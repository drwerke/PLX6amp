// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
#import "MPPlayback.h"
#import "MPEqualizer.h"
#import "MPBrowse.h"
#import "MPConnection.h"
#import "MPDownloads.h"
#import "MPImages.h"
#import "MPLevelling.h"
#import "MPRadio.h"
#import "MPSleep.h"
#import <AVFoundation/AVFoundation.h>
#import <MediaPlayer/MediaPlayer.h>
#include <malloc/malloc.h>
#include "mp_flac.h"
#include "mp_fmt.h"
#include "mp_ios.h"
#include "mp_net.h"
#include "mp_prep.h"
#include "mp_queue.h"
#include "mp_shuffle.h"

NSString *const MPPlaybackChanged = @"MPPlaybackChanged";
NSString *const MPQueueChanged = @"MPQueueChanged";

static int MPResolveC(void *ctx, int item, long long startMs, int attempt, mp_track *out, int *cancel);
static int MPNextC(void *ctx, int item);
static int MPInAlbumC(void *ctx, int item);
static int MPKeepPreparing(void *player);

NSString *const MPPrepareNextKey = @"prepareNext";
NSString *const MPCompressedAACKey = @"compressedAAC";

// how a track was actually opened (mp_track.mode): the kind, and the kbps asked for when the server converts
enum { MP_MODE_ORIGINAL = 1, MP_MODE_LOCAL, MP_MODE_MP3, MP_MODE_AAC, MP_MODE_LOCAL_MP3, MP_MODE_LOCAL_AAC };
#define MP_MODE(kind, kbps) ((kind) << 16 | (kbps))

#define SLOW_AFTER 5            // seconds without sound before saying that the server is slow
#define PREP_FULL 20000         // ms buffered before preparing the next track (the buffer holds about 23 s)...
#define PREP_KEEP 15000         // ...and below which the preparation is abandoned
#define PREP_PAUSE 60           // seconds of pause after which the prepared bytes are freed

static int MPQualityFor(MPServer *s)     // 0 = original, otherwise kbps of the conversion
{
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    return (int)[d integerForKey:s.atHome ? @"qualityHome" : @"qualityAway"];
}

// Format of a track: direct if the decoder can handle it and the chosen quality allows it.
const mp_codec *MPDirectCodec(NSDictionary *t, int kbps)
{
    NSString *codec = [t objectForKey:@"codec"], *cont = [t objectForKey:@"cont"];
    int br = [[t objectForKey:@"br"] intValue];
    if (![[t objectForKey:@"part"] hasPrefix:@"/"]) return NULL;
    if ([codec isEqualToString:@"flac"]) return !kbps && [cont isEqualToString:@"flac"] ? &mp_codec_flac : NULL;
    if (kbps && (br <= 0 || br > kbps)) return NULL;
    if ([codec isEqualToString:@"mp3"]) return &mp_codec_mp3;
    if ([codec isEqualToString:@"aac"])
        return [cont isEqualToString:@"aac"] ? &mp_codec_aac :
               [cont isEqualToString:@"mp4"] || [cont isEqualToString:@"m4a"] ? &mp_codec_m4a : NULL;
    return NULL;
}

// loudness as sent by the server with the metadata: gain, peak, album gain, album peak. Fills what rg lacks.
void MPServerGains(NSDictionary *t, mp_rg *rg)
{
    mp_rg sent;
    memset(&sent, 0, sizeof sent);
    NSArray *values = [t objectForKey:@"rg"];
    for (NSUInteger i = 0; i < [values count] && i < 4; i++) {
        const char *v = [MPStr([values objectAtIndex:i]) UTF8String] ?: "";
        mp_rg_value(&sent, 1u << i, v, strlen(v));
    }
    mp_rg_merge(rg, &sent);
}

// the original file of a track, when its tags can be read on their own (kind: MP_TAGS_*)
NSString *MPOriginalTagsURL(NSDictionary *t, MPServer *srv, int *kind)
{
    NSString *codec = [t objectForKey:@"codec"], *cont = [t objectForKey:@"cont"], *part = [t objectForKey:@"part"];
    *kind = [codec isEqualToString:@"flac"] && [cont isEqualToString:@"flac"] ? MP_TAGS_FLAC
        : [codec isEqualToString:@"mp3"] ? MP_TAGS_MP3 : 0;
    if (!*kind || ![part hasPrefix:@"/"]) { *kind = 0; return nil; }
    return [srv.base stringByAppendingString:part];
}

// the fields of the decision that say what will be sent: the audio stream first, then the part, then the media
static void MPDecided(NSDictionary *mc, mp_decision *d)
{
    NSArray *meta = MPArray(MPGet(mc, @"Metadata"));
    NSArray *media = MPArray(MPGet([meta count] ? [meta objectAtIndex:0] : nil, @"Media"));
    id m = [media count] ? [media objectAtIndex:0] : nil;
    for (id x in media) if ([MPStr(MPGet(x, @"selected")) boolValue]) { m = x; break; }
    NSArray *parts = MPArray(MPGet(m, @"Part"));
    id p = [parts count] ? [parts objectAtIndex:0] : nil;
    NSString *codec = @"";
    for (id s in MPArray(MPGet(p, @"Stream")))
        if ([MPStr(MPGet(s, @"streamType")) intValue] == 2) { codec = MPStr(MPGet(s, @"codec")); break; }
    if (![codec length]) codec = MPStr(MPGet(m, @"audioCodec"));
    NSString *container = MPStr(MPGet(p, @"container"));
    if (![container length]) container = MPStr(MPGet(m, @"container"));
    mp_fmt_name(d->container, sizeof d->container, [container UTF8String]);
    mp_fmt_name(d->codec, sizeof d->codec, [codec UTF8String]);
}

typedef int (^MPDecideBlock)(int aac, mp_decision *d);
static int MPDecideC(void *ctx, int aac, mp_decision *d) { return ((__bridge MPDecideBlock)ctx)(aac, d); }

