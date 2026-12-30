// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
#import "MPDownloads.h"
#import "MPBrowse.h"
#import "MPConnection.h"
#import "MPLanguage.h"
#import "MPLyrics.h"
#import "MPPlayback.h"
#import <CommonCrypto/CommonDigest.h>
#import <SystemConfiguration/SystemConfiguration.h>
#include <netinet/in.h>
#include "mp_adts.h"
#include "mp_find.h"
#include "mp_flac.h"
#include "mp_ios.h"
#include "mp_mp3.h"

NSString *const MPDownloadsChanged = @"MPDownloadsChanged";

#define RESERVE_BYTES (300LL << 20)     // free space always left on the device
#define MAX_COLLECTION 3000
#define PENDING_SCROBBLES 500

static NSString *MPDownloadDir(void)
{
    return [[NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES) objectAtIndex:0]
            stringByAppendingPathComponent:@"Downloads"];
}

static NSString *MPSha1(NSString *s)
{
    const char *u = [s UTF8String];
    unsigned char d[CC_SHA1_DIGEST_LENGTH];
    CC_SHA1(u, (CC_LONG)strlen(u), d);
    NSMutableString *h = [NSMutableString string];
    for (int i = 0; i < CC_SHA1_DIGEST_LENGTH; i++) [h appendFormat:@"%02x", d[i]];
    return h;
}

static BOOL MPValidId(NSString *s) { return mp_dl_valid_id([s UTF8String] ?: ""); }

static NSData *MPPack(NSDictionary *d)
{
    return [NSPropertyListSerialization dataWithPropertyList:d format:NSPropertyListBinaryFormat_v1_0 options:0 error:NULL];
}

static NSDictionary *MPUnpack(NSData *data)
{
    id d = [data length] ? [NSPropertyListSerialization propertyListWithData:data options:0 format:NULL error:NULL] : nil;
    return [d isKindOfClass:[NSDictionary class]] ? d : nil;
}

static void MPTell(NSString *title)
{
    [[[UIAlertView alloc] initWithTitle:title message:nil delegate:nil cancelButtonTitle:L(@"ok") otherButtonTitles:nil] show];
}

static NSString *MPCollectionKey(NSDictionary *d)
{
    NSString *type = [d objectForKey:@"type"];
    if (![type isEqualToString:@"album"] && ![type isEqualToString:@"playlist"]) return nil;
    return [([type isEqualToString:@"album"] ? @"a" : @"p") stringByAppendingString:[d objectForKey:@"k"] ?: @""];
}

#pragma mark - enumeration

@interface MPEntry : NSObject
@property (nonatomic, copy) NSString *sid, *key, *ext;
@property (nonatomic, strong) NSData *meta;
@property (nonatomic) long long duration;
@property (nonatomic) int state, error, single, count, done;
@end
@implementation MPEntry
@end

static void MPCollectTrack(void *ctx, const mp_dl_item *it, const mp_dl_info *info, int single)
{
    MPEntry *e = [MPEntry new];
    e.sid = [NSString stringWithUTF8String:it->server];
    e.key = [NSString stringWithUTF8String:it->key];
    e.ext = [NSString stringWithUTF8String:it->ext];
    e.meta = [NSData dataWithBytes:it->meta length:it->meta_len];
    e.duration = it->duration_ms;
    e.state = info->state;
    e.error = info->error;
    e.single = single;
    [(__bridge NSMutableArray *)ctx addObject:e];
}

static void MPCollectColl(void *ctx, const char *server, const char *key, const void *meta, size_t len, int n, int done)
{
    MPEntry *e = [MPEntry new];
    e.sid = [NSString stringWithUTF8String:server];
    e.key = [NSString stringWithUTF8String:key];
    e.meta = [NSData dataWithBytes:meta length:len];
    e.count = n;
    e.done = done;
    [(__bridge NSMutableArray *)ctx addObject:e];
}

// "server/key" of the complete tracks
static void MPCollectDone(void *ctx, const mp_dl_item *it, const mp_dl_info *info, int single)
{
    if (info->state == MP_DL_DONE) [(__bridge NSMutableSet *)ctx addObject:[NSString stringWithFormat:@"%s/%s", it->server, it->key]];
}

// the record of a track with another rating, NULL if it has it already
static void *MPRatedMeta(void *ctx, const void *meta, size_t len, size_t *newLen)
{
    float rating = *(const float *)ctx;
    NSDictionary *d = MPUnpack([NSData dataWithBytes:meta length:len]);
    if (!d || [[d objectForKey:@"rate"] floatValue] == rating) return NULL;
    NSMutableDictionary *m = [d mutableCopy];
    if (rating > 0) [m setObject:[NSNumber numberWithFloat:rating] forKey:@"rate"];
    else [m removeObjectForKey:@"rate"];
    NSData *out = MPPack(m);
    void *p = [out length] ? malloc([out length]) : NULL;
    if (p) { memcpy(p, [out bytes], [out length]); *newLen = [out length]; }
    return p;
}

#pragma mark -

@interface MPDownloads ()
- (int)resolve:(const mp_dl_item *)it into:(mp_dl_source *)out cancel:(int *)cancel;
- (void)storeChanged;
- (void)updateGate;
@end

static int MPDownloadResolve(void *ctx, const mp_dl_item *it, mp_dl_source *out, int *cancel)
{
    @autoreleasepool { return [(__bridge MPDownloads *)ctx resolve:it into:out cancel:cancel]; }
}

static void MPDownloadChanged(void *ctx)
{
    @autoreleasepool { [(__bridge MPDownloads *)ctx storeChanged]; }
}

