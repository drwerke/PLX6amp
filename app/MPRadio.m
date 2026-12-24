// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
#import "MPRadio.h"
#import "MPBrowse.h"
#import "MPConnection.h"
#import "MPCore.h"
#import "MPDownloads.h"
#import "MPPlayback.h"
#include "mp_radio.h"

#define SIMILAR 4               // similar artists looked up in the library, once
#define SAMPLE 25               // tracks asked to one source
#define ENOUGH 30               // fewer candidates than this: also the decade and the whole library
#define OFFLINE_MAX 400         // downloaded tracks considered at once

#pragma mark - requests (network thread)

// the MediaContainer of one page; nil with *lost = no answer (other HTTP errors are an answer: nothing there)
static NSDictionary *MPRadioGet(MPServer *srv, NSString *path, long start, int size, BOOL *lost)
{
    NSString *headers = [MPHeaders(srv.token) stringByAppendingFormat:
                         @"X-Plex-Container-Start: %ld\r\nX-Plex-Container-Size: %d\r\n", start, size];
    int status = 0;
    id json = MPRequest(@"server (radio)", @"GET", [srv.base stringByAppendingString:path], headers, 0, &status, NULL);
    if (!status || status == 503) *lost = YES;       // 503: the server is starting. Another error only means one source less
    return MPGet(json, @"MediaContainer");
}

static NSDictionary *MPRadioMetadata(MPServer *srv, NSString *key, BOOL *lost)
{
    if (!MPSafeKey(key)) return nil;
    NSDictionary *mc = MPRadioGet(srv, [@"/library/metadata/" stringByAppendingString:key], 0, 1, lost);
    NSArray *m = MPArray(MPGet(mc, @"Metadata"));
    return [m count] ? [m objectAtIndex:0] : nil;
}

static NSArray *MPTagNames(NSDictionary *m, NSString *field)
{
    NSMutableArray *a = [NSMutableArray array];
    for (id e in MPArray(MPGet(m, field))) if ([MPStr(MPGet(e, @"tag")) length]) [a addObject:MPStr(MPGet(e, @"tag"))];
    return a;
}

// filters want the number of a tag, metadata give its name
static NSArray *MPTagIds(MPServer *srv, NSString *section, NSString *field, NSArray *names, BOOL *lost)
{
    NSMutableArray *ids = [NSMutableArray array];
    if (![names count]) return ids;
    NSDictionary *mc = MPRadioGet(srv, [NSString stringWithFormat:@"/library/sections/%@/%@?type=9", section, field], 0, 2000, lost);
    NSString *mark = [field stringByAppendingString:@"="];
    for (id e in MPArray(MPGet(mc, @"Directory"))) {
        NSString *key = MPStr(MPGet(e, @"key")), *title = MPStr(MPGet(e, @"title"));
        NSRange r = [key rangeOfString:mark];
        if (r.location != NSNotFound) key = [key substringFromIndex:NSMaxRange(r)];
        for (NSString *name in names)
            if ([name caseInsensitiveCompare:title] == NSOrderedSame && MPSafeKey(key)) { [ids addObject:key]; break; }
    }
    return ids;
}

