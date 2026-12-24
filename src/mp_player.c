/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PLX6amp contributors */
#include "mp_player.h"
#include "mp_fmt.h"
#include "mp_xfade.h"
#include "tgl_resample.h"
#include "tgl_ring.h"
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <sys/time.h>
#include <time.h>
#include <unistd.h>
#ifdef __APPLE__
#include <mach/mach.h>
#endif

#define BLOCK 2048             /* stereo samples per decoding round */
#define MARKS 32
#define SEEK_HEADER (64 * 1024)   /* asked first when opening to seek: the metadata */

/* where the previous track ended in the ring: what a crossfade needs to know about it */
typedef struct { int valid, item; uint32_t end, seg; long long dur_ms; } mp_tail;
enum { XF_NONE, XF_ARMED, XF_COLLECT };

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
    uint32_t underruns, under_total;
    int first_ms_out;                   /* mp_status.first_ms */
    long long start_us;                 /* set while the audio is stopped */
    long long last_us, block_us;        /* callback only: when it last ran and how long that block lasts */
    uint32_t late_calls, late_max_ms;
    /* heads */
    mp_head_fn head_fn;
    void *head_ctx;
    long long tap_us;
    int fresh;                          /* the next item of the thread is the one the user asked for */
    int measure, resolve_ms;            /* decoding thread: wait_ms still to be published */
    /* shared between decoder and interface: under the mutex (never in the callback) */
    pthread_mutex_t mu;
    struct mp_mark {
        uint32_t pos; int item; long long base_ms;
        int mode, mode2;           /* how it was opened; again from pos2 if opened another way on the way */
        uint32_t pos2;
        mp_tail before;            /* the previous track, to come back here */
        int wanted;                /* a crossfade was called for */
        uint32_t xpos, xlen;       /* samples rewritten by it, and their original values */
        int16_t *saved;
    } mark[MARKS];
    int nmarks;
    mp_status st;
    /* volume levelling: `gain` is read by the callback; the rest is under the mutex */
    mp_gain gain;
    mp_gain_cfg gain_cfg;
    mp_album_fn album;
    struct { mp_rg rg; int item, seen, mixed; } loud[MP_GAIN_SEGS];
    int seen;                      /* loudness data has been met: see mp_player_seen_gain */
    int keep_item, keep_seen;      /* restart inside a track: it keeps its neutral level */
    int newtrack;                  /* decoding thread: the next segment starts a track */
    char tags_url[1024];           /* last header read for its tags, and the result */
    mp_rg tags;
    mp_eq eq;                      /* run by the callback */
    /* crossfade */
    int xf_ms;
    mp_xfade_fn xf;
    mp_tail prev;                  /* decoding thread; the interface only while it is stopped */
    uint32_t last_seg;
    int has_seg;
    struct { int state; int16_t *buf; uint32_t want, have; mp_tail from; } job;    /* decoding thread */
    long long mixed_us;            /* decoding thread: mixing time still to be taken out of its CPU figure */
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

enum { T_OK, T_FAIL, T_NET, T_STOP, T_STALE };

static long long now_us(void)
{
    struct timeval t;
    gettimeofday(&t, NULL);
    return (long long)t.tv_sec * 1000000 + t.tv_usec;
}

static int has_gain(const mp_rg *rg) { return (rg->have & (MP_RG_TRACK_GAIN | MP_RG_ALBUM_GAIN)) != 0; }

/* mu held */
static int32_t target_for(mp_player *p, const mp_rg *rg, int item, int seen)
{
    mp_gain_cfg c = p->gain_cfg;
    c.neutral = !seen;
    return mp_gain_target(&c, rg, p->album ? p->album(p->ctx, item) : 0);
}

static void set_opening(mp_player *p, int on)
{
    pthread_mutex_lock(&p->mu);
    p->st.opening = on;
    pthread_mutex_unlock(&p->mu);
}

/* publishes the gain of the samples from ring position `at`. `mixed`: a crossfade, where the gains are already in the
 * samples. Returns the segment number. */
