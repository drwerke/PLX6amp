// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
#import "MPHistory.h"
#import "MPConnection.h"
#import "MPDownloads.h"
#import "MPLanguage.h"
#import "MPPlayback.h"
#import "MPRow.h"
#import "MPTheme.h"
#include "mp_stats.h"

#define LIST_PAGE 50
#define LIST_MAX 3000           // rows kept in the list
#define STATS_PAGE 200
#define META_BATCH 100
#define TOP 15
#define ROWS_SMALL 10000        // plays counted on devices with 256 MB
#define ROWS_LARGE 50000

enum { MPWhoOwner, MPWhoShared, MPWhoUnknown };
enum { MPHistoryFine, MPHistoryDenied, MPHistoryFailed };

// main thread
static int sForgotten;          // counts the calls of MPHistoryForget: older results are thrown away
static BOOL sEveryone;          // the user accepted a history that may include other people's plays

static NSString *MPHistoryDir(void)
{
    return [[NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES) objectAtIndex:0]
            stringByAppendingPathComponent:@"history"];
}

void MPHistoryForget(void)
{
    sForgotten++;
    sEveryone = NO;
    [[NSFileManager defaultManager] removeItemAtPath:MPHistoryDir() error:NULL];
}

static NSDictionary *MPPlistRead(NSString *name)
{
    NSData *d = [NSData dataWithContentsOfFile:[MPHistoryDir() stringByAppendingPathComponent:name]];
    id p = d ? [NSPropertyListSerialization propertyListWithData:d options:0 format:NULL error:NULL] : nil;
    return [p isKindOfClass:[NSDictionary class]] ? p : nil;
}

static void MPPlistWrite(NSString *name, NSDictionary *d)
{
    [[NSFileManager defaultManager] createDirectoryAtPath:MPHistoryDir() withIntermediateDirectories:YES
                                               attributes:nil error:NULL];
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:d format:NSPropertyListBinaryFormat_v1_0 options:0 error:NULL];
    [data writeToFile:[MPHistoryDir() stringByAppendingPathComponent:name] atomically:YES];
}

// server and library the data on screen or on disk belongs to; nil while unknown
static NSString *MPSignature(void)
{
    MPConnection *c = [MPConnection shared];
    if (!c.record || !c.section) return nil;
    NSString *machine = [c.record objectForKey:@"machine"];
    if (![machine length]) machine = [NSString stringWithFormat:@"manual-%lu", (unsigned long)[c.server.base hash]];
    return [NSString stringWithFormat:@"%@|%@", machine, c.section];
}

// whether stored data is of this server and library; before connecting, the library may not be known yet
static BOOL MPSameSource(NSString *signature)
{
    MPConnection *c = [MPConnection shared];
    if (!signature || !c.record) return NO;
    if (c.section) return [signature isEqualToString:MPSignature()];
    NSString *machine = [c.record objectForKey:@"machine"], *section = [c.record objectForKey:@"section"];
    return [machine length] && [signature hasPrefix:[machine stringByAppendingString:@"|"]] &&
           (!section || [signature hasSuffix:[@"|" stringByAppendingString:section]]);
}

// what a request needs, taken on the main thread
@interface MPHistoryJob : NSObject {
@public
    int cancel;
    NSString *base, *headers, *section, *account, *signature;
    int who, forgotten;
}
@end
@implementation MPHistoryJob
@end

static MPHistoryJob *MPNewJob(void)
{
    MPConnection *c = [MPConnection shared];
    MPServer *srv = c.server;
    if (!srv || !c.section) return nil;
    MPHistoryJob *j = [MPHistoryJob new];
    j->base = srv.base;
    j->headers = MPHeaders(srv.token);
    j->section = c.section;
    j->account = c.accountToken;
    j->signature = MPSignature();
    j->who = -1;
    j->forgotten = sForgotten;
    return j;
}

#pragma mark - requests (network thread)

// Whose history the server gives. The owner of a server sees every account and is account 1 there; anyone else is only
// given their own plays. The account service says which of the two this is; its last answer is kept for when it cannot
// be reached.
static int MPWho(MPHistoryJob *j)
{
    if (![j->account length]) return MPWhoUnknown;
    id json = MPRequestCancel(@"server (identity)", @"GET", [j->base stringByAppendingString:@"/identity"],
                              MPHeaders(nil), &j->cancel, NULL);
    NSString *machine = MPStr(MPGet(MPGet(json, @"MediaContainer"), @"machineIdentifier"));
    if (![machine length]) return MPWhoUnknown;
    id list = MPRequestCancel(@"clients.plex.tv", @"GET", @"https://clients.plex.tv/api/v2/resources?includeHttps=1&includeRelay=1",
                              MPHeaders(j->account), &j->cancel, NULL);
    for (id r in MPArray(list))
        if ([MPStr(MPGet(r, @"clientIdentifier")) isEqualToString:machine] && MPGet(r, @"owned")) {
            int who = [MPGet(r, @"owned") boolValue] ? MPWhoOwner : MPWhoShared;
            MPPlistWrite(@"who.plist", [NSDictionary dictionaryWithObject:[NSNumber numberWithInt:who] forKey:machine]);
            return who;
        }
    NSNumber *kept = list ? nil : [MPPlistRead(@"who.plist") objectForKey:machine];
    return kept ? [kept intValue] : MPWhoUnknown;
}

