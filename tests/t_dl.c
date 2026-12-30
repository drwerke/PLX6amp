/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PLX6amp contributors */
/* Host tests of the download archive and queue, against the fake server of dl.py.  Usage: t_dl URL CA DIR A.flac */
#include "mp_dl.h"
#include "mp_flac.h"
#include "mp_mp3.h"
#include "mp_player.h"
#include <dirent.h>
#include <errno.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#define BODY_N 300000
#define FRAME 417
static const char *URL, *ROOT;
static mp_net_cfg net;
static int fails, short_space, no_space;
static long long fake_free = 1LL << 40;
static char dir[512];
static const char *tag_path;        /* original whose tags the converted downloads keep */
static int tag_kind;

static void check(const char *name, int ok)
{
    printf("%s %s\n", ok ? "ok   " : "FAIL ", name);
    fails += !ok;
    fflush(stdout);
}

static int asked_aac, asked_mp3;     /* attempts at converted tracks, by the format asked */

static int resolve(void *ctx, const mp_dl_item *it, mp_dl_source *out, int *cancel)
{
    (void)ctx; (void)cancel;
    snprintf(out->url, sizeof out->url, "%s%.*s", URL, (int)it->meta_len, (const char *)it->meta);
    /* the app asks for AAC when the item says so; "/aacdecided" is a server that answers the decision with MP3 */
    if (it->converted) {
        int aac = it->converted == MP_DL_TO_AAC;
        snprintf(out->url + strlen(out->url), sizeof out->url - strlen(out->url), "?aac=%d", aac);
        out->aac = aac && !strstr(out->url, "/aacdecided");
        if (aac) asked_aac++;
        else asked_mp3++;
    }
    snprintf(out->headers, sizeof out->headers, "X-Test: 1\r\n");
    if (tag_path && it->converted) {
        snprintf(out->tags_url, sizeof out->tags_url, "%s%s", URL, tag_path);
        out->tags = tag_kind;
    }
    return 1;
}

static long long free_bytes(void *ctx) { (void)ctx; return fake_free; }

static ssize_t fake_write(void *ctx, int fd, const void *buf, size_t n)
{
    (void)ctx;
    if (no_space) { errno = ENOSPC; return -1; }
    if (short_space && n > 100) n = 100;
    return write(fd, buf, n);
}

static void fresh(const char *name)
{
    snprintf(dir, sizeof dir, "%s/%s", ROOT, name);
}

static mp_dl *open_dl(int start)
{
    mp_dl_cfg c = { dir, &net, NULL, resolve, NULL, free_bytes, fake_write, 20 };
    mp_dl *d = mp_dl_open(&c);
    if (!d) exit(3);
    mp_dl_set_server(d, "srv1");
    if (start) mp_dl_start(d);
    return d;
}

static mp_dl_item item(const char *key, const char *path, const char *ext, int converted, long long size, long long ms)
{
    mp_dl_item it;
    memset(&it, 0, sizeof it);
    strcpy(it.server, "srv1");
    snprintf(it.key, sizeof it.key, "%s", key);
    strcpy(it.ext, ext);
    it.converted = converted; it.kbps = converted ? 128 : 0; it.size = size; it.duration_ms = ms;
    it.meta = path; it.meta_len = strlen(path);
    return it;
}

static mp_dl_info info(mp_dl *d, const char *key)
{
    mp_dl_info n;
    mp_dl_get(d, "srv1", key, &n);
    return n;
}

static int wait_state(mp_dl *d, const char *key, int state, int ms)
{
    for (; ms > 0; ms -= 10) {
        if (info(d, key).state == state) return 1;
        usleep(10000);
    }
    return 0;
}

static int wait_status(mp_dl *d, int status, int ms)
{
    for (; ms > 0; ms -= 10) {
        if (mp_dl_status(d, NULL, NULL) == status) return 1;
        usleep(10000);
    }
    return 0;
}

static int wait_bytes(mp_dl *d, const char *key, long long n)
{
    int ms;
    for (ms = 5000; ms > 0; ms -= 10) {
        if (info(d, key).bytes >= n) return 1;
        usleep(10000);
    }
    return 0;
}

static long long size_of(const char *path)
{
    struct stat st;
    return stat(path, &st) ? -1 : (long long)st.st_size;
}

static const char *in_dir(const char *name)
{
    static char p[4][700];
    static int i;
    i = (i + 1) & 3;
    snprintf(p[i], sizeof p[i], "%s/%s", dir, name);
    return p[i];
}

/* the body served for /file, /drop, /slow... */
static int is_body(const char *path)
{
    FILE *f = fopen(path, "rb");
    long i = 0;
    int c;
    if (!f) return 0;
    while ((c = fgetc(f)) != EOF) {
        if (c != (int)((i * 7 + i / 251) & 255)) break;
        i++;
    }
    fclose(f);
    return c == EOF && i == BODY_N;
}

static int done_file(mp_dl *d, const char *key)
{
    char p[1100], ext[8];
    return mp_dl_path(d, "srv1", key, p, sizeof p, ext) && is_body(p) && !mp_dl_converted_kbps(d, "srv1", key);
}

static void garbage(const char *path)
{
    FILE *f = fopen(path, "wb");
    fputs("this is not a record at all, really not", f);
    fclose(f);
}

static int files_in(const char *path)
{
    DIR *d = opendir(path);
    struct dirent *e;
    int n = 0;
    while (d && (e = readdir(d))) n += e->d_name[0] != '.';
    if (d) closedir(d);
    return n;
}