static uint32_t add_segment_at(mp_player *p, int item, const mp_rg *rg, uint32_t at, int mixed)
{
    uint32_t i;
    for (;;) {
        int ok, seen;
        pthread_mutex_lock(&p->mu);
        i = p->gain.count;
        if (has_gain(rg)) p->seen = 1;
        if (item != p->keep_item) p->keep_item = -1;
        seen = item == p->keep_item ? p->keep_seen : p->seen;
        ok = mp_gain_add(&p->gain, at, mixed ? MP_GAIN_UNITY : target_for(p, rg, item, seen), mixed ? 0 : p->newtrack);
        if (ok) {
            p->loud[i % MP_GAIN_SEGS].rg = *rg;
            p->loud[i % MP_GAIN_SEGS].item = item;
            p->loud[i % MP_GAIN_SEGS].seen = seen;
            p->loud[i % MP_GAIN_SEGS].mixed = mixed;
        }
        pthread_mutex_unlock(&p->mu);
        if (ok || stop_requested(p)) break;
        usleep(20000);
    }
    if (!mixed) { p->newtrack = 0; p->last_seg = i; p->has_seg = 1; }
    return i;
}

static uint32_t add_segment(mp_player *p, int item, const mp_rg *rg)
{
    return add_segment_at(p, item, rg, p->ring.head, 0);
}

/* ---- crossfade, producer side (see mp_xfade.h) ---- */

static int xfade_allowed(mp_player *p, int from, int to)
{
    return __atomic_load_n(&p->xf_ms, __ATOMIC_RELAXED) && p->xf && from != to && to >= 0
           && !__atomic_load_n(&p->gain.stop_after, __ATOMIC_ACQUIRE) && p->xf(p->ctx, from, to);
}

/* frames of the previous track the listener has not reached yet */
static long long still_to_play(const mp_player *p)
{
    return (int32_t)(p->job.from.end - __atomic_load_n(&p->ring.tail, __ATOMIC_ACQUIRE)) / 2;
}

static void job_free(mp_player *p)
{
    free(p->job.buf);
    p->job.buf = NULL;
    p->job.have = 0;
    p->job.state = XF_NONE;
}

/* decides how long the fade can be and starts collecting the beginning of the next track */
static void collect_begin(mp_player *p, long long dur_ms)
{
    long long want = (long long)__atomic_load_n(&p->xf_ms, __ATOMIC_RELAXED) * MP_RATE / 1000, pure, left;
    p->job.state = XF_NONE;
    if (p->gain.count - p->job.from.seg >= MP_GAIN_SEGS) return;
    /* only samples of the previous track alone: not its own fade-in */
    pure = (int32_t)(p->job.from.end - p->gain.seg[p->job.from.seg % MP_GAIN_SEGS].pos) / 2;
    left = still_to_play(p);
    if (want > pure) want = pure;
    if (p->job.from.dur_ms > 0 && want > p->job.from.dur_ms * MP_RATE / 2000) want = p->job.from.dur_ms * MP_RATE / 2000;
    if (dur_ms > 0 && want > dur_ms * MP_RATE / 2000) want = dur_ms * MP_RATE / 2000;
    if (left < MP_XF_GIVE_UP) return;
    if (want > left - MP_XF_MARGIN) want = left - MP_XF_MARGIN;
    if (want < MP_XF_SHORTEST) return;
    p->job.buf = malloc((size_t)want * 2 * sizeof *p->job.buf);
    if (!p->job.buf) return;
    p->job.want = (uint32_t)want;
    p->job.have = 0;
    p->job.state = XF_COLLECT;
}