// what the radio is close to; asked once. nil = no answer, try again later
static NSMutableDictionary *MPRadioProfile(MPServer *srv, NSString *section, NSDictionary *seed)
{
    NSMutableDictionary *p = [NSMutableDictionary dictionary];
    NSString *type = [seed objectForKey:@"type"], *k = [seed objectForKey:@"k"];
    if ([type isEqualToString:@"genre"]) {
        if (MPSafeKey(k)) [p setObject:[NSArray arrayWithObject:k] forKey:@"genre"];
        return p;
    }
    BOOL lost = NO;
    NSString *artist = nil, *album = nil;
    if ([type isEqualToString:@"artist"]) artist = k;
    else if ([type isEqualToString:@"album"]) album = k;
    else {
        artist = [seed objectForKey:@"gk"];
        album = [seed objectForKey:@"pk"];
        if (!MPSafeKey(artist) || !MPSafeKey(album)) {          // a track saved by an earlier version
            NSDictionary *m = MPRadioMetadata(srv, k, &lost);
            artist = MPStr(MPGet(m, @"grandparentRatingKey"));
            album = MPStr(MPGet(m, @"parentRatingKey"));
        }
    }
    NSDictionary *al = MPRadioMetadata(srv, album, &lost);
    if (!MPSafeKey(artist)) artist = MPStr(MPGet(al, @"parentRatingKey"));
    NSDictionary *ar = MPRadioMetadata(srv, artist, &lost);
    if (MPSafeKey(artist)) [p setObject:artist forKey:@"artist"];
    int year = [MPStr(MPGet(al, @"year")) intValue];
    if (year > 0) [p setObject:[NSNumber numberWithInt:year] forKey:@"year"];
    for (NSString *field in [NSArray arrayWithObjects:@"Genre", @"Style", @"Mood", nil]) {
        NSMutableArray *names = [NSMutableArray arrayWithArray:MPTagNames(al, field)];
        [names addObjectsFromArray:MPTagNames(ar, field)];
        NSString *name = [field lowercaseString];
        [p setObject:MPTagIds(srv, section, name, names, &lost) forKey:name];
    }
    NSMutableArray *similar = [NSMutableArray array];
    for (NSString *name in MPTagNames(ar, @"Similar")) {
        if ([similar count] >= SIMILAR || lost) break;
        NSDictionary *mc = MPRadioGet(srv, [NSString stringWithFormat:@"/library/sections/%@/all?type=8&title=%@", section,
                                            MPEscape(name)], 0, 5, &lost);
        for (id m in MPArray(MPGet(mc, @"Metadata")))
            if ([name caseInsensitiveCompare:MPStr(MPGet(m, @"title"))] == NSOrderedSame &&
                MPSafeKey(MPStr(MPGet(m, @"ratingKey")))) { [similar addObject:MPStr(MPGet(m, @"ratingKey"))]; break; }
    }
    [p setObject:similar forKey:@"similar"];
    return lost ? nil : p;
}

static id MPAnyOf(NSArray *a) { return [a count] ? [a objectAtIndex:arc4random_uniform((uint32_t)[a count])] : nil; }

// adds one page of a source to the candidates (key -> {t, from, year, plays, heard}), at a random place of its list
static void MPRadioSample(MPServer *srv, NSString *path, int size, unsigned from, NSMutableDictionary *totals,
                          NSMutableDictionary *cands, BOOL *lost)
{
    long total = [[totals objectForKey:path] longValue];
    long start = total > size ? (long)arc4random_uniform((uint32_t)(total - size + 1)) : 0;
    NSDictionary *mc = MPRadioGet(srv, path, start, size, lost);
    NSArray *all = MPArray(MPGet(mc, @"Metadata"));
    total = [MPStr(MPGet(mc, @"totalSize")) intValue];
    if (total > 0) [totals setObject:[NSNumber numberWithLong:total] forKey:path];
    // a server that ignores pagination sends everything: keep a part
    NSUInteger n = [all count], first = n > (NSUInteger)size * 2 ? arc4random_uniform((uint32_t)(n - size)) : 0;
    for (NSUInteger i = first; i < n && i < first + size * 2; i++) {
        id m = [all objectAtIndex:i];
        NSDictionary *t = MPItemFromMetadata(m);
        if (![[t objectForKey:@"type"] isEqualToString:@"track"]) continue;
        NSMutableDictionary *c = [cands objectForKey:[t objectForKey:@"k"]];
        if (c) {
            from |= [[c objectForKey:@"from"] unsignedIntValue];
            [c setObject:[NSNumber numberWithUnsignedInt:from] forKey:@"from"];
            continue;
        }
        int year = [MPStr(MPGet(m, @"parentYear")) intValue] ?: [MPStr(MPGet(m, @"year")) intValue];
        [cands setObject:[NSMutableDictionary dictionaryWithObjectsAndKeys:t, @"t",
            [NSNumber numberWithUnsignedInt:from], @"from", [NSNumber numberWithInt:year], @"year",
            [NSNumber numberWithInt:[MPStr(MPGet(m, @"viewCount")) intValue]], @"plays",
            [NSNumber numberWithLongLong:[MPStr(MPGet(m, @"lastViewedAt")) longLongValue]], @"heard", nil]
                  forKey:[t objectForKey:@"k"]];
    }
}