int MPResolveTrack(NSDictionary *t, MPServer *srv, int kbps, int attempt, long long startMs, NSString *session,
                   NSString *aacServer, mp_track *out, int *cancel)
{
    NSString *key = [t objectForKey:@"k"], *url, *headers = MPHeaders(srv.token);
    const mp_codec *direct = attempt ? NULL : MPDirectCodec(t, kbps);
    out->duration_ms = [[t objectForKey:@"dur"] longLongValue];
    if (direct && startMs > 0 && !direct->seek) direct = NULL;    // seeking is done by asking the server
    MPServerGains(t, &out->rg);
    // a converted FLAC loses its tags: the engine reads them from the start of the original
    int tags = 0;
    NSString *original = direct ? nil : MPOriginalTagsURL(t, srv, &tags);
    if (tags == MP_TAGS_FLAC && MPLevellingConfig().mode != MP_GAIN_OFF &&
        [original lengthOfBytesUsingEncoding:NSUTF8StringEncoding] < sizeof out->tags_url)
        strlcpy(out->tags_url, [original UTF8String], sizeof out->tags_url);
    if (direct) {
        out->mode = MP_MODE(MP_MODE_ORIGINAL, 0);
        url = [srv.base stringByAppendingString:[t objectForKey:@"part"]];
        out->codec = direct;
        out->fallback = 1;
    } else {
        if (!kbps) kbps = 320;
        out->at_offset = 1;
        // the usual headers say Platform=iOS: transcoding needs Generic
        headers = [headers stringByReplacingOccurrencesOfString:@"X-Plex-Platform: iOS" withString:@"X-Plex-Platform: Generic"];
        __block NSString *query = nil;
        __block int asked = 0;
        MPDecideBlock decide = ^int(int aac, mp_decision *d) {
            // Query of /music/:/transcode/universal/{decision,start}, in the order in which the API specification lists
            // them. The profile directives follow the "Profile Augmentations" grammar; the server needs Platform=Generic.
            // For AAC: replace=true, or a target the profile already has for music over http would win; two channels.
            NSString *profile = aac
                ? @"add-transcode-target(type=musicProfile&context=streaming&protocol=http&container=adts&audioCodec=aac&replace=true)"
                   "+add-limitation(scope=musicCodec&scopeName=aac&type=upperBound&name=audio.channels&value=2)"
                : @"add-transcode-target(type=musicProfile&context=streaming&protocol=http&container=mp3&audioCodec=mp3)";
            NSArray *params = [NSArray arrayWithObjects:
                @"directPlay", @"0",
                @"directStream", @"0",
                @"hasMDE", @"1",
                @"mediaIndex", @"0",
                @"musicBitrate", [NSString stringWithFormat:@"%d", kbps],
                @"partIndex", @"0",
                @"path", [@"/library/metadata/" stringByAppendingString:key],
                @"protocol", @"http",
                @"X-Plex-Client-Identifier", MPClientId(),
                @"X-Plex-Client-Profile-Extra", profile,
                @"X-Plex-Platform", @"Generic",
                @"X-Plex-Product", MPAppName(),
                @"X-Plex-Session-Identifier", session,
                @"session", [[NSUUID UUID] UUIDString], nil];
            NSMutableArray *pairs = [NSMutableArray array];
            for (NSUInteger i = 0; i + 1 < [params count]; i += 2)
                [pairs addObject:[NSString stringWithFormat:@"%@=%@", [params objectAtIndex:i], MPEscape([params objectAtIndex:i + 1])]];
            query = [pairs componentsJoinedByString:@"&"];
            if (startMs >= 1000) query = [query stringByAppendingFormat:@"&offset=%lld", startMs / 1000];
            asked = aac;
            int status = 0;
            id json = MPRequestCancel(@"server (decision)", @"GET",
                [NSString stringWithFormat:@"%@/music/:/transcode/universal/decision?%@", srv.base, query], headers, cancel, &status);
            NSDictionary *mc = MPGet(json, @"MediaContainer");
            d->status = status;
            if (!mc) {
                if (aac) MPDiag(@"decision (AAC asked): no answer, HTTP %d", status);
                return 0;
            }
            d->general = [MPStr(MPGet(mc, @"generalDecisionCode")) intValue];
            d->transcode = [MPStr(MPGet(mc, @"transcodeDecisionCode")) intValue];
            MPDecided(mc, d);
            if (aac) MPDiag(@"decision (AAC asked): general %d, transcode %d, container %s, codec %s", d->general,
                            d->transcode, d->container, d->codec);
            else if (d->general >= 2000 || d->transcode >= 2000)
                MPDiag(@"decision refused: general %d, transcode %d", d->general, d->transcode);
            return 1;
        };
        const char *server = [aacServer UTF8String] ?: "";
        BOOL want = aacServer && !out->no_trial;
        if (out->no_trial) MPDiag(@"AAC did not play (HTTP %d, 200 = no audio): asking MP3", out->trial_status);
        else if (want && mp_fmt_refused(server)) MPDiag(@"AAC refused earlier by this server: asking MP3");
        int aac = 0, r = mp_fmt_negotiate(server, want, MPDecideC, (__bridge void *)decide, &aac);
        if (r != 1) return r;
        out->mode = MP_MODE(aac ? MP_MODE_AAC : MP_MODE_MP3, kbps);
        out->codec = aac ? &mp_codec_aac_conv : &mp_codec_mp3;
        if (asked) {                // if the stream fails the engine asks again, for MP3
            out->fallback = 1;
            strlcpy(out->trial, server, sizeof out->trial);
        }
        url = [NSString stringWithFormat:@"%@/music/:/transcode/universal/start.%@?%@", srv.base, aac ? @"aac" : @"mp3", query];
    }
    if ([url lengthOfBytesUsingEncoding:NSUTF8StringEncoding] >= sizeof out->url ||
        [headers lengthOfBytesUsingEncoding:NSUTF8StringEncoding] >= sizeof out->headers) return -1;
    strlcpy(out->url, [url UTF8String], sizeof out->url);
    strlcpy(out->headers, [headers UTF8String], sizeof out->headers);
    MPDiag(@"opening track: %@ (original %@), from %lld s",
           direct ? @"direct" : [NSString stringWithFormat:@"%@ %d", out->codec == &mp_codec_mp3 ? @"MP3" : @"AAC", kbps],
           [t objectForKey:@"codec"], startMs / 1000);
    return 1;
}

static AVAudioSessionPortDescription *MPOutputPort(AVAudioSessionRouteDescription *route)
{
    return [route.outputs count] ? [route.outputs objectAtIndex:0] : nil;
}

static BOOL MPBuiltIn(NSString *port)      // the device's own speaker or earpiece
{
    return [port isEqualToString:AVAudioSessionPortBuiltInSpeaker] || [port isEqualToString:AVAudioSessionPortBuiltInReceiver];
}

#define HISTORY 50      // past tracks kept in the queue while it is being refilled
#define RADIO_LOW 4     // the radio adds tracks below this many ahead...
#define RADIO_FULL 14   // ...up to this many

// element `index` of a server list: one request for one track. Call from a network thread.
// NO = no answer; *track can stay nil (index past the end, invalid element)
static BOOL MPFetchOne(NSString *url, NSString *headers, uint32_t index, NSDictionary **track, long *total)
{
    NSString *h = [headers stringByAppendingFormat:@"X-Plex-Container-Start: %u\r\nX-Plex-Container-Size: 1\r\n", index];
    int status = 0;
    id json = MPRequest(@"server (shuffle)", @"GET", url, h, 0, &status, NULL);
    NSDictionary *mc = MPGet(json, @"MediaContainer");
    *track = nil;
    if (!mc) return NO;
    NSArray *m = MPArray(MPGet(mc, @"Metadata"));
    long n = [MPStr(MPGet(mc, @"totalSize")) intValue];
    if (n <= 0) n = [m count];
    if (total) *total = n;
    // a server that ignores pagination sends everything: pick the right element
    id one = [m count] > 1 ? (index < [m count] ? [m objectAtIndex:index] : nil) : [m lastObject];
    NSDictionary *d = one ? MPItemFromMetadata(one) : nil;
    if ([[d objectForKey:@"type"] isEqualToString:@"track"]) *track = d;
    return YES;
}

@implementation MPPlayback {
    mp_player *_player;
    mp_queue *_q;
    NSLock *_lock;                  // protects _q, _tracks and _server: never hold it while calling mp_player_*
    NSMutableDictionary *_tracks;
    MPServer *_server;
    NSString *_session, *_base;
    NSString *_sid;                 // server identifier for the downloads, under _lock
    NSTimer *_timer;
    long long _pos, _lastPos;
    long long _cpuMark, _audioMark;    // engine counters at the previous diagnostics report
    int _ticks, _retries;
    uint32_t _loggedErrors, _loggedUnder;
    BOOL _loaded, _interrupted, _wantResume;
    BOOL _connecting;               // lastError says that the search for the server is still going on
    UIImage *_art;
    NSString *_artThumb;
    UIBackgroundTaskIdentifier _task;
    mp_shuffle _sh;                 // refilling of the queue from a server list (main thread only)
    NSString *_src, *_srcMachine;   // path of the list (nil = ordinary queue) and server it belongs to
    BOOL _endless, _filling, _starved;
    int _srcGen;
    CFAbsoluteTime _retryAt;
    MPRadio *_radio;                // tracks are added by the radio; never together with _src
    mp_prep *_prep;                 // beginning of the next track; made with the engine
    CFAbsoluteTime _loadAt, _pausedAt;
    BOOL _soundLogged, _waitLogged;
    BOOL _publishedSound;           // what the lock screen was last told: the clock runs
    uint32_t _loggedLate, _loggedSeeks;
}

+ (MPPlayback *)shared
{
    static MPPlayback *s;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [MPPlayback new]; });
    return s;
}

- (id)init
{
    if ((self = [super init])) {
        _lock = [NSLock new];
        _q = mp_queue_new(arc4random());
        _tracks = [NSMutableDictionary dictionary];
        _session = [[NSUUID UUID] UUIDString];
        _currentItem = -1;
        _task = UIBackgroundTaskInvalid;
        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        [nc addObserver:self selector:@selector(interrupted:) name:AVAudioSessionInterruptionNotification object:nil];
        [nc addObserver:self selector:@selector(routeChanged:) name:AVAudioSessionRouteChangeNotification object:nil];
        [nc addObserver:self selector:@selector(connectionChanged) name:MPConnectionChanged object:nil];
        _sid = [MPDownloads serverId];
        [nc addObserver:self selector:@selector(applyGain) name:MPLevellingChanged object:nil];
        [nc addObserver:self selector:@selector(applyEffects) name:MPEffectsChanged object:nil];
        [self restore];
    }
    return self;
}

#pragma mark - decoding thread

- (int)resolveItem:(int)item start:(long long)startMs attempt:(int)attempt into:(mp_track *)out cancel:(int *)cancel
{
    [_lock lock];
    NSDictionary *t = [_tracks objectForKey:[NSNumber numberWithInt:item]];
    MPServer *srv = _server;
    NSString *sid = _sid;
    [_lock unlock];
    if (!t) return -1;
    // a downloaded file is used whenever there is one, with or without a server
    if (!attempt && [[MPDownloads shared] resolveLocal:t start:startMs into:out canFallBack:srv != nil]) {
        int kbps = [[MPDownloads shared] convertedKbps:t];
        out->mode = MP_MODE(!kbps ? MP_MODE_LOCAL : out->codec == &mp_codec_aac ? MP_MODE_LOCAL_AAC : MP_MODE_LOCAL_MP3, kbps);
        return 1;
    }
    [[MPDownloads shared] hold:YES];     // the stream and its tags come before any download
    // without one, a downloaded track whose file is gone is passed over; another track waits for the server
    if (!srv) return [t objectForKey:@"sid"] ? -1 : -2;
    if ([t objectForKey:@"sid"] && ![[t objectForKey:@"sid"] isEqualToString:sid]) return -1;    // another server's
    NSString *aac = [[NSUserDefaults standardUserDefaults] boolForKey:MPCompressedAACKey] ? sid ?: srv.base : nil;
    return MPResolveTrack(t, srv, MPQualityFor(srv), attempt, startMs, _session, aac, out, cancel);
}

