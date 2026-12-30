/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PLX6amp contributors */
#include "mp_dl.h"
#include "mp_adts.h"
#include "mp_fmt.h"
#include "mp_mp3.h"
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/statvfs.h>
#include <sys/time.h>
#include <unistd.h>

#define MAX_TRIES 5
#define MAX_TRACKS 20000
#define META_MAX 65536
#define REC_MAX (32 * 1024 * 1024)
#define SCAN_MAX (1024 * 1024)        /* how far into a local file its tags are looked for */

typedef struct {
    mp_dl_item it;                 /* it.meta is owned */
    int state, error, single, tries;
    int rebuilt;                   /* made up while repairing: its record must be written */
    long long expected;            /* length the server declared for the original */
    long long bytes, estimate;
    long long retry_at;
    unsigned seq, uid;
    mp_rg rg;                      /* loudness of the original: optional at the end of the record */
} track;

typedef struct {
    char server[MP_DL_ID], key[MP_DL_ID];
    void *meta;
    size_t meta_len;
    mp_dl_item *items;             /* metadata of every member: a damaged track record is rebuilt from here */
    int n;
    unsigned seq;
} coll;

struct mp_dl {
    mp_dl_cfg cfg;
    char *dir;
    /* lock order: io, then mu. io serialises changes of the archive and of its files; mu protects memory only */
    pthread_mutex_t io, mu;
    pthread_cond_t cond;
    pthread_t thread;
    track **tr;
    int ntr, captr;
    coll **co;
    int nco, capco;
    unsigned seq, uid, version;
    int running, quit, paused, hold, full, cancel;
    unsigned active;               /* uid of the track being downloaded, 0 = none */
    char server[MP_DL_ID];
    long long limit, reserve;
    int net_fails;
    long long net_retry_at;
};

static long long now_ms(void)
{
    struct timeval tv;
    gettimeofday(&tv, NULL);
    return (long long)tv.tv_sec * 1000 + tv.tv_usec / 1000;
}

int mp_dl_valid_id(const char *s)
{
    size_t i;
    if (!s) return 0;
    for (i = 0; s[i]; i++) {
        char c = s[i];
        if (i >= MP_DL_ID - 1 || !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z'))) return 0;
    }
    return i > 0;
}

static int valid_ext(const char *e)
{
    return !strcmp(e, "flac") || !strcmp(e, "mp3") || !strcmp(e, "aac") || !strcmp(e, "m4a");
}

static int valid_item(const mp_dl_item *it)
{
    return mp_dl_valid_id(it->server) && mp_dl_valid_id(it->key) && memchr(it->ext, 0, sizeof it->ext) && valid_ext(it->ext)
        && it->meta_len <= META_MAX && it->size >= 0 && it->duration_ms >= 0;
}

/* every name is built from validated identifiers only */
static void make_path(const mp_dl *d, char *out, size_t cap, char kind, const char *server, const char *key, const char *ext)
{
    snprintf(out, cap, "%s/%c.%s.%s.%s", d->dir, kind, server, key, ext);
}

static long long file_size(const char *path)
{
    struct stat st;
    return !stat(path, &st) && S_ISREG(st.st_mode) ? (long long)st.st_size : -1;
}

/* ---- records ---- */

typedef struct { unsigned char *p; size_t n, cap; int bad; } wbuf;

static void w_raw(wbuf *w, const void *p, size_t n)
{
    if (w->bad) return;
    if (w->n + n > w->cap) {
        size_t cap = w->cap ? w->cap : 512;
        unsigned char *q;
        while (cap < w->n + n) cap *= 2;
        q = realloc(w->p, cap);
        if (!q) { w->bad = 1; return; }
        w->p = q; w->cap = cap;
    }
    if (n) memcpy(w->p + w->n, p, n);
    w->n += n;
}

static void w_num(wbuf *w, long long v)
{
    unsigned char b[8];
    int i;
    for (i = 0; i < 8; i++) b[i] = (unsigned char)((unsigned long long)v >> (8 * i));
    w_raw(w, b, 8);
}

static void w_blob(wbuf *w, const void *p, size_t n) { w_num(w, (long long)n); w_raw(w, p, n); }
static void w_str(wbuf *w, const char *s) { w_blob(w, s, strlen(s)); }

typedef struct { const unsigned char *p; size_t n; int bad; } rbuf;

static long long r_num(rbuf *r)
{
    unsigned long long v = 0;
    int i;
    if (r->bad || r->n < 8) { r->bad = 1; return 0; }
    for (i = 0; i < 8; i++) v |= (unsigned long long)r->p[i] << (8 * i);
    r->p += 8; r->n -= 8;
    return (long long)v;
}

static const void *r_blob(rbuf *r, size_t *len, size_t max)
{
    long long n = r_num(r);
    const void *p = r->p;
    if (r->bad || n < 0 || (unsigned long long)n > r->n || (unsigned long long)n > max) { r->bad = 1; *len = 0; return NULL; }
    r->p += n; r->n -= (size_t)n;
    *len = (size_t)n;
    return p;
}

static void r_str(rbuf *r, char *out, size_t cap)
{
    size_t n;
    const void *p = r_blob(r, &n, cap - 1);
    if (p) memcpy(out, p, n);
    out[p ? n : 0] = 0;
}

static uint32_t fnv(const unsigned char *p, size_t n)
{
    uint32_t h = 2166136261u;
    while (n--) { h ^= *p++; h *= 16777619u; }
    return h;
}

/* atomic replacement: temporary file, fsync, rename */
static int save(const char *path, wbuf *w)
{
    char tmp[1200];
    int fd, ok;
    size_t done = 0;
    w_num(w, fnv(w->p, w->n));
    if (w->bad) return 0;
    snprintf(tmp, sizeof tmp, "%s.tmp", path);
    fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC, 0600);
    if (fd < 0) return 0;
    while (done < w->n) {
        ssize_t r = write(fd, w->p + done, w->n - done);
        if (r <= 0) break;
        done += (size_t)r;
    }
    ok = done == w->n && !fsync(fd);
    ok = !close(fd) && ok;
    if (ok) ok = !rename(tmp, path);
    if (!ok) unlink(tmp);
    return ok;
}

/* whole record with a correct checksum; the caller frees */
static unsigned char *load(const char *path, rbuf *r, const char *magic)
{
    long long size = file_size(path);
    unsigned char *p;
    FILE *f;
    rbuf tail;
    if (size < 16 || size > REC_MAX || !(p = malloc((size_t)size))) return NULL;
    f = fopen(path, "rb");
    if (!f || fread(p, 1, (size_t)size, f) != (size_t)size) { if (f) fclose(f); free(p); return NULL; }
    fclose(f);
    tail.p = p + size - 8; tail.n = 8; tail.bad = 0;
    if (memcmp(p, magic, 8) || (uint32_t)r_num(&tail) != fnv(p, (size_t)size - 8)) { free(p); return NULL; }
    r->p = p + 8; r->n = (size_t)size - 16; r->bad = 0;
    return p;
}

static void w_item(wbuf *w, const mp_dl_item *it)
{
    w_str(w, it->key); w_str(w, it->ext);
    w_num(w, it->kbps); w_num(w, it->converted); w_num(w, it->size); w_num(w, it->duration_ms);
    w_blob(w, it->meta, it->meta_len);
}

static void *dup_mem(const void *p, size_t n)
{
    void *q = malloc(n ? n : 1);
    if (q && n) memcpy(q, p, n);
    return q;
}