static void MPDownloadReach(SCNetworkReachabilityRef r, SCNetworkReachabilityFlags flags, void *info)
{
    [(__bridge MPDownloads *)info updateGate];
}

@implementation MPDownloads {
    mp_dl *_dl;
    dispatch_queue_t _work, _covers;         // archive changes; artwork
    SCNetworkReachabilityRef _reach;
    MPServer *_server;                       // guarded by @synchronized(self), read by the download thread
    NSString *_sid, *_session, *_base;
    NSMutableDictionary *_parsed;            // "sid/key" -> track dictionary
    NSObject *_parsedLock;
    UIBackgroundTaskIdentifier _task;
    BOOL _expired, _fetchingCovers, _moreCovers, _flushing;
    int _failed;
    BOOL _toldFull;
    int _notifying;
}

+ (MPDownloads *)shared
{
    static MPDownloads *s;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [MPDownloads new]; });
    return s;
}

+ (NSString *)serverId
{
    NSDictionary *r = [MPConnection shared].record;
    if (!r) return nil;
    NSString *machine = [r objectForKey:@"machine"];
    if ([machine length] && MPValidId(machine)) return machine;
    // a manual server has no identifier: its address stands for it
    NSArray *first = [[r objectForKey:@"connections"] count] ? [[r objectForKey:@"connections"] objectAtIndex:0] : nil;
    NSString *s = [machine length] ? machine : [first objectAtIndex:0];
    return s ? [@"m" stringByAppendingString:MPSha1(s)] : nil;
}

- (id)init
{
    if ((self = [super init])) {
        NSString *dir = MPDownloadDir();
        NSFileManager *fm = [NSFileManager defaultManager];
        [fm createDirectoryAtPath:[dir stringByAppendingPathComponent:@"covers"] withIntermediateDirectories:YES
                       attributes:nil error:NULL];
        [[NSURL fileURLWithPath:dir isDirectory:YES] setResourceValue:[NSNumber numberWithBool:YES]
                                                               forKey:NSURLIsExcludedFromBackupKey error:NULL];
        _work = dispatch_queue_create("downloads", NULL);
        _covers = dispatch_queue_create("downloads.covers", NULL);
        _parsed = [NSMutableDictionary dictionary];
        _parsedLock = [NSObject new];
        _session = [[NSUUID UUID] UUIDString];
        _task = UIBackgroundTaskInvalid;
        mp_dl_cfg cfg = { 0 };
        cfg.dir = [dir fileSystemRepresentation];
        cfg.net = MPNetCfg();
        cfg.ctx = (__bridge void *)self;
        cfg.resolve = MPDownloadResolve;
        cfg.changed = MPDownloadChanged;
        _dl = mp_dl_open(&cfg);
        if (!_dl) { MPDiag(@"downloads: the folder cannot be used"); return self; }
        mp_dl_set_paused(_dl, self.paused);
        [self applyLimits];
        struct sockaddr_in zero;
        memset(&zero, 0, sizeof zero);
        zero.sin_len = sizeof zero;
        zero.sin_family = AF_INET;
        _reach = SCNetworkReachabilityCreateWithAddress(NULL, (const struct sockaddr *)&zero);
        if (_reach) {
            SCNetworkReachabilityContext ctx = { 0, (__bridge void *)self, NULL, NULL, NULL };
            SCNetworkReachabilitySetCallback(_reach, MPDownloadReach, &ctx);
            SCNetworkReachabilityScheduleWithRunLoop(_reach, CFRunLoopGetMain(), kCFRunLoopCommonModes);
        }
        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        [nc addObserver:self selector:@selector(connectionChanged) name:MPConnectionChanged object:nil];
        [nc addObserver:self selector:@selector(updateBackground) name:MPPlaybackChanged object:nil];
        [nc addObserver:self selector:@selector(updateBackground) name:UIApplicationDidEnterBackgroundNotification object:nil];
        [nc addObserver:self selector:@selector(foreground) name:UIApplicationWillEnterForegroundNotification object:nil];
        mp_dl_start(_dl);
    }
    return self;
}

#pragma mark - settings

- (BOOL)paused { return [[NSUserDefaults standardUserDefaults] boolForKey:@"dlPaused"]; }
- (void)setPaused:(BOOL)p
{
    [[NSUserDefaults standardUserDefaults] setBool:p forKey:@"dlPaused"];
    [[NSUserDefaults standardUserDefaults] synchronize];
    if (_dl) mp_dl_set_paused(_dl, p);
    [self updateBackground];
}

- (int)qualityKbps
{
    NSNumber *n = [[NSUserDefaults standardUserDefaults] objectForKey:@"dlQuality"];
    return n ? [n intValue] : 320;
}
- (void)setQualityKbps:(int)k { [[NSUserDefaults standardUserDefaults] setInteger:k forKey:@"dlQuality"]; }

- (BOOL)aac { return [[NSUserDefaults standardUserDefaults] boolForKey:@"downloadAAC"]; }
- (void)setAac:(BOOL)on
{
    [[NSUserDefaults standardUserDefaults] setBool:on forKey:@"downloadAAC"];
    [[NSUserDefaults standardUserDefaults] synchronize];
}

- (BOOL)cellular { return [[NSUserDefaults standardUserDefaults] boolForKey:@"dlCellular"]; }
- (void)setCellular:(BOOL)on
{
    [[NSUserDefaults standardUserDefaults] setBool:on forKey:@"dlCellular"];
    [self updateGate];
}

- (NSUInteger)limitMB { return [[NSUserDefaults standardUserDefaults] integerForKey:@"dlLimitMB"] ?: 1024; }
- (void)setLimitMB:(NSUInteger)mb
{
    [[NSUserDefaults standardUserDefaults] setInteger:mb forKey:@"dlLimitMB"];
    [self applyLimits];
}