- (int)nextItemAfter:(int)item
{
    [_lock lock];
    int n = mp_queue_next(_q, item, 0);
    [_lock unlock];
    return n;
}

static int MPResolveC(void *ctx, int item, long long startMs, int attempt, mp_track *out, int *cancel)
{
    @autoreleasepool { return [(__bridge MPPlayback *)ctx resolveItem:item start:startMs attempt:attempt into:out cancel:cancel]; }
}

static int MPNextC(void *ctx, int item)
{
    @autoreleasepool { return [(__bridge MPPlayback *)ctx nextItemAfter:item]; }
}

#pragma mark - volume levelling and sleep timer

// is the item heard as part of its album, in order? (main and decoding thread)
- (BOOL)inAlbum:(int)item
{
    NSString *album[3] = { nil, nil, nil };
    int index[3] = { 0, 0, 0 };
    [_lock lock];
    int pos = mp_queue_pos(_q, item), shuffle = mp_queue_shuffle(_q);
    for (int i = 0; i < 3 && pos >= 0; i++) {                  // previous, this one, next
        NSDictionary *t = [_tracks objectForKey:[NSNumber numberWithInt:mp_queue_at(_q, pos + i - 1)]];
        album[i] = [[t objectForKey:@"pk"] length] ? [t objectForKey:@"pk"] : [t objectForKey:@"al"];
        index[i] = [[t objectForKey:@"idx"] intValue];
    }
    [_lock unlock];
    return mp_gain_in_album(shuffle, [album[1] UTF8String], index[1], [album[0] UTF8String], index[0],
                            [album[2] UTF8String], index[2]) != 0;
}

static int MPInAlbumC(void *ctx, int item)
{
    @autoreleasepool { return [(__bridge MPPlayback *)ctx inAlbum:item]; }
}

- (void)applyGain
{
    if (!_player) return;
    mp_gain_cfg c = MPLevellingConfig();
    mp_player_set_gain(_player, &c, MPInAlbumC);
}

- (void)fadeOut:(int)ms { if (_player) mp_player_fade(_player, ms); }
- (void)stopAfterTrack:(BOOL)on { if (_player) mp_player_stop_after_track(_player, on); }

#pragma mark - equaliser and crossfade

// crossfade, except between consecutive tracks of an album heard in order, which stay gapless (any thread)
- (BOOL)mayFade:(int)from to:(int)to
{
    [_lock lock];
    int shuffle = mp_queue_shuffle(_q);
    NSDictionary *a = [_tracks objectForKey:[NSNumber numberWithInt:from]];
    NSDictionary *b = [_tracks objectForKey:[NSNumber numberWithInt:to]];
    [_lock unlock];
    NSString *albumA = [[a objectForKey:@"pk"] length] ? [a objectForKey:@"pk"] : [a objectForKey:@"al"];
    NSString *albumB = [[b objectForKey:@"pk"] length] ? [b objectForKey:@"pk"] : [b objectForKey:@"al"];
    if (shuffle || ![albumA length] || ![albumA isEqualToString:albumB]) return YES;
    int i = [[a objectForKey:@"idx"] intValue], j = [[b objectForKey:@"idx"] intValue];
    return i && j && j != i + 1 && j != 1;                  // track 1 after the last one: the next disc
}

static int MPFadeC(void *ctx, int from, int to)
{
    @autoreleasepool { return [(__bridge MPPlayback *)ctx mayFade:from to:to] != NO; }
}

- (void)applyEffects
{
    if (!_player) return;
    MPEqualizerApply(_player);
    mp_player_set_crossfade(_player, MPCrossfadeSeconds() * 1000, MPFadeC);
}

#pragma mark - state

- (BOOL)shuffle { [_lock lock]; int v = mp_queue_shuffle(_q); [_lock unlock]; return v; }
- (int)repeatMode { [_lock lock]; int v = mp_queue_repeat(_q); [_lock unlock]; return v; }

- (NSArray *)queueItems
{
    [_lock lock];
    int n = mp_queue_count(_q);
    NSMutableArray *a = [NSMutableArray arrayWithCapacity:n];
    for (int i = 0; i < n; i++) [a addObject:[NSNumber numberWithInt:mp_queue_at(_q, i)]];
    [_lock unlock];
    return a;
}

- (NSDictionary *)trackForItem:(int)item
{
    [_lock lock];
    NSDictionary *t = [_tracks objectForKey:[NSNumber numberWithInt:item]];
    [_lock unlock];
    return t;
}

- (NSDictionary *)currentTrack { return _currentItem < 0 ? nil : [self trackForItem:_currentItem]; }

- (NSDictionary *)neighbourTrack:(int)dir
{
    if (_currentItem < 0 || (dir < 0 && [self positionMs] > 3000)) return nil;      // as in -previous
    [_lock lock];
    int n = dir > 0 ? mp_queue_next(_q, _currentItem, 1) : mp_queue_prev(_q, _currentItem);
    [_lock unlock];
    return n < 0 ? nil : [self trackForItem:n];
}

- (mp_status)engineStatus
{
    mp_status s;
    memset(&s, 0, sizeof s);
    s.item = -1;
    if (_player) mp_player_status(_player, &s);
    return s;
}

- (long long)positionMs
{
    if (!_loaded) return _pos;
    mp_status s = [self engineStatus];
    return s.item == _currentItem ? s.position_ms : _pos;
}

- (BOOL)buffering { return _playing && _loaded && [self engineStatus].buffering; }

- (BOOL)slow
{
    if (!_playing || !_loaded || CFAbsoluteTimeGetCurrent() - _loadAt < SLOW_AFTER || [self engineStatus].first_ms >= 0) return NO;
    MPConnection *c = [MPConnection shared];
    return c.server && ![c searching] && [[MPDownloads shared] networkReachable];
}

#pragma mark - preparing the next track

static int MPKeepPreparing(void *player)      // fetch thread
{
    mp_status s;
    mp_player_status(player, &s);
    return s.buffered_ms >= PREP_KEEP && !s.opening;
}

// address of the original that "next" would start, nil if it must not be fetched in advance: converted streams would
// open sessions on the server, downloads need nothing, and on a mobile network data is not spent on guesses
- (NSString *)prepareAddress:(MPServer *)srv
{
    if (![[NSUserDefaults standardUserDefaults] boolForKey:MPPrepareNextKey] || !srv || _currentItem < 0 ||
        [[MPDownloads shared] onCellular]) return nil;
    [_lock lock];
    int n = mp_queue_next(_q, _currentItem, 1);
    NSDictionary *t = n < 0 || n == _currentItem ? nil : [_tracks objectForKey:[NSNumber numberWithInt:n]];
    [_lock unlock];
    const mp_codec *codec = t ? MPDirectCodec(t, MPQualityFor(srv)) : NULL;
    if (!codec || codec == &mp_codec_m4a || [[MPDownloads shared] hasTrack:t]) return nil;
    if ([t objectForKey:@"sid"] && ![[t objectForKey:@"sid"] isEqualToString:[MPDownloads serverId]]) return nil;
    return [srv.base stringByAppendingString:[t objectForKey:@"part"]];
}

// by the timer: drops what is no longer the next track and, once the buffer is full, fetches the start of the new one
- (void)prepare
{
    // the track the user just asked for takes its head on the decoding thread: nothing is dropped before it sounds
    if (!_prep || (_playing && _loaded && [self engineStatus].first_ms < 0)) return;
    MPServer *srv = [MPConnection shared].server;
    NSString *url = [self prepareAddress:srv];
    mp_prep_target(_prep, [url UTF8String]);
    if (!_playing) {
        if (CFAbsoluteTimeGetCurrent() - _pausedAt > PREP_PAUSE) mp_prep_drop(_prep, 1);
        return;
    }
    mp_status s = [self engineStatus];
    if (!url || !_loaded || s.finished || s.opening || s.buffered_ms < PREP_FULL) return;
    // about 4 s of typical FLAC with 256 MB of memory
    size_t limit = [[NSProcessInfo processInfo] physicalMemory] > (300ULL << 20) ? 1536 * 1024 : 512 * 1024;
    if (mp_prep_start(_prep, [url UTF8String], [MPHeaders(srv.token) UTF8String], limit)) MPDiag(@"preparing the next track");
}

- (void)dropPrepared
{
    if (_prep) mp_prep_drop(_prep, 0);      // not fetched again for the same track
}

