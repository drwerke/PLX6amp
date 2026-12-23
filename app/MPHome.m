// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
// Home: rows of horizontally scrolling covers, loaded one at a time and kept on disk.
#import "MPBrowse.h"
#import "MPConnection.h"
#import "MPImages.h"
#import "MPLanguage.h"
#import "MPRating.h"
#import "MPRow.h"
#import "MPTheme.h"

#define TILE_W 104
#define TILE_H 140
#define HEAD_H 32
#define SHELF 20

@interface MPShelfModel : NSObject
@property (nonatomic, copy) NSString *title;      // Localizable key
@property (nonatomic, copy) NSString *path;       // "{s}" = library in use
@property (nonatomic, strong) NSArray *items;
@property (nonatomic) BOOL all;                   // has "See all"
@end
@implementation MPShelfModel
@end

#pragma mark - one cover

@interface MPTileView : UIView {
@public
    NSString *title, *subtitle, *icon;
    UIImage *cover;
    BOOL lit;
}
@end

@implementation MPTileView
- (void)drawRect:(CGRect)rect
{
    CGContextRef c = UIGraphicsGetCurrentContext();
    CGContextSetFillColorWithColor(c, MPBackColor().CGColor);
    CGContextFillRect(c, self.bounds);
    CGRect r = CGRectMake(0, 0, TILE_W, TILE_W);
    if (cover) [cover drawInRect:r];
    else {
        CGContextSetFillColorWithColor(c, MPRowColor().CGColor);
        CGContextFillRect(c, r);
        [MPIcon(icon ?: @"disc", 48, [UIColor colorWithWhite:0.38 alpha:1]) drawAtPoint:CGPointMake(28, 28)];
    }
    [(lit ? MPAccentColor() : MPTextColor()) set];
    [title drawInRect:CGRectMake(1, TILE_W + 3, TILE_W - 2, 16) withFont:[UIFont boldSystemFontOfSize:12]
        lineBreakMode:NSLineBreakByTruncatingTail];
    [MPSubColor() set];
    [subtitle drawInRect:CGRectMake(1, TILE_W + 19, TILE_W - 2, 15) withFont:[UIFont systemFontOfSize:11]
           lineBreakMode:NSLineBreakByTruncatingTail];
}
@end

@interface MPTile : UICollectionViewCell
- (void)show:(NSDictionary *)d;
@end

@implementation MPTile {
    MPTileView *_view;
    NSString *_thumb;
    NSOperation *_op;
}

- (id)initWithFrame:(CGRect)frame
{
    if ((self = [super initWithFrame:frame])) {
        _view = [[MPTileView alloc] initWithFrame:self.contentView.bounds];
        _view.opaque = YES;
        [self.contentView addSubview:_view];
        self.isAccessibilityElement = YES;
    }
    return self;
}

- (void)setHighlighted:(BOOL)h { [super setHighlighted:h]; _view->lit = h; [_view setNeedsDisplay]; }

- (void)show:(NSDictionary *)d
{
    [_op cancel];
    _op = nil;
    NSString *type = [d objectForKey:@"type"], *thumb = [d objectForKey:@"thumb"];
    _view->title = [d objectForKey:@"t"];
    _view->subtitle = [type isEqualToString:@"album"] || [type isEqualToString:@"track"] ? [d objectForKey:@"a"] :
        [type isEqualToString:@"playlist"] ? MPPlural(@"tracks.count", [[d objectForKey:@"count"] intValue]) : nil;
    _view->icon = [type isEqualToString:@"artist"] ? @"artist" : [type isEqualToString:@"playlist"] ? @"playlist" : @"disc";
    _thumb = thumb;
    _view->cover = [[MPImages shared] cached:thumb points:TILE_W];
    if ([thumb length] && !_view->cover) {
        __weak MPTile *weak = self;
        _op = [[MPImages shared] load:thumb points:TILE_W done:^(UIImage *img) {
            MPTile *me = weak;
            if (me && img && [me->_thumb isEqualToString:thumb]) { me->_view->cover = img; [me->_view setNeedsDisplay]; }
        }];
    }
    self.accessibilityLabel = [_view->subtitle length]
        ? [NSString stringWithFormat:@"%@, %@", _view->title, _view->subtitle] : _view->title;
    [_view setNeedsDisplay];
}
@end

#pragma mark - one row

@interface MPShelf : UITableViewCell <UICollectionViewDataSource, UICollectionViewDelegate>
@property (nonatomic, readonly) UIButton *all;
@property (nonatomic, copy) void (^pick)(NSDictionary *item);
- (void)show:(MPShelfModel *)m;
- (NSDictionary *)itemAtPoint:(CGPoint)p inView:(UIView *)v;
@end

@implementation MPShelf {
    UILabel *_title;
    UICollectionView *_strip;
    NSArray *_items;
}