/* a track is DONE an instant before its record is rewritten (through a temporary file): give that a moment, a real leftover stays */
static int settles_at(const char *path, int n)
{
    int i;
    for (i = 0; i < 100 && files_in(path) != n; i++) usleep(20000);
    return files_in(path) == n;
}

static void basics(void)
{
    mp_dl *d;
    mp_dl_item a = item("1", "/file/a", "flac", 0, BODY_N, 1000), b = item("2", "/drop/b", "flac", 0, 0, 1000),
               c = item("3", "/norange/c", "flac", 0, BODY_N, 1000), e = item("4", "/size/e", "flac", 0, BODY_N, 1000),
               f = item("5", "/404", "flac", 0, 0, 1000), g = item("6", "/busy/g", "flac", 0, 0, 1000),
               h = item("7", "/chunked/h", "flac", 0, 0, 1000), i = item("8", "/close/i", "flac", 0, 0, 1000);
    char p[1100], ext[8];
    int pending, failed;
    fresh("basics");
    d = open_dl(1);
    mp_dl_add(d, &a);
    check("original downloaded, final name only when complete",
          wait_state(d, "1", MP_DL_DONE, 5000) && done_file(d, "1") && size_of(in_dir("t.srv1.1.part")) < 0
          && info(d, "1").percent == 100 && mp_dl_usage(d) == BODY_N);
    {   /* lists are built from the state alone; the disk is looked at when a file is about to be played */
        char moved[1100];
        snprintf(moved, sizeof moved, "%s", in_dir("moved"));
        rename(in_dir("t.srv1.1.flac"), moved);
        check("state known without the disk, the path only with the file",
              info(d, "1").state == MP_DL_DONE && !mp_dl_path(d, "srv1", "1", p, sizeof p, ext));
        rename(moved, in_dir("t.srv1.1.flac"));
    }
    mp_dl_add(d, &b);
    check("dropped original resumed with Range", wait_state(d, "2", MP_DL_DONE, 8000) && done_file(d, "2"));
    mp_dl_add(d, &c);
    check("server ignoring Range: restarted from zero", wait_state(d, "3", MP_DL_DONE, 8000) && done_file(d, "3"));
    mp_dl_add(d, &e);
    check("wrong size: failed after the attempts, no file",
          wait_state(d, "4", MP_DL_FAILED, 8000) && info(d, "4").error == MP_DL_E_SIZE && size_of(in_dir("t.srv1.4.flac")) < 0
          && !mp_dl_path(d, "srv1", "4", p, sizeof p, ext));
    mp_dl_add(d, &f);
    check("HTTP error: failed after the attempts", wait_state(d, "5", MP_DL_FAILED, 8000) && info(d, "5").error == MP_DL_E_HTTP);
    mp_dl_add(d, &g);
    check("503 retried with growing waits, not counted as failure", wait_state(d, "6", MP_DL_DONE, 8000) && done_file(d, "6"));
    mp_dl_add(d, &h);
    mp_dl_add(d, &i);
    check("chunked original accepted", wait_state(d, "7", MP_DL_DONE, 5000) && done_file(d, "7"));
    check("close-delimited body of unknown size refused",
          wait_state(d, "8", MP_DL_FAILED, 8000) && info(d, "8").error == MP_DL_E_SIZE);
    mp_dl_status(d, &pending, &failed);
    check("status counts", pending == 0 && failed == 3);
    mp_dl_close(d);
    d = open_dl(0);
    check("states survive a restart", info(d, "1").state == MP_DL_DONE && info(d, "5").state == MP_DL_FAILED);
    mp_dl_retry(d);
    check("retry queues the failed ones again", info(d, "5").state == MP_DL_QUEUED);
    mp_dl_remove(d, "srv1", "1");
    check("removing a track deletes its files", info(d, "1").state == MP_DL_NONE && size_of(in_dir("t.srv1.1.flac")) < 0
          && size_of(in_dir("t.srv1.1.rec")) < 0);
    mp_dl_remove_all(d);
    check("delete all empties the folder", files_in(dir) == 0 && mp_dl_usage(d) == 0);
    mp_dl_close(d);
}