// what is being heard, not what the setting would open now; only the codec while that is not known
- (NSString *)formatText
{
    NSDictionary *t = [self currentTrack];
    if (!t) return @"";
    NSString *codec = [[t objectForKey:@"codec"] uppercaseString];
    mp_status s = [self engineStatus];
    int mode = _loaded && s.item == _currentItem ? s.mode : 0;
    switch (mode >> 16) {
        case MP_MODE_ORIGINAL: return [NSString stringWithFormat:L(@"format.original"), codec];
        case MP_MODE_LOCAL: return [NSString stringWithFormat:L(@"format.local"), codec];
        case MP_MODE_LOCAL_MP3:     // what the file is, not what it was converted from
        case MP_MODE_LOCAL_AAC:
            return [NSString stringWithFormat:L(@"format.local"), [NSString stringWithFormat:@"%@ %d",
                       mode >> 16 == MP_MODE_LOCAL_AAC ? @"AAC" : @"MP3", mode & 0xffff]];
        case MP_MODE_MP3: return [NSString stringWithFormat:L(@"format.converted"), codec, mode & 0xffff];
        case MP_MODE_AAC: return [NSString stringWithFormat:L(@"format.convertedAac"), codec, mode & 0xffff];
        default: return codec ?: @"";
    }
}

- (NSString *)externalOutputName
{
    AVAudioSessionPortDescription *out = MPOutputPort([AVAudioSession sharedInstance].currentRoute);
    if (!out || MPBuiltIn(out.portType) || [out.portType isEqualToString:AVAudioSessionPortHeadphones]) return nil;
    return out.portName;
}

- (NSString *)statsText
{
    mp_status s = [self engineStatus];
    double cpu = s.audio_us > 0 ? 100.0 * s.cpu_us / s.audio_us : 0;
    double eq = s.eq_audio_us > 0 ? 100.0 * s.eq_us / s.eq_audio_us : 0;
    // the average since the engine started moves slowly: also what was decoded since the previous report
    if (s.audio_us < _audioMark) _audioMark = _cpuMark = 0;
    double recent = s.audio_us > _audioMark ? 100.0 * (s.cpu_us - _cpuMark) / (s.audio_us - _audioMark) : 0;
    _audioMark = s.audio_us;
    _cpuMark = s.cpu_us;
    malloc_statistics_t heap;
    malloc_zone_statistics(NULL, &heap);    // all zones
    char net[160];
    mp_net_stats(net, sizeof net);
    return [NSString stringWithFormat:@"session: underruns %u, late audio callbacks %u (longest %u ms); prepared next "
            "track %lu KB; decoder CPU %.1f%% (recent %.1f%%), equaliser CPU %.1f%%, "
            "crossfades %u (mixed in %lld ms), RAM %.1f MB, heap %.1f MB, covers %.1f MB, "
            "tracks %lu, buffer %.1f s, underruns %u, resumes %u, track errors %u, %s", s.underruns_total, s.late_calls, s.late_max_ms,
            (unsigned long)(_prep ? mp_prep_bytes(_prep) / 1024 : 0), cpu, recent, eq, s.fades, s.mix_us / 1000,
            MPResidentMB(),
            heap.size_in_use / 1048576.0, [[MPImages shared] memoryBytes] / 1048576.0, (unsigned long)[_tracks count],
            s.buffered_ms / 1000.0, s.underruns, s.resumes, s.track_errors, net];
}

#pragma mark - starting the engine

- (void)fail:(NSString *)why
{
    _lastError = why;
    MPDiag(@"playback: %@", why);
}

- (BOOL)startAudio
{
    NSError *e = nil;
    AVAudioSession *s = [AVAudioSession sharedInstance];
    if (![s setCategory:AVAudioSessionCategoryPlayback error:&e] || ![s setActive:YES error:&e]) {
        [self fail:[NSString stringWithFormat:L(@"err.audio"), (int)[e code]]];
        return NO;
    }
    int st = mp_audio_start(_player);
    if (st) { [self fail:[NSString stringWithFormat:L(@"err.audio"), st]]; return NO; }
    return YES;
}

// without audio iOS suspends the app within seconds: while waiting for the network ask for time (10 minutes at most)
- (void)holdAwake:(BOOL)on
{
    UIApplication *app = [UIApplication sharedApplication];
    if (on && _task == UIBackgroundTaskInvalid)
        _task = [app beginBackgroundTaskWithExpirationHandler:^{ [self holdAwake:NO]; }];
    else if (!on && _task != UIBackgroundTaskInvalid) {
        [app endBackgroundTask:_task];
        _task = UIBackgroundTaskInvalid;
    }
}

- (void)stopEngine
{
    mp_audio_stop();
    if (_player) mp_player_stop(_player);
    _loaded = NO;
}

// starts item `item` at time `ms`; if play is NO it only becomes the current one
- (void)load:(int)item at:(long long)ms play:(BOOL)play
{
    mp_audio_stop();
    if (_player) { mp_player_stop(_player); mp_player_tap(_player); }
    _loadAt = CFAbsoluteTimeGetCurrent();
    _soundLogged = _waitLogged = NO;
    _loggedSeeks = 0;
    _currentItem = item;
    _pos = _lastPos = ms;
    _loaded = NO;
    _lastError = nil;
    _connecting = NO;
    _wantResume = NO;
    MPServer *srv = [MPConnection shared].server;
    NSString *sid = [MPDownloads serverId];
    [_lock lock]; _server = srv; _sid = sid; [_lock unlock];
    _base = srv.base;
    if (!play || item < 0) {
        _playing = NO;
    } else if (!srv && ![[self trackForItem:item] objectForKey:@"sid"] && ![[MPDownloads shared] hasTrack:[self trackForItem:item]]) {   // it will start as soon as connected
        _playing = NO;
        _wantResume = YES;
        if ([[MPConnection shared] searching]) {    // not a failure yet: read before reconnect
            _connecting = YES;
            _lastError = L(@"conn.trying");
            MPDiag(@"playback: waiting for the server");
        } else [self fail:L(@"conn.offline")];
        [[MPConnection shared] reconnect];
    } else {
        // ring of 2^21 samples = 4 MB, about 23 s; playback resumes after 2 s of buffer
        if (!_player) {
            _player = mp_player_new(MPNetCfg(), MPResolveC, MPNextC, (__bridge void *)self, 1u << 21, 2000);
            // holds nothing until something is prepared
            if (_player && (_prep = mp_prep_new(MPNetCfg(), MPKeepPreparing, _player)))
                mp_player_set_heads(_player, mp_prep_take, _prep);
        }
        [self applyGain];
        [self applyEffects];
        _loggedErrors = 0; _loggedUnder = 0;
        _cpuMark = _audioMark = 0;          // the engine counters start over
        if (!_player || !mp_player_start(_player, item, ms)) { [self fail:L(@"err.memory")]; _playing = NO; }
        else { _loaded = YES; _playing = [self startAudio]; }
        if (![[MPDownloads shared] hasTrack:[self trackForItem:item]]) [[MPDownloads shared] hold:YES];
    }
    if (_playing || !_wantResume) [self holdAwake:NO];
    if (!_timer) {
        _timer = [NSTimer timerWithTimeInterval:1 target:self selector:@selector(tick) userInfo:nil repeats:YES];
        [[NSRunLoop mainRunLoop] addTimer:_timer forMode:NSRunLoopCommonModes];
    }
    [self publish];
    [self saveState];
}

#pragma mark - queue

- (void)storeTracks:(NSArray *)tracks ids:(const int *)ids
{
    for (NSUInteger i = 0; i < [tracks count]; i++)
        [_tracks setObject:[tracks objectAtIndex:i] forKey:[NSNumber numberWithInt:ids[i]]];
}

- (void)playTracks:(NSArray *)tracks index:(int)index
{
    if (![tracks count]) return;
    [self dropSource];
    [self replaceQueue:tracks index:index];
}

- (void)replaceQueue:(NSArray *)tracks index:(int)index
{
    int n = (int)[tracks count];
    if (!n) return;
    [self timeline:@"stopped"];
    [self stopEngine];
    int *ids = malloc(n * sizeof *ids);
    [_lock lock];
    int start = mp_queue_set(_q, n, index, ids);
    if (start >= 0) { [_tracks removeAllObjects]; [self storeTracks:tracks ids:ids]; }
    [_lock unlock];
    free(ids);
    if (start < 0) return;
    [self queueChanged:NO];
    [self load:start at:0 play:YES];
}

- (void)playShuffled:(NSArray *)tracks
{
    if (![tracks count]) return;
    [_lock lock]; mp_queue_set_shuffle(_q, 1, -1); [_lock unlock];
    [self playTracks:tracks index:(int)arc4random_uniform((uint32_t)[tracks count])];
}

