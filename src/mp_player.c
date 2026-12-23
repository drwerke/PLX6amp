/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PLX6amp contributors */
#include "mp_player.h"
#include "tgl_resample.h"
#include "tgl_ring.h"
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#ifdef __APPLE__
#include <mach/mach.h>
#endif

#define BLOCK 2048             /* stereo samples per decoding round */
#define MARKS 32

struct mp_player {
    const mp_net_cfg *cfg;
    mp_resolve_fn resolve;
    mp_next_fn next;
    void *ctx;
    tgl_ring ring;
    uint32_t prime;            /* in int16 samples */
    pthread_t thread;
    int running, cancel, first;
    long long first_ms;
    /* shared with the callback: atomics only */
    int primed, done;
    uint32_t underruns;
    /* shared between decoder and interface: under the mutex (never in the callback) */
    pthread_mutex_t mu;
    struct { uint32_t pos; int item; long long base_ms; } mark[MARKS];
    int nmarks;
    mp_status st;
};

static long long thread_cpu_us(void)
{
#ifdef __APPLE__
    thread_basic_info_data_t i;
    mach_msg_type_number_t n = THREAD_BASIC_INFO_COUNT;
    thread_port_t t = mach_thread_self();
    kern_return_t r = thread_info(t, THREAD_BASIC_INFO, (thread_info_t)&i, &n);
    mach_port_deallocate(mach_task_self(), t);
    if (r != KERN_SUCCESS) return 0;
    return (long long)(i.user_time.seconds + i.system_time.seconds) * 1000000 +
           i.user_time.microseconds + i.system_time.microseconds;
#else
    struct timespec ts;
    clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts);
    return (long long)ts.tv_sec * 1000000 + ts.tv_nsec / 1000;
#endif
}

static int stop_requested(mp_player *p) { return __atomic_load_n(&p->cancel, __ATOMIC_ACQUIRE); }

/* writes into the ring, waiting for the callback to free space */
static int push(mp_player *p, const int16_t *s, uint32_t n)
{
    while (n) {
        uint32_t w;
        if (stop_requested(p)) return 0;
        w = tgl_ring_space(&p->ring) & ~1u;
        if (w > n) w = n;
        if (w) { w = tgl_ring_write(&p->ring, s, w); s += w; n -= w; }
        if (n) usleep(20000);
    }
    return 1;
}

static void set_error(mp_player *p, int err, int status, int net)
{
    pthread_mutex_lock(&p->mu);
    p->st.track_errors++;
    p->st.last_err = err;
    p->st.last_status = status;
    if (net) p->st.net_lost = 1;
    pthread_mutex_unlock(&p->mu);
}

static void add_resumes(mp_player *p, int n)
{
    pthread_mutex_lock(&p->mu);
    p->st.resumes += (uint32_t)n;
    pthread_mutex_unlock(&p->mu);
}

static int pause_ms(mp_player *p, int ms)
{
    while (ms > 0 && !stop_requested(p)) { usleep(100000); ms -= 100; }
    return !stop_requested(p);
}

enum { T_OK, T_FAIL, T_NET, T_STOP };