/* mixes what has been collected over the end of the previous track, or gives up and lets it follow as it is */
static int collect_end(mp_player *p, int item, const mp_rg *rg, int mix, int ended)
{
    uint32_t have = p->job.have, used = 0, end = p->job.from.end;
    long long frames = have, left = still_to_play(p);
    int16_t *saved = NULL;
    int ok;
    if (ended && have < p->job.want) frames = have / 2;       /* shorter than announced: half of it at most */
    if (frames > left - MP_XF_MARGIN) frames = left - MP_XF_MARGIN;
    frames &= ~1LL;
    if (mix && frames >= MP_XF_SHORTEST && !__atomic_load_n(&p->gain.stop_after, __ATOMIC_ACQUIRE))
        saved = malloc((size_t)frames * 2 * sizeof *saved);
    if (saved) {
        uint32_t n = (uint32_t)frames, pos = end - 2 * n;
        int32_t ga, gb;
        long long t0 = now_us();
        pthread_mutex_lock(&p->mu);
        ga = __atomic_load_n(&p->gain.seg[p->job.from.seg % MP_GAIN_SEGS].target, __ATOMIC_RELAXED);
        gb = target_for(p, rg, item, item == p->keep_item ? p->keep_seen : p->seen || has_gain(rg));
        pthread_mutex_unlock(&p->mu);
        add_segment_at(p, item, rg, pos, 1);
        mp_xfade_mix(&p->ring, pos, p->job.buf, n, ga, gb, saved);
        __atomic_store_n(&p->ring.head, end, __ATOMIC_RELEASE);        /* publishes the rewritten samples */
        add_segment(p, item, rg);
        pthread_mutex_lock(&p->mu);
        if (p->nmarks) {
            struct mp_mark *m = &p->mark[p->nmarks - 1];
            int i;
            for (i = 0; i < p->nmarks - 1; i++)               /* fades already heard need no undo */
                if (p->mark[i].saved && (int32_t)(__atomic_load_n(&p->ring.tail, __ATOMIC_ACQUIRE) - (p->mark[i].xpos + p->mark[i].xlen)) >= 0) {
                    free(p->mark[i].saved);
                    p->mark[i].saved = NULL;
                }
            m->saved = saved; m->xpos = pos; m->xlen = 2 * n;
            m->pos = pos + n;                             /* the track changes in the middle of the fade */
            m->base_ms = (long long)(n / 2) * 1000 / MP_RATE;
        }
        p->st.mix_us += now_us() - t0;
        p->mixed_us += now_us() - t0;
        p->st.fades++;
        pthread_mutex_unlock(&p->mu);
        used = n;
    } else add_segment(p, item, rg);
    ok = push(p, p->job.buf + 2 * used, (have - used) * 2);
    job_free(p);
    return ok;
}

/* decoded audio goes to the ring, or first into the buffer of a crossfade */
static int emit(mp_player *p, int item, const mp_rg *rg, const int16_t *src, uint32_t frames)
{
    if (p->job.state == XF_COLLECT) {
        uint32_t take = p->job.want - p->job.have;
        if (take > frames) take = frames;
        memcpy(p->job.buf + 2 * p->job.have, src, (size_t)take * 2 * sizeof *src);
        p->job.have += take;
        src += 2 * take; frames -= take;
        if (p->job.have == p->job.want) { if (!collect_end(p, item, rg, 1, 0)) return 0; }
        else if (still_to_play(p) < MP_XF_GIVE_UP) { if (!collect_end(p, item, rg, 0, 0)) return 0; }
    }
    return !frames || push(p, src, frames * 2);
}

/* tags of the original file of a converted stream: one small request, remembered for resumes */
static void original_tags(mp_player *p, const mp_track *t, mp_rg *rg)
{
    if (strcmp(p->tags_url, t->tags_url)) {
        mp_rg found;
        memset(&found, 0, sizeof found);
        mp_rg_fetch(p->cfg, t->tags_url, t->headers, &p->cancel, &found);
        if (stop_requested(p)) return;
        p->tags = found;
        memcpy(p->tags_url, t->tags_url, sizeof p->tags_url);
    }
    mp_rg_merge(rg, &p->tags);
}

/* the tags arrived after the samples were published: the volume moves with a ramp */
static void late_tags(mp_player *p, const mp_track *t, int item, uint32_t seg, mp_rg *rg)
{
    original_tags(p, t, rg);
    pthread_mutex_lock(&p->mu);
    p->loud[seg % MP_GAIN_SEGS].rg = *rg;
    if (has_gain(rg)) p->seen = 1;
    mp_gain_set(&p->gain, seg, target_for(p, rg, item, p->loud[seg % MP_GAIN_SEGS].seen));
    pthread_mutex_unlock(&p->mu);
}

/* what is about to be decoded was opened as `mode`. The track that follows is opened long before it is heard, so
 * the note stays with its place in the ring. */
static void note_mode(mp_player *p, int mode)
{
    pthread_mutex_lock(&p->mu);
    if (p->nmarks) {
        struct mp_mark *m = &p->mark[p->nmarks - 1];
        if (!m->mode || p->ring.head == m->pos) { m->mode = mode; m->mode2 = 0; }     /* nothing heard the old way */
        else if (mode != (m->mode2 ? m->mode2 : m->mode)) { m->mode2 = mode; m->pos2 = p->ring.head; }
    }
    pthread_mutex_unlock(&p->mu);
}