// the candidates for one block. first = the radio starts from a list (album, artist, genre): its own tracks as well
static void MPRadioCandidates(MPServer *srv, NSString *section, NSDictionary *seed, NSDictionary *profile, BOOL first,
                              BOOL wide, NSMutableDictionary *totals, NSMutableDictionary *cands, BOOL *lost)
{
    NSString *all = [NSString stringWithFormat:@"/library/sections/%@/all?type=10", section];
    NSString *type = [seed objectForKey:@"type"], *k = [seed objectForKey:@"k"];
    NSString *artist = [profile objectForKey:@"artist"];
    NSArray *similar = [profile objectForKey:@"similar"], *genre = [profile objectForKey:@"genre"];
    NSArray *style = [profile objectForKey:@"style"], *mood = [profile objectForKey:@"mood"];
    int year = [[profile objectForKey:@"year"] intValue];
    NSString *(^random)(NSString *) = ^(NSString *filter) {
        return [NSString stringWithFormat:@"%@%@&sort=random", all, filter];
    };
    NSString *(^leaves)(NSString *) = ^(NSString *key) {
        return [NSString stringWithFormat:@"/library/metadata/%@/allLeaves", key];
    };
    if (first && [type isEqualToString:@"album"] && MPSafeKey(k))
        MPRadioSample(srv, [NSString stringWithFormat:@"/library/metadata/%@/children", k], SAMPLE,
                      MP_RADIO_FIRST | MP_RADIO_SEED, totals, cands, lost);
    if (artist) MPRadioSample(srv, leaves(artist), SAMPLE - 5,
                              MP_RADIO_SEED | (first && [type isEqualToString:@"artist"] ? MP_RADIO_FIRST : 0),
                              totals, cands, lost);
    NSString *one = MPAnyOf(similar), *two = MPAnyOf(similar);
    if (one && !*lost) MPRadioSample(srv, leaves(one), SAMPLE - 10, MP_RADIO_SIMILAR, totals, cands, lost);
    if (two && ![two isEqualToString:one] && !*lost)
        MPRadioSample(srv, leaves(two), SAMPLE - 10, MP_RADIO_SIMILAR, totals, cands, lost);
    // one of style and mood at a time: one request less
    BOOL byStyle = [style count] && (![mood count] || arc4random_uniform(3));
    NSString *tag = MPAnyOf(byStyle ? style : mood);
    if (tag && !*lost)
        MPRadioSample(srv, random([NSString stringWithFormat:@"&album.%@=%@", byStyle ? @"style" : @"mood", tag]), SAMPLE,
                      byStyle ? MP_RADIO_STYLE : MP_RADIO_MOOD, totals, cands, lost);
    NSString *g = MPAnyOf(genre);
    if (g && !*lost)
        MPRadioSample(srv, random([@"&album.genre=" stringByAppendingString:g]), SAMPLE,
                      MP_RADIO_GENRE | (first && [type isEqualToString:@"genre"] ? MP_RADIO_FIRST : 0), totals, cands, lost);
    // poor metadata, or not much left: the same years, then anything
    if (year && !*lost && (wide || [cands count] < ENOUGH))
        MPRadioSample(srv, random([NSString stringWithFormat:@"&album.decade=%d", year / 10 * 10]), SAMPLE,
                      MP_RADIO_DECADE, totals, cands, lost);
    if (!*lost && (wide || [cands count] < ENOUGH))
        MPRadioSample(srv, random(@""), SAMPLE, MP_RADIO_LIBRARY, totals, cands, lost);
}

#pragma mark - downloaded tracks (main thread)

