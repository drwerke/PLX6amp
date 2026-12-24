/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PLX6amp contributors */
/* Lyrics parser. All the words are invented. */
#include "mp_lrc.h"
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* from a block of exactly len bytes, so that reading past the end is noticed */
static mp_lrc *parse_n(const char *s, size_t len)
{
    char *copy = malloc(len ? len : 1);
    mp_lrc *l;
    memcpy(copy, s, len);
    l = mp_lrc_parse(copy, len);
    free(copy);
    return l;
}
static mp_lrc *parse(const char *s) { return parse_n(s, strlen(s)); }

static void line(const mp_lrc *l, int i, long long ms, const char *text)
{
    if (i >= l->n || l->line[i].ms != ms || strcmp(l->line[i].text, text)) {
        fprintf(stderr, "line %d: wanted %lld \"%s\", got %lld \"%s\"\n", i, ms, text,
                i < l->n ? l->line[i].ms : -1, i < l->n ? l->line[i].text : "(none)");
        abort();
    }
}

static void check_valid(const mp_lrc *l)
{
    int i;
    if (!l) return;
    assert(l->n > 0 && l->n <= MP_LRC_MAX_LINES);
    for (i = 0; i < l->n; i++) {
        assert(strlen(l->line[i].text) <= MP_LRC_MAX_TEXT && l->line[i].ms >= 0);
        if (i && l->timed) assert(l->line[i - 1].ms <= l->line[i].ms);
    }
}

static void lrc(void)
{
    mp_lrc *l = parse("\xEF\xBB\xBF[ar:Nobody]\r\n[ti:Invented]\r\n[00:12.50]the second\r\n[00:01.5]the first\r\n\r\n"
                      "[00:30]a whole second\r\n[00:40.123][01:02.45]twice\r\n[00:50.00]\r\nno time, dropped\r\n[00:55:20]colon");
    assert(l && l->timed && l->n == 7);
    line(l, 0, 1500, "the first");
    line(l, 1, 12500, "the second");
    line(l, 2, 30000, "a whole second");
    line(l, 3, 40123, "twice");
    line(l, 4, 50000, "");
    line(l, 5, 55200, "colon");
    line(l, 6, 62450, "twice");
    assert(mp_lrc_at(l, 0) == -1 && mp_lrc_at(l, 1499) == -1 && mp_lrc_at(l, 1500) == 0 && mp_lrc_at(l, 12499) == 0);
    assert(mp_lrc_at(l, 12500) == 1 && mp_lrc_at(l, 1000000) == 6 && mp_lrc_at(NULL, 0) == -1);
    mp_lrc_free(l);

    l = parse("[offset:+500]\n[00:00.20]a\n[00:02.00]b\n");
    assert(l && l->n == 2);
    line(l, 0, 0, "a");
    line(l, 1, 1500, "b");
    mp_lrc_free(l);
    l = parse("[00:02.00]b\r[offset:-250]\r");           /* the offset may come later; old Mac line ends */
    assert(l && l->n == 1);
    line(l, 0, 2250, "b");
    mp_lrc_free(l);
    l = parse("[00:01.00] <00:01.00>two <00:01.40>words <b>\n[00:01.00]same time, later\n");
    assert(l && l->n == 2);
    line(l, 0, 1000, "two words <b>");
    line(l, 1, 1000, "same time, later");
    mp_lrc_free(l);
    assert(!parse("[00:01.00]\n[00:02.00]\n"));          /* only pauses */
}

static void plain(void)
{
    mp_lrc *l = parse("\n\n[ti:x]\nfirst\n\n[Chorus]\nsecond [00:01] inside\n[99:99] not a time\n\n\n");
    assert(l && !l->timed && l->n == 5);
    line(l, 0, 0, "first");
    line(l, 1, 0, "");
    line(l, 2, 0, "[Chorus]");
    line(l, 3, 0, "second [00:01] inside");
    line(l, 4, 0, "[99:99] not a time");
    assert(mp_lrc_at(l, 5000) == -1);
    mp_lrc_free(l);
    /* stray bytes: Latin-1 accents are kept, the rest is replaced; overlong and surrogate forms are not let through */
    l = parse("perch\xE9 \x81 \xC0\xAF \xED\xA0\x80 \xC3\xA8");
    assert(l && l->n == 1);
    line(l, 0, 0, "perch\xC3\xA9 \xEF\xBF\xBD \xC3\x80\xC2\xAF \xC3\xAD\xC2\xA0\xEF\xBF\xBD \xC3\xA8");
    mp_lrc_free(l);
    l = parse("a\tb\x01" "c\x7F");
    line(l, 0, 0, "a b c");
    mp_lrc_free(l);
}