- (id)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)rid
{
    if ((self = [super initWithStyle:style reuseIdentifier:rid])) {
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        CGFloat w = self.contentView.bounds.size.width;
        _title = MPLabel(CGRectMake(10, 4, w - 140, HEAD_H - 6), 15, YES, MPTextColor());
        _title.autoresizingMask = UIViewAutoresizingFlexibleWidth;
        _title.adjustsFontSizeToFitWidth = YES;
        _title.minimumScaleFactor = 0.75;
        [self.contentView addSubview:_title];
        _all = [UIButton buttonWithType:UIButtonTypeCustom];
        _all.frame = CGRectMake(w - 126, 2, 118, HEAD_H - 2);
        _all.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin;
        _all.contentHorizontalAlignment = UIControlContentHorizontalAlignmentRight;
        _all.titleLabel.font = [UIFont systemFontOfSize:12];
        _all.titleLabel.adjustsFontSizeToFitWidth = YES;
        [_all setTitle:L(@"home.all") forState:UIControlStateNormal];
        [_all setTitleColor:MPAccentColor() forState:UIControlStateNormal];
        [self.contentView addSubview:_all];
        UICollectionViewFlowLayout *flow = [UICollectionViewFlowLayout new];
        flow.scrollDirection = UICollectionViewScrollDirectionHorizontal;
        flow.itemSize = CGSizeMake(TILE_W, TILE_H);
        flow.minimumLineSpacing = 10;
        flow.sectionInset = UIEdgeInsetsMake(0, 10, 0, 10);
        _strip = [[UICollectionView alloc] initWithFrame:CGRectMake(0, HEAD_H, w, TILE_H) collectionViewLayout:flow];
        _strip.autoresizingMask = UIViewAutoresizingFlexibleWidth;
        _strip.backgroundColor = MPBackColor();
        _strip.showsHorizontalScrollIndicator = NO;
        _strip.alwaysBounceHorizontal = YES;
        _strip.scrollsToTop = NO;
        _strip.dataSource = self;
        _strip.delegate = self;
        [_strip registerClass:[MPTile class] forCellWithReuseIdentifier:@"tile"];
        [self.contentView addSubview:_strip];
    }
    return self;
}

- (void)show:(MPShelfModel *)m
{
    _title.text = L(m.title);
    _all.hidden = !m.all;
    if (_items == m.items) return;          // the table reloads often: the covers stay
    _items = m.items;
    [_strip reloadData];
}

- (NSInteger)collectionView:(UICollectionView *)cv numberOfItemsInSection:(NSInteger)s { return [_items count]; }

- (UICollectionViewCell *)collectionView:(UICollectionView *)cv cellForItemAtIndexPath:(NSIndexPath *)ip
{
    MPTile *t = [cv dequeueReusableCellWithReuseIdentifier:@"tile" forIndexPath:ip];
    [t show:[_items objectAtIndex:ip.item]];
    return t;
}

- (void)collectionView:(UICollectionView *)cv didSelectItemAtIndexPath:(NSIndexPath *)ip
{
    [cv deselectItemAtIndexPath:ip animated:NO];
    if (_pick && ip.item < (NSInteger)[_items count]) _pick([_items objectAtIndex:ip.item]);
}

- (NSDictionary *)itemAtPoint:(CGPoint)p inView:(UIView *)v
{
    CGPoint at = [_strip convertPoint:p fromView:v];
    NSIndexPath *ip = CGRectContainsPoint(_strip.bounds, at) ? [_strip indexPathForItemAtPoint:at] : nil;
    return ip && ip.item < (NSInteger)[_items count] ? [_items objectAtIndex:ip.item] : nil;
}
@end

#pragma mark - the page

static NSString *MPHomeCachePath(void)
{
    return [[NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES) objectAtIndex:0]
            stringByAppendingPathComponent:@"home.plist"];
}

@implementation MPHomeController {
    NSArray *_models;
    NSString *_error;
    int _loading;           // row being loaded, -1 = none
    int _generation;
    UILabel *_footer;
    CFAbsoluteTime _loadedAt;
}

