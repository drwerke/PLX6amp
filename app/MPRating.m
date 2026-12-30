// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
#import "MPRating.h"
#import "MPConnection.h"
#import "MPDownloadsUI.h"
#import "MPDownloads.h"
#import "MPPlayback.h"
#import "MPTheme.h"
#import <objc/runtime.h>
#include "mp_rateq.h"

NSString *const MPRatingChanged = @"MPRatingChanged";
// userRating>=8 in the server's media query syntax
NSString *const MPFavoritesPath = @"/library/sections/{s}/all?type=10&userRating%3E=8&sort=titleSort";

// Ratings are saved first and sent when the server can be told (src/mp_rateq.h). As with the plays reported later, they
// stay after a logout and are sent only to the server they were given for. All on the main thread.
static NSMutableDictionary *MPShown;       // server/key -> rating as shown (newer than the one in the track)
static NSMutableDictionary *MPStored;      // server/key -> rating in the download's record, NSNull = not downloaded
static NSMutableDictionary *MPStamp;       // server/key -> counts what happened to its rating: older reads are void
static NSMutableSet *MPFresh;              // just given while connected: a refusal is told to the user
static NSString *MPSending;                // server/key of the request in flight
static NSString *MPDenied;                 // token the server answered 401 to: not used again for ratings
static char MPServerOfTrack;

static NSString *MPPendingPath(void)
{
    NSString *dir = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES) objectAtIndex:0];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL];
    return [dir stringByAppendingPathComponent:@"ratings.txt"];
}

static mp_rateq *MPPending(void)
{
    static mp_rateq *q;
    if (!q) {
        q = mp_rateq_new(MP_RATEQ_MAX);
        if (!q) abort();
        mp_rateq_load(q, [MPPendingPath() fileSystemRepresentation]);
        MPShown = [NSMutableDictionary dictionary];
        MPFresh = [NSMutableSet set];
        MPStored = [NSMutableDictionary dictionary];
        MPStamp = [NSMutableDictionary dictionary];
    }
    return q;
}

static void MPSavePending(void)
{
    if (!mp_rateq_save(MPPending(), [MPPendingPath() fileSystemRepresentation])) MPDiag(@"ratings: cannot be saved");
}

// server a track belongs to: its own if downloaded, else the one in use when it was first looked at, so that a track
// still in the queue after another server is chosen is not rated there
static NSString *MPServerOf(NSDictionary *t)
{
    NSString *sid = [t objectForKey:@"sid"] ?: objc_getAssociatedObject(t, &MPServerOfTrack);
    if (!sid) {
        sid = [MPDownloads serverId];
        if (sid && t) objc_setAssociatedObject(t, &MPServerOfTrack, sid, OBJC_ASSOCIATION_COPY_NONATOMIC);
    }
    return sid;
}

static NSString *MPRatingKey(NSDictionary *t)
{
    NSString *k = [t objectForKey:@"k"], *sid = MPServerOf(t);
    MPPending();
    return MPSafeKey(k) && sid ? [NSString stringWithFormat:@"%@/%@", sid, k] : nil;
}

static const mp_rate *MPWaiting(NSDictionary *t)
{
    return mp_rateq_find(MPPending(), [MPServerOf(t) UTF8String], [[t objectForKey:@"k"] UTF8String]);
}

static int MPTenths(float rating) { return (int)(rating * 10 + 0.5f); }

static void MPTouch(NSString *id_)
{
    [MPStamp setObject:[NSNumber numberWithUnsignedInt:[[MPStamp objectForKey:id_] unsignedIntValue] + 1] forKey:id_];
}

// what the server has: kept for this run and, for a downloaded track, on disk
static void MPKnown(float rating, NSString *id_, NSString *key, NSString *sid)
{
    [MPShown setObject:[NSNumber numberWithFloat:rating] forKey:id_];
    [[MPDownloads shared] storeRating:rating track:key server:sid];
}

static void MPNotify(void) { [[NSNotificationCenter defaultCenter] postNotificationName:MPRatingChanged object:nil]; }

static NSString *MPStars(float rating)
{
    int half = (int)(rating + 0.5f);
    NSMutableString *s = [NSMutableString string];
    for (int i = 0; i < half / 2; i++) [s appendString:@"★"];
    if (half & 1) [s appendString:@"½"];
    return s;
}