// one page of the history of the library, newest first. Returns MPHistory*; `count` receives the rows the server sent,
// some of which may have been left out of `rows` (not music, another library, another account).
static int MPHistoryPage(MPHistoryJob *j, NSUInteger start, NSUInteger size, NSArray **rows, NSUInteger *count, long *total,
                         NSString **error)
{
    NSString *url = [NSString stringWithFormat:@"%@/status/sessions/history/all?sort=viewedAt:desc&librarySectionID=%@%@",
                     j->base, j->section, j->who == MPWhoOwner ? @"&accountID=1" : @""];
    NSString *headers = [j->headers stringByAppendingFormat:
                         @"X-Plex-Container-Start: %lu\r\nX-Plex-Container-Size: %lu\r\n", (unsigned long)start, (unsigned long)size];
    int status = 0;
    id json = MPRequestCancel(@"server (history)", @"GET", url, headers, &j->cancel, &status);
    if (!json) {
        if (status == 401 || status == 403 || status == 404) return MPHistoryDenied;
        *error = status && status != 200 ? [NSString stringWithFormat:@"HTTP %d", status] : L(@"err.connect");
        return MPHistoryFailed;
    }
    NSDictionary *mc = MPGet(json, @"MediaContainer");
    NSArray *raw = MPArray(MPGet(mc, @"Metadata"));
    NSMutableArray *out = [NSMutableArray array];
    NSString *account = nil;
    for (id m in raw) {
        NSString *type = MPStr(MPGet(m, @"type")), *lib = MPStr(MPGet(m, @"librarySectionID"));
        NSString *who = MPStr(MPGet(m, @"accountID"));
        if ([type length] && ![type isEqualToString:@"track"]) continue;
        if ([lib length] && ![lib isEqualToString:j->section]) continue;
        if (j->who == MPWhoOwner && [who length] && ![who isEqualToString:@"1"]) continue;
        // "only their own" did not hold: better not to show anything without asking
        if (j->who == MPWhoShared && [who length]) {
            if (account && ![account isEqualToString:who]) j->who = MPWhoUnknown;
            account = who;
        }
        [out addObject:m];
    }
    *rows = out;
    *count = [raw count];
    *total = [MPStr(MPGet(mc, @"totalSize")) intValue];
    return MPHistoryFine;
}

// the rating key of the track, album ("parent") or artist ("grandparent") of a history row, or ""
static NSString *MPRowKey(id m, NSString *prefix)
{
    NSString *k = MPStr(MPGet(m, [prefix length] ? [prefix stringByAppendingString:@"RatingKey"] : @"ratingKey"));
    if (!MPSafeKey(k)) k = [MPStr(MPGet(m, [prefix length] ? [prefix stringByAppendingString:@"Key"] : @"key")) lastPathComponent];
    return MPSafeKey(k) ? k : @"";
}

// metadata of up to META_BATCH items; items no longer on the server are simply absent. NO = the request failed
static BOOL MPMetadata(MPHistoryJob *j, NSArray *keys, NSMutableDictionary *into)
{
    if (![keys count]) return YES;
    int status = 0;
    id json = MPRequestCancel(@"server (metadata)", @"GET", [NSString stringWithFormat:@"%@/library/metadata/%@", j->base,
                              [keys componentsJoinedByString:@","]], j->headers, &j->cancel, &status);
    if (!json) return status == 404;                     // none of them is there any more
    for (id m in MPArray(MPGet(MPGet(json, @"MediaContainer"), @"Metadata"))) {
        NSDictionary *d = MPItemFromMetadata(m);
        if (d) [into setObject:d forKey:[d objectForKey:@"k"]];
    }
    return YES;
}

// a row for the list; "gone" = no longer on the server, it cannot be played. Always a new object: the same track
// appears once per play.
static NSMutableDictionary *MPRowFor(NSDictionary *item, id history)
{
    if (item) return [item mutableCopy];
    NSString *artist = MPStr(MPGet(history, @"originalTitle"));
    if (![artist length]) artist = MPStr(MPGet(history, @"grandparentTitle"));
    return [NSMutableDictionary dictionaryWithObjectsAndKeys:@"gone", @"type", MPStr(MPGet(history, @"title")), @"t",
            artist, @"a", @"", @"thumb", nil];
}

static NSString *MPDateText(long long at, NSDateFormatterStyle date, NSDateFormatterStyle time)
{
    NSDateFormatter *f = [NSDateFormatter new];
    f.locale = [[NSLocale alloc] initWithLocaleIdentifier:[MPLanguage activeCode]];
    f.dateStyle = date;
    f.timeStyle = time;
    return [f stringFromDate:[NSDate dateWithTimeIntervalSince1970:at]];
}

// shows the second line of a row built by MPTableController with our own text
static void MPRowText(UITableViewCell *cell, NSDictionary *d, NSString *sub, NSString *detail)
{
    BOOL gone = [[d objectForKey:@"type"] isEqualToString:@"gone"];
    NSString *thumb = [d objectForKey:@"thumb"], *type = [d objectForKey:@"type"];
    NSString *mark = [[MPDownloads shared] markFor:d];
    if (mark) detail = detail ? [NSString stringWithFormat:@"%@  %@", mark, detail] : mark;
    BOOL current = !gone && [[d objectForKey:@"k"] isEqualToString:[[[MPPlayback shared] currentTrack] objectForKey:@"k"]];
    [(MPRow *)cell setTitle:[d objectForKey:@"t"]
                   subtitle:gone ? [NSString stringWithFormat:@"%@ · %@", L(@"history.gone"), sub] : sub
                     detail:detail thumb:thumb number:nil
                placeholder:[type isEqualToString:@"artist"] ? @"artist" : @"disc" current:current];
}

#pragma mark - statistics