static int r_item(rbuf *r, mp_dl_item *it, const char *server)
{
    const void *m;
    size_t n;
    memset(it, 0, sizeof *it);
    snprintf(it->server, sizeof it->server, "%s", server);
    r_str(r, it->key, sizeof it->key); r_str(r, it->ext, sizeof it->ext);
    it->kbps = (int)r_num(r); it->converted = (int)r_num(r); it->size = r_num(r); it->duration_ms = r_num(r);
    m = r_blob(r, &n, META_MAX);
    if (r->bad) return 0;
    it->meta_len = n;
    if (!valid_item(it)) return 0;
    it->meta = dup_mem(m, n);
    return it->meta != NULL;
}

static void serialise_track(wbuf *w, const track *t)
{
    w_raw(w, "PLXTRK1\n", 8);
    w_str(w, t->it.server);
    w_item(w, &t->it);
    w_num(w, t->state == MP_DL_ACTIVE ? MP_DL_QUEUED : t->state);
    w_num(w, t->error); w_num(w, t->single); w_num(w, t->expected); w_num(w, t->seq);
    if (t->rg.have) {                               /* gains in mdB, peaks in millionths */
        w_num(w, t->rg.have); w_num(w, t->rg.track_mdb); w_num(w, t->rg.album_mdb);
        w_num(w, (long long)(t->rg.track_peak * 1e6 + 0.5)); w_num(w, (long long)(t->rg.album_peak * 1e6 + 0.5));
    }
}

static void serialise_coll(wbuf *w, const coll *c)
{
    int i;
    w_raw(w, "PLXCOL1\n", 8);
    w_str(w, c->server); w_str(w, c->key);
    w_blob(w, c->meta, c->meta_len);
    w_num(w, c->seq); w_num(w, c->n);
    for (i = 0; i < c->n; i++) w_item(w, &c->items[i]);
}

/* ---- memory ---- */

static int find_track(const mp_dl *d, const char *server, const char *key)
{
    int i;
    for (i = 0; i < d->ntr; i++) if (!strcmp(d->tr[i]->it.key, key) && !strcmp(d->tr[i]->it.server, server)) return i;
    return -1;
}

static int find_coll(const mp_dl *d, const char *server, const char *key)
{
    int i;
    for (i = 0; i < d->nco; i++) if (!strcmp(d->co[i]->key, key) && !strcmp(d->co[i]->server, server)) return i;
    return -1;
}

static void free_track(track *t) { if (t) { free((void *)t->it.meta); free(t); } }

static void free_coll(coll *c)
{
    int i;
    if (!c) return;
    for (i = 0; i < c->n; i++) free((void *)c->items[i].meta);
    free(c->items); free(c->meta); free(c);
}

/* copies `it` and appends; mu held (or before the thread starts) */
static track *put_track(mp_dl *d, const mp_dl_item *it)
{
    track *t;
    if (d->ntr >= MAX_TRACKS) return NULL;
    if (d->ntr == d->captr) {
        int cap = d->captr ? d->captr * 2 : 64;
        track **p = realloc(d->tr, (size_t)cap * sizeof *p);
        if (!p) return NULL;
        d->tr = p; d->captr = cap;
    }
    t = calloc(1, sizeof *t);
    if (!t) return NULL;
    t->it = *it;
    t->it.meta = dup_mem(it->meta, it->meta_len);
    if (!t->it.meta) { free(t); return NULL; }
    t->state = MP_DL_QUEUED;
    t->seq = ++d->seq;
    t->uid = ++d->uid;
    d->tr[d->ntr++] = t;
    return t;
}

static int put_coll(mp_dl *d, coll *c)
{
    if (d->nco == d->capco) {
        int cap = d->capco ? d->capco * 2 : 16;
        coll **p = realloc(d->co, (size_t)cap * sizeof *p);
        if (!p) return 0;
        d->co = p; d->capco = cap;
    }
    d->co[d->nco++] = c;
    return 1;
}

static void drop_track_at(mp_dl *d, int i)
{
    free_track(d->tr[i]);
    memmove(d->tr + i, d->tr + i + 1, (size_t)(--d->ntr - i) * sizeof *d->tr);
}

static void drop_coll_at(mp_dl *d, int i)
{
    free_coll(d->co[i]);
    memmove(d->co + i, d->co + i + 1, (size_t)(--d->nco - i) * sizeof *d->co);
}

static int listed(const mp_dl *d, const char *server, const char *key)
{
    int i, k;
    for (i = 0; i < d->nco; i++) {
        if (strcmp(d->co[i]->server, server)) continue;
        for (k = 0; k < d->co[i]->n; k++) if (!strcmp(d->co[i]->items[k].key, key)) return 1;
    }
    return 0;
}

static void save_track(mp_dl *d, const char *server, const char *key)
{
    wbuf w = { 0 };
    char path[1100];
    int i;
    pthread_mutex_lock(&d->mu);
    i = find_track(d, server, key);
    if (i >= 0) serialise_track(&w, d->tr[i]);
    pthread_mutex_unlock(&d->mu);
    if (i < 0) return;
    make_path(d, path, sizeof path, 't', server, key, "rec");
    save(path, &w);
    free(w.p);
}

static void save_coll(mp_dl *d, const char *server, const char *key)
{
    wbuf w = { 0 };
    char path[1100];
    int i;
    pthread_mutex_lock(&d->mu);
    i = find_coll(d, server, key);
    if (i >= 0) serialise_coll(&w, d->co[i]);
    pthread_mutex_unlock(&d->mu);
    if (i < 0) return;
    make_path(d, path, sizeof path, 'c', server, key, "col");
    save(path, &w);
    free(w.p);
}

/* the other name a converted file of this track can have */
static const char *other_ext(const char *ext) { return !strcmp(ext, "aac") ? "mp3" : "aac"; }

/* io held. The audio is renamed first: a crash half way never brings a removed track back */
static void delete_files(mp_dl *d, const mp_dl_item *it)
{
    char path[1100], del[1120], del2[1120] = "";
    make_path(d, path, sizeof path, 't', it->server, it->key, it->ext);
    snprintf(del, sizeof del, "%s.del", path);
    rename(path, del);
    if (it->converted) {
        make_path(d, path, sizeof path, 't', it->server, it->key, other_ext(it->ext));
        snprintf(del2, sizeof del2, "%s.del", path);
        rename(path, del2);
    }
    make_path(d, path, sizeof path, 't', it->server, it->key, "rec");
    unlink(path);
    unlink(del);
    if (del2[0]) unlink(del2);
    make_path(d, path, sizeof path, 't', it->server, it->key, "part");
    unlink(path);
}

/* ---- opening and repairing ---- */

/* splits "K.SERVER.KEY.EXT"; 0 if the name is not one of ours */
static int parse_name(const char *name, char *kind, char server[MP_DL_ID], char key[MP_DL_ID], char ext[8])
{
    const char *a, *b;
    if (strlen(name) < 7 || (name[0] != 't' && name[0] != 'c') || name[1] != '.') return 0;
    *kind = name[0];
    a = strchr(name + 2, '.');
    if (!a || a - (name + 2) >= MP_DL_ID) return 0;
    b = strchr(a + 1, '.');
    if (!b || b - (a + 1) >= MP_DL_ID || strlen(b + 1) > 4) return 0;
    memcpy(server, name + 2, (size_t)(a - name - 2)); server[a - name - 2] = 0;
    memcpy(key, a + 1, (size_t)(b - a - 1)); key[b - a - 1] = 0;
    strcpy(ext, b + 1);
    return mp_dl_valid_id(server) && mp_dl_valid_id(key);
}