static void converted(void)
{
    mp_dl *d;
    /* 200 frames = 5.2 s */
    mp_dl_item ok = item("1", "/conv/ok", "mp3", 1, 0, 5200), cut = item("2", "/convcut/x", "mp3", 1, 0, 5200),
               brief = item("3", "/convshort/x", "mp3", 1, 0, 30000), junk = item("4", "/file/junk", "mp3", 1, 0, 5200),
               closed = item("5", "/convclose/ok", "mp3", 1, 0, 5200), half = item("6", "/convframe/x", "mp3", 1, 0, 5200),
               once = item("7", "/convonce/x", "mp3", 1, 0, 5200);
    mp_mp3_info m;
    fresh("converted");
    d = open_dl(1);
    mp_dl_add(d, &ok);
    check("converted MP3 accepted when the stream ends properly and lasts long enough",
          wait_state(d, "1", MP_DL_DONE, 5000) && size_of(in_dir("t.srv1.1.mp3")) == 200 * FRAME + 20);
    check("MP3 scan: duration and seek position",
          mp_mp3_scan(in_dir("t.srv1.1.mp3"), 2000, &m) && m.frames == 200 && !m.truncated && m.ms > 5200 && m.ms < 5240
          && (m.off - 20) % FRAME == 0 && m.off_ms > 1940 && m.off_ms <= 2000);
    mp_dl_add(d, &cut);
    mp_dl_add(d, &brief);
    mp_dl_add(d, &junk);
    mp_dl_add(d, &half);
    check("stream without its end refused, partial file not kept",
          wait_state(d, "2", MP_DL_FAILED, 8000) && info(d, "2").error == MP_DL_E_INCOMPLETE
          && size_of(in_dir("t.srv1.2.part")) < 0 && size_of(in_dir("t.srv1.2.mp3")) < 0);
    check("cleanly ended but too short refused", wait_state(d, "3", MP_DL_FAILED, 8000) && info(d, "3").error == MP_DL_E_INCOMPLETE);
    check("not MP3 refused", wait_state(d, "4", MP_DL_FAILED, 8000));
    check("last frame cut in two refused", wait_state(d, "6", MP_DL_FAILED, 8000));
    mp_dl_add(d, &closed);
    check("close-delimited MP3 accepted through its duration", wait_state(d, "5", MP_DL_DONE, 5000));
    mp_dl_add(d, &once);
    check("interrupted conversion redone from the start",
          wait_state(d, "7", MP_DL_DONE, 8000) && size_of(in_dir("t.srv1.7.mp3")) == 200 * FRAME + 20);
    mp_dl_close(d);
}

static void space(void)
{
    mp_dl *d;
    mp_dl_item a = item("1", "/file/a", "flac", 0, BODY_N, 1000), b = item("2", "/file/b", "flac", 0, BODY_N, 1000);
    fresh("space");
    d = open_dl(1);
    mp_dl_set_limits(d, BODY_N + 1000, 0);
    mp_dl_add(d, &a);
    mp_dl_add(d, &b);
    check("limit reached: queue stops with a reason, the first stays",
          wait_state(d, "1", MP_DL_DONE, 5000) && wait_status(d, MP_DL_FULL_LIMIT, 5000) && info(d, "2").state == MP_DL_QUEUED
          && done_file(d, "1"));
    mp_dl_set_limits(d, 10 * BODY_N, 0);
    check("higher limit: continues", wait_state(d, "2", MP_DL_DONE, 5000));
    mp_dl_remove_all(d);
    fake_free = 1000000;
    mp_dl_set_limits(d, 0, 800000);
    mp_dl_add(d, &a);
    check("free-space reserve respected", wait_status(d, MP_DL_FULL_DISK, 5000) && info(d, "1").state == MP_DL_QUEUED);
    fake_free = 1LL << 40;
    no_space = 1;
    mp_dl_kick(d);
    check("disk full while writing", wait_status(d, MP_DL_FULL_DISK, 5000) && info(d, "1").state == MP_DL_QUEUED);
    no_space = 0;
    short_space = 1;
    mp_dl_kick(d);
    check("short writes, space back: complete", wait_state(d, "1", MP_DL_DONE, 20000) && done_file(d, "1"));
    short_space = 0;
    mp_dl_close(d);
}

static void control(void)
{
    mp_dl *d;
    mp_dl_item a = item("1", "/slow/a", "flac", 0, BODY_N, 1000), b = item("2", "/file/b", "flac", 0, BODY_N, 1000);
    long long got;
    fresh("control");
    d = open_dl(1);
    mp_dl_add(d, &a);
    mp_dl_add(d, &b);
    check("one file at a time", wait_bytes(d, "1", 1000) && info(d, "1").state == MP_DL_ACTIVE
          && info(d, "2").state == MP_DL_QUEUED && info(d, "1").percent > 0 && mp_dl_status(d, NULL, NULL) == MP_DL_RUNNING);
    mp_dl_hold(d, 1);
    usleep(400000);
    got = info(d, "1").bytes;
    usleep(800000);
    check("playback first: nothing read while held", info(d, "1").bytes == got && got < BODY_N
          && mp_dl_status(d, NULL, NULL) == MP_DL_HELD);
    mp_dl_hold(d, 0);
    check("released: continues", wait_bytes(d, "1", got + 1));
    mp_dl_set_paused(d, 1);
    check("pause keeps the partial original", wait_state(d, "1", MP_DL_QUEUED, 2000) && mp_dl_status(d, NULL, NULL) == MP_DL_PAUSED
          && size_of(in_dir("t.srv1.1.part")) > 0);
    usleep(500000);
    check("nothing starts while paused", info(d, "2").state == MP_DL_QUEUED);
    mp_dl_close(d);
    d = open_dl(1);
    check("after a restart the queue resumes from the partial file",
          wait_state(d, "1", MP_DL_DONE, 10000) && done_file(d, "1") && wait_state(d, "2", MP_DL_DONE, 5000));
    mp_dl_remove_all(d);
    mp_dl_add(d, &a);
    wait_bytes(d, "1", 1000);
    mp_dl_remove(d, "srv1", "1");
    mp_dl_add(d, &b);
    check("cancel of the running one: no leftovers, the next starts",
          wait_state(d, "2", MP_DL_DONE, 5000) && info(d, "1").state == MP_DL_NONE && settles_at(dir, 2));
    mp_dl_add(d, &a);
    wait_bytes(d, "1", 1000);
    mp_dl_set_server(d, NULL);
    check("no server: stops and waits", wait_state(d, "1", MP_DL_QUEUED, 2000) && mp_dl_status(d, NULL, NULL) == MP_DL_WAITING);
    mp_dl_set_server(d, "other");
    usleep(400000);
    check("another server's tracks are not asked for", info(d, "1").state == MP_DL_QUEUED);
    mp_dl_set_server(d, "srv1");
    check("back: completes", wait_state(d, "1", MP_DL_DONE, 10000) && done_file(d, "1"));
    mp_dl_close(d);
}