static NSMutableDictionary *MPRadioDownloaded(NSDictionary *seed)
{
    MPDownloads *d = [MPDownloads shared];
    NSArray *tracks = [d playable:[d allTracks]];
    NSString *type = [seed objectForKey:@"type"];
    NSString *artist = [type isEqualToString:@"artist"] ? [seed objectForKey:@"t"] : [seed objectForKey:@"a"];
    NSString *album = [type isEqualToString:@"album"] ? [seed objectForKey:@"t"] : nil;
    NSMutableDictionary *cands = [NSMutableDictionary dictionary];
    NSUInteger n = [tracks count], skip = n > OFFLINE_MAX ? arc4random_uniform((uint32_t)n) : 0;
    for (NSUInteger i = 0; i < n && i < OFFLINE_MAX; i++) {
        NSDictionary *t = [tracks objectAtIndex:(i + skip) % n];
        unsigned from = MP_RADIO_LIBRARY;
        if ([artist length] && [artist caseInsensitiveCompare:[t objectForKey:@"a"] ?: @""] == NSOrderedSame) {
            from = MP_RADIO_SEED;
            if ([type isEqualToString:@"artist"] || [album isEqualToString:[t objectForKey:@"al"]]) from |= MP_RADIO_FIRST;
        }
        [cands setObject:[NSDictionary dictionaryWithObjectsAndKeys:t, @"t", [NSNumber numberWithUnsignedInt:from], @"from", nil]
                  forKey:[t objectForKey:@"k"]];
    }
    return cands;
}

#pragma mark - the radio

static uint64_t MPHashOf(NSString *s) { return mp_radio_hash([s UTF8String]); }

static uint64_t MPAlbumHash(NSDictionary *t)
{
    return MPHashOf([[t objectForKey:@"pk"] length] ? [t objectForKey:@"pk"] : [t objectForKey:@"al"]);
}

@implementation MPRadio {
    NSDictionary *_seed, *_profile;         // profile: nil until the server has answered
    NSMutableDictionary *_totals;           // source -> how many tracks it has
    mp_radio _state;
    BOOL _wide;                             // the close sources are running out
}

- (id)initWithSeed:(NSDictionary *)item
{
    if ((self = [super init])) {
        NSMutableDictionary *seed = [NSMutableDictionary dictionary];
        for (NSString *k in [NSArray arrayWithObjects:@"type", @"k", @"t", @"a", @"al", @"gk", @"pk", @"sid", nil])
            if ([item objectForKey:k]) [seed setObject:[item objectForKey:k] forKey:k];
        _seed = seed;
        _totals = [NSMutableDictionary dictionary];
        mp_radio_init(&_state, ((uint64_t)arc4random() << 32) | arc4random(), 0);
    }
    return self;
}

- (id)initWithState:(NSDictionary *)state
{
    NSDictionary *seed = MPGet(state, @"seed");
    NSData *data = MPGet(state, @"recent");
    if (![seed isKindOfClass:[NSDictionary class]] || ![data isKindOfClass:[NSData class]] || [data length] != sizeof _state)
        return nil;
    if ((self = [self initWithSeed:seed])) {
        [data getBytes:&_state length:sizeof _state];
        if (!mp_radio_valid(&_state)) return nil;
        if ([MPGet(state, @"profile") isKindOfClass:[NSDictionary class]]) _profile = MPGet(state, @"profile");
        _wide = [MPGet(state, @"wide") boolValue];
    }
    return self;
}

- (NSDictionary *)state
{
    NSMutableDictionary *d = [NSMutableDictionary dictionaryWithObjectsAndKeys:_seed, @"seed",
        [NSData dataWithBytes:&_state length:sizeof _state], @"recent", [NSNumber numberWithBool:_wide], @"wide", nil];
    if (_profile) [d setObject:_profile forKey:@"profile"];
    return d;
}

