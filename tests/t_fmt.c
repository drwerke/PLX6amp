/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PLX6amp contributors */
/* Host tests of the format choice (mp_fmt): no network, the answers of the decision request are given here. */
#include "mp_fmt.h"
#include <stdio.h>
#include <string.h>

static int failures;
#define OK(c) do { if (!(c)) { failures++; printf("fmt FAIL line %d: %s\n", __LINE__, #c); } } while (0)

typedef struct { int read, status, general, transcode; const char *container, *codec; } answer;
typedef struct { answer aac, mp3; char asked[8]; } fake;

static int decide(void *ctx, int aac, mp_decision *d)
{
    fake *f = ctx;
    const answer *a = aac ? &f->aac : &f->mp3;
    snprintf(f->asked + strlen(f->asked), sizeof f->asked - strlen(f->asked), "%c", aac ? 'A' : 'M');
    d->status = a->status;
    if (!a->read) return 0;
    d->general = a->general;
    d->transcode = a->transcode;
    mp_fmt_name(d->container, sizeof d->container, a->container);
    mp_fmt_name(d->codec, sizeof d->codec, a->codec);
    return 1;
}

static const answer AAC = { 1, 200, 1001, 1001, "adts", "aac" }, MP3 = { 1, 200, 1001, 1001, "mp3", "mp3" };
static const answer NO = { 1, 200, 4005, 4005, "", "" };

/* one track: result, what was asked, decoder, and whether the server is now remembered as refusing */
static void track(answer a, answer m, int want, int result, const char *asked, int aac, int refused, int line)
{
    fake f = { a, m, "" };
    int got = -1, r = mp_fmt_negotiate("s", want, decide, &f, &got);
    if (r != result || strcmp(f.asked, asked) || (r == 1 && got != aac) || mp_fmt_refused("s") != refused) {
        failures++;
        printf("fmt FAIL line %d: result %d, asked %s, aac %d, refused %d\n", line, r, f.asked, got, mp_fmt_refused("s"));
    }
}
#define TRACK(...) do { mp_fmt_forget(); track(__VA_ARGS__, __LINE__); } while (0)

int fmt_main(void)
{
    TRACK(AAC, MP3, 1, 1, "A", 1, 0);                                       /* accepted */
    TRACK(AAC, MP3, 0, 1, "M", 0, 0);                                       /* MP3 chosen: AAC never asked */
    TRACK(NO, MP3, 1, 1, "AM", 0, 1);                                       /* decision refused */
    track(AAC, MP3, 1, 1, "M", 0, 1, __LINE__);                             /* ...and remembered */
    mp_fmt_forget();                                                        /* the setting changed */
    OK(!mp_fmt_refused("s"));
    TRACK(NO, NO, 1, -1, "AM", 0, 0);                                       /* it was the track, not AAC */
    TRACK((answer){ 0, 400, 0, 0, "", "" }, MP3, 1, 1, "AM", 0, 1);
    TRACK((answer){ 0, 404, 0, 0, "", "" }, (answer){ 0, 404, 0, 0, "", "" }, 1, -1, "AM", 0, 0);
    TRACK(MP3, MP3, 1, 1, "A", 0, 0);                                       /* asked AAC, got MP3 */
    TRACK(((answer){ 1, 200, 1001, 1001, "mp4", "aac" }), MP3, 1, 1, "AM", 0, 1);
    TRACK(((answer){ 1, 200, 1001, 1001, "ogg", "opus" }), MP3, 1, 1, "AM", 0, 1);
    TRACK(((answer){ 1, 200, 1001, 1001, "", "" }), MP3, 1, 1, "A", 1, 0);   /* nothing said: the decoder checks */
    /* network, timeout, cancellation (no status) and busy servers are not refusals */
    TRACK((answer){ 0, 0, 0, 0, "", "" }, MP3, 1, -2, "A", 0, 0);
    TRACK((answer){ 0, 503, 0, 0, "", "" }, MP3, 1, -1, "A", 0, 0);
    TRACK((answer){ 0, 429, 0, 0, "", "" }, MP3, 1, -1, "A", 0, 0);
    TRACK((answer){ 0, 401, 0, 0, "", "" }, MP3, 1, -1, "A", 0, 0);
    TRACK((answer){ 0, 502, 0, 0, "", "" }, MP3, 1, -1, "A", 0, 0);
    TRACK((answer){ 0, 400, 0, 0, "", "" }, (answer){ 0, 0, 0, 0, "", "" }, 1, -2, "AM", 0, 0);          /* MP3 not confirmed yet */
    TRACK((answer){ 0, 500, 0, 0, "", "" }, MP3, 1, 1, "AM", 0, 0);                        /* one strike... */
    track((answer){ 0, 500, 0, 0, "", "" }, MP3, 1, 1, "AM", 0, 1, __LINE__);              /* ...two */

    mp_fmt_forget();
    mp_fmt_fail("s", MP_FMT_STRIKE); mp_fmt_ok("s"); mp_fmt_fail("s", MP_FMT_STRIKE);
    OK(!mp_fmt_refused("s"));                                               /* not consecutive */
    mp_fmt_fail("s", MP_FMT_REFUSAL);
    OK(mp_fmt_refused("s") && !mp_fmt_refused("t"));                        /* per server */
    OK(mp_fmt_weight(200) == MP_FMT_STRIKE && mp_fmt_weight(403) == MP_FMT_REFUSAL && mp_fmt_weight(408) == MP_FMT_PASSING
       && mp_fmt_weight(0) == MP_FMT_PASSING && mp_fmt_weight(503) == MP_FMT_PASSING);

    char name[8];
    mp_fmt_name(name, sizeof name, "Mpeg-TS; x=/1234567");
    OK(!strcmp(name, "mpegtsx"));
    OK(mp_fmt_is_adts((const unsigned char *)"\xff\xf1\x50", 3) && mp_fmt_is_adts((const unsigned char *)"\xff\xf9", 2));
    OK(mp_fmt_is_adts((const unsigned char *)"ID3\4", 4));
    OK(!mp_fmt_is_adts((const unsigned char *)"\xff\xfb\x90", 3) && !mp_fmt_is_adts((const unsigned char *)"<html>", 6)
       && !mp_fmt_is_adts((const unsigned char *)"\xff", 1));
    mp_fmt_forget();
    puts(failures ? "fmt FAILED" : "fmt ok");
    return failures != 0;
}