// the bars of the graph; the first and last dates are written under them
@interface MPChartView : UIView
@property (nonatomic, strong) NSArray *bars;        // [year, month, day, plays]
@property (nonatomic) int unit;                     // MP_BAR_*
@end

@implementation MPChartView
- (NSString *)labelFor:(NSArray *)b
{
    int y = [[b objectAtIndex:0] intValue], m = [[b objectAtIndex:1] intValue], d = [[b objectAtIndex:2] intValue];
    if (_unit == MP_BAR_YEAR) return [NSString stringWithFormat:@"%d", y];
    NSDateComponents *c = [NSDateComponents new];
    c.year = y; c.month = m; c.day = d; c.hour = 12;
    NSCalendar *cal = [[NSCalendar alloc] initWithCalendarIdentifier:NSGregorianCalendar];
    NSDateFormatter *f = [NSDateFormatter new];
    NSLocale *locale = [[NSLocale alloc] initWithLocaleIdentifier:[MPLanguage activeCode]];
    f.locale = locale;
    f.dateFormat = [NSDateFormatter dateFormatFromTemplate:_unit == MP_BAR_DAY ? @"dMMM" : @"MMMyy" options:0 locale:locale];
    return [f stringFromDate:[cal dateFromComponents:c]];
}

- (void)drawRect:(CGRect)rect
{
    CGContextRef c = UIGraphicsGetCurrentContext();
    CGContextSetFillColorWithColor(c, MPBackColor().CGColor);
    CGContextFillRect(c, self.bounds);
    NSUInteger n = [_bars count];
    if (!n) return;
    long most = 0;
    for (NSArray *b in _bars) most = MAX(most, [[b objectAtIndex:3] longValue]);
    CGFloat w = self.bounds.size.width, h = self.bounds.size.height, top = 16, base = h - 18, step = w / n;
    UIFont *font = [UIFont systemFontOfSize:11];
    [MPSubColor() set];
    [MPPlural(@"history.plays", most) drawAtPoint:CGPointMake(0, 0) withFont:font];
    CGContextSetFillColorWithColor(c, MPLineColor().CGColor);
    CGContextFillRect(c, CGRectMake(0, top, w, 1));
    CGContextFillRect(c, CGRectMake(0, base, w, 1));
    CGContextSetFillColorWithColor(c, MPAccentColor().CGColor);
    for (NSUInteger i = 0; i < n && most > 0; i++) {
        long v = [[[_bars objectAtIndex:i] objectAtIndex:3] longValue];
        if (!v) continue;
        CGFloat bh = MAX(1, floor((base - top - 1) * v / most));
        CGContextFillRect(c, CGRectMake(floor(i * step) + 1, base - bh, MAX(1, floor(step) - 2), bh));
    }
    [MPSubColor() set];
    [[self labelFor:[_bars objectAtIndex:0]] drawAtPoint:CGPointMake(0, base + 3) withFont:font];
    NSString *last = [self labelFor:[_bars lastObject]];
    [last drawAtPoint:CGPointMake(w - [last sizeWithFont:font].width, base + 3) withFont:font];
}
@end

static long MPRowLimit(void)
{
    return [NSProcessInfo processInfo].physicalMemory < 400 * 1024 * 1024ULL ? ROWS_SMALL : ROWS_LARGE;
}