static void collections(void)
{
    mp_dl *d;
    mp_dl_item t[3];
    int done, failed;
    t[0] = item("1", "/file/a", "flac", 0, BODY_N, 1000);
    t[1] = item("2", "/file/b", "flac", 0, BODY_N, 1000);
    t[2] = item("3", "/file/c", "flac", 0, BODY_N, 1000);
    fresh("collections");
    d = open_dl(1);
    check("album added", mp_dl_add_collection(d, "srv1", "a10", "album", 5, t, 2));
    mp_dl_add_collection(d, "srv1", "p20", "list", 4, t + 1, 2);
    check("shared track downloaded once, progress per collection",
          wait_state(d, "3", MP_DL_DONE, 8000) && mp_dl_collection(d, "srv1", "a10", &done, &failed) == 2 && done == 2
          && mp_dl_usage(d) == 3 * BODY_N);
    mp_dl_add(d, &t[0]);                                   /* also wanted on its own */
    mp_dl_remove_collection(d, "srv1", "a10");
    check("deleting an album keeps what a playlist or the user still wants",
          done_file(d, "1") && done_file(d, "2") && done_file(d, "3") && !mp_dl_collection(d, "srv1", "a10", &done, &failed));
    mp_dl_remove_collection(d, "srv1", "p20");
    check("deleting the playlist removes what nobody else wants", done_file(d, "1") && info(d, "2").state == MP_DL_NONE
          && info(d, "3").state == MP_DL_NONE);
    mp_dl_add_collection(d, "srv1", "a10", "album", 5, t, 3);
    wait_state(d, "3", MP_DL_DONE, 8000);
    mp_dl_remove(d, "srv1", "2");
    check("removing one track takes it out of the collection",
          mp_dl_collection(d, "srv1", "a10", &done, &failed) == 2 && done == 2);
    mp_dl_close(d);

    /* damaged records */
    garbage(in_dir("t.srv1.1.rec"));
    garbage(in_dir("t.srv1.3.rec"));
    d = open_dl(0);
    check("damaged track records rebuilt, files kept", done_file(d, "1") && done_file(d, "3")
          && size_of(in_dir("t.srv1.1.rec.bad")) > 0);
    mp_dl_close(d);
    garbage(in_dir("c.srv1.a10.col"));
    d = open_dl(0);
    check("damaged collection: its songs stay, visible on their own",
          done_file(d, "1") && done_file(d, "3") && !mp_dl_collection(d, "srv1", "a10", &done, &failed));
    mp_dl_close(d);
    garbage(in_dir("t.srv1.3.rec"));
    d = open_dl(0);
    check("record lost without any collection: recovered from the file name", done_file(d, "3"));
    mp_dl_close(d);
    truncate(in_dir("t.srv1.1.rec"), 20);
    garbage(in_dir("t.srv1.9.rec"));
    garbage(in_dir("junk.txt"));
    garbage(in_dir("t.srv1.3.rec.tmp"));
    d = open_dl(0);
    check("truncated or stray files do not stop the start", done_file(d, "1") && info(d, "9").state == MP_DL_NONE
          && size_of(in_dir("t.srv1.3.rec.tmp")) < 0);
    unlink(in_dir("t.srv1.1.flac"));
    mp_dl_close(d);
    d = open_dl(0);
    check("missing file: queued again", info(d, "1").state == MP_DL_QUEUED);
    mp_dl_close(d);
}

static void hostile(void)
{
    mp_dl *d;
    static const char *bad[] = { "", "..", "../x", "a/b", "a.b", "a b", "%2e", "x\n",
                                 "01234567890123456789012345678901234567890123456789012345678901234" };
    unsigned k;
    int ok = 1;
    fresh("hostile");
    d = open_dl(0);
    for (k = 0; k < sizeof bad / sizeof *bad; k++) {
        mp_dl_item a = item("1", "/file/a", "flac", 0, 0, 0);
        ok = ok && !mp_dl_valid_id(bad[k]);
        snprintf(a.key, sizeof a.key, "%s", bad[k]);
        if (strlen(bad[k]) < sizeof a.key) ok = ok && !mp_dl_add(d, &a);
        a = item("1", "/file/a", "flac", 0, 0, 0);
        snprintf(a.server, sizeof a.server, "%s", bad[k]);
        if (strlen(bad[k]) < sizeof a.server) ok = ok && !mp_dl_add(d, &a);
        a = item("1", "/file/a", "flac", 0, 0, 0);
        ok = ok && !mp_dl_add_collection(d, "srv1", bad[k], "", 0, &a, 1);
        mp_dl_remove(d, "srv1", bad[k]);
        mp_dl_remove_collection(d, bad[k], "1");
    }
    {
        mp_dl_item a = item("1", "/file/a", "../a", 0, 0, 0);
        ok = ok && !mp_dl_add(d, &a);
    }
    check("hostile identifiers and extensions refused", ok && files_in(dir) == 0);
    mp_dl_close(d);
}

#define ADTS_N (224 * 371)
#define MP3_N (200 * FRAME + 20)