- (void)applyLimits
{
    _toldFull = NO;
    if (_dl) mp_dl_set_limits(_dl, (long long)self.limitMB << 20, RESERVE_BYTES);
}

#pragma mark - network policy

- (SCNetworkReachabilityFlags)flags
{
    SCNetworkReachabilityFlags f = 0;
    if (!_reach || !SCNetworkReachabilityGetFlags(_reach, &f)) return 0;
    return f;
}

- (BOOL)networkReachable { return !_reach || ([self flags] & kSCNetworkReachabilityFlagsReachable) != 0; }
- (BOOL)onCellular { return ([self flags] & kSCNetworkReachabilityFlagsIsWWAN) != 0; }

- (void)updateGate
{
    if (!_dl) return;
    MPConnection *c = [MPConnection shared];
    MPServer *srv = c.server;
    SCNetworkReachabilityFlags f = [self flags];
    BOOL allowed = !_expired && (f & kSCNetworkReachabilityFlagsReachable)
        && (!(f & kSCNetworkReachabilityFlagsIsWWAN) || self.cellular);
    NSString *sid = [MPDownloads serverId];
    // while the same server is being searched again, what is running goes on: a converted file could not be resumed
    if (c.probing && allowed && sid && [sid isEqualToString:_sid]) return;
    if (c.probing) srv = nil;
    BOOL moved = srv && _base && ![srv.base isEqualToString:_base];
    @synchronized (self) { _server = srv; _sid = sid; }
    if (moved && !c.betterRoute) mp_dl_set_server(_dl, NULL);     // the running request used the old address
    if (srv) _base = srv.base;
    mp_dl_set_server(_dl, srv && allowed ? [sid UTF8String] : NULL);
    if (srv && allowed) {
        mp_dl_kick(_dl);
        [self fetchCovers];
    }
}

- (void)connectionChanged
{
    [self updateGate];
    if ([MPConnection shared].server && ![MPConnection shared].probing) [self flushScrobbles];
    [self storeChanged];
}

#pragma mark - background (iOS 6)

// While music plays the app stays alive anyway. Otherwise ask for the background time iOS grants (about 10 minutes),
// then stop cleanly. No silent audio or other tricks.
- (void)updateBackground
{
    if (!_dl) return;
    UIApplication *app = [UIApplication sharedApplication];
    // with the screen locked iOS 6 may say "inactive" instead of "background"
    BOOL background = app.applicationState != UIApplicationStateActive, playing = [MPPlayback shared].playing;
    int pending = 0, status = mp_dl_status(_dl, &pending, NULL);
    BOOL working = status == MP_DL_RUNNING || status == MP_DL_RETRYING || status == MP_DL_HELD;
    if ((!background || playing) && _expired) { _expired = NO; [self updateGate]; }
    if (background && !playing && working && !_expired) {
        if (_task == UIBackgroundTaskInvalid) {
            _task = [app beginBackgroundTaskWithExpirationHandler:^{
                MPDiag(@"downloads: background time over, pausing");
                _expired = YES;
                [self updateGate];
                [self endTask];
            }];
        }
    } else [self endTask];
}

- (void)endTask
{
    if (_task == UIBackgroundTaskInvalid) return;
    [[UIApplication sharedApplication] endBackgroundTask:_task];
    _task = UIBackgroundTaskInvalid;
}

- (void)foreground
{
    _expired = NO;
    [self endTask];
    [self updateGate];
}

#pragma mark - changes

// any thread: coalesced, so that progress does not redraw the lists all the time
- (void)storeChanged
{
    if (__atomic_exchange_n(&_notifying, 1, __ATOMIC_ACQ_REL)) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 700 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        __atomic_store_n(&_notifying, 0, __ATOMIC_RELEASE);
        [self logFailures];
        [self updateBackground];
        [[NSNotificationCenter defaultCenter] postNotificationName:MPDownloadsChanged object:nil];
    });
}

// numbers only: nothing about what was being downloaded
- (void)logFailures
{
    int failed = 0, status = _dl ? mp_dl_status(_dl, NULL, &failed) : MP_DL_IDLE;
    // said once, until the limit changes or something is removed
    if ((status == MP_DL_FULL_LIMIT || status == MP_DL_FULL_DISK) && !_toldFull
        && [UIApplication sharedApplication].applicationState == UIApplicationStateActive) {
        _toldFull = YES;
        MPTell(L(status == MP_DL_FULL_LIMIT ? @"dl.status.limit" : @"dl.status.disk"));
    }
    if (failed > _failed) {
        NSMutableArray *entries = [NSMutableArray array];
        mp_dl_tracks(_dl, MPCollectTrack, (__bridge void *)entries);
        int error = 0;
        for (MPEntry *e in entries) if (e.state == MP_DL_FAILED) error = e.error;
        MPDiag(@"downloads: %d failed (last reason %d)", failed, error);
    }
    _failed = failed;
}

#pragma mark - download thread