// reads the history and counts it. Returns MPHistory*; `result` is a property list.
static int MPComputeStats(MPHistoryJob *j, int period, BOOL everyone, NSDictionary **result, NSString **error, void (^progress)(NSString *))
{
    long long now = (long long)[[NSDate date] timeIntervalSince1970];
    long limit = MPRowLimit();
    mp_stats *s = mp_stats_new(now, period, limit, limit);
    if (!s) { *error = L(@"err.generic"); return MPHistoryFailed; }
    long long since = mp_stats_since(now, period);
    NSUInteger start = 0;
    BOOL done = NO, capped = NO;
    int who = j->who, outcome = MPHistoryFine;
    while (!done && !j->cancel) {
        @autoreleasepool {
            NSArray *rows = nil;
            NSUInteger count = 0;
            long total = 0;
            outcome = MPHistoryPage(j, start, STATS_PAGE, &rows, &count, &total, error);
            if (outcome != MPHistoryFine) break;
            if (j->who != who && !everyone) break;         // another account showed up
            NSUInteger older = 0;
            for (id m in rows) {
                NSString *album = MPRowKey(m, @"parent"), *artist = MPRowKey(m, @"grandparent"), *key = MPRowKey(m, @"");
                NSString *hid = MPStr(MPGet(m, @"historyKey")), *at = MPStr(MPGet(m, @"viewedAt"));
                if (![hid length]) hid = [NSString stringWithFormat:@"%@/%@", at, key];
                mp_play p = {
                    .at = [at longLongValue], .id = [hid UTF8String], .track_key = [key UTF8String],
                    .title = [MPStr(MPGet(m, @"title")) UTF8String], .thumb = [MPStr(MPGet(m, @"thumb")) UTF8String],
                    .artist_key = [artist UTF8String], .artist = [MPStr(MPGet(m, @"grandparentTitle")) UTF8String],
                    .artist_thumb = [MPStr(MPGet(m, @"grandparentThumb")) UTF8String], .album_key = [album UTF8String],
                    .album = [MPStr(MPGet(m, @"parentTitle")) UTF8String],
                    .album_thumb = [MPStr(MPGet(m, @"parentThumb")) UTF8String]
                };
                int added = mp_stats_add(s, &p);
                if (added == MP_ADD_OLD) older++;
                if (added == MP_ADD_FULL) { capped = done = YES; break; }
            }
            start += count;
            // newest first: a page entirely before the period ends the reading
            if (!count || (total > 0 ? (long)start >= total : count < STATS_PAGE) || (since && older && older == [rows count]))
                done = YES;
            progress([NSString stringWithFormat:L(@"history.reading"), mp_stats_plays(s)]);
        }
    }
    if (outcome != MPHistoryFine || j->cancel || !done) { mp_stats_free(s); return outcome; }

    // track lengths (the history does not carry them) and the playable items of the first places
    mp_stats_entry top[TOP];
    int n = mp_stats_top(s, MP_STATS_TRACK, top, TOP);
    NSMutableSet *wanted = [NSMutableSet set];
    for (int i = 0; i < n; i++) if (*top[i].key) [wanted addObject:[NSString stringWithUTF8String:top[i].key]];
    NSMutableDictionary *kept = [NSMutableDictionary dictionary];
    long distinct = mp_stats_distinct(s, MP_STATS_TRACK);
    for (long i = 0; i < distinct && !j->cancel; ) {
        @autoreleasepool {
            NSMutableArray *keys = [NSMutableArray array], *places = [NSMutableArray array];
            for (; i < distinct && [keys count] < META_BATCH; i++) {
                NSString *k = [NSString stringWithUTF8String:mp_stats_key(s, MP_STATS_TRACK, i)];
                if (!MPSafeKey(k)) continue;
                [keys addObject:k];
                [places addObject:[NSNumber numberWithLong:i]];
            }
            NSMutableDictionary *found = [NSMutableDictionary dictionary];
            if (!MPMetadata(j, keys, found)) {
                if (!j->cancel) *error = L(@"err.connect");
                mp_stats_free(s);
                return MPHistoryFailed;
            }
            for (NSUInteger k = 0; k < [keys count]; k++) {
                NSDictionary *d = [found objectForKey:[keys objectAtIndex:k]];
                if (!d) continue;
                mp_stats_duration(s, [[places objectAtIndex:k] longValue], [[d objectForKey:@"dur"] longLongValue]);
                if ([wanted containsObject:[keys objectAtIndex:k]]) [kept setObject:d forKey:[keys objectAtIndex:k]];
            }
            progress([NSString stringWithFormat:L(@"history.lengths"), i, distinct]);
        }
    }
    if (j->cancel) { mp_stats_free(s); return MPHistoryFine; }

    long unknown = 0;
    long long ms = mp_stats_ms(s, &unknown);
    NSMutableDictionary *r = [NSMutableDictionary dictionaryWithObjectsAndKeys:
        j->signature, @"signature", [NSNumber numberWithLongLong:now], @"date",
        [NSNumber numberWithLong:mp_stats_plays(s)], @"plays", [NSNumber numberWithLong:mp_stats_days(s)], @"days",
        [NSNumber numberWithLong:distinct], @"tracks", [NSNumber numberWithLong:mp_stats_distinct(s, MP_STATS_ARTIST)], @"artists",
        [NSNumber numberWithLong:mp_stats_distinct(s, MP_STATS_ALBUM)], @"albums",
        [NSNumber numberWithLongLong:ms], @"ms", [NSNumber numberWithLong:unknown], @"unknown",
        [NSNumber numberWithBool:capped], @"capped", [NSNumber numberWithBool:mp_stats_partial(s)], @"partial",
        [NSNumber numberWithBool:j->who == MPWhoUnknown], @"everyone", nil];
    mp_bar bars[64];
    int unit = 0, nb = mp_stats_bars(s, bars, 64, &unit);
    NSMutableArray *b = [NSMutableArray array];
    for (int i = 0; i < nb; i++)
        [b addObject:[NSArray arrayWithObjects:[NSNumber numberWithInt:bars[i].year], [NSNumber numberWithInt:bars[i].month],
                      [NSNumber numberWithInt:bars[i].day], [NSNumber numberWithLong:bars[i].plays], nil]];
    [r setObject:b forKey:@"bars"];
    [r setObject:[NSNumber numberWithInt:unit] forKey:@"unit"];
    static NSString *const types[] = { @"track", @"artist", @"album" };
    for (int kind = 0; kind < MP_STATS_KINDS; kind++) {
        n = mp_stats_top(s, kind, top, TOP);
        NSMutableArray *a = [NSMutableArray array];
        for (int i = 0; i < n; i++) {
            NSString *key = [NSString stringWithUTF8String:top[i].key] ?: @"";
            NSString *title = [NSString stringWithUTF8String:top[i].title] ?: @"";
            NSString *sub = [NSString stringWithUTF8String:top[i].sub] ?: @"";
            NSString *thumb = [NSString stringWithUTF8String:top[i].thumb] ?: @"";
            NSDictionary *item = kind == MP_STATS_TRACK ? [kept objectForKey:key] : nil;
            NSMutableDictionary *d = item ? [item mutableCopy] : [NSMutableDictionary dictionaryWithObjectsAndKeys:
                kind != MP_STATS_TRACK && MPSafeKey(key) ? types[kind] : @"gone", @"type", title, @"t", sub, @"a",
                thumb, @"thumb", @"", @"year", nil];
            if (![[d objectForKey:@"type"] isEqualToString:@"gone"]) [d setObject:key forKey:@"k"];
            [d setObject:[NSNumber numberWithLong:top[i].plays] forKey:@"plays"];
            [a addObject:d];
        }
        [r setObject:a forKey:[NSString stringWithFormat:@"top%d", kind]];
    }
    mp_stats_free(s);
    *result = r;
    return MPHistoryFine;
}