static void MPRatingFailed(void)
{
    [[[UIAlertView alloc] initWithTitle:L(@"rating.failed") message:nil delegate:nil cancelButtonTitle:L(@"ok")
                      otherButtonTitles:nil] show];
}

static BOOL MPCanSend(void)
{
    MPConnection *c = [MPConnection shared];
    return c.server && !c.probing && [[MPDownloads shared] networkReachable];
}

// one at a time, oldest first. No timer: started by a new rating, a connection event or the return to the foreground;
// it stops at the first answer that asks to wait
static void MPFlushRatings(void)
{
    if (MPSending || !MPCanSend()) return;
    MPServer *srv = [MPConnection shared].server;
    NSString *sid = [MPDownloads serverId];
    if (!sid || [srv.token isEqualToString:MPDenied]) return;
    const mp_rate *e = mp_rateq_next(MPPending(), [sid UTF8String]);
    if (!e) return;
    NSString *key = [NSString stringWithUTF8String:e->key], *id_ = [NSString stringWithFormat:@"%@/%@", sid, key];
    int sent = e->rating;
    NSString *url = [NSString stringWithFormat:@"%@/:/rate?identifier=com.plexapp.plugins.library&key=%@&rating=%g",
                     srv.base, key, sent > 0 ? sent / 10.0 : -1.0];
    NSString *token = srv.token, *headers = MPHeaders(token);
    MPSending = id_;
    MPRunNet(^{
        int status = 0;
        MPRequest(@"server (rate)", @"PUT", url, headers, 0, &status, NULL);
        MPMain(^{
            int revert = 0;
            int out = mp_rateq_done(MPPending(), [sid UTF8String], [key UTF8String], sent, status, &revert);
            MPSending = nil;
            MPTouch(id_);
            MPSavePending();
            if (out == MP_RATE_LATER || out == MP_RATE_AUTH) {
                if (out == MP_RATE_AUTH) MPDenied = [token copy];
                [MPFresh removeAllObjects];
                return;
            }
            if (out == MP_RATE_SENT) MPKnown(sent / 10.0f, id_, key, sid);
            if (out == MP_RATE_REFUSED) {
                MPDiag(@"ratings: one refused and dropped");
                [MPShown setObject:[NSNumber numberWithFloat:revert / 10.0f] forKey:id_];
                MPNotify();
                if ([MPFresh containsObject:id_]) MPRatingFailed();
            }
            if (!mp_rateq_find(MPPending(), [sid UTF8String], [key UTF8String])) [MPFresh removeObject:id_];
            MPFlushRatings();
        });
    });
}

@interface MPRatingSheet : NSObject <UIActionSheetDelegate>
@property (nonatomic, strong) NSDictionary *track;
@end

@implementation MPRatingSheet
- (void)actionSheet:(UIActionSheet *)s clickedButtonAtIndex:(NSInteger)i
{
    NSDictionary *t = _track;
    _track = nil;
    if (i < 0 || i == s.cancelButtonIndex || !t) return;
    [MPRating set:i < 5 ? (5 - i) * 2 : 0 for:t];
}
@end

@implementation MPRating

+ (void)load
{
    @autoreleasepool {
        for (NSString *name in [NSArray arrayWithObjects:MPConnectionChanged, UIApplicationWillEnterForegroundNotification, nil])
            [[NSNotificationCenter defaultCenter] addObserverForName:name object:nil queue:nil
                                                          usingBlock:^(NSNotification *n) { MPFlushRatings(); }];
    }
}

+ (float)ratingFor:(NSDictionary *)t
{
    NSString *id_ = MPRatingKey(t);
    const mp_rate *e = id_ ? MPWaiting(t) : NULL;
    if (e) return e->rating / 10.0f;
    NSNumber *n = id_ ? [MPShown objectForKey:id_] : nil;
    // A track taken from the downloads, or restored with the queue while there is no server, may carry an old value:
    // the record on disk is kept up to date
    if (!n && id_ && ([t objectForKey:@"sid"] || ![MPConnection shared].server)) {
        id stored = [MPStored objectForKey:id_];
        if (!stored) {
            stored = [[MPDownloads shared] storedRating:[t objectForKey:@"k"] server:MPServerOf(t)] ?: (id)[NSNull null];
            [MPStored setObject:stored forKey:id_];
        }
        if (stored != [NSNull null]) n = stored;
    }
    return [n ?: [t objectForKey:@"rate"] floatValue];
}