- (int)resolve:(const mp_dl_item *)it into:(mp_dl_source *)out cancel:(int *)cancel
{
    MPServer *srv;
    NSString *sid;
    @synchronized (self) { srv = _server; sid = _sid; }
    if (!srv || ![sid isEqualToString:[NSString stringWithUTF8String:it->server]]) return 0;
    NSDictionary *t = MPUnpack([NSData dataWithBytes:it->meta length:it->meta_len]);
    if (![[t objectForKey:@"k"] isEqualToString:[NSString stringWithUTF8String:it->key]]) return -1;
    mp_track *tr = calloc(1, sizeof *tr);
    if (!tr) return 0;
    // AAC by what was chosen when the track was added; the refusals of this server are those streaming has met
    NSString *aacServer = it->converted == MP_DL_TO_AAC ? [NSString stringWithUTF8String:it->server] : nil;
    int r = MPResolveTrack(t, srv, it->converted ? it->kbps ?: 320 : 0, it->converted ? 1 : 0, 0, _session, aacServer,
                           tr, cancel);
    if (r == 1 && !it->converted == !tr->at_offset) {
        strlcpy(out->url, tr->url, sizeof out->url);
        strlcpy(out->headers, tr->headers, sizeof out->headers);
        out->aac = tr->codec == &mp_codec_aac_conv;
        // a converted file loses the tags: those of the original are saved with it
        int kind = 0;
        NSString *original = it->converted ? MPOriginalTagsURL(t, srv, &kind) : nil;
        if (original && [original lengthOfBytesUsingEncoding:NSUTF8StringEncoding] < sizeof out->tags_url) {
            strlcpy(out->tags_url, [original UTF8String], sizeof out->tags_url);
            out->tags = kind;
        }
    } else r = r == -2 ? 0 : -1;
    free(tr);
    return r;
}

#pragma mark - adding and removing

- (mp_dl_item)itemFor:(NSDictionary *)t server:(NSString *)sid aac:(BOOL)aac meta:(NSData **)meta
{
    mp_dl_item it;
    memset(&it, 0, sizeof it);
    int kbps = self.qualityKbps;
    const mp_codec *direct = MPDirectCodec(t, kbps);
    // an M4A file may keep its index at the end, which the decoder cannot read: it is converted
    if (direct == &mp_codec_m4a) direct = NULL;
    const char *ext = direct == &mp_codec_flac ? "flac" : direct == &mp_codec_aac ? "aac" : "mp3";
    strlcpy(it.server, [sid UTF8String] ?: "", sizeof it.server);
    strlcpy(it.key, [[t objectForKey:@"k"] UTF8String] ?: "", sizeof it.key);
    strlcpy(it.ext, ext, sizeof it.ext);
    it.converted = direct ? MP_DL_ORIGINAL : aac ? MP_DL_TO_AAC : MP_DL_TO_MP3;
    it.kbps = direct ? 0 : kbps ?: 320;
    it.size = direct ? [[t objectForKey:@"size"] longLongValue] : 0;
    it.duration_ms = [[t objectForKey:@"dur"] longLongValue];
    NSMutableDictionary *d = [t mutableCopy];
    [d setObject:sid forKey:@"sid"];
    NSString *thumb = [t objectForKey:@"thumb"];
    if ([thumb hasPrefix:@"/"]) {
        [d setObject:thumb forKey:@"rthumb"];
        [d setObject:[@"dl:" stringByAppendingString:MPSha1([NSString stringWithFormat:@"%@|%@", sid, thumb])] forKey:@"thumb"];
    }
    *meta = MPPack(d);
    it.meta = [*meta bytes];
    it.meta_len = [*meta length];
    return it;
}

- (void)add:(NSArray *)tracks collection:(NSDictionary *)coll server:(NSString *)sid
{
    BOOL aac = self.aac;                    // one format for the whole request
    dispatch_async(_work, ^{
        NSUInteger n = [tracks count];
        mp_dl_item *items = calloc(n, sizeof *items);
        NSMutableArray *keep = [NSMutableArray arrayWithCapacity:n];
        if (!items) return;
        for (NSUInteger i = 0; i < n; i++) {
            NSData *meta = nil;
            items[i] = [self itemFor:[tracks objectAtIndex:i] server:sid aac:aac meta:&meta];
            [keep addObject:meta];
        }
        BOOL ok;
        if (coll) {
            NSData *meta = nil;
            NSMutableDictionary *d = [coll mutableCopy];
            [d setObject:[NSString stringWithFormat:@"%lu", (unsigned long)n] forKey:@"count"];
            NSString *thumb = [coll objectForKey:@"thumb"];
            if ([thumb hasPrefix:@"/"]) {
                [d setObject:thumb forKey:@"rthumb"];
                [d setObject:[@"dl:" stringByAppendingString:MPSha1([NSString stringWithFormat:@"%@|%@", sid, thumb])]
                      forKey:@"thumb"];
            }
            [d setObject:sid forKey:@"sid"];
            meta = MPPack(d);
            ok = mp_dl_add_collection(_dl, [sid UTF8String], [MPCollectionKey(coll) UTF8String] ?: "",
                                      [meta bytes], [meta length], items, (int)n);
        } else ok = mp_dl_add(_dl, &items[0]);
        free(items);
        MPDiag(@"downloads: %lu tracks queued%@", (unsigned long)n, ok ? @"" : @" (refused)");
        MPMain(^{
            if (!ok) MPTell(L(@"dl.failedAdd"));
            [self fetchCovers];
            [self updateBackground];
        });
    });
}

- (void)fetch:(NSString *)path from:(NSUInteger)start into:(NSMutableArray *)tracks collection:(NSDictionary *)coll
       server:(NSString *)sid
{
    MPFetchPage(path, start, 200, ^(NSArray *items, NSArray *raw, long total, NSString *error) {
        if (!items) { MPTell(error ?: L(@"dl.failedAdd")); return; }
        if (![sid isEqualToString:[MPDownloads serverId]]) return;          // the server changed meanwhile
        float least = [[coll objectForKey:@"minRate"] floatValue];    // in case the server ignored the filter
        for (NSDictionary *d in items)
            if ([[d objectForKey:@"type"] isEqualToString:@"track"] && [[d objectForKey:@"rate"] floatValue] >= least)
                [tracks addObject:d];
        NSUInteger next = start + [raw count];
        if ([raw count] && (long)next < total && next < MAX_COLLECTION)
            [self fetch:path from:next into:tracks collection:coll server:sid];
        else if ([tracks count]) [self add:tracks collection:coll server:sid];
    });
}