static void set_aside(const char *path)
{
    char bad[1200];
    snprintf(bad, sizeof bad, "%s.bad", path);
    rename(path, bad);
}

static void load_track(mp_dl *d, const char *path, const char *server, const char *key)
{
    rbuf r;
    unsigned char *p = load(path, &r, "PLXTRK1\n");
    char srv[MP_DL_ID];
    mp_dl_item it;
    track *t = NULL;
    memset(&it, 0, sizeof it);
    if (p) {
        r_str(&r, srv, sizeof srv);
        if (r_item(&r, &it, srv) && !strcmp(srv, server) && !strcmp(it.key, key) && find_track(d, server, key) < 0)
            t = put_track(d, &it);
        if (t) {
            t->state = (int)r_num(&r); t->error = (int)r_num(&r); t->single = !!r_num(&r);
            t->expected = r_num(&r); t->seq = (unsigned)r_num(&r);
            if (!r.bad && r.n >= 40) {
                t->rg.have = (unsigned)r_num(&r) & 15;
                t->rg.track_mdb = (int32_t)r_num(&r); t->rg.album_mdb = (int32_t)r_num(&r);
                t->rg.track_peak = (float)(r_num(&r) / 1e6); t->rg.album_peak = (float)(r_num(&r) / 1e6);
            }
            if (t->state != MP_DL_DONE && t->state != MP_DL_FAILED) t->state = MP_DL_QUEUED;
            if (t->seq > d->seq) d->seq = t->seq;
        }
        free((void *)it.meta);
        free(p);
    }
    if (!t) set_aside(path);
}

static void load_coll(mp_dl *d, const char *path, const char *server, const char *key)
{
    rbuf r;
    unsigned char *p = load(path, &r, "PLXCOL1\n");
    coll *c = p ? calloc(1, sizeof *c) : NULL;
    int ok = 0;
    if (c) {
        const void *m;
        size_t n;
        long long count, i;
        r_str(&r, c->server, sizeof c->server); r_str(&r, c->key, sizeof c->key);
        m = r_blob(&r, &n, META_MAX);
        if (m) { c->meta = dup_mem(m, n); c->meta_len = n; }
        c->seq = (unsigned)r_num(&r);
        count = r_num(&r);
        if (!r.bad && c->meta && count > 0 && count <= MAX_TRACKS && !strcmp(c->server, server) && !strcmp(c->key, key)
            && (c->items = calloc((size_t)count, sizeof *c->items))) {
            for (i = 0; i < count && r_item(&r, &c->items[i], c->server); i++) c->n++;
            ok = c->n == count && put_coll(d, c);
        }
        if (ok && c->seq > d->seq) d->seq = c->seq;
    }
    if (!ok) { free_coll(c); set_aside(path); }
    free(p);
}

static int by_seq(const void *a, const void *b)
{
    unsigned x = (*(track *const *)a)->seq, y = (*(track *const *)b)->seq;
    return x < y ? -1 : x > y;
}

static int coll_by_seq(const void *a, const void *b)
{
    unsigned x = (*(coll *const *)a)->seq, y = (*(coll *const *)b)->seq;
    return x < y ? -1 : x > y;
}

static void repair(mp_dl *d)
{
    DIR *dir;
    struct dirent *e;
    char path[1100], server[MP_DL_ID], key[MP_DL_ID], ext[8], kind;
    int pass, i, k;

    /* records first, then what is left over */
    for (pass = 0; pass < 2; pass++) {
        if (!(dir = opendir(d->dir))) return;
        while ((e = readdir(dir))) {
            size_t n = strlen(e->d_name);
            snprintf(path, sizeof path, "%s/%s", d->dir, e->d_name);
            if (n > 4 && (!strcmp(e->d_name + n - 4, ".del") || !strcmp(e->d_name + n - 4, ".tmp"))) {
                if (!pass) unlink(path);
                continue;
            }
            if (!parse_name(e->d_name, &kind, server, key, ext)) continue;
            if (!pass) {
                if (kind == 't' && !strcmp(ext, "rec")) load_track(d, path, server, key);
                else if (kind == 'c' && !strcmp(ext, "col")) load_coll(d, path, server, key);
                continue;
            }
            if (kind != 't') continue;
            i = find_track(d, server, key);
            if (!strcmp(ext, "part")) {
                if (i >= 0 && d->tr[i]->it.converted) unlink(path);
            } else if (valid_ext(ext) && i < 0 && !listed(d, server, key)) {
                /* a complete file whose record was lost */
                mp_dl_item it;
                track *t;
                memset(&it, 0, sizeof it);
                strcpy(it.server, server); strcpy(it.key, key); strcpy(it.ext, ext);
                if ((t = put_track(d, &it))) { t->single = 1; t->rebuilt = 1; }
            }
        }
        closedir(dir);
        /* tracks a collection lists and that have no record */
        if (!pass)
            for (i = 0; i < d->nco; i++)
                for (k = 0; k < d->co[i]->n; k++)
                    if (find_track(d, d->co[i]->server, d->co[i]->items[k].key) < 0) {
                        track *t = put_track(d, &d->co[i]->items[k]);
                        if (t) t->rebuilt = 1;
                    }
    }
    for (i = 0; i < d->ntr; i++) {
        track *t = d->tr[i];
        long long size;
        /* A converted file is found under either name: the program may have stopped between giving the file its name
         * and writing the record, or the record was rebuilt from a collection. With neither it is mp3 again. */
        if (t->it.converted) {
            make_path(d, path, sizeof path, 't', t->it.server, t->it.key, t->it.ext);
            if (file_size(path) < 0) {
                const char *found = other_ext(t->it.ext);
                make_path(d, path, sizeof path, 't', t->it.server, t->it.key, found);
                if (file_size(path) < 0) found = "mp3";
                if (strcmp(t->it.ext, found)) { snprintf(t->it.ext, sizeof t->it.ext, "%s", found); t->rebuilt = 1; }
            }
        }
        make_path(d, path, sizeof path, 't', t->it.server, t->it.key, t->it.ext);
        size = file_size(path);
        if (size >= 0 && !t->it.converted && t->expected > 0 && size != t->expected) { set_aside(path); size = -1; }
        if (size >= 0) { t->state = MP_DL_DONE; t->error = 0; t->bytes = size; }
        else {
            if (t->state == MP_DL_DONE) t->state = MP_DL_QUEUED;
            make_path(d, path, sizeof path, 't', t->it.server, t->it.key, "part");
            size = file_size(path);
            t->bytes = size > 0 ? size : 0;
        }
        /* no collection lists it any more: keep it, visible among the songs */
        if (!t->single && !listed(d, t->it.server, t->it.key)) t->single = 1;
    }
    if (d->ntr) qsort(d->tr, (size_t)d->ntr, sizeof *d->tr, by_seq);
    if (d->nco) qsort(d->co, (size_t)d->nco, sizeof *d->co, coll_by_seq);
}