+ (void)refresh:(NSDictionary *)t
{
    NSString *id_ = MPRatingKey(t), *sid = MPServerOf(t);
    MPServer *srv = [MPConnection shared].server;
    if (!id_ || !srv || ![sid isEqualToString:[MPDownloads serverId]] || [MPSending isEqualToString:id_]) return;
    NSNumber *stamp = [MPStamp objectForKey:id_] ?: [NSNumber numberWithUnsignedInt:0];
    MPFetchPage([@"/library/metadata/" stringByAppendingString:[t objectForKey:@"k"]], 0, 1,
                ^(NSArray *items, NSArray *raw, long total, NSString *error) {
        // a rating given or sent since the question was asked: the answer may be older than it
        if (![raw count] || [MPSending isEqualToString:id_] || ![sid isEqualToString:[MPDownloads serverId]] ||
            [[MPStamp objectForKey:id_] unsignedIntValue] != [stamp unsignedIntValue]) return;
        float r = [MPStr(MPGet([raw objectAtIndex:0], @"userRating")) floatValue];
        float was = [self ratingFor:t];
        MPKnown(r, id_, [t objectForKey:@"k"], sid);
        if (MPWaiting(t)) {                 // the one given here still wins; this is what a refusal would go back to
            mp_rateq_set_previous(MPPending(), [sid UTF8String], [[t objectForKey:@"k"] UTF8String], MPTenths(r));
            MPSavePending();
        } else if (r != was) MPNotify();
    });
}

+ (void)set:(float)rating for:(NSDictionary *)t
{
    if (!MPSafeKey([t objectForKey:@"k"])) return;
    NSString *id_ = MPRatingKey(t);
    if (!id_) { MPRatingFailed(); return; }      // no server has ever been chosen for it
    if (!mp_rateq_put(MPPending(), [MPServerOf(t) UTF8String], [[t objectForKey:@"k"] UTF8String],
                      MPTenths(rating > 0 ? rating : 0), MPTenths([self ratingFor:t]))) { MPRatingFailed(); return; }
    MPSavePending();
    MPTouch(id_);
    if (MPCanSend()) [MPFresh addObject:id_];
    MPNotify();
    MPFlushRatings();
}

+ (void)heart:(NSDictionary *)t from:(UIView *)view
{
    float r = [self ratingFor:t];
    if (r >= 10) [self set:0 for:t];
    else if (r <= 0) [self set:10 for:t];
    else [self choose:t from:view];
}

+ (void)choose:(NSDictionary *)t from:(UIView *)view
{
    static MPRatingSheet *delegate;
    if (!t || !view) return;
    if (!delegate) delegate = [MPRatingSheet new];
    delegate.track = t;
    float r = [self ratingFor:t];
    NSString *title = r > 0 ? [NSString stringWithFormat:@"%@: %@", L(@"rating.title"), MPStars(r)] : L(@"rating.title");
    UIActionSheet *s = [[UIActionSheet alloc] initWithTitle:title delegate:delegate cancelButtonTitle:nil
                                     destructiveButtonTitle:nil otherButtonTitles:nil];
    for (int i = 5; i >= 1; i--) [s addButtonWithTitle:MPStars(i * 2)];
    [s addButtonWithTitle:L(@"rating.remove")];
    s.cancelButtonIndex = [s addButtonWithTitle:L(@"cancel")];
    s.actionSheetStyle = UIActionSheetStyleBlackTranslucent;
    [s showInView:view];
}

// full = 5 stars; a partial rating shows the outline with the number of stars inside
+ (UIImage *)heartImage:(float)rating
{
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(28, 26), NO, 0);
    UIBezierPath *p = [UIBezierPath bezierPath];
    [p moveToPoint:CGPointMake(14, 24)];
    [p addCurveToPoint:CGPointMake(2, 9) controlPoint1:CGPointMake(7, 18) controlPoint2:CGPointMake(2, 14)];
    [p addCurveToPoint:CGPointMake(14, 7) controlPoint1:CGPointMake(2, 1) controlPoint2:CGPointMake(11, 1)];
    [p addCurveToPoint:CGPointMake(26, 9) controlPoint1:CGPointMake(17, 1) controlPoint2:CGPointMake(26, 1)];
    [p addCurveToPoint:CGPointMake(14, 24) controlPoint1:CGPointMake(26, 14) controlPoint2:CGPointMake(21, 18)];
    [p closePath];
    p.lineWidth = 1.8;
    if (rating >= 10) {
        [MPAccentColor() setFill];
        [p fill];
    } else {
        [(rating > 0 ? MPAccentColor() : MPSubColor()) set];
        [p stroke];
        if (rating > 0)
            [[NSString stringWithFormat:@"%g", rating / 2] drawInRect:CGRectMake(3, 7, 22, 12) withFont:[UIFont boldSystemFontOfSize:9]
                lineBreakMode:NSLineBreakByClipping alignment:NSTextAlignmentCenter];
    }
    UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return img;
}
@end