/* one request: open, seek, decode. *got_ms = audio produced. 1 in *again = redo with the fallback format */
static int decode_once(mp_player *p, mp_track *t, int item, long long start_ms, int fresh, char *failed,
                       long long *got_ms, int *again, int *err, int *status)
{
    mp_stream s;
    mp_netinfo info;
    void *dec = NULL;
    tgl_resampler *rl = NULL, *rr = NULL;
    int16_t in[BLOCK * 2], mono[BLOCK], *out = NULL, *l = NULL, *r = NULL;
    int rate = 0, n = 0, max_out = 0, i, res = T_FAIL, decoded = 0;
    long long cpu = thread_cpu_us(), frames_out = 0, discard = 0;
    mp_rg rg;
    uint32_t seg, enough;
    int late;

    *got_ms = 0; *again = 0; *err = MP_E_PROTO; *status = 0;
    /* this one is opened to seek inside it */
    int to_seek = start_ms > 0 && !t->at_offset && !t->positioned && !t->file_off && t->codec->seek;
    long long opened = now_us();
    mp_head *head = NULL;
    if (fresh && p->head_fn && !start_ms && !t->at_offset && !t->positioned && !t->file_off)
        head = p->head_fn(p->head_ctx, t->url);
    if (head) {
        mp_stream_open_head(&s, p->cfg, t->url, t->headers, &p->cancel, head);
        pthread_mutex_lock(&p->mu);
        p->st.prepared = 1;
        pthread_mutex_unlock(&p->mu);
    } else if (!(to_seek ? mp_stream_open_start(&s, p->cfg, t->url, t->headers, &p->cancel, &info, SEEK_HEADER)
                         : mp_stream_open(&s, p->cfg, t->url, t->headers, &p->cancel, &info))) {
        if (stop_requested(p)) return T_STOP;
        *err = info.err ? info.err : MP_E_PROTO;
        *status = info.status;
        /* a busy server says nothing against the format on trial: the same one is asked again */
        if (t->fallback && info.status && (!t->trial[0] || mp_fmt_weight(info.status) != MP_FMT_PASSING)) *again = 1;
        return mp_err_is_network(info.err) ? T_NET : T_FAIL;
    }
    if (t->file_off > 0 && !mp_stream_seek(&s, t->file_off)) goto out;
    dec = t->codec->open(&s, &rate);
    if (!dec || (start_ms > 0 && !t->at_offset && !t->positioned && (!t->codec->seek || !t->codec->seek(dec, start_ms)))) {
        if (s.stale) res = T_STALE;
        else if (mp_err_is_network(s.err)) { *err = s.err; res = T_NET; }
        else if (t->fallback) { *again = 1; *status = 200; }
        goto out;
    }
    if (to_seek && s.fd < 0) {
        pthread_mutex_lock(&p->mu);
        p->st.seeks++;
        p->st.seek_requests = s.requests;
        p->st.seek_kb = (int)(s.bytes / 1024);
        p->st.seek_ms = (int)((now_us() - opened) / 1000);
        pthread_mutex_unlock(&p->mu);
    }
    note_mode(p, t->mode);
    if (t->at_offset) discard = start_ms % 1000 * MP_RATE / 1000;    /* the requested offset is in whole seconds */
    if (t->positioned) discard = t->skip_ms * MP_RATE / 1000;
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

    memset(&rg, 0, sizeof rg);
    if (t->codec->gain) { const mp_rg *tag = t->codec->gain(dec); if (tag) rg = *tag; }
    mp_rg_merge(&rg, &t->rg);
    /* The original is only asked for when audio is already buffered, so that nothing starts later. At the start of a
     * playback it is read once enough has been decoded, and the volume then moves with a ramp. */
    late = t->tags_url[0] && !(rg.have & (MP_RG_TRACK_GAIN | MP_RG_ALBUM_GAIN));
    enough = p->ring.cap / 4 < 6 * MP_RATE * 2 ? p->ring.cap / 4 : 6 * MP_RATE * 2;
    if (late && tgl_ring_avail(&p->ring) >= enough) { original_tags(p, t, &rg); late = 0; }
    if (p->job.state == XF_ARMED) {
        if (!start_ms && !late) collect_begin(p, t->duration_ms);
        else p->job.state = XF_NONE;
    }
    seg = p->job.state == XF_COLLECT ? 0 : add_segment(p, item, &rg);
    set_opening(p, late);

    while (!stop_requested(p) && (n = t->codec->read(dec, in, BLOCK)) > 0) {
        const int16_t *src = in;
        int frames = n;
        if (!decoded) {             /* at the first sound, not at the end: the listener may skip long before */
            decoded = 1;
            if (t->trial[0]) mp_fmt_ok(t->trial);
            if (failed[0]) { mp_fmt_fail(failed, mp_fmt_weight(t->trial_status)); failed[0] = 0; }
        }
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
            p->st.cpu_us += now - cpu > p->mixed_us ? now - cpu - p->mixed_us : 0;
            p->mixed_us = 0;
            p->st.audio_us += (long long)frames * 1000000 / MP_RATE;
            if (p->measure && s.wait_ms >= 0) { p->st.wait_ms = p->resolve_ms + s.wait_ms; p->measure = 0; }
            pthread_mutex_unlock(&p->mu);
            cpu = now;
        }
        if (!emit(p, item, &rg, src, (uint32_t)frames)) break;
        frames_out += frames;
        if (late && tgl_ring_avail(&p->ring) >= enough) { late = 0; late_tags(p, t, item, seg, &rg); set_opening(p, 0); }
    }
    if (late && !stop_requested(p)) late_tags(p, t, item, seg, &rg);      /* shorter than the threshold */
    if (p->job.state == XF_COLLECT && !stop_requested(p)) {
        if (p->job.have) collect_end(p, item, &rg, n == 0 && !s.err, 1);
        else { job_free(p); p->job.state = XF_ARMED; }          /* nothing yet: the retry can still fade */
    }
    *got_ms = frames_out * 1000 / MP_RATE;
    /* opened but silent (not at the very end of the track, where there may be nothing left) */
    if (!stop_requested(p) && t->trial[0] && !decoded && !mp_err_is_network(s.err) &&
        (!t->duration_ms || start_ms < t->duration_ms - 2000)) { *again = 1; *status = 200; }
    if (stop_requested(p)) res = T_STOP;
    else if (s.stale) res = T_STALE;
    else if (n < 0 || s.err) {
        *err = s.err ? s.err : MP_E_PROTO;
        *status = s.status;
        res = mp_err_is_network(s.err) ? T_NET : T_FAIL;
    } else res = T_OK;