mp_dl *mp_dl_open(const mp_dl_cfg *cfg)
{
    struct stat st;
    mp_dl *d;
    if (!cfg->dir || strlen(cfg->dir) > 800) return NULL;
    mkdir(cfg->dir, 0700);
    if (stat(cfg->dir, &st) || !S_ISDIR(st.st_mode)) return NULL;
    d = calloc(1, sizeof *d);
    if (!d || !(d->dir = strdup(cfg->dir))) { free(d); return NULL; }
    d->cfg = *cfg;
    d->cfg.dir = d->dir;
    if (d->cfg.retry_ms <= 0) d->cfg.retry_ms = 2000;
    pthread_mutex_init(&d->io, NULL);
    pthread_mutex_init(&d->mu, NULL);
    pthread_cond_init(&d->cond, NULL);
    repair(d);
    {
        int i;
        for (i = 0; i < d->ntr; i++) if (d->tr[i]->rebuilt) save_track(d, d->tr[i]->it.server, d->tr[i]->it.key);
    }
    return d;
}

/* ---- public changes ---- */

static void changed(mp_dl *d) { if (d->cfg.changed) d->cfg.changed(d->cfg.ctx); }

/* mu held */
static void wake(mp_dl *d)
{
    d->full = 0;
    d->net_fails = 0;
    d->net_retry_at = 0;
    pthread_cond_broadcast(&d->cond);
}

static void stop_active(mp_dl *d) { if (d->active) __atomic_store_n(&d->cancel, 1, __ATOMIC_RELEASE); }

/* io and mu held: an existing track stays as it is (one file per track), a failed one is queued again */
static track *enqueue(mp_dl *d, const mp_dl_item *it)
{
    int i = find_track(d, it->server, it->key);
    track *t;
    if (i < 0) return put_track(d, it);
    t = d->tr[i];
    if (t->state == MP_DL_FAILED) { t->state = MP_DL_QUEUED; t->error = 0; t->tries = 0; t->retry_at = 0; }
    /* a track recovered without metadata gets it now */
    if (!t->it.meta_len && it->meta_len) {
        void *m = dup_mem(it->meta, it->meta_len);
        if (m) {
            free((void *)t->it.meta);
            t->it.meta = m; t->it.meta_len = it->meta_len; t->it.duration_ms = it->duration_ms;
        }
    }
    return t;
}

int mp_dl_add(mp_dl *d, const mp_dl_item *it)
{
    track *t;
    if (!valid_item(it)) return 0;
    pthread_mutex_lock(&d->io);
    pthread_mutex_lock(&d->mu);
    t = enqueue(d, it);
    if (t) { t->single = 1; d->version++; wake(d); }
    pthread_mutex_unlock(&d->mu);
    if (t) save_track(d, it->server, it->key);
    pthread_mutex_unlock(&d->io);
    if (t) changed(d);
    return t != NULL;
}

int mp_dl_add_collection(mp_dl *d, const char *server, const char *key, const void *meta, size_t meta_len,
                         const mp_dl_item *items, int n)
{
    coll *c;
    int i, ok;
    if (!mp_dl_valid_id(server) || !mp_dl_valid_id(key) || meta_len > META_MAX || n <= 0 || n > MAX_TRACKS) return 0;
    for (i = 0; i < n; i++) if (!valid_item(&items[i]) || strcmp(items[i].server, server)) return 0;
    c = calloc(1, sizeof *c);
    if (!c) return 0;
    strcpy(c->server, server); strcpy(c->key, key);
    c->meta = dup_mem(meta, meta_len); c->meta_len = meta_len;
    c->items = calloc((size_t)n, sizeof *c->items);
    for (i = 0; c->meta && c->items && i < n; i++) {
        c->items[i] = items[i];
        if (!(c->items[i].meta = dup_mem(items[i].meta, items[i].meta_len))) break;
        c->n++;
    }
    if (c->n != n) { free_coll(c); return 0; }
    pthread_mutex_lock(&d->io);
    pthread_mutex_lock(&d->mu);
    i = find_coll(d, server, key);
    if (i >= 0) {
        /* tracks that left the list stay as single songs */
        coll *old = d->co[i];
        int k;
        c->seq = old->seq;
        d->co[i] = c;
        for (k = 0; k < old->n; k++) {
            int j = find_track(d, server, old->items[k].key);
            if (j >= 0 && !listed(d, server, old->items[k].key)) d->tr[j]->single = 1;
        }
        free_coll(old);
        ok = 1;
    } else {
        c->seq = ++d->seq;
        ok = put_coll(d, c);
    }
    d->version++;
    pthread_mutex_unlock(&d->mu);
    if (!ok) { free_coll(c); pthread_mutex_unlock(&d->io); return 0; }
    save_coll(d, server, key);                      /* first: a crash now is repaired from it */
    for (i = 0; i < n; i++) {
        pthread_mutex_lock(&d->mu);
        enqueue(d, &items[i]);
        wake(d);
        pthread_mutex_unlock(&d->mu);
        save_track(d, server, items[i].key);
    }
    pthread_mutex_unlock(&d->io);
    changed(d);
    return 1;
}

/* io and mu held: forgets track i; its files are deleted by the caller from the copy */
static mp_dl_item detach(mp_dl *d, int i)
{
    mp_dl_item it = d->tr[i]->it;
    it.meta = NULL; it.meta_len = 0;
    if (d->tr[i]->uid == d->active) stop_active(d);
    drop_track_at(d, i);
    return it;
}

void mp_dl_remove(mp_dl *d, const char *server, const char *key)
{
    mp_dl_item gone;
    char srv[MP_DL_ID], k[MP_DL_ID];
    int i, j, found = 0;
    if (!mp_dl_valid_id(server) || !mp_dl_valid_id(key)) return;
    strcpy(srv, server); strcpy(k, key);
    pthread_mutex_lock(&d->io);
    for (i = 0;;) {                                 /* out of every collection first */
        coll *c = NULL;
        char ck[MP_DL_ID];
        int hit = 0, empty = 0;
        pthread_mutex_lock(&d->mu);
        if (i < d->nco) c = d->co[i];
        if (c && !strcmp(c->server, srv)) {
            for (j = 0; j < c->n; )
                if (!strcmp(c->items[j].key, k)) {
                    free((void *)c->items[j].meta);
                    memmove(c->items + j, c->items + j + 1, (size_t)(--c->n - j) * sizeof *c->items);
                    hit = 1;
                } else j++;
            strcpy(ck, c->key);
            if (hit && !c->n) { drop_coll_at(d, i); empty = 1; }
        }
        pthread_mutex_unlock(&d->mu);
        if (!c) break;
        if (empty) {
            char path[1100];
            make_path(d, path, sizeof path, 'c', srv, ck, "col");
            unlink(path);
            continue;
        }
        if (hit) save_coll(d, srv, ck);
        i++;
    }
    pthread_mutex_lock(&d->mu);
    i = find_track(d, srv, k);
    if (i >= 0) { gone = detach(d, i); found = 1; }
    d->version++;
    wake(d);
    pthread_mutex_unlock(&d->mu);
    if (found) delete_files(d, &gone);
    pthread_mutex_unlock(&d->io);
    changed(d);
}

void mp_dl_remove_collection(mp_dl *d, const char *server, const char *key)
{
    coll *c = NULL;
    char path[1100];
    int i, k;
    if (!mp_dl_valid_id(server) || !mp_dl_valid_id(key)) return;
    pthread_mutex_lock(&d->io);
    pthread_mutex_lock(&d->mu);
    i = find_coll(d, server, key);
    if (i >= 0) {
        c = d->co[i];
        memmove(d->co + i, d->co + i + 1, (size_t)(--d->nco - i) * sizeof *d->co);
        d->version++;
    }
    pthread_mutex_unlock(&d->mu);
    if (c) {
        make_path(d, path, sizeof path, 'c', c->server, c->key, "col");
        unlink(path);
        for (k = 0; k < c->n; k++) {
            mp_dl_item gone;
            int found = 0;
            pthread_mutex_lock(&d->mu);
            i = find_track(d, c->server, c->items[k].key);
            if (i >= 0 && !d->tr[i]->single && !listed(d, c->server, c->items[k].key)) { gone = detach(d, i); found = 1; }
            pthread_mutex_unlock(&d->mu);
            if (found) delete_files(d, &gone);
        }
        free_coll(c);
    }
    pthread_mutex_lock(&d->mu);
    wake(d);
    pthread_mutex_unlock(&d->mu);
    pthread_mutex_unlock(&d->io);
    changed(d);
}