#pragma mark - the list

#define QUEUE_FIRST 8      // queued at once; the rest arrives along the way, as in Songs

@interface MPListController (MPFavorites)
- (long)total;
- (NSString *)resolvedPath;
@end

@implementation MPFavoritesController

- (id)init { return [super initWithPath:MPFavoritesPath title:L(@"home.favorites")]; }

- (void)viewDidLoad
{
    [super viewDidLoad];
    CGFloat w = self.view.bounds.size.width;
    UIView *h = [[UIView alloc] initWithFrame:CGRectMake(0, 0, w, 56)];
    h.backgroundColor = MPBackColor();
    UIButton *play = MPBigButton(L(@"play"), YES), *shuffle = MPBigButton(L(@"shuffle"), NO);
    NSDictionary *list = [NSDictionary dictionaryWithObjectsAndKeys:@"playlist", @"type", @"favorites", @"k",
                          L(@"home.favorites"), @"t", MPFavoritesPath, @"path",
                          [NSString stringWithFormat:@"%d", MP_FAVORITE], @"minRate", nil];
    UIButton *save = [MPDownloadButton buttonFor:list];
    CGFloat bw = floor((w - 36) / 3);
    play.frame = CGRectMake(10, 9, bw, 38);
    shuffle.frame = CGRectMake(18 + bw, 9, bw, 38);
    save.frame = CGRectMake(26 + 2 * bw, 9, bw, 38);
    save.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleLeftMargin;
    play.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleRightMargin;
    shuffle.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleLeftMargin |
        UIViewAutoresizingFlexibleRightMargin;
    [play addTarget:self action:@selector(playAll) forControlEvents:UIControlEventTouchUpInside];
    [shuffle addTarget:self action:@selector(shuffleAll:) forControlEvents:UIControlEventTouchUpInside];
    [h addSubview:play];
    [h addSubview:shuffle];
    [h addSubview:save];
    self.tableView.tableHeaderView = h;
    // removed with the other observers of the table (MPListController)
    [[NSNotificationCenter defaultCenter] addObserver:self.tableView selector:@selector(reloadData) name:MPRatingChanged
                                               object:nil];
}

// in case the server ignored the filter, nothing unrated is shown as a favorite; nor one whose removal is still waiting
- (NSArray *)itemsInSection:(NSInteger)section
{
    NSMutableArray *a = [NSMutableArray array];
    for (NSDictionary *d in [super itemsInSection:section])
        if ([MPRating ratingFor:d] >= MP_FAVORITE) [a addObject:d];
    return a;
}

- (void)playFrom:(NSUInteger)at items:(NSArray *)items
{
    if (at >= [items count]) return;
    if ([MPPlayback shared].shuffle) [[MPPlayback shared] toggleShuffle];
    NSArray *first = [items subarrayWithRange:NSMakeRange(at, MIN((NSUInteger)QUEUE_FIRST, [items count] - at))];
    // where the server's list goes on: counted before the filter above
    NSUInteger last = [[super itemsInSection:0] indexOfObjectIdenticalTo:[first lastObject]];
    [[MPPlayback shared] playTracks:first index:0 continuing:[self resolvedPath]
                                 at:(long)(last == NSNotFound ? at + [first count] : last + 1) total:[self total]];
    [[NSNotificationCenter defaultCenter] postNotificationName:MPShowNowPlayingNotification object:nil];
}

- (void)playAll { [self playFrom:0 items:[self itemsInSection:0]]; }
- (void)shuffleAll:(UIButton *)b { MPStartRandom(MPFavoritesPath, NO, b); }

- (void)open:(NSDictionary *)d in:(NSArray *)items
{
    NSUInteger at = [items indexOfObjectIdenticalTo:d];
    if (at != NSNotFound) [self playFrom:at items:items];
}
@end