typedef struct { char key[MP_DL_ID], ext[8]; int converted, found; } format;
static void find_format(void *ctx, const mp_dl_item *it, const mp_dl_info *n, int single)
{
    format *f = ctx;
    (void)n; (void)single;
    if (strcmp(it->key, f->key)) return;
    strcpy(f->ext, it->ext);
    f->converted = it->converted;
    f->found++;
}

/* what the index says of a track, and that the folder agrees */
static int is_format(mp_dl *d, const char *key, const char *ext, int converted)
{
    format f;
    char p[1100], e[8], name[64], other[64];
    memset(&f, 0, sizeof f);
    snprintf(f.key, sizeof f.key, "%s", key);
    mp_dl_tracks(d, find_format, &f);
    snprintf(name, sizeof name, "t.srv1.%s.%s", key, ext);
    snprintf(other, sizeof other, "t.srv1.%s.%s", key, strcmp(ext, "aac") ? "aac" : "mp3");
    if (f.found != 1 || strcmp(f.ext, ext) || f.converted != converted) return 0;
    if (info(d, key).state != MP_DL_DONE) return size_of(in_dir(name)) < 0 && size_of(in_dir(other)) < 0;
    return mp_dl_path(d, "srv1", key, p, sizeof p, e) && !strcmp(e, ext) && size_of(in_dir(name)) > 0
        && size_of(in_dir(other)) < 0;
}

static mp_dl_item aac_item(const char *key, const char *path)
{
    mp_dl_item it = item(key, path, "mp3", MP_DL_TO_AAC, 0, 5200);
    return it;
}

static void copy_file(const char *from, const char *to)
{
    char b[8192];
    size_t n;
    FILE *a = fopen(from, "rb"), *z = fopen(to, "wb");
    while (a && z && (n = fread(b, 1, sizeof b, a)) > 0) fwrite(b, 1, n, z);
    if (a) fclose(a);
    if (z) fclose(z);
}

/* one AAC download that must end in `ext`, after so many attempts in each format */
static void one(mp_dl *d, const char *name, const char *key, const char *path, const char *ext, int converted,
                int aac, int mp3)
{
    mp_dl_item it = aac_item(key, path);
    int ok;
    asked_aac = asked_mp3 = 0;
    mp_dl_add(d, &it);
    ok = wait_state(d, key, MP_DL_DONE, 10000) && is_format(d, key, ext, converted) && asked_aac == aac && asked_mp3 == mp3
        && info(d, key).bytes == (strcmp(ext, "aac") ? MP3_N : ADTS_N);
    if (!ok) printf("      asked AAC %d, MP3 %d, state %d\n", asked_aac, asked_mp3, info(d, key).state);
    check(name, ok);
}