/* one request: open, seek, decode. *got_ms = audio produced. 1 in *again = redo with the fallback format */
static int decode_once(mp_player *p, mp_track *t, long long start_ms, long long *got_ms, int *again, int *err, int *status)
{
    mp_stream s;
    mp_netinfo info;
    void *dec = NULL;
    tgl_resampler *rl = NULL, *rr = NULL;
    int16_t in[BLOCK * 2], mono[BLOCK], *out = NULL, *l = NULL, *r = NULL;
    int rate = 0, n = 0, max_out = 0, i, res = T_FAIL;
    long long cpu = thread_cpu_us(), frames_out = 0, discard = 0;

    *got_ms = 0; *again = 0; *err = MP_E_PROTO; *status = 0;
    if (!mp_stream_open(&s, p->cfg, t->url, t->headers, &p->cancel, &info)) {
        if (stop_requested(p)) return T_STOP;
        *err = info.err ? info.err : MP_E_PROTO;
        *status = info.status;
        if (t->fallback && info.status) *again = 1;
        return mp_err_is_network(info.err) ? T_NET : T_FAIL;
    }
    dec = t->codec->open(&s, &rate);
    if (!dec || (start_ms > 0 && !t->at_offset && (!t->codec->seek || !t->codec->seek(dec, start_ms)))) {
        if (mp_err_is_network(s.err)) { *err = s.err; res = T_NET; }
        else if (t->fallback) *again = 1;
        goto out;
    }
    if (t->at_offset) discard = start_ms % 1000 * MP_RATE / 1000;    /* the requested offset is in whole seconds */
    if (rate != MP_RATE) {
        rl = tgl_resampler_new(rate, MP_RATE);
        rr = tgl_resampler_new(rate, MP_RATE);
        if (!rl || !rr) goto out;
        max_out = tgl_resampler_max_out(rl, BLOCK);
        l = malloc((size_t)max_out * sizeof *l);
        r = malloc((size_t)max_out * sizeof *r);
        out = malloc((size_t)max_out * 2 * sizeof *out);
        if (!l || !r || !out) goto out;
    }

    while (!stop_requested(p) && (n = t->codec->read(dec, in, BLOCK)) > 0) {
        const int16_t *src = in;
        int frames = n;
        if (rl) {
            int a, b;
            for (i = 0; i < n; i++) mono[i] = in[2 * i];
            a = tgl_resampler_process(rl, mono, n, l, max_out);
            for (i = 0; i < n; i++) mono[i] = in[2 * i + 1];
            b = tgl_resampler_process(rr, mono, n, r, max_out);
            if (a < 0 || a != b) break;
            for (i = 0; i < a; i++) { out[2 * i] = l[i]; out[2 * i + 1] = r[i]; }
            src = out; frames = a;
        }
        if (discard) {
            int skip = discard < frames ? (int)discard : frames;
            discard -= skip; src += 2 * skip; frames -= skip;
        }
        {
            long long now = thread_cpu_us();
            pthread_mutex_lock(&p->mu);
            p->st.cpu_us += now - cpu;
            p->st.audio_us += (long long)frames * 1000000 / MP_RATE;
            pthread_mutex_unlock(&p->mu);
            cpu = now;
        }
        if (!push(p, src, (uint32_t)frames * 2)) break;
        frames_out += frames;
    }
    *got_ms = frames_out * 1000 / MP_RATE;
    if (stop_requested(p)) res = T_STOP;
    else if (n < 0 || s.err) {
        *err = s.err ? s.err : MP_E_PROTO;
        *status = s.status;
        res = mp_err_is_network(s.err) ? T_NET : T_FAIL;
    } else res = T_OK;
out:
    if (stop_requested(p)) res = T_STOP;
    add_resumes(p, s.resumes);
    if (dec) t->codec->close(dec);
    tgl_resampler_free(rl); tgl_resampler_free(rr);
    free(l); free(r); free(out);
    mp_stream_close(&s);
    return res;
}

static int play_item(mp_player *p, mp_track *t, int item, long long pos)
{
    int attempt = 0, tries = 0, resuming = 0;
    for (;;) {
        long long got = 0;
        int r, again = 0, err = MP_E_PROTO, status = 0, cut;
        memset(t, 0, sizeof *t);
        r = p->resolve(p->ctx, item, pos, attempt, t, &p->cancel);
        if (stop_requested(p)) return T_STOP;
        if (r == -2) { r = T_NET; err = MP_E_CONNECT; }
        else if (r != 1) r = T_FAIL;
        else {
            r = decode_once(p, t, pos, &got, &again, &err, &status);
            if (r == T_STOP) return r;
            if (again && attempt < 2) { attempt++; continue; }
            if (resuming && got > 0) add_resumes(p, 1);
        }
        /* transcoded stream ended long before the track (session closed by the server): it counts as a drop */
        cut = r == T_OK && t->at_offset && got >= 1000 && t->duration_ms > 0 && pos + got < t->duration_ms - 5000;
        if (r == T_OK && !cut) return T_OK;
        if (got > 5000) tries = 0;
        /* resume by requesting the stream from the point reached */
        if ((t->at_offset || (r == T_NET && !got)) && tries < 3) {
            tries++;
            pos += got;
            resuming = 1;
            if (!pause_ms(p, 500 * tries)) return T_STOP;
            continue;
        }
        if (cut) return T_OK;
        set_error(p, err, status, r == T_NET);
        return r;
    }
}