@interface MPStatsController : MPTableController
@end

@implementation MPStatsController {
    UISegmentedControl *_period;
    UILabel *_summary;
    MPChartView *_chart;
    UIButton *_footer;
    NSDictionary *_data;
    MPHistoryJob *_job;
    NSString *_status, *_signature;
    BOOL _ask;                      // waiting for the user to accept other people's plays
}

- (id)init
{
    if ((self = [super initWithStyle:UITableViewStylePlain])) self.title = L(@"history.stats");
    return self;
}

- (void)dealloc { if (_job) _job->cancel = 1; }

- (void)viewDidLoad
{
    [super viewDidLoad];
    CGFloat w = self.view.bounds.size.width;
    UIView *h = [[UIView alloc] initWithFrame:CGRectMake(0, 0, w, 262)];
    h.backgroundColor = MPBackColor();
    _period = [[UISegmentedControl alloc] initWithItems:[NSArray arrayWithObjects:L(@"history.week"), L(@"history.month"),
                                                         L(@"history.year"), L(@"history.all"), nil]];
    _period.segmentedControlStyle = UISegmentedControlStyleBar;
    _period.tintColor = [UIColor colorWithWhite:0.25 alpha:1];
    [_period setTitleTextAttributes:[NSDictionary dictionaryWithObject:[UIFont boldSystemFontOfSize:11] forKey:UITextAttributeFont]
                           forState:UIControlStateNormal];
    _period.frame = CGRectMake(10, 9, w - 20, 30);
    _period.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    NSInteger p = [[NSUserDefaults standardUserDefaults] integerForKey:@"statsPeriod"];
    _period.selectedSegmentIndex = p >= 0 && p <= MP_PERIOD_ALL ? p : 0;
    [_period addTarget:self action:@selector(periodChanged) forControlEvents:UIControlEventValueChanged];
    [h addSubview:_period];
    _summary = MPLabel(CGRectMake(10, 44, w - 20, 100), 13, NO, MPTextColor());
    _summary.numberOfLines = 6;
    _summary.adjustsFontSizeToFitWidth = YES;
    _summary.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    [h addSubview:_summary];
    _chart = [[MPChartView alloc] initWithFrame:CGRectMake(10, 150, w - 20, 106)];
    _chart.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    _chart.contentMode = UIViewContentModeRedraw;
    _chart.opaque = YES;
    [h addSubview:_chart];
    self.tableView.tableHeaderView = h;
    _footer = [UIButton buttonWithType:UIButtonTypeCustom];
    _footer.frame = CGRectMake(0, 0, w, 96);
    _footer.titleLabel.font = [UIFont systemFontOfSize:13];
    _footer.titleLabel.numberOfLines = 0;
    _footer.titleLabel.textAlignment = NSTextAlignmentCenter;
    _footer.contentEdgeInsets = UIEdgeInsetsMake(6, 10, 6, 10);
    [_footer setTitleColor:MPSubColor() forState:UIControlStateNormal];
    [_footer addTarget:self action:@selector(footerTapped) forControlEvents:UIControlEventTouchUpInside];
    self.tableView.tableFooterView = _footer;
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
        initWithBarButtonSystemItem:UIBarButtonSystemItemRefresh target:self action:@selector(compute)];
    [self showPeriod];
}

- (void)connectionReady { if (![_signature isEqualToString:MPSignature()] || (!_data && !_job && !_status)) [self showPeriod]; }

- (NSString *)cacheName { return [NSString stringWithFormat:@"stats-%d.plist", (int)_period.selectedSegmentIndex]; }

- (void)stop
{
    if (_job) _job->cancel = 1;
    _job = nil;
}

- (void)periodChanged
{
    [[NSUserDefaults standardUserDefaults] setInteger:_period.selectedSegmentIndex forKey:@"statsPeriod"];
    [self showPeriod];
}

// what is on disk for this period, computed now if there is nothing
- (void)showPeriod
{
    [self stop];
    _signature = MPSignature();
    _status = nil;
    _ask = NO;
    NSDictionary *d = MPPlistRead([self cacheName]);
    _data = MPSameSource([d objectForKey:@"signature"]) ? d : nil;
    [self show];
    if (!_data) [self compute];
}

- (void)footerTapped
{
    if (_job) { [self stop]; _status = L(@"history.cancelled"); [self show]; return; }
    if (_ask) sEveryone = YES;
    [self compute];
}

- (void)compute
{
    [self stop];
    MPHistoryJob *j = MPNewJob();
    if (!j) { _status = [NSString stringWithFormat:@"%@\n%@", [MPConnection shared].status, L(@"tapRetry")]; [self show]; return; }
    _job = j;
    _ask = NO;
    _signature = j->signature;
    _status = L(@"loading");
    [self show];
    int period = (int)_period.selectedSegmentIndex;
    NSString *name = [self cacheName];
    BOOL everyone = sEveryone;
    __weak MPStatsController *weak = self;
    MPRunNet(^{
        j->who = MPWho(j);
        NSDictionary *result = nil;
        NSString *error = nil;
        int outcome = MPHistoryFine;
        if (j->who != MPWhoUnknown || everyone)
            outcome = MPComputeStats(j, period, everyone, &result, &error, ^(NSString *text) {
                MPMain(^{
                    MPStatsController *me = weak;
                    if (!me) j->cancel = 1;
                    else if (me->_job == j) { me->_status = text; [me showStatus]; }
                });
            });
        MPMain(^{
            MPStatsController *me = weak;
            if (!me || me->_job != j || j->forgotten != sForgotten) return;
            me->_job = nil;
            me->_status = nil;
            if (result) {
                me->_data = result;
                MPPlistWrite(name, result);
            } else if (outcome == MPHistoryDenied) {
                me->_data = nil;
                me->_status = L(@"history.denied");
            } else if (outcome == MPHistoryFailed)
                me->_status = [NSString stringWithFormat:@"%@\n%@", error ?: L(@"err.generic"), L(@"tapRetry")];
            else if (j->who == MPWhoUnknown && !sEveryone) {
                me->_ask = YES;
                me->_data = nil;
                me->_status = L(@"history.ask");
            }
            [me show];
        });
    });
}