static void aac(void)
{
    mp_dl *d;
    mp_dl_item it, t[2];
    int done, failed;
    fresh("aac");
    d = open_dl(1);
    one(d, "AAC asked and received: .aac in the index and on disk", "1", "/aacok/a", "aac", MP_DL_TO_AAC, 1, 0);
    one(d, "MP3 sent instead of AAC: kept as .mp3, no second request", "2", "/aacmp3/a", "mp3", MP_DL_TO_AAC, 1, 0);
    one(d, "server decides on MP3: kept as .mp3", "3", "/aacdecided/a", "mp3", MP_DL_TO_AAC, 1, 0);
    one(d, "AAC refused (400): MP3 at once", "4", "/aacrefuse/a", "mp3", MP_DL_TO_MP3, 1, 1);
    one(d, "AAC fails (500): MP3", "5", "/aacerror/a", "mp3", MP_DL_TO_MP3, 1, 1);
    one(d, "empty 200 answer: MP3, once", "6", "/aacempty/a", "mp3", MP_DL_TO_MP3, 1, 1);
    one(d, "not audio: MP3, once", "7", "/aacjunk/a", "mp3", MP_DL_TO_MP3, 1, 1);
    one(d, "ADTS with the last frame cut: MP3", "8", "/aacframe/a", "mp3", MP_DL_TO_MP3, 1, 1);
    one(d, "ADTS ending cleanly but too short: MP3", "9", "/aacshort/a", "mp3", MP_DL_TO_MP3, 1, 1);
    one(d, "AAC cut on the way twice: then MP3", "10", "/aaccut/a", "mp3", MP_DL_TO_MP3, 2, 1);
    one(d, "AAC cut once: redone, still AAC", "11", "/aaconce/a", "aac", MP_DL_TO_AAC, 2, 0);
    one(d, "busy server: waits, still AAC", "12", "/aacbusy/a", "aac", MP_DL_TO_AAC, 3, 0);

    it = aac_item("13", "/aacbad/a");
    asked_aac = asked_mp3 = 0;
    mp_dl_add(d, &it);
    check("neither format works: fails as usual, AAC tried once, no loop",
          wait_state(d, "13", MP_DL_FAILED, 15000) && info(d, "13").error == MP_DL_E_INCOMPLETE && asked_aac == 1
          && asked_mp3 == 5 && is_format(d, "13", "mp3", MP_DL_TO_MP3) && size_of(in_dir("t.srv1.13.part")) < 0);

    it = item("1", "/conv/a", "mp3", MP_DL_TO_MP3, 0, 5200);
    asked_aac = asked_mp3 = 0;
    mp_dl_add(d, &it);
    check("added again as MP3: the one file there stays", is_format(d, "1", "aac", MP_DL_TO_AAC) && !asked_mp3);
    mp_dl_close(d);
    d = open_dl(0);
    check("formats survive a restart", is_format(d, "1", "aac", MP_DL_TO_AAC) && is_format(d, "2", "mp3", MP_DL_TO_AAC)
          && is_format(d, "4", "mp3", MP_DL_TO_MP3));
    it = aac_item("1", "/aacok/a");
    check("quality of a conversion; none for what is not stored", mp_dl_converted_kbps(d, "srv1", "1") == (it.kbps ? it.kbps : 320)
          && !mp_dl_converted_kbps(d, "srv1", "13") && !mp_dl_converted_kbps(d, "srv1", "99"));
    mp_dl_remove(d, "srv1", "1");
    check("removing an AAC download deletes it", info(d, "1").state == MP_DL_NONE && size_of(in_dir("t.srv1.1.aac")) < 0
          && size_of(in_dir("t.srv1.1.rec")) < 0);
    copy_file(in_dir("t.srv1.11.aac"), in_dir("t.srv1.11.mp3"));
    mp_dl_remove(d, "srv1", "11");
    check("a leftover under the other name goes too", size_of(in_dir("t.srv1.11.aac")) < 0
          && size_of(in_dir("t.srv1.11.mp3")) < 0);
    mp_dl_remove_all(d);
    check("delete all empties the folder", files_in(dir) == 0);
    mp_dl_close(d);

    /* stopped between the rename of the file and the writing of the record: the record still says queued, mp3 */
    fresh("aacstop");
    d = open_dl(0);
    it = aac_item("1", "/aacok/b");
    mp_dl_add(d, &it);
    mp_dl_close(d);
    copy_file(in_dir("t.srv1.1.rec"), in_dir("before"));
    d = open_dl(1);
    wait_state(d, "1", MP_DL_DONE, 5000);
    mp_dl_close(d);
    copy_file(in_dir("before"), in_dir("t.srv1.1.rec"));
    asked_aac = asked_mp3 = 0;
    d = open_dl(0);
    check("stopped before the record was written: the .aac file is found", is_format(d, "1", "aac", MP_DL_TO_AAC));
    mp_dl_close(d);
    d = open_dl(0);
    check("and the record then says so", is_format(d, "1", "aac", MP_DL_TO_AAC));
    unlink(in_dir("t.srv1.1.aac"));
    mp_dl_close(d);
    d = open_dl(0);
    check("AAC file lost: queued again, mp3 until there is a new one",
          info(d, "1").state == MP_DL_QUEUED && is_format(d, "1", "mp3", MP_DL_TO_AAC));
    mp_dl_remove_all(d);
    mp_dl_close(d);

    /* stopped half way through an AAC stream */
    d = open_dl(1);
    it = aac_item("1", "/aacslow/a");
    mp_dl_add(d, &it);
    check("AAC in progress is a .part", wait_bytes(d, "1", 4000) && size_of(in_dir("t.srv1.1.part")) > 0
          && size_of(in_dir("t.srv1.1.aac")) < 0);
    mp_dl_close(d);
    d = open_dl(1);
    check("after a restart half way: from the start, in AAC", wait_state(d, "1", MP_DL_DONE, 10000)
          && is_format(d, "1", "aac", MP_DL_TO_AAC) && info(d, "1").bytes == ADTS_N && settles_at(dir, 3));   /* and "before" */
    mp_dl_remove_all(d);
    mp_dl_add(d, &it);
    wait_bytes(d, "1", 4000);
    mp_dl_remove(d, "srv1", "1");
    usleep(300000);
    check("removed half way: nothing left", info(d, "1").state == MP_DL_NONE && settles_at(dir, 1));
    mp_dl_close(d);

    /* two collections sharing a track, asked with different formats */
    fresh("aaccoll");
    d = open_dl(1);
    t[0] = aac_item("1", "/aacok/c");
    t[1] = item("1", "/aacok/c", "mp3", MP_DL_TO_MP3, 0, 5200);
    mp_dl_add_collection(d, "srv1", "a1", "album", 5, t, 1);
    mp_dl_add_collection(d, "srv1", "p1", "list", 4, t + 1, 1);
    check("shared track: one file, in the format it was added with",
          wait_state(d, "1", MP_DL_DONE, 5000) && is_format(d, "1", "aac", MP_DL_TO_AAC) && mp_dl_usage(d) == ADTS_N);
    mp_dl_remove_collection(d, "srv1", "a1");
    check("still wanted by the other collection", is_format(d, "1", "aac", MP_DL_TO_AAC)
          && mp_dl_collection(d, "srv1", "p1", &done, &failed) == 1 && done == 1);
    mp_dl_close(d);
    /* the record is rebuilt from the collection that says MP3 */
    garbage(in_dir("t.srv1.1.rec"));
    d = open_dl(0);
    check("record rebuilt from a collection: the .aac file is found", info(d, "1").state == MP_DL_DONE
          && is_format(d, "1", "aac", MP_DL_TO_MP3));
    mp_dl_remove_collection(d, "srv1", "p1");
    check("deleting the last collection deletes the file", size_of(in_dir("t.srv1.1.aac")) < 0);
    mp_dl_close(d);
}

/* a downloaded file played by the engine */
static char local[1100];
static long long local_off, local_skip;
static int presolve(void *ctx, int i, long long start_ms, int attempt, mp_track *t, int *cancel)
{
    (void)ctx; (void)i; (void)attempt; (void)cancel;
    snprintf(t->url, sizeof t->url, "file:%s", local);
    t->codec = &mp_codec_flac;
    if (local_skip) { t->positioned = 1; t->skip_ms = start_ms; t->file_off = local_off; }
    return 1;
}
static int pnext(void *ctx, int i) { (void)ctx; (void)i; return -1; }