// from the candidates to the tracks of one block
- (NSArray *)choose:(int)want from:(NSDictionary *)cands after:(NSArray *)queue
{
    for (NSDictionary *t in queue)
        mp_radio_note(&_state, MPHashOf([t objectForKey:@"k"]), MPHashOf([t objectForKey:@"a"]), MPAlbumHash(t));
    int n = (int)[cands count];
    if (!n || want <= 0) return [NSArray array];
    NSArray *keys = [[cands allKeys] sortedArrayUsingSelector:@selector(compare:)];
    mp_radio_cand *c = calloc(n, sizeof *c);
    int *out = malloc(want * sizeof *out);
    NSString *sid = [MPDownloads serverId];
    for (int i = 0; i < n; i++) {
        NSDictionary *d = [cands objectForKey:[keys objectAtIndex:i]], *t = [d objectForKey:@"t"];
        NSString *other = [t objectForKey:@"sid"];
        c[i].track = MPHashOf([t objectForKey:@"k"]);
        c[i].artist = MPHashOf([t objectForKey:@"a"]);
        c[i].album = MPAlbumHash(t);
        c[i].from = [[d objectForKey:@"from"] unsignedIntValue];
        c[i].year = [[d objectForKey:@"year"] intValue];
        c[i].plays = [[d objectForKey:@"plays"] intValue];
        c[i].heard = [[d objectForKey:@"heard"] longLongValue];
        if (!other || [other isEqualToString:sid]) c[i].rating = [[t objectForKey:@"rate"] floatValue];
    }
    long long now = (long long)[[NSDate date] timeIntervalSince1970];
    uint64_t previous = MPHashOf([[queue lastObject] objectForKey:@"a"]);
    int got = 0;
    if (![queue count]) got = mp_radio_pick(&_state, c, n, 0, now, MP_RADIO_FIRST, 1, out, 1);
    if (got) previous = c[out[0]].artist;
    got += mp_radio_pick(&_state, c, n, previous, now, 0, 0, out + got, want - got);
    if (got < want) {
        // before hearing something again, look further next time
        if (_wide || !got)
            got += mp_radio_pick(&_state, c, n, got ? c[out[got - 1]].artist : previous, now, 0, 1, out + got, want - got);
        _wide = YES;
    }
    NSMutableArray *tracks = [NSMutableArray array];
    for (int i = 0; i < got; i++) [tracks addObject:[[cands objectForKey:[keys objectAtIndex:out[i]]] objectForKey:@"t"]];
    free(c);
    free(out);
    MPDiag(@"radio: %d tracks chosen among %d", got, n);
    return tracks;
}

- (void)next:(int)want after:(NSArray *)queue downloads:(BOOL)downloads done:(void (^)(NSArray *tracks, BOOL answered))done
{
    MPServer *srv = [MPConnection shared].server;
    NSString *section = [MPConnection shared].section;
    void (^offline)(void) = ^{
        NSDictionary *cands = downloads ? MPRadioDownloaded(_seed) : nil;
        done([self choose:want from:cands after:queue], [cands count] > 0);
    };
    if (!srv || !section || ![[MPDownloads shared] networkReachable]) { offline(); return; }
    NSString *sid = [_seed objectForKey:@"sid"];
    // the keys of a track downloaded from another server mean nothing to this one
    NSDictionary *seed = sid && ![sid isEqualToString:[MPDownloads serverId]] ? [NSDictionary dictionary] : _seed;
    NSDictionary *known = _profile;
    NSMutableDictionary *totals = [_totals mutableCopy];
    BOOL first = ![queue count], wide = _wide;
    MPRunNet(^{
        NSDictionary *profile = known ?: MPRadioProfile(srv, section, seed);
        NSMutableDictionary *cands = [NSMutableDictionary dictionary];
        BOOL lost = !profile;
        if (profile) MPRadioCandidates(srv, section, seed, profile, first, wide, totals, cands, &lost);
        MPMain(^{
            if (lost && ![cands count]) {
                [[MPConnection shared] reconnect];
                offline();
                return;
            }
            if (!_profile) {
                _profile = profile;
                _state.year = [[profile objectForKey:@"year"] intValue];
            }
            _totals = totals;
            done([self choose:want from:cands after:queue], YES);
        });
    });
}
@end

#pragma mark - for the screens

void MPRadioStart(NSDictionary *item)
{
    if (!item) return;
    [[MPPlayback shared] startRadio:item done:^(NSString *error) {
        if (error) [[[UIAlertView alloc] initWithTitle:error message:nil delegate:nil cancelButtonTitle:L(@"ok")
                                     otherButtonTitles:nil] show];
        else [[NSNotificationCenter defaultCenter] postNotificationName:MPShowNowPlayingNotification object:nil];
    }];
}

void MPRadioStop(void) { [[MPPlayback shared] stopRadio]; }
BOOL MPRadioActive(void) { return [MPPlayback shared].radio; }
BOOL MPRadioContinues(void) { return [[NSUserDefaults standardUserDefaults] boolForKey:@"radioContinue"]; }

void MPSetRadioContinues(BOOL on)
{
    [[NSUserDefaults standardUserDefaults] setBool:on forKey:@"radioContinue"];
    [[NSUserDefaults standardUserDefaults] synchronize];
}