- (void)insert:(NSArray *)tracks next:(BOOL)next
{
    int n = (int)[tracks count];
    if (!n) return;
    if (_currentItem < 0) { [self playTracks:tracks index:0]; return; }
    int *ids = malloc(n * sizeof *ids);
    [_lock lock];
    if (next ? mp_queue_insert(_q, _currentItem, n, ids) : mp_queue_append(_q, n, ids)) [self storeTracks:tracks ids:ids];
    [_lock unlock];
    free(ids);
    [self queueChanged:YES];
}

- (void)playNext:(NSArray *)tracks { [self insert:tracks next:YES]; }
- (void)addToQueue:(NSArray *)tracks { [self insert:tracks next:NO]; }

- (void)queueChanged:(BOOL)reschedule
{
    if (reschedule && _loaded) mp_player_reschedule(_player);
    [self applyGain];                        // album or track gain depends on the order
    [self saveQueue];
    if (_prep) mp_prep_target(_prep, [[self prepareAddress:[MPConnection shared].server] UTF8String]);
    [[NSNotificationCenter defaultCenter] postNotificationName:MPQueueChanged object:nil];
}

- (void)jumpTo:(int)item
{
    [self timeline:@"stopped"];
    [self load:item at:0 play:YES];
}

- (void)removeItem:(int)item
{
    int follow = -1;
    BOOL current = item == _currentItem, play = _playing;
    if (current) {
        [self timeline:@"stopped"];
        [self stopEngine];
    }
    [_lock lock];
    if (current) {
        follow = mp_queue_next(_q, item, 1);
        if (follow == item) follow = -1;
        if (follow < 0) follow = mp_queue_prev(_q, item);
        if (follow == item) follow = -1;
    }
    mp_queue_remove(_q, item);
    [_tracks removeObjectForKey:[NSNumber numberWithInt:item]];
    [_lock unlock];
    [self queueChanged:!current];
    if (current) [self load:follow at:0 play:play && follow >= 0];
}

- (void)moveFrom:(int)from to:(int)to
{
    [_lock lock]; mp_queue_move(_q, from, to); [_lock unlock];
    [self queueChanged:YES];
}

- (void)toggleShuffle
{
    [_lock lock]; mp_queue_set_shuffle(_q, !mp_queue_shuffle(_q), _currentItem); [_lock unlock];
    [self queueChanged:YES];
}

- (void)cycleRepeat
{
    [_lock lock]; mp_queue_set_repeat(_q, (mp_queue_repeat(_q) + 1) % 3); [_lock unlock];
    [self queueChanged:YES];
}

- (void)clear
{
    [[MPSleep shared] cancel];
    [self stopEngine];
    if (_prep) mp_prep_drop(_prep, 1);
    [_lock lock];
    mp_queue_free(_q);
    _q = mp_queue_new(arc4random());
    [_tracks removeAllObjects];
    _server = nil;
    [_lock unlock];
    _currentItem = -1; _pos = 0; _playing = NO; _wantResume = NO; _lastError = nil; _connecting = NO;
    [self dropSource];
    [[MPNowPlayingInfoCenter defaultCenter] setNowPlayingInfo:nil];
    [self queueChanged:NO];
    [self publish];
}

#pragma mark - library-wide shuffle, Songs list

- (void)dropSource
{
    _srcGen++;
    _src = nil;
    _filling = _starved = NO;
    _retryAt = 0;
    [[NSFileManager defaultManager] removeItemAtPath:[self sourcePath] error:NULL];
    // something else was chosen: the radio ends, and may continue after it again
    _radio = nil;
    [[NSFileManager defaultManager] removeItemAtPath:[self radioPath] error:NULL];
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"radioStopped"];
}

- (NSString *)sourcePath
{
    return [[[self queuePath] stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"shuffle.plist"];
}

- (void)saveSource
{
    if (!_src) return;
    NSMutableArray *retry = [NSMutableArray array];
    for (int i = 0; i < _sh.nretry; i++) [retry addObject:[NSNumber numberWithUnsignedInt:_sh.retry[i]]];
    for (int i = 0; i < _sh.nfly; i++) [retry addObject:[NSNumber numberWithUnsignedInt:_sh.fly[i]]];
    NSDictionary *d = [NSDictionary dictionaryWithObjectsAndKeys:_src, @"path",
        [NSNumber numberWithBool:_endless], @"endless", [NSNumber numberWithBool:_sh.linear], @"linear",
        [NSNumber numberWithUnsignedInt:_sh.lo], @"lo", [NSNumber numberWithUnsignedInt:_sh.hi], @"hi",
        [NSNumber numberWithUnsignedInt:_sh.total], @"total", [NSNumber numberWithUnsignedInt:_sh.cursor], @"cursor",
        [NSNumber numberWithUnsignedLongLong:_sh.seed], @"seed", retry, @"retry",
        [[MPConnection shared].record objectForKey:@"machine"] ?: @"", @"machine", nil];
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:d format:NSPropertyListBinaryFormat_v1_0 options:0 error:NULL];
    [data writeToFile:[self sourcePath] atomically:YES];
}

- (void)restoreSource
{
    NSData *data = [NSData dataWithContentsOfFile:[self sourcePath]];
    id d = data ? [NSPropertyListSerialization propertyListWithData:data options:0 format:NULL error:NULL] : nil;
    NSString *path = MPStr(MPGet(d, @"path"));
    if (![path hasPrefix:@"/library/"]) return;
    if (![MPStr(MPGet(d, @"machine")) isEqualToString:[[MPConnection shared].record objectForKey:@"machine"] ?: @""]) return;
    mp_shuffle_init(&_sh, [MPGet(d, @"total") unsignedIntValue], [MPGet(d, @"seed") unsignedLongLongValue],
                    [MPGet(d, @"linear") boolValue], 0);
    _sh.lo = [MPGet(d, @"lo") unsignedIntValue];
    _sh.hi = [MPGet(d, @"hi") unsignedIntValue];
    _sh.cursor = [MPGet(d, @"cursor") unsignedIntValue];
    for (NSNumber *n in MPArray(MPGet(d, @"retry")))
        if (_sh.nretry < MP_SH_PENDING) _sh.retry[_sh.nretry++] = [n unsignedIntValue];
    _endless = [MPGet(d, @"endless") boolValue];
    _src = path;
    _srcMachine = [[MPConnection shared].record objectForKey:@"machine"] ?: @"";
}

- (int)itemsAhead
{
    [_lock lock];
    int pos = mp_queue_pos(_q, _currentItem), ahead = pos < 0 ? -1 : mp_queue_count(_q) - 1 - pos;
    [_lock unlock];
    return ahead;
}

// asks the server for the next tracks, 4 at a time; called by the timer (also with the screen locked) and at start
- (void)fill
{
    if (!_src) { [self fillRadio]; return; }
    MPServer *srv = [MPConnection shared].server;
    if (_filling || _currentItem < 0 || !srv || CFAbsoluteTimeGetCurrent() < _retryAt) return;
    if (![_srcMachine isEqualToString:[[MPConnection shared].record objectForKey:@"machine"] ?: @""]) return;
    int ahead = [self itemsAhead];
    if (ahead < 0) return;
    int want = mp_shuffle_need(ahead);
    if (!want) return;
    uint32_t idx[4];
    int n = mp_shuffle_take(&_sh, idx, MIN(want, 4), _endless || self.repeatMode == MP_REPEAT_ALL);
    if (!n) {                                      // list finished
        if (MPRadioContinues() && !self.repeatMode) { BOOL waiting = _starved; [self dropSource]; _starved = waiting; return; }
        if (_starved) { _starved = NO; [self holdAwake:NO]; }
        return;
    }
    _filling = YES;
    [self saveSource];
    int gen = _srcGen;
    NSMutableArray *indices = [NSMutableArray array];
    for (int i = 0; i < n; i++) [indices addObject:[NSNumber numberWithUnsignedInt:idx[i]]];
    NSString *url = [srv.base stringByAppendingString:_src], *headers = MPHeaders(srv.token);
    MPRunNet(^{
        NSMutableArray *got = [NSMutableArray array];       // NSNull = index without a track
        long total = 0;
        for (NSNumber *i in indices) {
            NSDictionary *t = nil;
            if (!MPFetchOne(url, headers, [i unsignedIntValue], &t, &total)) break;   // network: no point insisting
            [got addObject:t ?: (id)[NSNull null]];
        }
        MPMain(^{ [self filled:indices got:got total:total generation:gen]; });
    });
}

- (void)filled:(NSArray *)indices got:(NSArray *)got total:(long)total generation:(int)gen
{
    if (gen != _srcGen) return;
    _filling = NO;
    if (total > 0) mp_shuffle_total(&_sh, (uint32_t)total);
    NSMutableArray *tracks = [NSMutableArray array];
    for (NSUInteger i = 0; i < [indices count]; i++) {
        uint32_t index = [[indices objectAtIndex:i] unsignedIntValue];
        if (i >= [got count]) { mp_shuffle_fail(&_sh, index); continue; }
        mp_shuffle_done(&_sh, index);
        if ([got objectAtIndex:i] != [NSNull null]) [tracks addObject:[got objectAtIndex:i]];
    }
    if ([got count] < [indices count] || ![tracks count]) _retryAt = CFAbsoluteTimeGetCurrent() + 10;
    if ([tracks count]) [self appendRefill:tracks];
    [self saveSource];
    if ([got count] == [indices count]) [self fill];
}