static long play(long long start_ms, int *errors)
{
    mp_player *p = mp_player_new(&net, presolve, pnext, NULL, 1u << 17, 10);
    int16_t pcm[1024 * 2];
    mp_status st;
    long frames = 0;
    int i, turns = 0;
    mp_player_start(p, 0, start_ms);
    for (;;) {
        mp_player_status(p, &st);
        if (st.finished || ++turns > 20000) break;
        if (st.buffering && st.buffered_ms < 50) { usleep(1000); continue; }
        mp_player_render(p, pcm, 1024);
        for (i = 0; i < 1024; i++) frames += pcm[2 * i] || pcm[2 * i + 1];
        usleep(500);
    }
    *errors = (int)st.track_errors;
    mp_player_free(p);
    return frames;
}

static void playback(const char *flac)
{
    int errors;
    long n;
    snprintf(local, sizeof local, "%s", flac);
    n = play(0, &errors);
    check("local FLAC plays", !errors && n > 88000 && n <= 88200);
    n = play(1000, &errors);
    check("local FLAC seeks", !errors && n > 43900 && n <= 44100);
    local_skip = 1;
    n = play(1500, &errors);
    check("positioned start: decoded audio dropped", !errors && n > 21900 && n <= 22050);
    local_skip = 0;
    snprintf(local, sizeof local, "%s/missing", ROOT);
    n = play(0, &errors);
    check("missing local file: an error, no network wait", errors == 1 && n == 0);
}

static mp_rg rg_of(mp_dl *d, const char *key)
{
    mp_rg r;
    memset(&r, 0, sizeof r);
    mp_dl_rg(d, "srv1", key, &r);
    return r;
}

static int has(mp_rg r, int track_mdb) { return (r.have & MP_RG_TRACK_GAIN) && r.track_mdb == track_mdb; }

static void loudness(void)
{
    mp_dl *d;
    mp_dl_item a = item("1", "/conv/a", "mp3", 1, 0, 5200), b = item("2", "/conv/b", "mp3", 1, 0, 5200),
               c = item("3", "/conv/c", "mp3", 1, 0, 5200), m = item("4", "/mp3file/m", "mp3", 0, 0, 5200),
               plain = item("5", "/file/p", "flac", 0, BODY_N, 1000);
    mp_rg r;
    fresh("loudness");
    d = open_dl(1);
    tag_path = "/tagflac"; tag_kind = MP_TAGS_FLAC;
    mp_dl_add(d, &a);
    r = rg_of(d, "1");
    check("converted FLAC keeps the loudness of the original",
          wait_state(d, "1", MP_DL_DONE, 8000) && has(r = rg_of(d, "1"), -7250) && (r.have & MP_RG_TRACK_PEAK)
          && r.track_peak > 0.49f && r.track_peak < 0.51f);
    tag_path = "/tagmp3"; tag_kind = MP_TAGS_MP3;
    mp_dl_add(d, &b);
    check("converted MP3 keeps the loudness of the original", wait_state(d, "2", MP_DL_DONE, 8000) && has(rg_of(d, "2"), -4500));
    tag_path = "/404";
    mp_dl_add(d, &c);
    check("tags not readable: downloaded all the same, nothing kept",
          wait_state(d, "3", MP_DL_DONE, 8000) && !rg_of(d, "3").have);
    tag_path = NULL;
    mp_dl_add(d, &m);
    mp_dl_add(d, &plain);
    check("original MP3: its own tags kept for resumes", wait_state(d, "4", MP_DL_DONE, 8000) && has(rg_of(d, "4"), -4500));
    wait_state(d, "5", MP_DL_DONE, 8000);
    mp_dl_close(d);
    d = open_dl(0);
    check("loudness survives a restart; records without it stay valid",
          has(rg_of(d, "1"), -7250) && has(rg_of(d, "2"), -4500) && info(d, "3").state == MP_DL_DONE && !rg_of(d, "3").have
          && info(d, "5").state == MP_DL_DONE && !rg_of(d, "5").have);
    mp_dl_close(d);
}

/* levelling and the sleep timer on downloaded files */
typedef struct { const char *file[3]; } three;
static int lresolve(void *ctx, int i, long long start_ms, int attempt, mp_track *t, int *cancel)
{
    three *l = ctx;
    (void)start_ms; (void)attempt; (void)cancel;
    snprintf(t->url, sizeof t->url, "file:%s", l->file[i]);
    t->codec = &mp_codec_flac;
    return 1;
}
static int lnext(void *ctx, int i) { (void)ctx; return i < 2 ? i + 1 : -1; }

#define SECOND 44100
static int16_t heard[8 * SECOND * 2];

/* renders everything once it is all decoded; returns the frames up to the end */
static long drain(mp_player *p)
{
    mp_status st;
    long frames = 0;
    int i;
    for (i = 0; i < 300; i++) { mp_player_status(p, &st); if (!st.buffering) break; usleep(10000); }
    usleep(500000);
    for (i = 0; frames + 1024 <= 8 * SECOND; i++) {
        mp_player_status(p, &st);
        if (st.finished || mp_player_slept(p)) break;
        mp_player_render(p, heard + 2 * frames, 1024);
        frames += 1024;
    }
    return frames;
}