static void *run(void *arg)
{
    mp_player *p = arg;
    mp_track *t = malloc(sizeof *t);
    int item = p->first, failed = 0;
    long long ms = p->first_ms;
    /* the next item is opened as soon as decoding ends, while the ring is still playing */
    while (t && item >= 0 && !stop_requested(p)) {
        uint32_t at = p->ring.head;
        int r;
        pthread_mutex_lock(&p->mu);
        if (p->nmarks == MARKS) memmove(p->mark, p->mark + 1, (size_t)(--p->nmarks) * sizeof p->mark[0]);
        p->mark[p->nmarks].pos = at;
        p->mark[p->nmarks].item = item;
        p->mark[p->nmarks].base_ms = ms;
        p->nmarks++;
        pthread_mutex_unlock(&p->mu);
        r = play_item(p, t, item, ms);
        if (r == T_STOP || r == T_NET) break;     /* network lost: stay on this item */
        if (r == T_FAIL) {
            if (++failed >= 3) break;             /* do not run through the whole queue */
        } else failed = 0;
        item = p->next(p->ctx, item);
        ms = 0;
    }
    free(t);
    __atomic_store_n(&p->done, 1, __ATOMIC_RELEASE);
    return NULL;
}

static int spawn(mp_player *p, int item, long long ms)
{
    pthread_attr_t a;
    p->cancel = 0; p->done = 0; p->first = item; p->first_ms = ms;
    pthread_attr_init(&a);
    pthread_attr_setstacksize(&a, 1 << 20);
    p->running = pthread_create(&p->thread, &a, run, p) == 0;
    pthread_attr_destroy(&a);
    if (!p->running) p->done = 1;
    return p->running;
}

/* audible item: the last mark already reached by the consumer. Call with the mutex held. */
static int audible(const mp_player *p, uint32_t tail)
{
    int i;
    for (i = p->nmarks - 1; i >= 0; i--)
        if ((int32_t)(tail - p->mark[i].pos) >= 0) return i;
    return -1;
}

void mp_player_reschedule(mp_player *p)
{
    uint32_t tail = __atomic_load_n(&p->ring.tail, __ATOMIC_ACQUIRE), pos = 0;
    int cur, later, cur_item = -1, later_item = -1, want;
    if (!p->running) return;
    pthread_mutex_lock(&p->mu);
    cur = audible(p, tail);
    later = cur >= 0 && cur + 1 < p->nmarks;
    if (cur >= 0) cur_item = p->mark[cur].item;
    if (later) { later_item = p->mark[cur + 1].item; pos = p->mark[cur + 1].pos; }
    pthread_mutex_unlock(&p->mu);
    if (cur < 0) return;
    want = p->next(p->ctx, cur_item);
    if (later) {
        /* margin: the callback must not have read past the point we return to */
        if (later_item == want) return;
        if ((int32_t)(pos - tail) < 32768 && __atomic_load_n(&p->ring.head, __ATOMIC_ACQUIRE) != pos) return;
        mp_player_stop(p);
        /* if the callback got too close meanwhile, do not go back: continue from here */
        tail = __atomic_load_n(&p->ring.tail, __ATOMIC_ACQUIRE);
        if (p->ring.head != pos && (int32_t)(pos - tail) < 16384) pos = p->ring.head;
        __atomic_store_n(&p->ring.head, pos, __ATOMIC_RELEASE);
        p->nmarks = cur + 1;                        /* the thread is stopped */
        p->st.net_lost = 0;
    } else {
        if (!__atomic_load_n(&p->done, __ATOMIC_ACQUIRE) || p->st.net_lost || want < 0 || !tgl_ring_avail(&p->ring)) return;
        mp_player_stop(p);
    }
    if (want >= 0) spawn(p, want, 0);
    else __atomic_store_n(&p->done, 1, __ATOMIC_RELEASE);
}