void mp_dl_remove_all(mp_dl *d)
{
    DIR *dir;
    struct dirent *e;
    pthread_mutex_lock(&d->io);
    pthread_mutex_lock(&d->mu);
    stop_active(d);
    while (d->ntr) drop_track_at(d, d->ntr - 1);
    while (d->nco) drop_coll_at(d, d->nco - 1);
    d->version++;
    wake(d);
    pthread_mutex_unlock(&d->mu);
    /* also files set aside as damaged; only names of ours */
    if ((dir = opendir(d->dir))) {
        while ((e = readdir(dir))) {
            char path[1100];
            if ((e->d_name[0] != 't' && e->d_name[0] != 'c') || e->d_name[1] != '.') continue;
            snprintf(path, sizeof path, "%s/%s", d->dir, e->d_name);
            unlink(path);
        }
        closedir(dir);
    }
    pthread_mutex_unlock(&d->io);
    changed(d);
}

void mp_dl_retry(mp_dl *d)
{
    int i;
    pthread_mutex_lock(&d->mu);
    for (i = 0; i < d->ntr; i++) {
        track *t = d->tr[i];
        if (t->state == MP_DL_FAILED) { t->state = MP_DL_QUEUED; t->error = 0; }
        t->tries = 0; t->retry_at = 0;
    }
    wake(d);
    pthread_mutex_unlock(&d->mu);
    changed(d);
}

void mp_dl_set_paused(mp_dl *d, int paused)
{
    pthread_mutex_lock(&d->mu);
    d->paused = !!paused;
    if (paused) stop_active(d);
    else wake(d);
    pthread_mutex_unlock(&d->mu);
    changed(d);
}

void mp_dl_set_server(mp_dl *d, const char *server)
{
    int same;
    pthread_mutex_lock(&d->mu);
    same = !strcmp(d->server, server && mp_dl_valid_id(server) ? server : "");
    if (!same) {
        snprintf(d->server, sizeof d->server, "%s", server && mp_dl_valid_id(server) ? server : "");
        stop_active(d);
        d->net_fails = 0; d->net_retry_at = 0;
        pthread_cond_broadcast(&d->cond);
    }
    pthread_mutex_unlock(&d->mu);
    if (!same) changed(d);
}

void mp_dl_hold(mp_dl *d, int hold) { __atomic_store_n(&d->hold, !!hold, __ATOMIC_RELEASE); }

void mp_dl_set_limits(mp_dl *d, long long limit, long long reserve)
{
    pthread_mutex_lock(&d->mu);
    d->limit = limit; d->reserve = reserve;
    wake(d);
    pthread_mutex_unlock(&d->mu);
    changed(d);
}

void mp_dl_kick(mp_dl *d)
{
    int i;
    pthread_mutex_lock(&d->mu);
    for (i = 0; i < d->ntr; i++) d->tr[i]->retry_at = 0;
    wake(d);
    pthread_mutex_unlock(&d->mu);
}

/* ---- queries ---- */

static long long usage_locked(const mp_dl *d)
{
    long long n = 0;
    int i;
    for (i = 0; i < d->ntr; i++) n += d->tr[i]->bytes;
    return n;
}

long long mp_dl_usage(mp_dl *d)
{
    long long n;
    pthread_mutex_lock(&d->mu);
    n = usage_locked(d);
    pthread_mutex_unlock(&d->mu);
    return n;
}

unsigned mp_dl_version(mp_dl *d)
{
    unsigned v;
    pthread_mutex_lock(&d->mu);
    v = d->version;
    pthread_mutex_unlock(&d->mu);
    return v;
}

int mp_dl_status(mp_dl *d, int *pending, int *failed)
{
    int i, p = 0, f = 0, here = 0, later = 0, r;
    long long now = now_ms();
    pthread_mutex_lock(&d->mu);
    for (i = 0; i < d->ntr; i++) {
        track *t = d->tr[i];
        if (t->state == MP_DL_FAILED) f++;
        else if (t->state != MP_DL_DONE) {
            p++;
            if (!strcmp(t->it.server, d->server)) { here++; later += t->retry_at > now; }
        }
    }
    if (!p) r = MP_DL_IDLE;
    else if (d->paused) r = MP_DL_PAUSED;
    else if (d->full) r = d->full;
    else if (!here) r = MP_DL_WAITING;
    else if (d->net_retry_at > now || later == here) r = MP_DL_RETRYING;
    else if (__atomic_load_n(&d->hold, __ATOMIC_ACQUIRE)) r = MP_DL_HELD;
    else r = MP_DL_RUNNING;
    pthread_mutex_unlock(&d->mu);
    if (pending) *pending = p;
    if (failed) *failed = f;
    return r;
}

static mp_dl_info info_of(const track *t)
{
    mp_dl_info n;
    n.state = t->state; n.error = t->error; n.bytes = t->bytes; n.percent = 0;
    if (t->state == MP_DL_DONE) n.percent = 100;
    else if (t->estimate > 0) {
        n.percent = (int)(t->bytes * 100 / t->estimate);
        if (n.percent > 99) n.percent = 99;
    }
    return n;
}

void mp_dl_get(mp_dl *d, const char *server, const char *key, mp_dl_info *out)
{
    int i;
    memset(out, 0, sizeof *out);
    pthread_mutex_lock(&d->mu);
    i = server && key ? find_track(d, server, key) : -1;
    if (i >= 0) *out = info_of(d->tr[i]);
    pthread_mutex_unlock(&d->mu);
}

int mp_dl_path(mp_dl *d, const char *server, const char *key, char *path, size_t cap, char ext[8])
{
    int i, ok = 0;
    pthread_mutex_lock(&d->mu);
    i = server && key ? find_track(d, server, key) : -1;
    if (i >= 0 && d->tr[i]->state == MP_DL_DONE) {
        make_path(d, path, cap, 't', d->tr[i]->it.server, d->tr[i]->it.key, d->tr[i]->it.ext);
        if (ext) memcpy(ext, d->tr[i]->it.ext, sizeof d->tr[i]->it.ext);
        ok = 1;
    }
    pthread_mutex_unlock(&d->mu);
    return ok && file_size(path) >= 0;
}

int mp_dl_converted_kbps(mp_dl *d, const char *server, const char *key)
{
    int i, kbps = 0;
    pthread_mutex_lock(&d->mu);
    i = server && key ? find_track(d, server, key) : -1;
    if (i >= 0 && d->tr[i]->state == MP_DL_DONE && d->tr[i]->it.converted) kbps = d->tr[i]->it.kbps ? d->tr[i]->it.kbps : 320;
    pthread_mutex_unlock(&d->mu);
    return kbps;
}

void mp_dl_rg(mp_dl *d, const char *server, const char *key, mp_rg *rg)
{
    int i;
    pthread_mutex_lock(&d->mu);
    i = server && key ? find_track(d, server, key) : -1;
    if (i >= 0) mp_rg_merge(rg, &d->tr[i]->rg);
    pthread_mutex_unlock(&d->mu);
}