out:
    if (stop_requested(p)) res = T_STOP;
    add_resumes(p, s.resumes);
    if (p->job.state == XF_COLLECT) job_free(p);
    if (dec) t->codec->close(dec);
    tgl_resampler_free(rl); tgl_resampler_free(rr);
    free(l); free(r); free(out);
    mp_stream_close(&s);
    return res;
}

static int play_item(mp_player *p, mp_track *t, int item, long long pos, int fresh)
{
    int attempt = 0, tries = 0, resuming = 0, no_trial = 0, trial_status = 0;
    char failed[sizeof ((mp_track *)0)->trial] = "";      /* server whose AAC just failed, until the other format is heard */
    for (;;) {
        long long got = 0;
        int r, again = 0, err = MP_E_PROTO, status = 0, cut;
        memset(t, 0, sizeof *t);
        t->no_trial = no_trial;
        t->trial_status = trial_status;
        set_opening(p, 1);
        /* the user is waiting: whatever is being fetched in advance gives way */
        if (fresh && p->head_fn) p->head_fn(p->head_ctx, NULL);
        long long asked = now_us();
        r = p->resolve(p->ctx, item, pos, attempt, t, &p->cancel);
        if (stop_requested(p)) return T_STOP;
        if (r == -2) { r = T_NET; err = MP_E_CONNECT; }
        else if (r != 1) r = T_FAIL;
        else {
            p->resolve_ms = (int)((now_us() - asked) / 1000);
            r = decode_once(p, t, item, pos, fresh, failed, &got, &again, &err, &status);
            if (r == T_STOP) return r;
            /* the head did not fit what the server has now: ordinary opening, from the point reached */
            if (r == T_STALE) { fresh = 0; pos += got; continue; }
            if (again && attempt < 2) {
                if (t->trial[0]) {
                    memcpy(failed, t->trial, sizeof t->trial);
                    no_trial = 1;
                    trial_status = status;
                }
                attempt++;
                continue;
            }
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
        mp_tail before;
        int r, wanted;
        pthread_mutex_lock(&p->mu);
        if (p->nmarks == MARKS) {
            free(p->mark[0].saved);
            memmove(p->mark, p->mark + 1, (size_t)(--p->nmarks) * sizeof p->mark[0]);
        }
        pthread_mutex_unlock(&p->mu);
        before = p->prev;
        p->prev.valid = 0;
        wanted = before.valid && xfade_allowed(p, before.item, item);
        p->job.from = before;
        p->job.state = wanted && !ms && before.end == at ? XF_ARMED : XF_NONE;
        pthread_mutex_lock(&p->mu);
        memset(&p->mark[p->nmarks], 0, sizeof p->mark[0]);
        p->mark[p->nmarks].pos = at;
        p->mark[p->nmarks].item = item;
        p->mark[p->nmarks].base_ms = ms;
        p->mark[p->nmarks].before = before;
        p->mark[p->nmarks].wanted = wanted;
        p->nmarks++;
        pthread_mutex_unlock(&p->mu);
        p->newtrack = 1;
        p->has_seg = 0;
        int fresh = p->fresh;
        p->fresh = 0;
        p->measure = fresh;
        r = play_item(p, t, item, ms, fresh);
        p->measure = 0;
        set_opening(p, 0);
        job_free(p);
        if (r == T_OK && p->has_seg && p->ring.head != at) {
            p->prev.valid = 1;
            p->prev.item = item;
            p->prev.end = p->ring.head;
            p->prev.seg = p->last_seg;
            p->prev.dur_ms = t->duration_ms;
        } else if (p->ring.head == at) p->prev = before;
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

static void drop_saved(mp_player *p, int from)
{
    for (; from < p->nmarks; from++) { free(p->mark[from].saved); p->mark[from].saved = NULL; }
}

void mp_player_reschedule(mp_player *p)
{
    uint32_t tail = __atomic_load_n(&p->ring.tail, __ATOMIC_ACQUIRE), pos = 0;
    int cur, later, cur_item = -1, later_item = -1, want, wanted = 0, mixed = 0;
    if (!p->running) return;
    pthread_mutex_lock(&p->mu);
    cur = audible(p, tail);
    later = cur >= 0 && cur + 1 < p->nmarks;
    if (cur >= 0) cur_item = p->mark[cur].item;
    if (later) {
        const struct mp_mark *m = &p->mark[cur + 1];
        later_item = m->item;
        wanted = m->wanted;
        mixed = m->saved != NULL;
        pos = mixed ? m->xpos : m->pos;              /* where the samples that depend on it begin */
    }
    pthread_mutex_unlock(&p->mu);
    if (cur < 0) return;
    want = p->next(p->ctx, cur_item);
    if (later) {
        /* margin: the callback must not have read past the point we return to */
        if (later_item == want && wanted == xfade_allowed(p, cur_item, want)) return;
        if ((int32_t)(pos - tail) < 32768 && (mixed || __atomic_load_n(&p->ring.head, __ATOMIC_ACQUIRE) != pos)) return;
        mp_player_stop(p);
        tail = __atomic_load_n(&p->ring.tail, __ATOMIC_ACQUIRE);
        cur = audible(p, tail);                      /* the thread is stopped */
        if (cur >= 0 && p->mark[cur].item == cur_item && cur + 1 < p->nmarks) {
            struct mp_mark *m = &p->mark[cur + 1];
            pos = m->saved ? m->xpos : m->pos;
            /* if the callback got too close meanwhile, do not go back: continue from here */
            if (p->ring.head == pos || (int32_t)(pos - tail) >= 16384) {
                uint32_t head = pos;
                if (m->saved) { mp_xfade_restore(&p->ring, m->xpos, m->saved, m->xlen); head = m->before.end; }
                __atomic_store_n(&p->ring.head, head, __ATOMIC_RELEASE);
                mp_gain_truncate(&p->gain, pos);
                p->prev = m->before;
                drop_saved(p, cur + 1);
                p->nmarks = cur + 1;
            }
        } else if (p->nmarks) want = p->next(p->ctx, p->mark[p->nmarks - 1].item);   /* it is already being heard */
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
    p->first_ms_out = -1;
    p->keep_item = -1;
    mp_gain_init(&p->gain);
    mp_eq_init(&p->eq);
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
    p->keep_item = -1;
    if (p->gain.count) {                       /* the segment being heard before this start */
        uint32_t k = (p->gain.cur ? p->gain.cur - 1 : 0) % MP_GAIN_SEGS;
        if (p->loud[k].item == item) { p->keep_item = item; p->keep_seen = p->loud[k].seen; }
    }
    mp_gain_reset(&p->gain);
    mp_eq_reset(&p->eq);
    drop_saved(p, 0);
    p->prev.valid = 0;
    p->primed = 0; p->nmarks = 0;
    p->underruns = 0;
    memset(&p->st, 0, sizeof p->st);
    p->st.item = -1;
    p->st.wait_ms = -1;
    p->first_ms_out = -1;
    p->start_us = p->tap_us ? p->tap_us : now_us();
    p->tap_us = 0;
    p->last_us = 0;
    p->fresh = 1;
    return spawn(p, item, start_ms > 0 ? start_ms : 0);
}

void mp_player_free(mp_player *p)
{
    if (!p) return;
    mp_player_stop(p);
    drop_saved(p, 0);
    tgl_ring_free(&p->ring);
    pthread_mutex_destroy(&p->mu);
    free(p);
}

void mp_player_set_heads(mp_player *p, mp_head_fn take, void *ctx) { p->head_fn = take; p->head_ctx = ctx; }
void mp_player_tap(mp_player *p) { p->tap_us = now_us(); }
void mp_player_clock_reset(mp_player *p) { p->last_us = 0; }

/* a gap of more than twice the previous block, plus some slack: the system could not call in time */
static void clock_call(mp_player *p, long long now, int frames)
{
    if (p->last_us && now - p->last_us > 2 * p->block_us + 20000) {
        uint32_t ms = (uint32_t)((now - p->last_us) / 1000);
        __atomic_fetch_add(&p->late_calls, 1, __ATOMIC_RELAXED);
        if (ms > __atomic_load_n(&p->late_max_ms, __ATOMIC_RELAXED)) __atomic_store_n(&p->late_max_ms, ms, __ATOMIC_RELAXED);
    }
    p->last_us = now;
    p->block_us = (long long)frames * 1000000 / MP_RATE;
}

void mp_player_render(mp_player *p, int16_t *out, int frames)
{
    long long now = now_us();
    clock_call(p, now, frames);
    uint32_t want = (uint32_t)frames * 2, got = 0;
    int done = __atomic_load_n(&p->done, __ATOMIC_ACQUIRE);
    if (!__atomic_load_n(&p->primed, __ATOMIC_RELAXED)) {
        if (done || tgl_ring_avail(&p->ring) >= p->prime) __atomic_store_n(&p->primed, 1, __ATOMIC_RELAXED);
    }
    if (__atomic_load_n(&p->primed, __ATOMIC_RELAXED)) {
        uint32_t tail = p->ring.tail, may = mp_gain_limit(&p->gain, tail, want);
        got = tgl_ring_read(&p->ring, out, may);
        mp_gain_apply(&p->gain, out, got, tail);
        if (got && __atomic_load_n(&p->first_ms_out, __ATOMIC_RELAXED) < 0)
            __atomic_store_n(&p->first_ms_out, (int)((now - p->start_us) / 1000), __ATOMIC_RELAXED);
        if (got < may && !done) {          /* the network cannot keep up: silence, and buffer again */
            __atomic_fetch_add(&p->underruns, 1, __ATOMIC_RELAXED);
            __atomic_fetch_add(&p->under_total, 1, __ATOMIC_RELAXED);
            __atomic_store_n(&p->primed, 0, __ATOMIC_RELAXED);
        }
    }
    if (got < want) memset(out + got, 0, (want - got) * sizeof *out);
    mp_eq_process(&p->eq, out, (uint32_t)frames);
}

void mp_player_status(mp_player *p, mp_status *st)
{
    uint32_t tail = __atomic_load_n(&p->ring.tail, __ATOMIC_ACQUIRE);
    uint32_t avail = tgl_ring_avail(&p->ring);
    int i, done = __atomic_load_n(&p->done, __ATOMIC_ACQUIRE);
    pthread_mutex_lock(&p->mu);
    *st = p->st;
    st->item = -1; st->position_ms = 0; st->mode = 0;
    i = audible(p, tail);
    if (i >= 0) {
        const struct mp_mark *m = &p->mark[i];
        st->item = p->mark[i].item;
        st->mode = m->mode2 && (int32_t)(tail - m->pos2) >= 0 ? m->mode2 : m->mode;
        st->position_ms = p->mark[i].base_ms + (long long)((tail - p->mark[i].pos) / 2) * 1000 / MP_RATE;
    }
    pthread_mutex_unlock(&p->mu);
    st->finished = done && !avail;
    st->buffering = !done && !__atomic_load_n(&p->primed, __ATOMIC_RELAXED);
    st->buffered_ms = (uint32_t)((long long)(avail / 2) * 1000 / MP_RATE);
    st->underruns = __atomic_load_n(&p->underruns, __ATOMIC_RELAXED);
    st->underruns_total = __atomic_load_n(&p->under_total, __ATOMIC_RELAXED);
    st->first_ms = __atomic_load_n(&p->first_ms_out, __ATOMIC_RELAXED);
    st->late_calls = __atomic_load_n(&p->late_calls, __ATOMIC_RELAXED);
    st->late_max_ms = __atomic_load_n(&p->late_max_ms, __ATOMIC_RELAXED);
    st->eq_us = __atomic_load_n(&p->eq.cost_ns, __ATOMIC_RELAXED) / 1000;
    st->eq_audio_us = (long long)__atomic_load_n(&p->eq.cost_frames, __ATOMIC_RELAXED) * 1000000 / MP_RATE;
}

void mp_player_set_gain(mp_player *p, const mp_gain_cfg *cfg, mp_album_fn album)
{
    uint32_t i, n;
    pthread_mutex_lock(&p->mu);
    p->gain_cfg = *cfg;
    p->album = album;
    if (!cfg->neutral) p->seen = 1;
    n = p->gain.count;
    i = __atomic_load_n(&p->gain.cur, __ATOMIC_ACQUIRE);
    if (i) i--;                        /* the segment being heard, and those after it */
    for (; i != n && (int32_t)(n - i) > 0; i++) {
        uint32_t k = i % MP_GAIN_SEGS;
        if (p->loud[k].mixed) continue;
        mp_gain_set(&p->gain, i, target_for(p, &p->loud[k].rg, p->loud[k].item, p->loud[k].seen));
    }
    pthread_mutex_unlock(&p->mu);
}

int mp_player_seen_gain(mp_player *p)
{
    int v;
    pthread_mutex_lock(&p->mu);
    v = p->seen;
    pthread_mutex_unlock(&p->mu);
    return v;
}

void mp_player_fade(mp_player *p, int ms)
{
    mp_gain_fade(&p->gain, (int32_t)((long long)ms * MP_RATE / 1000));
}

void mp_player_stop_after_track(mp_player *p, int on)
{
    int was;
    if (!on) __atomic_store_n(&p->gain.slept, 0, __ATOMIC_RELEASE);
    was = __atomic_exchange_n(&p->gain.stop_after, on, __ATOMIC_ACQ_REL);
    if (on && !was) mp_player_reschedule(p);      /* the track must end whole: a fade already prepared is undone */
}

void mp_player_set_crossfade(mp_player *p, int ms, mp_xfade_fn allow)
{
    int was = p->xf_ms;
    ms = ms <= 0 ? 0 : ms < MP_XF_MIN_MS ? MP_XF_MIN_MS : ms > MP_XF_MAX_MS ? MP_XF_MAX_MS : ms;
    p->xf = allow;
    __atomic_store_n(&p->xf_ms, ms, __ATOMIC_RELEASE);
    if (!was != !ms) mp_player_reschedule(p);
}

void mp_player_set_eq(mp_player *p, int on, const int gain_mdb[MP_EQ_BANDS])
{
    mp_eq_set s;
    mp_eq_design(&s, on, gain_mdb);
    mp_eq_publish(&p->eq, &s);
}

int mp_player_slept(const mp_player *p) { return __atomic_load_n(&p->gain.slept, __ATOMIC_ACQUIRE); }