// tracks of the source or of the radio: at the end of the queue, forgetting the oldest ones
- (void)appendRefill:(NSArray *)tracks
{
    BOOL last = [self itemsAhead] <= 0;
    int count = (int)[tracks count], *ids = malloc(count * sizeof *ids);
    [_lock lock];
    if (mp_queue_append(_q, count, ids)) [self storeTracks:tracks ids:ids];
    while (mp_queue_pos(_q, _currentItem) > HISTORY) {
        int old = mp_queue_at(_q, 0);
        mp_queue_remove(_q, old);
        [_tracks removeObjectForKey:[NSNumber numberWithInt:old]];
    }
    [_lock unlock];
    free(ids);
    [self queueChanged:last];
    if (_starved) {
        [_lock lock]; int next = mp_queue_next(_q, _currentItem, 1); [_lock unlock];
        if (next >= 0) { _starved = NO; [self load:next at:0 play:YES]; }
    }
}

#pragma mark - radio

- (BOOL)radio { return _radio != nil; }

- (NSString *)radioPath
{
    return [[[self queuePath] stringByDeletingLastPathComponent] stringByAppendingPathComponent:@"radio.plist"];
}

- (void)saveRadio
{
    if (!_radio) return;
    NSDictionary *d = [NSDictionary dictionaryWithObjectsAndKeys:[_radio state], @"radio",
        [[MPConnection shared].record objectForKey:@"machine"] ?: @"", @"machine", nil];
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:d format:NSPropertyListBinaryFormat_v1_0 options:0 error:NULL];
    [data writeToFile:[self radioPath] atomically:YES];
}

- (void)restoreRadio
{
    NSData *data = [NSData dataWithContentsOfFile:[self radioPath]];
    id d = data ? [NSPropertyListSerialization propertyListWithData:data options:0 format:NULL error:NULL] : nil;
    if (![MPStr(MPGet(d, @"machine")) isEqualToString:[[MPConnection shared].record objectForKey:@"machine"] ?: @""]) return;
    _radio = [[MPRadio alloc] initWithState:MPGet(d, @"radio")];
}

- (NSArray *)queuedTracks
{
    NSMutableArray *a = [NSMutableArray array];
    for (NSNumber *item in [self queueItems]) {
        NSDictionary *t = [self trackForItem:[item intValue]];
        if (t) [a addObject:t];
    }
    return a;
}

// may the radio still add something after the queue? Repeat comes first.
- (BOOL)radioExpected
{
    if (self.repeatMode != MP_REPEAT_OFF) return NO;
    return _radio || (MPRadioContinues() && ![[NSUserDefaults standardUserDefaults] boolForKey:@"radioStopped"]);
}

// called like -fill, by the timer also with the screen locked
- (void)fillRadio
{
    if (_filling || _currentItem < 0 || CFAbsoluteTimeGetCurrent() < _retryAt || ![self radioExpected]) return;
    int ahead = [self itemsAhead];
    if (ahead < 0) return;
    if (!_radio) {                      // "continue with the radio": from the last track of the queue
        if (ahead > 2 || !(_playing || _starved)) return;
        NSDictionary *seed = [[self queuedTracks] lastObject];
        if (!seed) return;
        _radio = [[MPRadio alloc] initWithSeed:seed];
        MPDiag(@"radio: the queue is about to end, continuing");
    }
    if (ahead >= RADIO_LOW) return;
    _filling = YES;
    int gen = _srcGen;
    MPRadio *radio = _radio;
    // the downloads only when the music is about to stop
    [radio next:RADIO_FULL - ahead after:[self queuedTracks] downloads:ahead <= 1 done:^(NSArray *tracks, BOOL answered) {
        if (gen != _srcGen || radio != _radio) return;
        _filling = NO;
        if (self.repeatMode != MP_REPEAT_OFF) return;
        if ([tracks count]) {
            [self appendRefill:tracks];
            [self saveRadio];
            return;
        }
        _retryAt = CFAbsoluteTimeGetCurrent() + (answered ? 60 : 10);
        // no server and nothing downloaded: stop cleanly
        if (_starved && ![MPConnection shared].server && ![[MPConnection shared] searching]) {
            _starved = NO;
            [self holdAwake:NO];
        }
    }];
}

- (void)startRadio:(NSDictionary *)item done:(void (^)(NSString *error))done
{
    MPRadio *radio = [[MPRadio alloc] initWithSeed:item];
    if ([[item objectForKey:@"type"] isEqualToString:@"track"]) {
        [_lock lock]; mp_queue_set_repeat(_q, MP_REPEAT_OFF); [_lock unlock];    // it would never go past the first track
        NSDictionary *now = [self currentTrack];
        if ([[now objectForKey:@"k"] isEqualToString:[item objectForKey:@"k"]]) {   // playing it: only what follows changes
            [self dropSource];
            [_lock lock];
            mp_queue_set_shuffle(_q, 0, _currentItem);
            for (int i; (i = mp_queue_at(_q, mp_queue_pos(_q, _currentItem) + 1)) >= 0; ) {
                mp_queue_remove(_q, i);
                [_tracks removeObjectForKey:[NSNumber numberWithInt:i]];
            }
            [_lock unlock];
            _radio = radio;
            [self queueChanged:YES];
            [self resume];
        } else {
            [_lock lock]; mp_queue_set_shuffle(_q, 0, -1); [_lock unlock];
            [self playTracks:[NSArray arrayWithObject:item] index:0];
            _radio = radio;
            [self queueChanged:NO];
        }
        [self saveRadio];
        done(nil);
        [self fill];
        return;
    }
    int gen = ++_srcGen;                    // as in -playRandom: the queue changes only once there is something to play
    _filling = NO;
    mp_shuffle_recover(&_sh);
    _retryAt = CFAbsoluteTimeGetCurrent() + 30;
    [radio next:RADIO_FULL after:[NSArray array] downloads:YES done:^(NSArray *tracks, BOOL answered) {
        if (gen != _srcGen) return;                    // something else was chosen meanwhile
        _retryAt = 0;
        if (![tracks count]) { done(L(answered ? @"empty" : @"err.network")); return; }
        [self dropSource];
        [_lock lock];
        mp_queue_set_shuffle(_q, 0, -1);
        mp_queue_set_repeat(_q, MP_REPEAT_OFF);
        [_lock unlock];
        [self replaceQueue:tracks index:0];
        _radio = radio;
        [self saveRadio];
        [self queueChanged:NO];
        done(nil);
    }];
}

- (void)stopRadio
{
    if (!_radio) return;
    _radio = nil;
    _srcGen++;                          // what was asked for is dropped
    _filling = NO;
    if (_starved) { _starved = NO; [self holdAwake:NO]; }
    [[NSFileManager defaultManager] removeItemAtPath:[self radioPath] error:NULL];
    [[NSUserDefaults standardUserDefaults] setBool:YES forKey:@"radioStopped"];
    [self queueChanged:NO];
    [self publish];
}

- (void)playRandom:(NSString *)path endless:(BOOL)endless done:(void (^)(NSString *error))done
{
    MPServer *srv = [MPConnection shared].server;
    if (!srv) { done([MPConnection shared].status); return; }
    int gen = ++_srcGen;
    _filling = NO;
    mp_shuffle_recover(&_sh);                            // requests in flight are ignored from now on
    _retryAt = CFAbsoluteTimeGetCurrent() + 30;          // the previous queue is not refilled meanwhile
    NSString *url = [srv.base stringByAppendingString:path], *headers = MPHeaders(srv.token);
    uint64_t seed = ((uint64_t)arc4random() << 32) | arc4random();
    MPRunNet(^{
        NSDictionary *t = nil;
        long total = 0;
        mp_shuffle sh;
        uint32_t index = 0;
        BOOL ok = MPFetchOne(url, headers, 0, &t, &total);          // how many there are
        mp_shuffle_init(&sh, total > 0 ? (uint32_t)total : 0, seed, 0, 0);
        t = nil;
        for (int tries = 0; ok && !t && tries < 3 && mp_shuffle_take(&sh, &index, 1, 0); tries++) {
            ok = MPFetchOne(url, headers, index, &t, NULL);
            if (ok) mp_shuffle_done(&sh, index);
        }
        NSData *state = [NSData dataWithBytes:&sh length:sizeof sh];
        MPMain(^{
            if (gen != _srcGen) return;                    // something else was chosen meanwhile
            _retryAt = 0;
            if (!t) { done(ok ? L(@"empty") : L(@"err.network")); return; }
            [self dropSource];
            [state getBytes:&_sh length:sizeof _sh];
            [_lock lock]; mp_queue_set_shuffle(_q, 0, -1); [_lock unlock];    // the order is already random
            _src = [path copy];
            _srcMachine = [[MPConnection shared].record objectForKey:@"machine"] ?: @"";
            _endless = endless;
            [self replaceQueue:[NSArray arrayWithObject:t] index:0];
            [self saveSource];
            done(nil);
            [self fill];
        });
    });
}