/* peak of one second in the middle of the n-th two-second track heard */
static int peak(int n)
{
    long i;
    int m = 0;
    for (i = 2 * (n * 2 * SECOND + SECOND / 2); i < 2 * (n * 2 * SECOND + 3 * SECOND / 2); i++)
        if (abs(heard[i]) > m) m = abs(heard[i]);
    return m;
}

static int near(int a, double b) { return a > b * 0.98 - 2 && a < b * 1.02 + 2; }

static void levelling(const char *plain, const char *tagged)
{
    three l = { { plain, tagged, plain } };
    mp_gain_cfg c = { MP_GAIN_TRACK, 0, -6000, 1 };
    mp_player *p = mp_player_new(&net, lresolve, lnext, &l, 1u << 21, 10);
    int full;
    long n;
    mp_player_set_gain(p, &c, NULL);
    mp_player_start(p, 0, 0);
    drain(p);
    full = peak(0);
    check("local files: tags read from the file, exact neutral level before and after the first tagged track",
          full > 1000 && near(peak(1), full * 0.2512) && near(peak(2), full * 0.5012) && mp_player_seen_gain(p));
    mp_player_free(p);

    p = mp_player_new(&net, lresolve, lnext, &l, 1u << 21, 10);
    mp_player_set_gain(p, &c, NULL);
    mp_player_stop_after_track(p, 1);
    mp_player_start(p, 0, 0);
    n = drain(p);
    check("sleep at the end of a local track", mp_player_slept(p) && n >= 2 * SECOND && n < 2 * SECOND + 2048
          && near(peak(0), full));
    /* the tagged track has been prepared, so data is known by now: what is being heard does not change */
    check("not seen by the callback yet, but decoded", mp_player_seen_gain(p));
    c.neutral = 0;
    mp_player_set_gain(p, &c, NULL);
    mp_player_stop_after_track(p, 0);
    mp_player_stop(p);
    mp_player_start(p, 0, 0);
    drain(p);
    check("a track keeps its level across a restart; the next ones follow the setting",
          near(peak(0), full) && near(peak(2), full * 0.5012));
    mp_player_free(p);
}

static void copy_meta(void *ctx, const mp_dl_item *it, const mp_dl_info *n, int single)
{
    snprintf(ctx, 64, "%.*s", (int)it->meta_len, (const char *)it->meta);
}

static void *new_meta(void *ctx, const void *meta, size_t len, size_t *new_len)
{
    if (strlen(ctx) == len && !memcmp(ctx, meta, len)) return NULL;
    *new_len = strlen(ctx);
    return strdup(ctx);
}

static int meta_is(mp_dl *d, const char *key, const char *want)
{
    char got[64] = "";
    return mp_dl_meta(d, "srv1", key, copy_meta, got) && !strcmp(got, want);
}

/* what the app keeps in a record and changes later, such as the rating */
static void edited(void)
{
    mp_dl *d;
    mp_dl_item a = item("1", "/file/a", "flac", 0, BODY_N, 1000);
    char got[64] = "", rec[1200], tmp[1200];
    struct stat before, after;
    fresh("edited");
    d = open_dl(1);
    mp_dl_add(d, &a);
    check("downloaded", wait_state(d, "1", MP_DL_DONE, 8000));
    check("metadata replaced", mp_dl_edit_meta(d, "srv1", "1", new_meta, "rated 100") == 1 && meta_is(d, "1", "rated 100"));
    snprintf(rec, sizeof rec, "%s", in_dir("t.srv1.1.rec"));
    stat(rec, &before);
    check("same value: nothing written", mp_dl_edit_meta(d, "srv1", "1", new_meta, "rated 100") == 0
          && !stat(rec, &after) && after.st_ino == before.st_ino);
    check("no such track, or of another server: nothing", mp_dl_edit_meta(d, "srv1", "9", new_meta, "x") == 0
          && mp_dl_edit_meta(d, "srv2", "1", new_meta, "x") == 0 && mp_dl_edit_meta(d, "../x", "1", new_meta, "x") == 0
          && !mp_dl_meta(d, "srv2", "1", copy_meta, got) && info(d, "9").state == MP_DL_NONE && meta_is(d, "1", "rated 100"));
    mp_dl_close(d);
    d = open_dl(0);
    check("still there after reopening, file untouched", meta_is(d, "1", "rated 100") && done_file(d, "1"));
    snprintf(tmp, sizeof tmp, "%s.tmp", rec);
    mkdir(tmp, 0700);                                   /* the temporary file cannot be created */
    check("write failed: old value in memory", mp_dl_edit_meta(d, "srv1", "1", new_meta, "rated 0") == -1
          && meta_is(d, "1", "rated 100"));
    mp_dl_close(d);
    rmdir(tmp);
    d = open_dl(0);
    check("write failed: old record intact", meta_is(d, "1", "rated 100") && done_file(d, "1"));
    mp_dl_close(d);
}

int main(int argc, char **argv)
{
    if (argc < 6) return 2;
    signal(SIGPIPE, SIG_IGN);
    setvbuf(stdout, NULL, _IOLBF, 0);
    URL = argv[1];
    net.ca_file = argv[2];
    net.timeout_ms = 3000;
    ROOT = argv[3];
    mkdir(ROOT, 0700);
    basics();
    converted();
    space();
    control();
    collections();
    aac();
    hostile();
    edited();
    loudness();
    playback(argv[4]);
    levelling(argv[4], argv[5]);
    mp_net_flush();
    printf("FAILED: %d\n", fails);
    return fails != 0;
}