- (void)download:(NSDictionary *)item
{
    NSString *sid = [MPDownloads serverId], *k = [item objectForKey:@"k"];
    if (!_dl || !sid || !MPValidId(k)) return;
    if ([[item objectForKey:@"type"] isEqualToString:@"track"]) {
        [self add:[NSArray arrayWithObject:item] collection:nil server:sid];
        return;
    }
    if (!MPCollectionKey(item)) return;
    NSString *path = [[item objectForKey:@"type"] isEqualToString:@"playlist"]
        ? [NSString stringWithFormat:@"/playlists/%@/items", k] : [NSString stringWithFormat:@"/library/metadata/%@/children", k];
    if ([item objectForKey:@"path"]) {                  // a list that is not a playlist of the server: Favorites
        NSString *section = [MPConnection shared].section;
        if (!section) { MPTell(L(@"dl.failedAdd")); return; }
        path = [[item objectForKey:@"path"] stringByReplacingOccurrencesOfString:@"{s}" withString:section];
    }
    [self fetch:path from:0 into:[NSMutableArray array] collection:item server:sid];
}

- (NSString *)sidOf:(NSDictionary *)item { return [item objectForKey:@"sid"] ?: [MPDownloads serverId]; }

- (void)remove:(NSDictionary *)item
{
    NSString *sid = [self sidOf:item], *coll = MPCollectionKey(item), *k = [item objectForKey:@"k"];
    if (!_dl || !sid || !k) return;
    _toldFull = NO;
    dispatch_async(_work, ^{
        if (coll) mp_dl_remove_collection(_dl, [sid UTF8String], [coll UTF8String]);
        else mp_dl_remove(_dl, [sid UTF8String], [k UTF8String]);
        [self pruneCovers];
        @synchronized (_parsedLock) { [_parsed removeAllObjects]; }
    });
}

- (void)removeAll
{
    if (!_dl) return;
    _toldFull = NO;
    dispatch_async(_work, ^{
        mp_dl_remove_all(_dl);
        [self pruneCovers];
        @synchronized (_parsedLock) { [_parsed removeAllObjects]; }
    });
}

- (void)retry { if (_dl) { mp_dl_retry(_dl); [self updateBackground]; } }

- (BOOL)contains:(NSDictionary *)item
{
    NSString *sid = [self sidOf:item], *coll = MPCollectionKey(item);
    if (!_dl || !sid) return NO;
    if (coll) return mp_dl_collection(_dl, [sid UTF8String], [coll UTF8String], NULL, NULL) > 0;
    mp_dl_info info;
    mp_dl_get(_dl, [sid UTF8String], [[item objectForKey:@"k"] UTF8String], &info);
    return info.state != MP_DL_NONE;
}

- (NSString *)markFor:(NSDictionary *)item
{
    NSString *sid = [self sidOf:item], *coll = MPCollectionKey(item);
    if (!_dl || !sid) return nil;
    if (coll) {
        int done = 0, failed = 0, n = mp_dl_collection(_dl, [sid UTF8String], [coll UTF8String], &done, &failed);
        if (!n) return nil;
        if (done == n) return @"✓";
        return [NSString stringWithFormat:@"%@%d/%d", failed ? @"! " : @"", done, n];
    }
    if (![[item objectForKey:@"type"] isEqualToString:@"track"]) return nil;
    mp_dl_info info;
    mp_dl_get(_dl, [sid UTF8String], [[item objectForKey:@"k"] UTF8String], &info);
    switch (info.state) {
        case MP_DL_DONE: return @"✓";
        case MP_DL_QUEUED: return @"…";
        case MP_DL_ACTIVE: return [NSString stringWithFormat:@"%d%%", info.percent];
        case MP_DL_FAILED: return @"!";
    }
    return nil;
}

#pragma mark - ratings

- (NSNumber *)storedRating:(NSString *)key server:(NSString *)sid
{
    NSMutableArray *found = [NSMutableArray array];
    if (!_dl || !key || !sid ||
        !mp_dl_meta(_dl, [sid UTF8String], [key UTF8String], MPCollectTrack, (__bridge void *)found)) return nil;
    NSDictionary *d = MPUnpack([[found lastObject] meta]);
    return d ? [NSNumber numberWithFloat:[[d objectForKey:@"rate"] floatValue]] : nil;
}

- (void)storeRating:(float)rating track:(NSString *)key server:(NSString *)sid
{
    if (!_dl || !key || !sid) return;
    dispatch_async(_work, ^{
        @autoreleasepool {
            float value = rating;
            int r = mp_dl_edit_meta(_dl, [sid UTF8String], [key UTF8String], MPRatedMeta, &value);
            if (r < 0) MPDiag(@"downloads: a rating cannot be saved");
            if (r > 0) @synchronized (_parsedLock) { [_parsed removeObjectForKey:[NSString stringWithFormat:@"%@/%@", sid, key]]; }
        }
    });
}

#pragma mark - the archive as lists