- (void)playTracks:(NSArray *)tracks index:(int)index continuing:(NSString *)path at:(long)next total:(long)total
{
    if (![tracks count]) return;
    [self dropSource];
    [_lock lock]; mp_queue_set_shuffle(_q, 0, -1); [_lock unlock];
    if (total > next) {
        mp_shuffle_init(&_sh, (uint32_t)total, arc4random(), 1, (uint32_t)next);
        _endless = NO;
        _src = [path copy];
        _srcMachine = [[MPConnection shared].record objectForKey:@"machine"] ?: @"";
    }
    [self replaceQueue:tracks index:index];
    [self saveSource];
    [self fill];
}

#pragma mark - controls

- (void)pause
{
    _wantResume = _starved = NO;
    [self holdAwake:NO];
    [[MPDownloads shared] hold:NO];
    if (!_playing) return;
    _pos = [self positionMs];
    mp_audio_stop();
    _playing = NO;
    _pausedAt = CFAbsoluteTimeGetCurrent();
    _soundLogged = YES;                     // a time that includes a pause says nothing
    // in the background a paused app is soon suspended and could not free it later
    if ([UIApplication sharedApplication].applicationState == UIApplicationStateBackground) [self dropPrepared];
    [self timeline:@"paused"];
    [self publish];
    [self saveState];
}

- (void)resume
{
    if (_playing || _currentItem < 0) return;
    if (!_loaded || [self engineStatus].finished) { [self load:_currentItem at:_pos play:YES]; return; }
    _loadAt = CFAbsoluteTimeGetCurrent();
    _playing = [self startAudio];
    [self publish];
}

- (void)toggle { if (_playing) [self pause]; else [self resume]; }

- (void)next
{
    [_lock lock]; int n = mp_queue_next(_q, _currentItem, 1); [_lock unlock];
    if (n < 0) return;
    [self timeline:@"stopped"];
    [self load:n at:0 play:_playing];
}

- (void)previous
{
    if (_currentItem < 0) return;
    if ([self positionMs] > 3000) { [self seekTo:0]; return; }
    [_lock lock]; int n = mp_queue_prev(_q, _currentItem); [_lock unlock];
    if (n < 0) { [self seekTo:0]; return; }
    [self timeline:@"stopped"];
    [self load:n at:0 play:_playing];
}

- (void)seekTo:(long long)ms
{
    if (_currentItem < 0) return;
    long long dur = [[[self currentTrack] objectForKey:@"dur"] longLongValue];
    if (dur > 2000 && ms > dur - 2000) ms = dur - 2000;
    if (ms < 0) ms = 0;
    [self load:_currentItem at:ms play:_playing];
}

#pragma mark - lock screen and server

- (BOOL)sounding
{
    if (!_playing || !_loaded) return NO;
    mp_status s = [self engineStatus];
    return s.first_ms >= 0 && !s.buffering;
}

- (void)watchSoundSoon
{
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(watchSound) object:nil];
    [self performSelector:@selector(watchSound) withObject:nil afterDelay:0.2
                  inModes:[NSArray arrayWithObject:NSRunLoopCommonModes]];
}

// publishes again when the sound starts, stops for an empty buffer or comes back; nothing otherwise
- (void)watchSound
{
    if ([self sounding] != _publishedSound) [self publish];
    else if (_playing && !_publishedSound) [self watchSoundSoon];
}

- (void)publish
{
    NSDictionary *t = [self currentTrack];
    if (!t) {
        [[MPNowPlayingInfoCenter defaultCenter] setNowPlayingInfo:nil];
        _publishedSound = NO;
    } else {
        NSMutableDictionary *d = [NSMutableDictionary dictionary];
        [d setObject:[t objectForKey:@"t"] forKey:MPMediaItemPropertyTitle];
        [d setObject:[t objectForKey:@"a"] forKey:MPMediaItemPropertyArtist];
        [d setObject:[t objectForKey:@"al"] forKey:MPMediaItemPropertyAlbumTitle];
        [d setObject:[NSNumber numberWithDouble:[[t objectForKey:@"dur"] doubleValue] / 1000] forKey:MPMediaItemPropertyPlaybackDuration];
        [d setObject:[NSNumber numberWithDouble:[self positionMs] / 1000.0] forKey:MPNowPlayingInfoPropertyElapsedPlaybackTime];
        // the clock of the lock screen and of Bluetooth devices runs only while there is sound
        _publishedSound = [self sounding];
        [d setObject:[NSNumber numberWithDouble:_publishedSound ? 1 : 0] forKey:MPNowPlayingInfoPropertyPlaybackRate];
        if (_playing && !_publishedSound) [self watchSoundSoon];
        NSString *thumb = [t objectForKey:@"thumb"];
        if (![thumb isEqualToString:_artThumb]) {
            _artThumb = [thumb copy];
            _art = nil;
            [[MPImages shared] load:thumb points:320 done:^(UIImage *img) {
                if (![thumb isEqualToString:_artThumb]) return;
                if (img) { _art = img; [self publish]; }
                else _artThumb = nil;                   // retried at the next publication
            }];
        }
        if (_art) [d setObject:[[MPMediaItemArtwork alloc] initWithImage:_art] forKey:MPMediaItemPropertyArtwork];
        [[MPNowPlayingInfoCenter defaultCenter] setNowPlayingInfo:d];
    }
    [[NSNotificationCenter defaultCenter] postNotificationName:MPPlaybackChanged object:nil];
}

// only one "playing" request in flight; none if the audio buffer is low
- (void)timeline:(NSString *)state
{
    static BOOL busy;
    NSDictionary *t = [self currentTrack];
    MPServer *srv = [MPConnection shared].server;
    BOOL periodic = [state isEqualToString:@"playing"];
    if ([t objectForKey:@"sid"] && ![[t objectForKey:@"sid"] isEqualToString:[MPDownloads serverId]]) return;
    if (!t || !srv || !_loaded || (periodic && (busy || [self engineStatus].buffering))) return;
    if (periodic) busy = YES;
    NSString *key = [t objectForKey:@"k"];
    NSString *url = [NSString stringWithFormat:@"%@/:/timeline?ratingKey=%@&key=%@&state=%@&time=%lld&duration=%@", srv.base,
        key, MPEscape([@"/library/metadata/" stringByAppendingString:key]), state, [self positionMs], [t objectForKey:@"dur"]];
    NSString *headers = [MPHeaders(srv.token) stringByAppendingFormat:@"X-Plex-Session-Identifier: %@\r\n", _session];
    MPRunNet(^{
        MPRequest(@"server (timeline)", @"POST", url, headers, 0, NULL, NULL);
        if (periodic) MPMain(^{ busy = NO; });
    });
}

// also without a network: the report is kept until the server can be told
- (void)scrobble:(NSDictionary *)t
{
    if (t) [[MPDownloads shared] scrobble:[t objectForKey:@"k"] server:[t objectForKey:@"sid"] ?: [MPDownloads serverId]];
}

- (BOOL)playedOut:(long long)pos track:(NSDictionary *)t
{
    long long dur = [[t objectForKey:@"dur"] longLongValue];
    return dur > 0 && (pos >= dur * 9 / 10 || pos >= dur - 15000);
}