static void structured(void)
{
    mp_lrc *l = parse("<?xml version=\"1.0\"?>\n<MediaContainer size=\"1\"><Lyrics timed=\"1\" by=\"a > b\">\n"
                      "<Line startOffset=\"2000\"><Span text=\"b &amp; &#232; &#x27;c&#x27; &nope;\" startOffset=\"2000\"/></Line>\n"
                      "<Line><Span text='one ' startOffset='1000'/><Span text='line' startOffset='1500'/></Line>\n"
                      "<Line/>\n</Lyrics></MediaContainer>");
    assert(l && l->timed && l->n == 2);
    line(l, 0, 1000, "one line");
    line(l, 1, 2000, "b & \xC3\xA8 'c' &nope;");
    mp_lrc_free(l);
    l = parse("<Lyrics><Line><Span text=\"no\"/></Line><Line></Line><Line><Span text=\"times\"/></Line></Lyrics>");
    assert(l && !l->timed && l->n == 3);
    line(l, 2, 0, "times");
    mp_lrc_free(l);
    l = parse("{\"MediaContainer\":{\"size\":1,\"Lyrics\":[{\"timed\":true,\"Line\":[{\"startOffset\":500,\"Span\":"
              "[{\"text\":\"caff\\u00e8 \\ud83c\\udfb5 \\\"q\\\"\",\"startOffset\":500,\"endOffset\":900}]},"
              "{\"Span\":[{\"startOffset\":\"100\",\"text\":\"early\"}]}]}]}}");
    assert(l && l->timed && l->n == 2);
    line(l, 0, 100, "early");
    line(l, 1, 500, "caff\xC3\xA8 \xF0\x9F\x8E\xB5 \"q\"");
    mp_lrc_free(l);
    assert(!parse("{\"MediaContainer\":{\"size\":0}}"));
    assert(!parse("{\"Line\":[{\"Span\":[{\"text\":\"cut"));
    assert(!parse("<!DOCTYPE html><html><body>404</body></html>"));
    assert(!parse("<html>not lyrics</html>"));
}

static void hostile(void)
{
    static const char *const bits[] = { "[", "]", "00:", "12.5", "offset:", "\n", "\r", "<", ">", "/", "=", "\"", "'", "{", "}",
        ":", ",", "Line", "Span", "text", "startOffset", "&", "#x", ";", "\\", "u", "d800", "\xE2\x82", "\xF0", " ", "word",
        "99999999999999999999", "Lyrics", "<?xml" };
    static const char *const heads[] = { "", "{", "<?xml ", "<Line ", "[00:01]", "{\"Line\":[", "[offset:" };
    char *big = malloc(MP_LRC_MAX_BYTES + 1);
    mp_lrc *l;
    int i, round;
    size_t n;
    assert(!mp_lrc_parse(NULL, 0) && !mp_lrc_parse("", 0) && !parse("   \n \r\n") && !parse_n("a\0b", 3));
    /* too large */
    memset(big, 'a', MP_LRC_MAX_BYTES + 1);
    assert(!parse_n(big, MP_LRC_MAX_BYTES + 1));
    l = parse_n(big, MP_LRC_MAX_BYTES);                  /* one huge line is cut */
    assert(l && l->n == 1 && strlen(l->line[0].text) == MP_LRC_MAX_TEXT);
    mp_lrc_free(l);
    for (n = 0; n + 2 <= MP_LRC_MAX_BYTES; n += 2) memcpy(big + n, "x\n", 2);
    l = parse_n(big, n);
    assert(l && l->n == MP_LRC_MAX_LINES);
    mp_lrc_free(l);
    /* many times in front of the same long text: bounded */
    for (n = 0; n + 7 <= MP_LRC_MAX_BYTES / 2; n += 7) memcpy(big + n, "[00:01]", 7);
    memset(big + n, 'z', 1000);
    l = parse_n(big, n + 1000);
    check_valid(l);
    mp_lrc_free(l);
    /* cut in the middle of a character */
    big[0] = 'a';
    for (n = 1; n + 2 <= 1201; n += 2) memcpy(big + n, "\xC3\xA8", 2);
    l = parse_n(big, n);
    assert(l && strlen(l->line[0].text) == MP_LRC_MAX_TEXT - 1);
    mp_lrc_free(l);
    /* deeply nested JSON */
    for (n = 0; n < 100000; n++) big[n] = n & 1 ? '[' : '{';
    assert(!parse_n(big, n));
    memset(big, '[', 100000);
    big[0] = '{';
    assert(!parse_n(big, 100000));
    /* random soup */
    srand(7);
    for (round = 0; round < 20000; round++) {
        const char *h = heads[rand() % (int)(sizeof heads / sizeof *heads)];
        n = strlen(h);
        memcpy(big, h, n);
        for (i = rand() % 60; i > 0; i--) {
            const char *b = bits[rand() % (int)(sizeof bits / sizeof *bits)];
            memcpy(big + n, b, strlen(b));
            n += strlen(b);
        }
        if (n && rand() % 3 == 0) big[rand() % (int)n] = (char)(1 + rand() % 255);
        l = parse_n(big, n);
        check_valid(l);
        mp_lrc_free(l);
    }
    free(big);
}

int main(void)
{
    lrc();
    plain();
    structured();
    hostile();
    puts("ok    lyrics: LRC, plain text, XML and JSON lines, size limits, hostile input");
    return 0;
}