int mp_dl_meta(mp_dl *d, const char *server, const char *key, mp_dl_track_fn fn, void *ctx)
{
    int i;
    pthread_mutex_lock(&d->mu);
    i = server && key ? find_track(d, server, key) : -1;
    if (i >= 0) {
        mp_dl_info n = info_of(d->tr[i]);
        fn(ctx, &d->tr[i]->it, &n, d->tr[i]->single);
    }
    pthread_mutex_unlock(&d->mu);
    return i >= 0;
}

int mp_dl_edit_meta(mp_dl *d, const char *server, const char *key, mp_dl_meta_fn fn, void *ctx)
{
    void *old = NULL, *meta = NULL;
    size_t old_len = 0, len = 0;
    wbuf w = { 0 };
    char path[1100];
    int i, r = 0;
    if (!mp_dl_valid_id(server) || !mp_dl_valid_id(key)) return 0;
    pthread_mutex_lock(&d->io);             /* held throughout: the track cannot be removed, nor its record written */
    pthread_mutex_lock(&d->mu);
    i = find_track(d, server, key);
    if (i >= 0) { old_len = d->tr[i]->it.meta_len; old = dup_mem(d->tr[i]->it.meta, old_len); }
    pthread_mutex_unlock(&d->mu);
    if (old) meta = fn(ctx, old, old_len, &len);
    if (meta && len <= META_MAX) {
        /* the record is written from a copy: memory changes only once it is on disk */
        track t;
        pthread_mutex_lock(&d->mu);
        i = find_track(d, server, key);
        t = *d->tr[i];
        t.it.meta = meta; t.it.meta_len = len;
        serialise_track(&w, &t);
        pthread_mutex_unlock(&d->mu);
        make_path(d, path, sizeof path, 't', server, key, "rec");
        r = save(path, &w) ? 1 : -1;
        if (r == 1) {
            void *gone;
            pthread_mutex_lock(&d->mu);
            i = find_track(d, server, key);
            gone = (void *)d->tr[i]->it.meta;
            d->tr[i]->it.meta = meta; d->tr[i]->it.meta_len = len;
            pthread_mutex_unlock(&d->mu);
            meta = gone;
        }
        free(w.p);
    }
    pthread_mutex_unlock(&d->io);
    free(meta);
    free(old);
    return r;
}

void mp_dl_tracks(mp_dl *d, mp_dl_track_fn fn, void *ctx)
{
    int i;
    pthread_mutex_lock(&d->mu);
    for (i = 0; i < d->ntr; i++) {
        mp_dl_info n = info_of(d->tr[i]);
        fn(ctx, &d->tr[i]->it, &n, d->tr[i]->single);
    }
    pthread_mutex_unlock(&d->mu);
}

static void count(const mp_dl *d, const coll *c, int *done, int *failed)
{
    int k, i;
    *done = *failed = 0;
    for (k = 0; k < c->n; k++) {
        i = find_track(d, c->server, c->items[k].key);
        if (i < 0) continue;
        *done += d->tr[i]->state == MP_DL_DONE;
        *failed += d->tr[i]->state == MP_DL_FAILED;
    }
}

void mp_dl_collections(mp_dl *d, mp_dl_coll_fn fn, void *ctx)
{
    int i, done, failed;
    pthread_mutex_lock(&d->mu);
    for (i = 0; i < d->nco; i++) {
        count(d, d->co[i], &done, &failed);
        fn(ctx, d->co[i]->server, d->co[i]->key, d->co[i]->meta, d->co[i]->meta_len, d->co[i]->n, done);
    }
    pthread_mutex_unlock(&d->mu);
}

void mp_dl_members(mp_dl *d, const char *server, const char *key, mp_dl_track_fn fn, void *ctx)
{
    int i, k;
    pthread_mutex_lock(&d->mu);
    i = find_coll(d, server, key);
    if (i >= 0) {
        coll *c = d->co[i];
        for (k = 0; k < c->n; k++) {
            int j = find_track(d, c->server, c->items[k].key);
            if (j >= 0) {
                mp_dl_info n = info_of(d->tr[j]);
                fn(ctx, &d->tr[j]->it, &n, d->tr[j]->single);
            }
        }
    }
    pthread_mutex_unlock(&d->mu);
}

int mp_dl_collection(mp_dl *d, const char *server, const char *key, int *done, int *failed)
{
    int i, n = 0, a = 0, b = 0;
    pthread_mutex_lock(&d->mu);
    i = server && key ? find_coll(d, server, key) : -1;
    if (i >= 0) { n = d->co[i]->n; count(d, d->co[i], &a, &b); }
    pthread_mutex_unlock(&d->mu);
    if (done) *done = a;
    if (failed) *failed = b;
    return n;
}

/* ---- the download thread ---- */

/* what one attempt ends with, besides the MP_DL_E_* codes */
enum { R_DONE = 0, R_CANCEL = -1, R_FULL_LIMIT = -2, R_FULL_DISK = -3, R_AGAIN = -4, R_NO_AAC = -5 };

typedef struct {
    mp_dl_item it;                /* copy, meta owned */
    unsigned uid;
    long long expected;
    long long had;                /* bytes already on disk when the attempt began */
    char part[1100];
    mp_rg rg;
    int aac;                      /* this attempt asked for AAC */
    const char *ext;              /* name the finished file gets */
} job;

static int cancelled(mp_dl *d) { return __atomic_load_n(&d->cancel, __ATOMIC_ACQUIRE); }

static long long free_space(mp_dl *d)
{
    struct statvfs v;
    if (d->cfg.free_bytes) return d->cfg.free_bytes(d->cfg.ctx);
    if (statvfs(d->dir, &v)) return 0;
    return (long long)v.f_bavail * (long long)(v.f_frsize ? v.f_frsize : v.f_bsize);
}

/* room for a file of `size` bytes of which `have` are on disk */
static int room(mp_dl *d, const job *j, long long have, long long size)
{
    long long limit, reserve, others, more = size > have ? size - have : 0;
    int i;
    pthread_mutex_lock(&d->mu);
    limit = d->limit; reserve = d->reserve;
    others = usage_locked(d);
    for (i = 0; i < d->ntr; i++) if (d->tr[i]->uid == j->uid) others -= d->tr[i]->bytes;
    pthread_mutex_unlock(&d->mu);
    if (limit > 0 && others + (size > have ? size : have) > limit) return R_FULL_LIMIT;
    if (free_space(d) - more < reserve) return R_FULL_DISK;
    return R_DONE;
}

static void progress(mp_dl *d, const job *j, long long bytes, long long estimate, long long expected)
{
    int i, tell = 0;
    pthread_mutex_lock(&d->mu);
    for (i = 0; i < d->ntr; i++)
        if (d->tr[i]->uid == j->uid) {
            track *t = d->tr[i];
            int before = info_of(t).percent;
            t->bytes = bytes;
            if (estimate > 0) t->estimate = estimate;
            if (expected > 0) t->expected = expected;
            tell = info_of(t).percent != before;
            break;
        }
    pthread_mutex_unlock(&d->mu);
    if (tell) changed(d);
}

static int complete_mp3(const job *j, int framed)
{
    mp_mp3_info m;
    long long dur = j->it.duration_ms;
    if (!mp_mp3_scan(j->part, -1, &m) || m.truncated || m.junk > 4096) return 0;
    /* a transcoder session closed by the server can end the stream cleanly: compare the length in time */
    if (dur > 0) return m.ms >= dur - 2500 - dur / 500;
    return framed;
}