// the footer: what is going on, or what the numbers mean
- (void)showStatus
{
    NSString *t = _status;
    if (_job) t = [NSString stringWithFormat:@"%@\n%@", _status, L(@"history.tapCancel")];
    else if (!t && _data) {
        NSMutableArray *notes = [NSMutableArray array];
        [notes addObject:[NSString stringWithFormat:L(@"history.updated"),
            MPDateText([[_data objectForKey:@"date"] longLongValue], NSDateFormatterShortStyle, NSDateFormatterShortStyle)]];
        [notes addObject:L(@"history.estimate")];
        long unknown = [[_data objectForKey:@"unknown"] longValue];
        if (unknown) [notes addObject:MPPlural(@"history.unknown", unknown)];
        if ([[_data objectForKey:@"capped"] boolValue])
            [notes addObject:[NSString stringWithFormat:L(@"history.capped"), [[_data objectForKey:@"plays"] longValue]]];
        if ([[_data objectForKey:@"partial"] boolValue]) [notes addObject:L(@"history.partial")];
        if ([[_data objectForKey:@"everyone"] boolValue]) [notes addObject:L(@"history.everyone")];
        t = [notes componentsJoinedByString:@"\n"];
    }
    [_footer setTitle:t ?: @"" forState:UIControlStateNormal];
    CGRect f = _footer.frame;
    CGFloat height = 24 + [t sizeWithFont:_footer.titleLabel.font constrainedToSize:CGSizeMake(f.size.width - 20, 600)].height;
    if (fabs(height - f.size.height) > 1) {
        f.size.height = height;
        _footer.frame = f;
        self.tableView.tableFooterView = _footer;
    }
}

- (void)show
{
    NSString *text = @"";
    if (_data) {
        long long minutes = [[_data objectForKey:@"ms"] longLongValue] / 60000;
        text = [NSString stringWithFormat:@"%@\n%@\n%@\n%@\n%@\n%@",
            MPPlural(@"history.plays", [[_data objectForKey:@"plays"] longValue]),
            [NSString stringWithFormat:L(@"history.time"), (long)(minutes / 60), (long)(minutes % 60)],
            MPPlural(@"history.days", [[_data objectForKey:@"days"] longValue]),
            MPPlural(@"tracks.count", [[_data objectForKey:@"tracks"] longValue]),
            [NSString stringWithFormat:L(@"history.artistCount"), [[_data objectForKey:@"artists"] longValue]],
            [NSString stringWithFormat:L(@"history.albumCount"), [[_data objectForKey:@"albums"] longValue]]];
    }
    _summary.text = text;
    _chart.unit = [[_data objectForKey:@"unit"] intValue];
    _chart.bars = [_data objectForKey:@"bars"];
    [_chart setNeedsDisplay];
    [self showStatus];
    [self.tableView reloadData];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv { return MP_STATS_KINDS; }
- (NSArray *)itemsInSection:(NSInteger)s { return [_data objectForKey:[NSString stringWithFormat:@"top%d", (int)s]] ?: [NSArray array]; }
- (NSString *)tableView:(UITableView *)tv titleForHeaderInSection:(NSInteger)s
{
    return [[self itemsInSection:s] count]
        ? L(s == MP_STATS_TRACK ? @"history.topTracks" : s == MP_STATS_ARTIST ? @"history.topArtists" : @"history.topAlbums") : nil;
}

- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip
{
    UITableViewCell *c = [super tableView:tv cellForRowAtIndexPath:ip];
    NSDictionary *d = [[self itemsInSection:ip.section] objectAtIndex:ip.row];
    NSString *plays = MPPlural(@"history.plays", [[d objectForKey:@"plays"] longValue]);
    NSString *artist = [d objectForKey:@"a"];
    MPRowText(c, d, [artist length] ? [NSString stringWithFormat:@"%@ · %@", plays, artist] : plays, nil);
    return c;
}

- (void)open:(NSDictionary *)d in:(NSArray *)items
{
    if (![[d objectForKey:@"type"] isEqualToString:@"gone"]) [super open:d in:items];
}

- (void)showActions:(NSDictionary *)d
{
    if (![[d objectForKey:@"type"] isEqualToString:@"gone"]) [super showActions:d];
}
@end

#pragma mark - history

@implementation MPHistoryController {
    NSMutableArray *_days;          // {day, at, rows}
    NSMutableDictionary *_known;    // rating key -> item, or NSNull when no longer on the server
    NSUInteger _offset, _count;
    BOOL _more, _loading, _denied, _ask;
    MPHistoryJob *_job;
    NSString *_error, *_signature;
    UIButton *_footer;
    UILabel *_note;
    CFAbsoluteTime _loadedAt;
}

- (id)init
{
    if ((self = [super initWithStyle:UITableViewStylePlain])) {
        self.title = L(@"menu.history");
        _days = [NSMutableArray array];
        _known = [NSMutableDictionary dictionary];
    }
    return self;
}

- (void)dealloc { if (_job) _job->cancel = 1; }

- (void)viewDidLoad
{
    [super viewDidLoad];
    CGFloat w = self.view.bounds.size.width;
    _footer = [UIButton buttonWithType:UIButtonTypeCustom];
    _footer.frame = CGRectMake(0, 0, w, 100);
    _footer.titleLabel.font = [UIFont systemFontOfSize:14];
    _footer.titleLabel.numberOfLines = 0;
    _footer.titleLabel.textAlignment = NSTextAlignmentCenter;
    _footer.contentEdgeInsets = UIEdgeInsetsMake(6, 10, 6, 10);
    [_footer setTitleColor:MPSubColor() forState:UIControlStateNormal];
    [_footer addTarget:self action:@selector(footerTapped) forControlEvents:UIControlEventTouchUpInside];
    self.tableView.tableFooterView = _footer;
    _note = MPLabel(CGRectMake(0, 0, w, 64), 12, NO, MPSubColor());
    _note.numberOfLines = 0;
    _note.textAlignment = NSTextAlignmentCenter;
    UIRefreshControl *r = [UIRefreshControl new];
    r.tintColor = MPSubColor();
    [r addTarget:self action:@selector(restart) forControlEvents:UIControlEventValueChanged];
    self.refreshControl = r;
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:L(@"history.stats")
        style:UIBarButtonItemStyleBordered target:self action:@selector(stats)];
    [self restart];
}