// the stored metadata of a track, parsed once
- (NSDictionary *)dictionaryFor:(MPEntry *)e
{
    NSString *k = [NSString stringWithFormat:@"%@/%@", e.sid, e.key];
    NSDictionary *d;
    @synchronized (_parsedLock) { d = [_parsed objectForKey:k]; }
    if (d) return d;
    d = MPUnpack(e.meta);
    if (![[d objectForKey:@"k"] isEqualToString:e.key] || ![d objectForKey:@"t"]) {
        // the record was lost and the file recovered: it can still be played
        NSString *codec = [e.ext isEqualToString:@"m4a"] ? @"aac" : e.ext;
        return [NSDictionary dictionaryWithObjectsAndKeys:@"track", @"type", e.key, @"k", e.sid, @"sid", L(@"dl.unknown"), @"t",
                @"", @"a", @"", @"al", @"", @"thumb", codec, @"codec", codec, @"cont",
                [NSNumber numberWithLongLong:e.duration], @"dur", nil];
    }
    @synchronized (_parsedLock) { [_parsed setObject:d forKey:k]; }
    return d;
}

- (NSArray *)collectionsOfType:(NSString *)type
{
    NSMutableArray *entries = [NSMutableArray array], *out = [NSMutableArray array];
    if (_dl) mp_dl_collections(_dl, MPCollectColl, (__bridge void *)entries);
    for (MPEntry *e in entries) {
        NSDictionary *d = MPUnpack(e.meta);
        if (![[d objectForKey:@"type"] isEqualToString:type] || ![d objectForKey:@"t"]) continue;
        if ([d objectForKey:@"minRate"]) {              // Favorites: named in the language now in use
            NSMutableDictionary *named = [d mutableCopy];
            [named setObject:L(@"home.favorites") forKey:@"t"];
            d = named;
        }
        [out addObject:d];
    }
    return out;
}

- (NSDictionary *)albumOf:(NSDictionary *)track
{
    NSString *k = [track objectForKey:@"pk"], *sid = [self sidOf:track];
    if (![k length] || !sid) return nil;
    for (NSDictionary *d in [self collectionsOfType:@"album"])
        if ([[d objectForKey:@"k"] isEqualToString:k] && [[d objectForKey:@"sid"] isEqualToString:sid]) return d;
    return nil;
}

- (NSArray *)singles
{
    NSMutableArray *entries = [NSMutableArray array], *out = [NSMutableArray array];
    if (_dl) mp_dl_tracks(_dl, MPCollectTrack, (__bridge void *)entries);
    for (MPEntry *e in entries) if (e.single) [out addObject:[self dictionaryFor:e]];
    return out;
}

- (NSArray *)allTracks
{
    NSMutableArray *entries = [NSMutableArray array], *out = [NSMutableArray array];
    if (_dl) mp_dl_tracks(_dl, MPCollectTrack, (__bridge void *)entries);
    for (MPEntry *e in entries) [out addObject:[self dictionaryFor:e]];
    return out;
}

+ (NSString *)foldedName:(NSString *)name
{
    char buf[256];
    mp_find_fold([name UTF8String], buf, sizeof buf);
    return [NSString stringWithUTF8String:buf] ?: @"";
}

- (NSArray *)tracksOf:(NSDictionary *)collection
{
    NSMutableArray *entries = [NSMutableArray array], *out = [NSMutableArray array];
    if ([[collection objectForKey:@"type"] isEqualToString:@"artist"]) {
        NSString *fold = [collection objectForKey:@"fold"];
        for (NSDictionary *t in [self allTracks])
            if ([[MPDownloads foldedName:[t objectForKey:@"a"]] isEqualToString:fold]) [out addObject:t];
        return out;
    }
    NSString *sid = [self sidOf:collection], *key = MPCollectionKey(collection);
    if (_dl && sid && key) mp_dl_members(_dl, [sid UTF8String], [key UTF8String], MPCollectTrack, (__bridge void *)entries);
    for (MPEntry *e in entries) [out addObject:[self dictionaryFor:e]];
    return out;
}

- (NSArray *)playable:(NSArray *)tracks
{
    NSMutableSet *done = [NSMutableSet set];
    if (_dl) mp_dl_tracks(_dl, MPCollectDone, (__bridge void *)done);
    NSString *current;
    @synchronized (self) { current = _sid; }
    NSMutableArray *a = [NSMutableArray array];
    for (NSDictionary *t in tracks)
        if ([done containsObject:[NSString stringWithFormat:@"%@/%@", [t objectForKey:@"sid"] ?: current, [t objectForKey:@"k"]]])
            [a addObject:t];
    return a;
}

- (BOOL)hasDownloads
{
    NSMutableArray *entries = [NSMutableArray array];
    if (_dl) mp_dl_tracks(_dl, MPCollectTrack, (__bridge void *)entries);
    for (MPEntry *e in entries) if (e.state == MP_DL_DONE) return YES;
    return NO;
}

- (unsigned)version { return _dl ? mp_dl_version(_dl) : 0; }
- (long long)usedBytes { return _dl ? mp_dl_usage(_dl) : 0; }

- (BOOL)hasFailures
{
    int failed = 0;
    if (_dl) mp_dl_status(_dl, NULL, &failed);
    return failed > 0;
}

- (NSString *)statusText
{
    int pending = 0, failed = 0, s = _dl ? mp_dl_status(_dl, &pending, &failed) : MP_DL_IDLE;
    NSString *what = nil;
    switch (s) {
        case MP_DL_RUNNING: what = L(@"dl.status.running"); break;
        case MP_DL_PAUSED: what = L(@"dl.status.paused"); break;
        case MP_DL_WAITING: what = [self networkReachable] && ([self flags] & kSCNetworkReachabilityFlagsIsWWAN) && !self.cellular
                                   ? L(@"dl.status.wifi") : L(@"dl.status.waiting"); break;
        case MP_DL_HELD: what = L(@"dl.status.held"); break;
        case MP_DL_RETRYING: what = L(@"dl.status.retrying"); break;
        case MP_DL_FULL_LIMIT: what = L(@"dl.status.limit"); break;
        case MP_DL_FULL_DISK: what = L(@"dl.status.disk"); break;
    }
    NSMutableArray *lines = [NSMutableArray array];
    if (what) [lines addObject:[NSString stringWithFormat:@"%@ — %@", what, MPPlural(@"tracks.count", pending)]];
    if (failed) [lines addObject:[NSString stringWithFormat:L(@"dl.status.failed"), failed]];
    [lines addObject:[NSString stringWithFormat:L(@"dl.used"), [self usedBytes] / 1048576.0]];
    return [lines componentsJoinedByString:@"\n"];
}