static int complete_aac(const job *j, int framed)
{
    mp_adts_info m;
    long long dur = j->it.duration_ms;
    if (!mp_adts_scan(j->part, -1, &m) || m.truncated || m.lead || m.junk > 4096) return 0;
    if (dur > 0) return m.ms >= dur - 2500 - dur / 500;
    return framed;
}

/* A converted stream that ended properly: its bytes say what it is. A server asked for AAC may answer with MP3, which
 * is kept if complete. */
static int check_converted(job *j, int framed)
{
    j->ext = "mp3";
    if (j->aac && complete_aac(j, framed)) { j->ext = "aac"; return R_DONE; }
    if (complete_mp3(j, framed)) return R_DONE;
    return j->aac ? R_NO_AAC : MP_DL_E_INCOMPLETE;
}

/* the tags of an MP3 or AAC file on disk: a resume by position would not read them again */
static void scan_file(const char *path, mp_rg *rg)
{
    mp_rgscan s;
    unsigned char buf[4096];
    size_t total = 0, n;
    FILE *f = fopen(path, "rb");
    if (!f) return;
    mp_rgscan_init(&s);
    while (total < SCAN_MAX && (n = fread(buf, 1, sizeof buf, f)) > 0) { mp_rgscan_push(&s, buf, n); total += n; }
    fclose(f);
    mp_rg_merge(rg, &s.rg);
}

/* the tags of the original of a converted file. One small request, after the audio and never while playback waits for
 * the network. A failure only means there is nothing to keep. */
static void original_tags(mp_dl *d, job *j, const mp_dl_source *src)
{
    mp_netinfo info;
    mp_http *h;
    char hdr[1600];
    unsigned char buf[4096];
    size_t total = 0;
    long n;
    if (!src->tags_url[0]) return;
    while (__atomic_load_n(&d->hold, __ATOMIC_ACQUIRE) && !cancelled(d)) usleep(100000);
    if (cancelled(d)) return;
    if (src->tags == MP_TAGS_FLAC) {
        mp_rg_fetch(d->cfg.net, src->tags_url, src->headers, &d->cancel, &j->rg);
        return;
    }
    snprintf(hdr, sizeof hdr, "%sRange: bytes=0-%d\r\n", src->headers, MP_RG_HEAD - 1);
    h = mp_http_open(d->cfg.net, "GET", src->tags_url, hdr, NULL, 0, &d->cancel, &info);
    if (h && (info.status == 200 || info.status == 206)) {
        mp_rgscan s;
        mp_rgscan_init(&s);
        while (total < MP_RG_HEAD && (n = mp_http_read(h, buf, sizeof buf)) > 0) {
            mp_rgscan_push(&s, buf, (size_t)n);
            total += (size_t)n;
        }
        mp_rg_merge(&j->rg, &s.rg);
    }
    mp_http_close(h);
}

/* one attempt at one track */
static int fetch(mp_dl *d, job *j)
{
    mp_dl_source *src = calloc(1, sizeof *src);
    mp_netinfo info;
    mp_http *h = NULL;
    unsigned char *buf = NULL;
    long long off = 0, total = 0, length, estimate, have, checked;
    int fd = -1, res, framed = 0;
    long n = 0;

    if (!src) return MP_DL_E_DISK;
    if (!j->it.converted) {
        have = file_size(j->part);
        if (have > 0) off = have;
        if (j->it.size > 0 && off > j->it.size) off = 0;
        /* finished but not yet renamed */
        if (off > 0 && off == (j->it.size > 0 ? j->it.size : j->expected)) { free(src); return R_DONE; }
    }
    res = room(d, j, off, j->it.converted ? j->it.duration_ms * (j->it.kbps ? j->it.kbps : 320) / 8 : j->it.size);
    if (res) goto out;
    res = d->cfg.resolve(d->cfg.ctx, &j->it, src, &d->cancel);
    if (cancelled(d)) { res = R_CANCEL; goto out; }
    if (res != 1) { res = res ? MP_DL_E_REFUSED : MP_DL_E_NET; goto out; }
    j->aac = src->aac && j->it.converted == MP_DL_TO_AAC;
    if (off > 0) {
        size_t l = strlen(src->headers);
        snprintf(src->headers + l, sizeof src->headers - l, "Range: bytes=%lld-\r\n", off);
    }
    h = mp_http_open(d->cfg.net, "GET", src->url, src->headers, NULL, 0, &d->cancel, &info);
    if (cancelled(d)) { res = R_CANCEL; goto out; }
    if (!h) { res = mp_err_is_network(info.err) ? MP_DL_E_NET : MP_DL_E_HTTP; goto out; }
    if (info.status == 416 && off > 0) { unlink(j->part); progress(d, j, 0, 0, 0); res = R_AGAIN; goto out; }
    if (info.status >= 502 && info.status <= 504) { res = MP_DL_E_NET; goto out; }      /* server busy: wait */
    if (info.status != 200 && !(info.status == 206 && off > 0)) {
        /* by the rules of the streaming fallback: busy servers and the sign-in say nothing about the format */
        res = j->aac && mp_fmt_weight(info.status) != MP_FMT_PASSING ? R_NO_AAC : MP_DL_E_HTTP;
        goto out;
    }
    if (info.status == 200) off = 0;                        /* the Range was ignored: from the start */
    length = mp_http_length(h);
    framed = mp_http_chunked(h) || length >= 0;
    total = length >= 0 ? off + length : 0;
    if (!j->it.converted) {
        if (total > 0 && ((j->it.size > 0 && total != j->it.size) || (j->expected > 0 && total != j->expected))) {
            unlink(j->part); progress(d, j, 0, 0, 0); res = MP_DL_E_SIZE; goto out;
        }
        if (!total) total = j->it.size;
        if (!total && !framed) { res = MP_DL_E_SIZE; goto out; }       /* completeness could not be told */
    }
    estimate = total > 0 ? total : j->it.duration_ms * (j->it.kbps ? j->it.kbps : 320) / 8;
    res = room(d, j, off, estimate);
    if (res) goto out;

    fd = open(j->part, O_WRONLY | O_CREAT | (off > 0 ? O_APPEND : O_TRUNC), 0600);
    buf = malloc(32768);
    if (fd < 0 || !buf) { res = MP_DL_E_DISK; goto out; }
    have = checked = off;
    progress(d, j, have, estimate, j->it.converted ? 0 : total);
    for (;;) {
        size_t done = 0;
        while (__atomic_load_n(&d->hold, __ATOMIC_ACQUIRE) && !cancelled(d)) usleep(100000);
        if (cancelled(d)) { res = R_CANCEL; goto out; }
        n = mp_http_read(h, buf, 32768);
        if (n <= 0) break;
        while (done < (size_t)n) {
            ssize_t w = d->cfg.write ? d->cfg.write(d->cfg.ctx, fd, buf + done, (size_t)n - done)
                                     : write(fd, buf + done, (size_t)n - done);
            if (w < 0 && errno == EINTR) continue;
            if (w <= 0) { res = errno == ENOSPC || errno == EDQUOT ? R_FULL_DISK : MP_DL_E_DISK; goto out; }
            done += (size_t)w;
        }
        have += n;
        if (have - checked >= 512 * 1024 || have > estimate) {
            checked = have;
            if ((res = room(d, j, have, have > estimate ? have : estimate))) goto out;
        }
        progress(d, j, have, 0, 0);
    }
    if (cancelled(d)) res = R_CANCEL;
    /* an original resumes where it stopped; a converted stream cut half way counts against the track, which would
       otherwise hold up the queue for ever */
    else if (n < 0) res = mp_err_is_network((int)-n) && !j->it.converted ? MP_DL_E_NET : MP_DL_E_INCOMPLETE;
    else if (fsync(fd)) res = MP_DL_E_DISK;
    else if (j->it.converted) res = check_converted(j, framed);
    else res = total > 0 && have != total ? MP_DL_E_INCOMPLETE : R_DONE;
    if (res == R_DONE && j->it.converted) {
        mp_http_close(h);
        h = NULL;
        original_tags(d, j, src);
    }
out:
    if (fd >= 0) close(fd);
    mp_http_close(h);
    free(buf);
    free(src);
    return res;
}