- (void)stats { [self.navigationController pushViewController:[MPStatsController new] animated:YES]; }

- (void)connectionReady { if (![_signature isEqualToString:MPSignature()] || (![_days count] && !_loading && !_error)) [self restart]; }

// new plays may have arrived: from the top again, if the list is at the top anyway
- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    if (_loadedAt && CFAbsoluteTimeGetCurrent() - _loadedAt > 60 && self.tableView.contentOffset.y <= 0) [self restart];
}

- (void)restart
{
    if (_job) _job->cancel = 1;
    _job = nil;
    _signature = MPSignature();
    [_days removeAllObjects];
    [_known removeAllObjects];
    _offset = _count = 0;
    _more = YES;
    _loading = _denied = _ask = NO;
    _error = nil;
    [self showNote:nil];
    [self.tableView reloadData];
    [self load];
}

- (void)showNote:(NSString *)text
{
    _note.text = text;
    self.tableView.tableHeaderView = [text length] ? _note : nil;
}

- (void)updateFooter
{
    NSString *t = @"";
    if (_loading) t = L(@"loading");
    else if (_error) t = [NSString stringWithFormat:@"%@\n%@", _error, L(@"tapRetry")];
    else if (_ask) t = L(@"history.ask");
    else if (![_days count] && !_more) t = L(@"empty");
    [_footer setTitle:t forState:UIControlStateNormal];
}

- (void)footerTapped
{
    if (_ask) { sEveryone = YES; _ask = NO; _more = YES; }
    [self load];
}

- (void)load
{
    if (_loading || !_more || _ask) return;
    if (_denied) { [self loadMost]; return; }
    MPHistoryJob *j = MPNewJob();
    if (!j) {
        _error = [MPConnection shared].status;
        [self.refreshControl endRefreshing];
        [self updateFooter];
        return;
    }
    _job = j;
    _signature = j->signature;
    _loading = YES;
    _error = nil;
    [self updateFooter];
    NSUInteger offset = _offset;
    NSDictionary *known = [_known copy];
    BOOL everyone = sEveryone;
    __weak MPHistoryController *weak = self;
    MPRunNet(^{
        j->who = MPWho(j);
        NSArray *rows = nil;
        NSUInteger count = 0;
        long total = 0;
        NSString *error = nil;
        int outcome = MPHistoryFine;
        NSMutableDictionary *found = [NSMutableDictionary dictionaryWithDictionary:known];
        if (j->who != MPWhoUnknown || everyone) {
            outcome = MPHistoryPage(j, offset, LIST_PAGE, &rows, &count, &total, &error);
            if (outcome == MPHistoryFine) {
                NSMutableOrderedSet *missing = [NSMutableOrderedSet orderedSet];
                for (id m in rows) {
                    NSString *k = MPRowKey(m, @"");
                    if ([k length] && ![found objectForKey:k]) [missing addObject:k];
                }
                if (!MPMetadata(j, [missing array], found)) { outcome = MPHistoryFailed; error = L(@"err.connect"); }
                else for (NSString *k in missing) if (![found objectForKey:k]) [found setObject:[NSNull null] forKey:k];
            }
        }
        BOOL ask = j->who == MPWhoUnknown && !everyone;
        MPMain(^{
            MPHistoryController *me = weak;
            if (!me || me->_job != j || j->forgotten != sForgotten) return;
            me->_job = nil;
            me->_loading = NO;
            [me.refreshControl endRefreshing];
            if (ask) {
                [me->_days removeAllObjects];
                me->_ask = YES;
            } else if (outcome == MPHistoryDenied) {
                me->_denied = YES;
                me->_offset = me->_count = 0;
                [me->_days removeAllObjects];
                [me showNote:L(@"history.denied")];
                [me loadMost];
            } else if (outcome == MPHistoryFailed) {
                me->_error = error;
                if ([error isEqualToString:L(@"err.connect")]) [[MPConnection shared] reconnect];
            } else {
                [me->_known setDictionary:found];
                [me add:rows];
                me->_offset += count;
                me->_more = count > 0 && (total > 0 ? (long)me->_offset < total : count == LIST_PAGE) && me->_count < LIST_MAX;
                me->_loadedAt = CFAbsoluteTimeGetCurrent();
                if (j->who == MPWhoUnknown) [me showNote:L(@"history.everyone")];
                if (![rows count]) [me load];               // a page with nothing for us: the next one
            }
            [me updateFooter];
            [me.tableView reloadData];
        });
    });
}