#pragma mark - playback

- (BOOL)localPath:(NSDictionary *)t path:(char *)path size:(size_t)cap ext:(char *)ext
{
    // tracks of the library carry no server: they are those of the current one
    NSString *sid = [t objectForKey:@"sid"];
    if (!sid) @synchronized (self) { sid = _sid; }
    return _dl && sid && mp_dl_path(_dl, [sid UTF8String], [[t objectForKey:@"k"] UTF8String], path, cap, ext);
}

- (BOOL)hasTrack:(NSDictionary *)t
{
    char path[1100], ext[8];
    return [self localPath:t path:path size:sizeof path ext:ext];
}

- (int)convertedKbps:(NSDictionary *)t
{
    NSString *sid = [t objectForKey:@"sid"];
    if (!sid) @synchronized (self) { sid = _sid; }
    return _dl && sid ? mp_dl_converted_kbps(_dl, [sid UTF8String], [[t objectForKey:@"k"] UTF8String]) : 0;
}

- (BOOL)resolveLocal:(NSDictionary *)t start:(long long)ms into:(mp_track *)out canFallBack:(BOOL)fallback
{
    char path[1100], ext[8];
    if (![self localPath:t path:path size:sizeof path ext:ext]) return NO;
    if (snprintf(out->url, sizeof out->url, "file:%s", path) >= (int)sizeof out->url) return NO;
    out->codec = !strcmp(ext, "flac") ? &mp_codec_flac : !strcmp(ext, "aac") ? &mp_codec_aac :
                 !strcmp(ext, "m4a") ? &mp_codec_m4a : &mp_codec_mp3;
    out->duration_ms = [[t objectForKey:@"dur"] longLongValue];
    out->fallback = fallback;
    // loudness saved with the download, then what the server said; the file's own tags come before both
    NSString *sid = [t objectForKey:@"sid"];
    if (!sid) @synchronized (self) { sid = _sid; }
    mp_dl_rg(_dl, [sid UTF8String], [[t objectForKey:@"k"] UTF8String], &out->rg);
    MPServerGains(t, &out->rg);
    if (!out->codec->seek && ms > 0) {
        mp_mp3_info m;
        out->positioned = 1;
        out->skip_ms = ms;
        // MP3 and AAC: start reading at the frame before the point wanted and drop only the rest
        mp_adts_info a;
        if (out->codec == &mp_codec_mp3 && mp_mp3_scan(path, ms > 100 ? ms - 100 : 0, &m)) {
            out->file_off = m.off;
            out->skip_ms = ms - m.off_ms;
        } else if (out->codec == &mp_codec_aac && mp_adts_scan(path, ms > 100 ? ms - 100 : 0, &a)) {
            out->file_off = a.off;
            out->skip_ms = ms - a.off_ms;
        }
    }
    return YES;
}

- (void)hold:(BOOL)hold { if (_dl) mp_dl_hold(_dl, hold); }

#pragma mark - artwork

+ (NSString *)coverPath:(NSString *)thumb
{
    NSString *h = [thumb hasPrefix:@"dl:"] ? [thumb substringFromIndex:3] : nil;
    if (!MPValidId(h)) return nil;
    return [[MPDownloadDir() stringByAppendingPathComponent:@"covers"] stringByAppendingPathComponent:h];
}

// thumb "dl:HASH" -> path on the server, for everything stored
- (NSDictionary *)covers:(NSString *)sid
{
    NSMutableArray *entries = [NSMutableArray array];
    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    mp_dl_tracks(_dl, MPCollectTrack, (__bridge void *)entries);
    mp_dl_collections(_dl, MPCollectColl, (__bridge void *)entries);
    for (MPEntry *e in entries) {
        NSDictionary *d = MPUnpack(e.meta);
        NSString *thumb = [d objectForKey:@"thumb"], *remote = [d objectForKey:@"rthumb"];
        if (thumb && remote && (!sid || [sid isEqualToString:e.sid])) [out setObject:remote forKey:thumb];
    }
    return out;
}

// the covers still missing, one at a time, only when downloading is allowed
- (void)fetchCovers
{
    MPServer *srv = [MPConnection shared].server;
    NSString *sid = [MPDownloads serverId];
    SCNetworkReachabilityFlags f = [self flags];
    if (!_dl || !srv || !sid || _expired || ((f & kSCNetworkReachabilityFlagsIsWWAN) && !self.cellular)) return;
    if (_fetchingCovers) { _moreCovers = YES; return; }
    _fetchingCovers = YES;
    _moreCovers = NO;
    dispatch_async(_covers, ^{
        @autoreleasepool {
            NSDictionary *all = [self covers:sid];
            for (NSString *thumb in all) {
                NSString *path = [MPDownloads coverPath:thumb];
                if (!path || [[NSFileManager defaultManager] fileExistsAtPath:path]) continue;
                NSString *url = [NSString stringWithFormat:@"%@/photo/:/transcode?width=600&height=600&minSize=1&upscale=1"
                                 "&format=jpeg&url=%@", srv.base, MPEscape([all objectForKey:thumb])];
                int status = 0;
                NSData *data = MPFetch(url, MPHeaders(srv.token), NULL, &status);
                if (data) [data writeToFile:path atomically:YES];
                else if (!status) break;                         // network: try again later
            }
            [self fetchLyrics:srv server:sid];
            MPMain(^{
                _fetchingCovers = NO;
                if (_moreCovers) [self fetchCovers];
            });
        }
    });
}