- (id)init
{
    if ((self = [super initWithStyle:UITableViewStylePlain])) {
        self.title = L(@"menu.home");
        _loading = -1;
        NSString *albums = @"/library/sections/{s}/all?type=9&sort=";
        NSArray *defs = [NSArray arrayWithObjects:
            @"home.favorites", [MPFavoritesPath stringByReplacingOccurrencesOfString:@"sort=titleSort" withString:@"sort=random"], @"1",
            @"home.added", [albums stringByAppendingString:@"addedAt:desc"], @"1",
            @"home.played", [albums stringByAppendingString:@"lastViewedAt:desc"], @"1",
            @"home.most", [albums stringByAppendingString:@"viewCount:desc"], @"1",
            @"home.rediscover", [albums stringByAppendingString:@"lastViewedAt"], @"1",
            @"home.random", [albums stringByAppendingString:@"random"], @"0",
            @"home.artists", @"/library/sections/{s}/all?type=8&sort=random", @"1",
            @"menu.playlists", @"/playlists?playlistType=audio", @"1", nil];
        NSMutableArray *a = [NSMutableArray array];
        for (NSUInteger i = 0; i + 2 < [defs count]; i += 3) {
            MPShelfModel *m = [MPShelfModel new];
            m.title = [defs objectAtIndex:i];
            m.path = [defs objectAtIndex:i + 1];
            m.all = [[defs objectAtIndex:i + 2] isEqualToString:@"1"];
            m.items = [NSArray array];
            [a addObject:m];
        }
        _models = a;
    }
    return self;
}

- (NSArray *)visible
{
    NSMutableArray *a = [NSMutableArray array];
    for (MPShelfModel *m in _models) if ([m.items count]) [a addObject:m];
    return a;
}

// the last Home, if it belongs to the same server and library
- (void)loadCache
{
    NSData *data = [NSData dataWithContentsOfFile:MPHomeCachePath()];
    id d = data ? [NSPropertyListSerialization propertyListWithData:data options:0 format:NULL error:NULL] : nil;
    MPConnection *c = [MPConnection shared];
    if (![MPStr(MPGet(d, @"machine")) isEqualToString:[c.record objectForKey:@"machine"] ?: @""]) return;
    if (c.section && ![MPStr(MPGet(d, @"section")) isEqualToString:c.section]) return;
    for (MPShelfModel *m in _models) {
        NSArray *items = MPArray(MPGet(MPGet(d, @"rows"), m.title));
        if ([items count]) m.items = items;
    }
}

- (void)saveCache
{
    MPConnection *c = [MPConnection shared];
    NSMutableDictionary *rows = [NSMutableDictionary dictionary];
    for (MPShelfModel *m in _models) [rows setObject:m.items forKey:m.title];
    NSDictionary *d = [NSDictionary dictionaryWithObjectsAndKeys:rows, @"rows", c.section ?: @"", @"section",
                       [c.record objectForKey:@"machine"] ?: @"", @"machine", nil];
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:d format:NSPropertyListBinaryFormat_v1_0 options:0 error:NULL];
    [data writeToFile:MPHomeCachePath() atomically:YES];
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.view.backgroundColor = MPBackColor();
    self.tableView.separatorStyle = UITableViewCellSeparatorStyleNone;
    self.tableView.rowHeight = HEAD_H + TILE_H + 4;
    UIRefreshControl *r = [UIRefreshControl new];
    r.tintColor = MPSubColor();
    [r addTarget:self action:@selector(reload) forControlEvents:UIControlEventValueChanged];
    self.refreshControl = r;
    CGFloat w = self.view.bounds.size.width;
    UIView *h = [[UIView alloc] initWithFrame:CGRectMake(0, 0, w, 62)];
    UIButton *b = MPBigButton(L(@"home.shuffleAll"), YES);
    b.frame = CGRectMake(10, 10, w - 20, 44);
    b.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    [b addTarget:self action:@selector(random:) forControlEvents:UIControlEventTouchUpInside];
    [h addSubview:b];
    self.tableView.tableHeaderView = h;
    _footer = MPLabel(CGRectMake(0, 0, w, 60), 14, NO, MPSubColor());
    _footer.numberOfLines = 0;
    _footer.textAlignment = NSTextAlignmentCenter;
    self.tableView.tableFooterView = _footer;
    [self loadCache];
    [self reload];
}

- (void)random:(UIButton *)b { MPStartRandom(MPAllTracksPath, YES, b); }

- (void)connectionReady { [self reload]; }
- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    if (_loadedAt && CFAbsoluteTimeGetCurrent() - _loadedAt > 300) [self reload];
}

- (void)reload
{
    MPConnection *c = [MPConnection shared];
    if (!c.server || !c.section) {
        _footer.text = !c.record ? L(@"noServer") : c.server ? L(@"noLibrary") : c.status;
        [self.refreshControl endRefreshing];
        return;
    }
    if (_loading >= 0) return;
    _error = nil;
    _footer.text = [[self visible] count] ? @"" : L(@"loading");
    _generation++;
    [self loadRow:0];
}