static void finish(mp_dl *d, job *j, int res)
{
    char path[1100], rec_server[MP_DL_ID], rec_key[MP_DL_ID];
    int i, keep = 0;
    long long now = now_ms();
    strcpy(rec_server, j->it.server); strcpy(rec_key, j->it.key);
    /* an original FLAC carries its own tags; the others are read here, also when a resume finished them */
    if (res == R_DONE && !j->it.converted && strcmp(j->it.ext, "flac")) scan_file(j->part, &j->rg);
    pthread_mutex_lock(&d->io);
    pthread_mutex_lock(&d->mu);
    d->active = 0;
    for (i = 0; i < d->ntr && d->tr[i]->uid != j->uid; i++) { }
    if (i == d->ntr) {
        /* removed meanwhile: delete what was just written, unless the same track was added again */
        if (find_track(d, rec_server, rec_key) < 0) unlink(j->part);
    } else {
        track *t = d->tr[i];
        keep = 1;
        if (res == R_DONE) {
            make_path(d, path, sizeof path, 't', t->it.server, t->it.key, j->ext);
            if (rename(j->part, path)) res = MP_DL_E_DISK;
            else if (t->it.converted) {
                char old[1100];
                make_path(d, old, sizeof old, 't', t->it.server, t->it.key, other_ext(j->ext));
                unlink(old);
                snprintf(t->it.ext, sizeof t->it.ext, "%s", j->ext);
            }
        }
        if (res == R_DONE) {
            long long size = file_size(path);
            t->state = MP_DL_DONE; t->error = 0; t->bytes = size > 0 ? size : 0; t->tries = 0;
            t->rg = j->rg;
            d->net_fails = 0; d->net_retry_at = 0;
        } else {
            t->state = MP_DL_QUEUED;
            if (j->it.converted) { unlink(j->part); t->bytes = 0; }
            else { long long size = file_size(j->part); t->bytes = size > 0 ? size : 0; }
            /* Once, and for good (the record says so): no loop between the two formats. A cut stream is given one
             * more try in AAC first. The memory of refusals that streaming uses is not touched. */
            if (res == R_NO_AAC || (j->aac && res == MP_DL_E_INCOMPLETE && t->tries >= 1)) t->it.converted = MP_DL_TO_MP3;
            if (res == R_FULL_LIMIT) d->full = MP_DL_FULL_LIMIT;
            else if (res == R_FULL_DISK) d->full = MP_DL_FULL_DISK;
            else if (res == MP_DL_E_NET) {                   /* the network: wait longer each time, never give up */
                int k;
                long long wait;
                if (!j->it.converted && t->bytes > j->had) d->net_fails = 0;   /* it is advancing: no long wait */
                k = d->net_fails < 8 ? d->net_fails : 8;
                wait = (long long)d->cfg.retry_ms << k;
                d->net_fails++;
                d->net_retry_at = now + (wait > 300000 ? 300000 : wait);
            } else if (res > 0) {
                if (++t->tries >= MAX_TRIES) { t->state = MP_DL_FAILED; t->error = res; }
                else t->retry_at = now + ((long long)d->cfg.retry_ms << (t->tries - 1));
            }
        }
    }
    pthread_mutex_unlock(&d->mu);
    if (keep) save_track(d, rec_server, rec_key);
    pthread_mutex_unlock(&d->io);
    changed(d);
}

static void *run(void *arg)
{
    mp_dl *d = arg;
    pthread_mutex_lock(&d->mu);
    while (!d->quit) {
        track *t = NULL;
        long long now = now_ms();
        int i, res;
        if (!d->paused && !d->full && d->server[0] && d->net_retry_at <= now && !__atomic_load_n(&d->hold, __ATOMIC_ACQUIRE))
            for (i = 0; i < d->ntr && !t; i++)
                if (d->tr[i]->state == MP_DL_QUEUED && d->tr[i]->retry_at <= now && !strcmp(d->tr[i]->it.server, d->server))
                    t = d->tr[i];
        if (t) {
            job j;
            memset(&j.rg, 0, sizeof j.rg);
            j.it = t->it;
            j.it.meta = dup_mem(t->it.meta, t->it.meta_len);
            j.uid = t->uid;
            j.expected = t->expected;
            j.had = t->bytes;
            j.aac = 0;
            j.ext = j.it.ext;
            make_path(d, j.part, sizeof j.part, 't', t->it.server, t->it.key, "part");
            t->state = MP_DL_ACTIVE;
            d->active = t->uid;
            __atomic_store_n(&d->cancel, 0, __ATOMIC_RELEASE);
            pthread_mutex_unlock(&d->mu);
            changed(d);
            res = j.it.meta ? fetch(d, &j) : MP_DL_E_DISK;
            finish(d, &j, res);
            free((void *)j.it.meta);
            pthread_mutex_lock(&d->mu);
        } else {
            struct timespec ts;
            long long at = now + 200;
            ts.tv_sec = (time_t)(at / 1000);
            ts.tv_nsec = (long)(at % 1000) * 1000000;
            pthread_cond_timedwait(&d->cond, &d->mu, &ts);
        }
    }
    pthread_mutex_unlock(&d->mu);
    return NULL;
}

int mp_dl_start(mp_dl *d)
{
    pthread_attr_t a;
    struct sched_param sp;
    int policy;
    if (d->running) return 1;
    pthread_attr_init(&a);
    pthread_attr_setstacksize(&a, 1 << 20);
    d->quit = 0;
    d->running = pthread_create(&d->thread, &a, run, d) == 0;
    pthread_attr_destroy(&a);
    /* below the decoding thread; ignored where the policy has a single priority */
    if (d->running && !pthread_getschedparam(d->thread, &policy, &sp) && sp.sched_priority > sched_get_priority_min(policy)) {
        sp.sched_priority = sched_get_priority_min(policy);
        pthread_setschedparam(d->thread, policy, &sp);
    }
    return d->running;
}

void mp_dl_close(mp_dl *d)
{
    if (!d) return;
    if (d->running) {
        pthread_mutex_lock(&d->mu);
        d->quit = 1;
        stop_active(d);
        pthread_cond_broadcast(&d->cond);
        pthread_mutex_unlock(&d->mu);
        pthread_join(d->thread, NULL);
    }
    while (d->ntr) drop_track_at(d, d->ntr - 1);
    while (d->nco) drop_coll_at(d, d->nco - 1);
    free(d->tr); free(d->co); free(d->dir);
    pthread_mutex_destroy(&d->io);
    pthread_mutex_destroy(&d->mu);
    pthread_cond_destroy(&d->cond);
    free(d);
}