- (void)tick
{
    [self fill];
    [self prepare];
    mp_status h = [self engineStatus];          // listening comes first: downloads wait while the buffer is low
    // ...and while the next track is being prepared, which matters more than they do
    [[MPDownloads shared] hold:(_playing && _loaded && !h.finished && (h.opening || h.buffered_ms < 12000)) ||
                               (_prep && mp_prep_busy(_prep))];
    // from the first track that carries loudness data on, those without follow the chosen level
    if (_player && mp_player_seen_gain(_player)) MPLevellingFound();
    if (!_loaded) return;
    mp_status s = [self engineStatus];
    if (s.track_errors != _loggedErrors) {
        _loggedErrors = s.track_errors;
        _lastError = s.last_status && s.last_status / 100 != 2 ? [NSString stringWithFormat:L(@"err.track.http"), s.last_status]
                     : [NSString stringWithFormat:L(@"err.track"), MPErrorText(s.last_err)];
        MPDiag(@"track failed (%u): %s, HTTP %d", s.track_errors, mp_err_text(s.last_err), s.last_status);
        [[NSNotificationCenter defaultCenter] postNotificationName:MPPlaybackChanged object:nil];
    }
    if (s.underruns != _loggedUnder) {
        _loggedUnder = s.underruns;
        MPDiag(@"buffer underrun #%u", s.underruns);
    }
    if (!_soundLogged && s.first_ms >= 0) {
        _soundLogged = YES;
        MPDiag(@"first sound after %d ms%@", s.first_ms, s.prepared ? @" (prepared)" : @"");
    }
    if (!_waitLogged && s.wait_ms >= 0) {
        _waitLogged = YES;
        MPDiag(@"server answered in %d ms%@", s.wait_ms, s.prepared ? @" (after the prepared part)" : @"");
    }
    if (s.seeks != _loggedSeeks) {
        _loggedSeeks = s.seeks;
        MPDiag(@"seek: %d requests, %d KB, %d ms", s.seek_requests, s.seek_kb, s.seek_ms);
    }
    if (s.late_calls != _loggedLate) {
        _loggedLate = s.late_calls;
        MPDiag(@"late audio callback #%u (longest %u ms)", s.late_calls, s.late_max_ms);
    }
    if (s.item >= 0) {
        BOOL changed = s.item != _currentItem;
        BOOL restarted = !changed && s.position_ms + 5000 < _lastPos;        // "repeat one"
        if (changed || restarted) {
            NSDictionary *old = [self currentTrack];
            if ([self playedOut:_lastPos track:old]) [self scrobble:old];
            _currentItem = s.item;
            _lastError = nil;
            _pos = _lastPos = s.position_ms;
            [self publish];
            [self saveState];
        } else {
            _pos = _lastPos = s.position_ms;
            if (_playing && !s.buffering) _retries = 0;
        }
    }
    if (_player && mp_player_slept(_player)) {          // sleep timer: the track ended, the next one has not started
        [self pause];
        [[MPSleep shared] playbackStopped];
        return;
    }
    if (_playing && s.finished) {
        NSDictionary *t = [self currentTrack];
        mp_audio_stop();
        _playing = NO;
        _loaded = NO;
        if (s.net_lost) {                        // stay on this point and retry as soon as the network is back
            _wantResume = _retries++ < 5;
            [self holdAwake:_wantResume];
            [self fail:L(@"err.network")];
            mp_net_flush();
            [[MPConnection shared] reconnect];
        } else {
            if ([self playedOut:_lastPos track:t]) [self scrobble:t];
            _pos = _lastPos = 0;
            MPDiag(@"queue finished. %@", [self statsText]);
            // wait for the next block of the list or of the radio
            if (![[MPSleep shared] playbackStopped] && (_src || [self radioExpected])) { _starved = YES; [self holdAwake:YES]; }
        }
        [self publish];
        [self saveState];
        return;
    }
    if (!_playing) return;
    [self watchSound];                          // an empty buffer is noticed here
    if (++_ticks % 10 == 0) { [self timeline:@"playing"]; [self saveState]; }
    if (_ticks % 30 == 0) MPDiag(@"state: %@", [self statsText]);
}

- (void)connectionChanged
{
    MPServer *srv = [MPConnection shared].server;
    if ([MPConnection shared].probing) return;
    if (_connecting && ![[MPConnection shared] searching]) {    // the search has ended: found (no message) or failed
        _connecting = NO;
        _lastError = nil;
        if (!srv) [self fail:L(@"conn.offline")];
        [self publish];
    }
    if (!srv) return;
    BOOL moved = _base && ![srv.base isEqualToString:_base];
    NSString *sid = [MPDownloads serverId];
    [_lock lock]; _server = srv; _sid = sid; [_lock unlock];
    if (_wantResume) {
        [self load:_currentItem at:_pos play:YES];
    // a better route found after the choice serves what comes next: the track being heard is not restarted
    } else if (_loaded && ((moved && ![MPConnection shared].betterRoute && ![[MPDownloads shared] hasTrack:[self currentTrack]])
                           || [self engineStatus].net_lost)) {
        MPDiag(@"connection changed: the track restarts from the point reached");
        if (_playing) [self load:_currentItem at:[self positionMs] play:YES];
        else { _pos = [self positionMs]; [self stopEngine]; _base = srv.base; }
    } else _base = srv.base;
}

#pragma mark - persistence

- (NSString *)queuePath
{
    NSString *dir = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES) objectAtIndex:0];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL];
    return [dir stringByAppendingPathComponent:@"coda.plist"];
}

- (void)saveQueue
{
    NSMutableArray *tracks = [NSMutableArray array], *natural = [NSMutableArray array];
    [_lock lock];
    for (int i = 0; i < mp_queue_count(_q); i++) {
        NSDictionary *t = [_tracks objectForKey:[NSNumber numberWithInt:mp_queue_at(_q, i)]];
        if (t) [tracks addObject:t];
        [natural addObject:[NSNumber numberWithInt:mp_queue_natural(_q, i)]];
    }
    [_lock unlock];
    NSDictionary *d = [NSDictionary dictionaryWithObjectsAndKeys:tracks, @"tracks", natural, @"natural",
                       [[MPConnection shared].record objectForKey:@"machine"] ?: @"", @"machine", nil];
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:d format:NSPropertyListBinaryFormat_v1_0 options:0 error:NULL];
    [data writeToFile:[self queuePath] atomically:YES];
    [self saveState];
}

- (void)saveState
{
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    [_lock lock];
    int index = mp_queue_pos(_q, _currentItem), shuffle = mp_queue_shuffle(_q), repeat = mp_queue_repeat(_q);
    [_lock unlock];
    [d setInteger:index forKey:@"queueIndex"];
    [d setObject:[NSNumber numberWithLongLong:[self positionMs]] forKey:@"queuePosition"];
    [d setBool:shuffle forKey:@"shuffle"];
    [d setInteger:repeat forKey:@"repeat"];
    [d synchronize];
}

// on restart: same queue, same position, paused
- (void)restore
{
    NSData *data = [NSData dataWithContentsOfFile:[self queuePath]];
    id d = data ? [NSPropertyListSerialization propertyListWithData:data options:0 format:NULL error:NULL] : nil;
    NSArray *tracks = MPArray(MPGet(d, @"tracks")), *natural = MPArray(MPGet(d, @"natural"));
    int n = (int)[tracks count];
    if (!n || [natural count] != (NSUInteger)n) return;
    if (![MPStr(MPGet(d, @"machine")) isEqualToString:[[MPConnection shared].record objectForKey:@"machine"] ?: @""]) return;
    int *nat = malloc(n * sizeof *nat), *ids = malloc(n * sizeof *ids);
    for (int i = 0; i < n; i++) nat[i] = [[natural objectAtIndex:i] intValue];
    NSUserDefaults *u = [NSUserDefaults standardUserDefaults];
    if (mp_queue_load(_q, n, nat, [u boolForKey:@"shuffle"], (int)[u integerForKey:@"repeat"], ids)) {
        [self storeTracks:tracks ids:ids];
        int index = (int)[u integerForKey:@"queueIndex"];
        BOOL valid = index >= 0 && index < n;
        _currentItem = ids[valid ? index : 0];
        _pos = valid ? [[u objectForKey:@"queuePosition"] longLongValue] : 0;
        [self restoreSource];
        if (!_src) [self restoreRadio];
    }
    free(nat); free(ids);
}

#pragma mark - system

- (void)interrupted:(NSNotification *)n
{
    MPMain(^{
        NSUInteger type = [[n.userInfo objectForKey:AVAudioSessionInterruptionTypeKey] unsignedIntegerValue];
        if (type == AVAudioSessionInterruptionTypeBegan) {
            _interrupted = _playing;
            MPDiag(@"audio interruption: begin");
            [self pause];
        } else {
            NSUInteger opt = [[n.userInfo objectForKey:AVAudioSessionInterruptionOptionKey] unsignedIntegerValue];
            MPDiag(@"audio interruption: end");
            if (_interrupted && (opt & AVAudioSessionInterruptionOptionShouldResume)) [self resume];
            _interrupted = NO;
        }
    });
}

- (void)routeChanged:(NSNotification *)n
{
    NSUInteger why = [[n.userInfo objectForKey:AVAudioSessionRouteChangeReasonKey] unsignedIntegerValue];
    NSString *was = MPOutputPort([n.userInfo objectForKey:AVAudioSessionRouteChangePreviousRouteKey]).portType;
    MPMain(^{
        NSString *port = MPOutputPort([AVAudioSession sharedInstance].currentRoute).portType;
        MPDiag(@"audio route change %lu: %@", (unsigned long)why, port ?: @"none");     // the type only, never the name
        // headphones unplugged, Bluetooth or AirPlay gone; an output that appears changes nothing
        if (why != AVAudioSessionRouteChangeReasonOldDeviceUnavailable) return;
        // lost during a call or an alarm: the end of the interruption must not restart the music on the speaker
        if (was && !MPBuiltIn(was) && MPBuiltIn(port)) _interrupted = NO;
        MPDiag(@"audio output lost: pause");
        [self pause];
    });
}
@end
