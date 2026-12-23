// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
#import "MPRating.h"
#import "MPConnection.h"
#import "MPDownloadsUI.h"
#import "MPDownloads.h"
#import "MPPlayback.h"
#import "MPTheme.h"

NSString *const MPRatingChanged = @"MPRatingChanged";
// userRating>=8 in the server's media query syntax
NSString *const MPFavoritesPath = @"/library/sections/{s}/all?type=10&userRating%3E=8&sort=titleSort";

// all on the main thread
static NSMutableDictionary *MPShown;       // machine/key -> rating as shown (newer than the one in the track)
static NSMutableDictionary *MPSaved;       // last value the server is known to have, while writing
static NSMutableSet *MPWriting;

static NSString *MPRatingKey(NSDictionary *t)
{
    NSString *k = [t objectForKey:@"k"];
    if (!MPSafeKey(k)) return nil;
    if (!MPShown) {
        MPShown = [NSMutableDictionary dictionary];
        MPSaved = [NSMutableDictionary dictionary];
        MPWriting = [NSMutableSet set];
    }
    return [NSString stringWithFormat:@"%@/%@",
            [t objectForKey:@"sid"] ?: [[MPConnection shared].record objectForKey:@"machine"] ?: @"", k];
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

// a track downloaded from another server: its number means nothing to this one
static BOOL MPForeign(NSDictionary *t)
{
    NSString *sid = [t objectForKey:@"sid"];
    return sid && ![sid isEqualToString:[MPDownloads serverId]];
}

static void MPRatingFailed(NSString *why)
{
    [[[UIAlertView alloc] initWithTitle:why message:nil delegate:nil cancelButtonTitle:L(@"ok") otherButtonTitles:nil] show];
}

static void MPSendRating(NSString *id_, NSString *key)
{
    MPServer *srv = [MPConnection shared].server;
    float wanted = [[MPShown objectForKey:id_] floatValue];
    NSString *url = [NSString stringWithFormat:@"%@/:/rate?identifier=com.plexapp.plugins.library&key=%@&rating=%g",
                     srv.base, key, wanted > 0 ? wanted : -1];
    NSString *headers = MPHeaders(srv.token);
    [MPWriting addObject:id_];
    void (^finish)(int) = ^(int status) {
        BOOL ok = status >= 200 && status <= 299;
        [MPWriting removeObject:id_];
        if (ok) [MPSaved setObject:[NSNumber numberWithFloat:wanted] forKey:id_];
        if ([[MPShown objectForKey:id_] floatValue] != wanted) { MPSendRating(id_, key); return; }    // changed meanwhile
        if (!ok) {
            [MPShown setObject:[MPSaved objectForKey:id_] ?: [NSNumber numberWithFloat:0] forKey:id_];
            MPNotify();
            MPRatingFailed(L(status ? @"rating.failed" : @"rating.offline"));
        }
        [MPSaved removeObjectForKey:id_];
    };
    if (!srv || ![[MPDownloads shared] networkReachable]) { MPMain(^{ finish(0); }); return; }
    MPRunNet(^{
        int status = 0;
        MPRequest(@"server (rate)", @"PUT", url, headers, 0, &status, NULL);
        MPMain(^{ finish(status); });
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

+ (float)ratingFor:(NSDictionary *)t
{
    NSString *id_ = MPRatingKey(t);
    NSNumber *n = id_ ? [MPShown objectForKey:id_] : nil;
    return [n ?: [t objectForKey:@"rate"] floatValue];
}

+ (void)refresh:(NSDictionary *)t
{
    NSString *id_ = MPRatingKey(t);
    MPServer *srv = [MPConnection shared].server;
    if (!id_ || !srv || MPForeign(t) || [MPWriting containsObject:id_]) return;
    MPFetchPage([@"/library/metadata/" stringByAppendingString:[t objectForKey:@"k"]], 0, 1,
                ^(NSArray *items, NSArray *raw, long total, NSString *error) {
        if (![raw count] || [MPWriting containsObject:id_]) return;
        float r = [MPStr(MPGet([raw objectAtIndex:0], @"userRating")) floatValue];
        float was = [self ratingFor:t];
        [MPShown setObject:[NSNumber numberWithFloat:r] forKey:id_];
        if (r != was) MPNotify();
    });
}

+ (void)set:(float)rating for:(NSDictionary *)t
{
    NSString *id_ = MPRatingKey(t);
    if (!id_) return;
    if (MPForeign(t)) { MPRatingFailed(L(@"rating.offline")); return; }
    BOOL busy = [MPWriting containsObject:id_];
    if (!busy) [MPSaved setObject:[NSNumber numberWithFloat:[self ratingFor:t]] forKey:id_];
    [MPShown setObject:[NSNumber numberWithFloat:rating > 0 ? rating : 0] forKey:id_];
    MPNotify();
    if (!busy) MPSendRating(id_, [t objectForKey:@"k"]);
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
}

// in case the server ignored the filter, nothing unrated is shown as a favorite
- (NSArray *)itemsInSection:(NSInteger)section
{
    NSMutableArray *a = [NSMutableArray array];
    for (NSDictionary *d in [super itemsInSection:section])
        if ([[d objectForKey:@"rate"] floatValue] >= MP_FAVORITE) [a addObject:d];
    return a;
}

- (void)playFrom:(NSUInteger)at items:(NSArray *)items
{
    if (at >= [items count]) return;
    if ([MPPlayback shared].shuffle) [[MPPlayback shared] toggleShuffle];
    NSArray *first = [items subarrayWithRange:NSMakeRange(at, MIN((NSUInteger)QUEUE_FIRST, [items count] - at))];
    [[MPPlayback shared] playTracks:first index:0 continuing:[self resolvedPath] at:(long)(at + [first count]) total:[self total]];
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