- (void)add:(NSArray *)rows
{
    for (id m in rows) {
        long long at = [MPStr(MPGet(m, @"viewedAt")) longLongValue];
        long day = mp_stats_day(at);
        NSDictionary *section = [_days lastObject];
        if (!section || [[section objectForKey:@"day"] longValue] != day) {
            section = [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithLong:day], @"day",
                       [NSNumber numberWithLongLong:at], @"at", [NSMutableArray array], @"rows", nil];
            [_days addObject:section];
        }
        id item = [_known objectForKey:MPRowKey(m, @"")];
        NSMutableDictionary *row = MPRowFor([item isKindOfClass:[NSDictionary class]] ? item : nil, m);
        [row setObject:[NSNumber numberWithLongLong:at] forKey:@"at"];
        [[section objectForKey:@"rows"] addObject:row];
        _count++;
    }
}

// without a history: the server's play counts, which have no dates
- (void)loadMost
{
    MPConnection *c = [MPConnection shared];
    if (_loading || !_more || !c.section) return;
    _loading = YES;
    _error = nil;
    [self updateFooter];
    NSString *signature = _signature;
    NSUInteger offset = _offset;
    __weak MPHistoryController *weak = self;
    MPFetchPage([NSString stringWithFormat:@"/library/sections/%@/all?type=10&sort=viewCount:desc", c.section], offset, LIST_PAGE,
                ^(NSArray *items, NSArray *raw, long total, NSString *error) {
        MPHistoryController *me = weak;
        if (!me || !me->_denied || me->_offset != offset || ![me->_signature isEqualToString:signature]) return;
        me->_loading = NO;
        [me.refreshControl endRefreshing];
        if (!items) { me->_error = error ?: L(@"err.generic"); [me updateFooter]; return; }
        if (![me->_days count])
            [me->_days addObject:[NSDictionary dictionaryWithObjectsAndKeys:[NSMutableArray array], @"rows", nil]];
        BOOL played = YES;
        for (id r in raw) {
            int plays = [MPStr(MPGet(r, @"viewCount")) intValue];
            NSDictionary *d = MPItemFromMetadata(r);
            if (plays < 1) { played = NO; continue; }
            if (!d) continue;
            NSMutableDictionary *row = [d mutableCopy];
            [row setObject:[NSNumber numberWithInt:plays] forKey:@"plays"];
            [[[me->_days objectAtIndex:0] objectForKey:@"rows"] addObject:row];
            me->_count++;
        }
        me->_offset += [raw count];
        me->_more = played && [raw count] > 0 && (long)me->_offset < total && me->_count < LIST_MAX;
        if (![[[me->_days objectAtIndex:0] objectForKey:@"rows"] count]) [me->_days removeAllObjects];
        [me updateFooter];
        [me.tableView reloadData];
    });
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv { return [_days count]; }
- (NSArray *)itemsInSection:(NSInteger)s
{
    return s < (NSInteger)[_days count] ? [[_days objectAtIndex:s] objectForKey:@"rows"] : [NSArray array];
}

- (NSString *)tableView:(UITableView *)tv titleForHeaderInSection:(NSInteger)s
{
    if (_denied) return L(@"home.most");
    if (s >= (NSInteger)[_days count]) return nil;
    NSDictionary *d = [_days objectAtIndex:s];
    long ago = mp_stats_day((long long)[[NSDate date] timeIntervalSince1970]) - [[d objectForKey:@"day"] longValue];
    if (ago == 0) return L(@"history.today");
    if (ago == 1) return L(@"history.yesterday");
    return MPDateText([[d objectForKey:@"at"] longLongValue], NSDateFormatterLongStyle, NSDateFormatterNoStyle);
}

- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip
{
    UITableViewCell *c = [super tableView:tv cellForRowAtIndexPath:ip];
    NSDictionary *d = [[self itemsInSection:ip.section] objectAtIndex:ip.row];
    NSString *artist = [d objectForKey:@"a"] ?: @"";
    NSString *first = _denied ? MPPlural(@"history.plays", [[d objectForKey:@"plays"] longValue])
        : MPDateText([[d objectForKey:@"at"] longLongValue], NSDateFormatterNoStyle, NSDateFormatterShortStyle);
    BOOL gone = [[d objectForKey:@"type"] isEqualToString:@"gone"];
    MPRowText(c, d, [NSString stringWithFormat:@"%@ · %@", first, artist],
              gone ? nil : MPDuration([[d objectForKey:@"dur"] longLongValue]));
    return c;
}

- (void)tableView:(UITableView *)tv willDisplayCell:(UITableViewCell *)cell forRowAtIndexPath:(NSIndexPath *)ip
{
    [super tableView:tv willDisplayCell:cell forRowAtIndexPath:ip];
    if (!_error && ip.section + 1 == (NSInteger)[_days count] && ip.row + 15 >= (NSInteger)[[self itemsInSection:ip.section] count])
        [self performSelector:@selector(load) withObject:nil afterDelay:0];
}

- (void)open:(NSDictionary *)d in:(NSArray *)items
{
    if (![[d objectForKey:@"type"] isEqualToString:@"gone"]) [super open:d in:items];
}

- (void)showActions:(NSDictionary *)d
{
    if (![[d objectForKey:@"type"] isEqualToString:@"gone"]) [super showActions:d];
}
@end