mp_player *mp_player_new(const mp_net_cfg *cfg, mp_resolve_fn resolve, mp_next_fn next, void *ctx, uint32_t ring_pow2,
                         int prime_ms)
{
    mp_player *p = calloc(1, sizeof *p);
    if (!p || tgl_ring_init(&p->ring, ring_pow2)) { free(p); return NULL; }
    p->cfg = cfg; p->resolve = resolve; p->next = next; p->ctx = ctx;
    p->prime = (uint32_t)((long long)prime_ms * MP_RATE / 1000 * 2);
    if (p->prime > ring_pow2 / 2) p->prime = ring_pow2 / 2;
    p->st.item = -1;
    pthread_mutex_init(&p->mu, NULL);
    return p;
}

void mp_player_stop(mp_player *p)
{
    if (!p->running) return;
    __atomic_store_n(&p->cancel, 1, __ATOMIC_RELEASE);
    pthread_join(p->thread, NULL);
    p->running = 0;
}

int mp_player_start(mp_player *p, int item, long long start_ms)
{
    mp_player_stop(p);
    tgl_ring_reset(&p->ring);
    p->primed = 0; p->nmarks = 0;
    p->underruns = 0;
    memset(&p->st, 0, sizeof p->st);
    p->st.item = -1;
    return spawn(p, item, start_ms > 0 ? start_ms : 0);
}

void mp_player_free(mp_player *p)
{
    if (!p) return;
    mp_player_stop(p);
    tgl_ring_free(&p->ring);
    pthread_mutex_destroy(&p->mu);
    free(p);
}

void mp_player_render(mp_player *p, int16_t *out, int frames)
{
    uint32_t want = (uint32_t)frames * 2, got = 0;
    int done = __atomic_load_n(&p->done, __ATOMIC_ACQUIRE);
    if (!__atomic_load_n(&p->primed, __ATOMIC_RELAXED)) {
        if (done || tgl_ring_avail(&p->ring) >= p->prime) __atomic_store_n(&p->primed, 1, __ATOMIC_RELAXED);
    }
    if (__atomic_load_n(&p->primed, __ATOMIC_RELAXED)) {
        got = tgl_ring_read(&p->ring, out, want);
        if (got < want && !done) {          /* the network cannot keep up: silence, and buffer again */
            __atomic_fetch_add(&p->underruns, 1, __ATOMIC_RELAXED);
            __atomic_store_n(&p->primed, 0, __ATOMIC_RELAXED);
        }
    }
    if (got < want) memset(out + got, 0, (want - got) * sizeof *out);
}

void mp_player_status(mp_player *p, mp_status *st)
{
    uint32_t tail = __atomic_load_n(&p->ring.tail, __ATOMIC_ACQUIRE);
    uint32_t avail = tgl_ring_avail(&p->ring);
    int i, done = __atomic_load_n(&p->done, __ATOMIC_ACQUIRE);
    pthread_mutex_lock(&p->mu);
    *st = p->st;
    st->item = -1; st->position_ms = 0;
    i = audible(p, tail);
    if (i >= 0) {
        st->item = p->mark[i].item;
        st->position_ms = p->mark[i].base_ms + (long long)((tail - p->mark[i].pos) / 2) * 1000 / MP_RATE;
    }
    pthread_mutex_unlock(&p->mu);
    st->finished = done && !avail;
    st->buffering = !done && !__atomic_load_n(&p->primed, __ATOMIC_RELAXED);
    st->buffered_ms = (uint32_t)((long long)(avail / 2) * 1000 / MP_RATE);
    st->underruns = __atomic_load_n(&p->underruns, __ATOMIC_RELAXED);
}