// one row at a time: on the 3GS requests and covers do not pile up
- (void)loadRow:(int)i
{
    if (i >= (int)[_models count]) {
        _loading = -1;
        _footer.text = [[self visible] count] ? @"" : _error ?: L(@"empty");
        [self.refreshControl endRefreshing];
        _loadedAt = CFAbsoluteTimeGetCurrent();
        [self saveCache];                    // a failed row keeps its previous content
        return;
    }
    if (![MPConnection shared].section) { _loading = -1; [self.refreshControl endRefreshing]; return; }
    _loading = i;
    MPShelfModel *m = [_models objectAtIndex:i];
    NSString *path = [m.path stringByReplacingOccurrencesOfString:@"{s}" withString:[MPConnection shared].section];
    if (![m.title isEqualToString:@"home.rediscover"]) { [self fetch:path from:0 row:i]; return; }
    // "rediscover": never played or idle the longest; start at a random point of the first third
    __weak MPHomeController *weak = self;
    int gen = _generation;
    MPFetchPage(path, 0, 1, ^(NSArray *items, NSArray *raw, long total, NSString *error) {
        MPHomeController *me = weak;
        if (me && gen == me->_generation)
            [me fetch:path from:total > SHELF * 3 ? arc4random_uniform((uint32_t)(total / 3)) : 0 row:i];
    });
}

- (void)fetch:(NSString *)path from:(NSUInteger)start row:(int)i
{
    __weak MPHomeController *weak = self;
    int gen = _generation;
    MPFetchPage(path, start, SHELF, ^(NSArray *items, NSArray *raw, long total, NSString *error) {
        MPHomeController *me = weak;
        if (me && gen == me->_generation) [me row:i got:items raw:raw error:error];
    });
}

- (void)row:(int)i got:(NSArray *)items raw:(NSArray *)raw error:(NSString *)error
{
    MPShelfModel *m = [_models objectAtIndex:i];
    if (!items) _error = error ?: L(@"err.generic");     // keep what was there; if nothing, the row stays hidden
    else {
        BOOL played = [m.title isEqualToString:@"home.played"], most = [m.title isEqualToString:@"home.most"];
        BOOL rest = [m.title isEqualToString:@"home.rediscover"], favorite = [m.title isEqualToString:@"home.favorites"];
        NSTimeInterval recent = [[NSDate date] timeIntervalSince1970] - 90 * 86400;
        NSMutableArray *a = [NSMutableArray array];
        for (id r in raw) {
            if (played && !MPGet(r, @"lastViewedAt")) continue;
            if (favorite && [MPStr(MPGet(r, @"userRating")) floatValue] < MP_FAVORITE) continue;
            if (most && [MPStr(MPGet(r, @"viewCount")) intValue] < 1) continue;
            if (rest && [MPStr(MPGet(r, @"lastViewedAt")) longLongValue] > recent) continue;
            NSDictionary *d = MPItemFromMetadata(r);
            if (d) [a addObject:d];
        }
        if (![a isEqualToArray:m.items]) m.items = a;
    }
    [self.tableView reloadData];
    [self loadRow:i + 1];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv { return 1; }
- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return [[self visible] count]; }

- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip
{
    MPShelfModel *m = [[self visible] objectAtIndex:ip.row];
    // one identifier per row: each keeps its own scroll position
    MPShelf *c = [tv dequeueReusableCellWithIdentifier:m.title];
    if (!c) {
        c = [[MPShelf alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:m.title];
        __weak MPHomeController *weak = self;
        c.pick = ^(NSDictionary *d) { [weak open:d in:m.items]; };     // favorite tracks: the row plays on
        [c.all addTarget:self action:@selector(seeAll:event:) forControlEvents:UIControlEventTouchUpInside];
    }
    [c show:m];
    return c;
}

- (void)tableView:(UITableView *)tv willDisplayCell:(UITableViewCell *)cell forRowAtIndexPath:(NSIndexPath *)ip
{
    cell.backgroundColor = MPBackColor();
}

- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {}

- (void)seeAll:(UIButton *)b event:(UIEvent *)e
{
    NSIndexPath *ip = [self.tableView indexPathForRowAtPoint:[[[e allTouches] anyObject] locationInView:self.tableView]];
    if (!ip || ip.row >= (NSInteger)[[self visible] count]) return;
    MPShelfModel *m = [[self visible] objectAtIndex:ip.row];
    NSString *path = [m.title isEqualToString:@"home.artists"] ? @"/library/sections/{s}/all?type=8&sort=titleSort" : m.path;
    MPListController *list = [m.title isEqualToString:@"home.favorites"] ? [MPFavoritesController new]
        : [[MPListController alloc] initWithPath:path title:L(m.title)];
    [self.navigationController pushViewController:list animated:YES];
}

- (void)longPress:(UILongPressGestureRecognizer *)g
{
    if (g.state != UIGestureRecognizerStateBegan) return;
    CGPoint p = [g locationInView:self.tableView];
    NSIndexPath *ip = [self.tableView indexPathForRowAtPoint:p];
    MPShelf *c = ip ? (MPShelf *)[self.tableView cellForRowAtIndexPath:ip] : nil;
    [self showActions:[c itemAtPoint:p inView:self.tableView]];
}
@end