// the lyrics of what is stored, asked once: one file per track next to the artwork, empty = none.
// The records of the archive are not touched.
- (void)fetchLyrics:(MPServer *)srv server:(NSString *)sid
{
    NSMutableArray *entries = [NSMutableArray array];
    mp_dl_tracks(_dl, MPCollectTrack, (__bridge void *)entries);
    NSString *dir = [MPLyrics downloadDir];
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL];
    for (MPEntry *e in entries) {
        @autoreleasepool {
            if (![e.sid isEqualToString:sid]) continue;
            NSString *name = [MPLyrics keyFor:[NSDictionary dictionaryWithObject:e.key forKey:@"k"] server:sid];
            NSString *path = name ? [dir stringByAppendingPathComponent:name] : nil;
            if (!path || [fm fileExistsAtPath:path]) continue;
            // the list may be long: not a reason to go on over mobile data once Wi-Fi is left
            if (([self flags] & kSCNetworkReachabilityFlagsIsWWAN) && !self.cellular) break;
            NSData *data = nil;
            int r = [MPLyrics ask:srv key:e.key data:&data];
            if (r < 0) break;                                    // try again later
            [r ? data : [NSData data] writeToFile:path atomically:YES];
        }
    }
}

- (void)pruneLyrics
{
    NSMutableArray *entries = [NSMutableArray array];
    NSMutableSet *used = [NSMutableSet set];
    mp_dl_tracks(_dl, MPCollectTrack, (__bridge void *)entries);
    for (MPEntry *e in entries) {
        NSString *name = [MPLyrics keyFor:[NSDictionary dictionaryWithObject:e.key forKey:@"k"] server:e.sid];
        if (name) [used addObject:name];
    }
    NSString *dir = [MPLyrics downloadDir];
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *n in [fm contentsOfDirectoryAtPath:dir error:NULL])
        if (![used containsObject:n]) [fm removeItemAtPath:[dir stringByAppendingPathComponent:n] error:NULL];
}

- (void)pruneCovers
{
    [self pruneLyrics];
    NSDictionary *used = [self covers:nil];
    NSString *dir = [MPDownloadDir() stringByAppendingPathComponent:@"covers"];
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *n in [fm contentsOfDirectoryAtPath:dir error:NULL])
        if (![used objectForKey:[@"dl:" stringByAppendingString:n]])
            [fm removeItemAtPath:[dir stringByAppendingPathComponent:n] error:NULL];
}

#pragma mark - plays reported later

- (void)scrobble:(NSString *)key server:(NSString *)sid
{
    if (!MPValidId(key) || !MPValidId(sid)) return;
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    NSMutableArray *a = [NSMutableArray arrayWithArray:[d arrayForKey:@"dlScrobbles"] ?: [NSArray array]];
    [a addObject:[NSString stringWithFormat:@"%@/%@", sid, key]];
    while ([a count] > PENDING_SCROBBLES) [a removeObjectAtIndex:0];
    [d setObject:a forKey:@"dlScrobbles"];
    [d synchronize];
    [self flushScrobbles];
}

// one at a time. An entry leaves the list before it is sent, and goes back only if the request certainly never left:
// a play may be lost, it is not counted twice.
- (void)flushScrobbles
{
    MPServer *srv = [MPConnection shared].server;
    NSString *sid = [MPDownloads serverId];
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    if (_flushing || !srv || !sid || [MPConnection shared].probing || ![self networkReachable]) return;
    NSMutableArray *a = [NSMutableArray arrayWithArray:[d arrayForKey:@"dlScrobbles"] ?: [NSArray array]];
    NSString *entry = nil, *prefix = [sid stringByAppendingString:@"/"];
    for (NSString *s in a) if ([s isKindOfClass:[NSString class]] && [s hasPrefix:prefix]) { entry = s; break; }
    if (!entry) return;
    NSString *key = [entry substringFromIndex:[prefix length]];
    [a removeObjectAtIndex:[a indexOfObject:entry]];
    [d setObject:a forKey:@"dlScrobbles"];
    [d synchronize];
    if (!MPValidId(key)) return;
    _flushing = YES;
    NSString *url = [NSString stringWithFormat:@"%@/:/scrobble?identifier=com.plexapp.plugins.library&key=%@", srv.base, key];
    NSString *headers = MPHeaders(srv.token);
    MPRunNet(^{
        mp_netinfo info;
        mp_http *h = mp_http_open(MPNetCfg(), "PUT", [url UTF8String] ?: "", [headers UTF8String], NULL, 0, NULL, &info);
        BOOL unsent = !h && (info.err == MP_E_DNS || info.err == MP_E_CONNECT || info.err == MP_E_TLS || info.err == MP_E_VERIFY);
        if (h) {
            char buf[512];
            while (mp_http_read(h, buf, sizeof buf) > 0) { }
            mp_http_close(h);
        }
        MPMain(^{
            _flushing = NO;
            if (unsent) {
                NSMutableArray *b = [NSMutableArray arrayWithArray:[d arrayForKey:@"dlScrobbles"] ?: [NSArray array]];
                [b insertObject:entry atIndex:0];
                [d setObject:b forKey:@"dlScrobbles"];
                [d synchronize];
            } else [self flushScrobbles];
        });
    });
}
@end
