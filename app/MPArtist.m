// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
// At most four small requests: the albums (today's page), the most played tracks, the artist's own metadata (biography,
// genres, country) and, only if that lists similar artists, the ones of them the server has. All of them are cancelled
// when the page is left. Albums are shown as soon as they arrive; what comes later must not move what is being touched.
#import "MPArtist.h"
#import "MPConnection.h"
#import "MPImages.h"
#import "MPLanguage.h"
#import "MPPlayback.h"
#import "MPRadio.h"
#import "MPTheme.h"

#define PHOTO 80
#define HEADER_H 148
#define ROW_H 53
#define TOP 5                    // most played tracks on the page
#define TOP_ALL 100              // and behind "See all"
#define ALBUM_PAGE 300
#define ALBUM_MAX 3000
#define SIMILAR 10
#define BIO_PREVIEW 600          // characters measured for the excerpt, however long the biography is
#define BIO_MAX 30000            // UITextView of iOS 6 lays out the whole text at once
#define BIO_FONT 14

enum { SEC_TOP, SEC_ALBUMS, SEC_BIO, SEC_SIMILAR, SECTIONS };
enum { REQ_ALBUMS, REQ_TOP, REQ_ABOUT, REQ_SIMILAR, REQUESTS };

// shared with the network thread, which reads it while the request is running
@interface MPCancelFlag : NSObject {
@public
    int value;
}
@end
@implementation MPCancelFlag
@end

// a request for a part of a server list that can be abandoned; the block runs on the main thread (mc nil = failed)
static MPCancelFlag *MPArtistFetch(NSString *path, NSUInteger start, NSUInteger size,
                                   void (^done)(NSDictionary *mc, NSArray *items, NSString *error))
{
    MPServer *srv = [MPConnection shared].server;
    if (!srv) return nil;
    NSString *url = [srv.base stringByAppendingString:path];
    NSString *headers = [MPHeaders(srv.token) stringByAppendingFormat:
                         @"X-Plex-Container-Start: %lu\r\nX-Plex-Container-Size: %lu\r\n", (unsigned long)start, (unsigned long)size];
    MPCancelFlag *cancel = [MPCancelFlag new];
    MPRunNet(^{
        if (cancel->value) return;
        int status = 0;
        id json = MPRequestCancel(@"server (artist)", @"GET", url, headers, &cancel->value, &status);
        if (cancel->value) return;
        NSDictionary *mc = MPGet(json, @"MediaContainer");
        NSMutableArray *items = [NSMutableArray array];
        for (id m in MPArray(MPGet(mc, @"Metadata"))) { NSDictionary *d = MPItemFromMetadata(m); if (d) [items addObject:d]; }
        NSString *error = mc ? nil : status == 401 ? L(@"err.auth") : status && status != 200
            ? [NSString stringWithFormat:@"HTTP %d", status] : L(@"err.generic");
        MPMain(^{
            if (cancel->value) return;
            if (!json && !status) [[MPConnection shared] reconnect];
            done(mc, items, error);
        });
    });
    return cancel;
}

// the most played tracks of an artist, nil without a library
static NSString *MPTopPath(NSString *key)
{
    NSString *s = [MPConnection shared].section;
    return s ? [NSString stringWithFormat:@"/library/sections/%@/all?type=10&artist.id=%@&sort=viewCount:desc", s, key] : nil;
}

// only tracks of this artist that were really played: nothing wrong is shown if the server ignores the filter
static NSArray *MPPlayed(NSArray *items, NSString *key)
{
    NSMutableArray *a = [NSMutableArray array];
    for (NSDictionary *d in items)
        if ([[d objectForKey:@"type"] isEqualToString:@"track"] && [[d objectForKey:@"gk"] isEqualToString:key]
            && [[d objectForKey:@"plays"] intValue] > 0) [a addObject:d];
    return a;
}

// newest first; albums without a year last
static NSArray *MPNewestFirst(NSArray *albums)
{
    return [albums sortedArrayWithOptions:NSSortStable usingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        int x = [[a objectForKey:@"year"] intValue], y = [[b objectForKey:@"year"] intValue];
        if (x != y) return x > y ? NSOrderedAscending : NSOrderedDescending;
        NSString *p = [a objectForKey:@"date"] ?: @"", *q = [b objectForKey:@"date"] ?: @"";
        return [q compare:p];
    }];
}

// the first `max` characters, without cutting a composed one
static NSString *MPHead(NSString *s, NSUInteger max)
{
    if ([s length] <= max) return s;
    return [[s substringToIndex:[s rangeOfComposedCharacterSequenceAtIndex:max].location] stringByAppendingString:@"…"];
}

static NSString *MPTags(id metadata, NSString *field, NSUInteger max)
{
    NSMutableArray *a = [NSMutableArray array];
    for (id t in MPArray(MPGet(metadata, field))) {
        NSString *s = MPStr(MPGet(t, @"tag"));
        if ([s length] && [a count] < max) [a addObject:s];
    }
    return [a componentsJoinedByString:@" · "];
}

#pragma mark - header

@interface MPArtistHeader : UIView {
@public
    UIImageView *photo;
    UILabel *genres, *country;
    NSMutableArray *buttons;        // side by side under the photo
    UILabel *name;
}
@end

@implementation MPArtistHeader
- (id)initWithFrame:(CGRect)frame
{
    if ((self = [super initWithFrame:frame])) {
        self.backgroundColor = MPBackColor();
        photo = [[UIImageView alloc] initWithFrame:CGRectMake(10, 10, PHOTO, PHOTO)];
        photo.backgroundColor = MPRowColor();
        photo.contentMode = UIViewContentModeCenter;
        name = MPLabel(CGRectZero, 17, YES, MPTextColor());
        name.numberOfLines = 2;
        genres = MPLabel(CGRectZero, 13, NO, MPSubColor());
        country = MPLabel(CGRectZero, 13, NO, MPSubColor());
        buttons = [NSMutableArray array];
        for (UIView *v in [NSArray arrayWithObjects:photo, name, genres, country, nil]) [self addSubview:v];
    }
    return self;
}

- (void)layoutSubviews
{
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width, x = PHOTO + 20;
    name.frame = CGRectMake(x, 8, w - x - 10, 44);
    genres.frame = CGRectMake(x, 54, w - x - 10, 18);
    country.frame = CGRectMake(x, 73, w - x - 10, 18);
    NSUInteger n = [buttons count], i = 0;
    CGFloat bw = n ? floor((w - 20 - 8 * (n - 1)) / n) : 0;
    for (UIButton *b in buttons) b.frame = CGRectMake(10 + (bw + 8) * i++, PHOTO + 20, bw, 38);
}
@end

#pragma mark - biography

@interface MPBioCell : UITableViewCell {
@public
    UILabel *text, *more;
}
@end

@implementation MPBioCell
- (id)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)rid
{
    if ((self = [super initWithStyle:style reuseIdentifier:rid])) {
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        text = MPLabel(CGRectZero, BIO_FONT, NO, MPTextColor());
        text.numberOfLines = 4;
        more = MPLabel(CGRectZero, BIO_FONT, YES, MPAccentColor());
        more.text = L(@"artist.more");
        [self.contentView addSubview:text];
        [self.contentView addSubview:more];
        self.isAccessibilityElement = YES;
    }
    return self;
}

- (void)layoutSubviews
{
    [super layoutSubviews];
    CGFloat w = self.contentView.bounds.size.width, h = self.contentView.bounds.size.height;
    text.frame = CGRectMake(10, 8, w - 20, h - (more.hidden ? 16 : 40));
    more.frame = CGRectMake(10, h - 28, w - 20, 20);
}
@end

@interface MPBioController : UIViewController
@property (nonatomic, copy) NSString *text;
@end

@implementation MPBioController
- (void)loadView
{
    UITextView *v = [[UITextView alloc] initWithFrame:CGRectMake(0, 0, 320, 416)];
    v.editable = NO;
    v.backgroundColor = MPBackColor();
    v.textColor = MPTextColor();
    v.font = [UIFont systemFontOfSize:15];
    v.indicatorStyle = UIScrollViewIndicatorStyleWhite;
    v.text = _text;
    self.view = v;
}

- (BOOL)shouldAutorotateToInterfaceOrientation:(UIInterfaceOrientation)o { return UI_USER_INTERFACE_IDIOM() == UIUserInterfaceIdiomPad || o == UIInterfaceOrientationPortrait; }
@end

#pragma mark - all the most played

@interface MPTopController : MPTableController
@property (nonatomic, copy) NSString *key;
@end

@implementation MPTopController {
    NSArray *_tracks;
    MPCancelFlag *_request;
    UILabel *_footer;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    _footer = MPLabel(CGRectMake(0, 0, self.view.bounds.size.width, 60), 14, NO, MPSubColor());
    _footer.numberOfLines = 2;
    _footer.textAlignment = NSTextAlignmentCenter;
    self.tableView.tableFooterView = _footer;
    [self load];
}

- (void)load
{
    if (_tracks || _request) return;
    NSString *path = MPTopPath(_key);
    __weak MPTopController *weak = self;
    _footer.text = L(@"loading");
    _request = path ? MPArtistFetch(path, 0, TOP_ALL, ^(NSDictionary *mc, NSArray *items, NSString *error) {
        [weak loaded:mc ? items : nil error:error];
    }) : nil;
    if (!_request) _footer.text = [MPConnection shared].status;
}

- (void)loaded:(NSArray *)items error:(NSString *)error
{
    _request = nil;
    if (!items) { _footer.text = error; return; }
    _tracks = MPPlayed(items, _key);
    _footer.text = [_tracks count] ? @"" : L(@"empty");
    [self.tableView reloadData];
}

- (void)connectionReady { [self load]; }
- (NSArray *)itemsInSection:(NSInteger)s { return _tracks; }
- (void)dealloc { if (_request) _request->value = 1; }
@end

#pragma mark - artist

@implementation MPArtistController {
    NSDictionary *_item;
    NSString *_key;
    // what is on screen
    NSArray *_albums, *_top, *_similar;
    NSString *_bio, *_preview;
    NSUInteger _places;             // empty rows kept for the most played tracks that are on their way
    BOOL _seeAll;
    // what has arrived, applied by -refresh
    NSArray *_gotAlbums, *_gotTop, *_gotSimilar;
    NSString *_gotBio, *_gotGenres, *_gotCountry;
    BOOL _gotSeeAll, _topFailed, _wantSimilar;
    MPCancelFlag *_requests[REQUESTS];
    NSMutableArray *_pages;         // albums while more pages follow
    NSUInteger _offset;
    NSString *_error;
    MPArtistHeader *_header;
    NSOperation *_photo;
    UIButton *_footer;
    UIActivityIndicatorView *_spin;
    CGFloat _width;
}

- (id)initWithItem:(NSDictionary *)item
{
    if ((self = [super initWithStyle:UITableViewStylePlain])) {
        _item = item;
        _key = [[item objectForKey:@"k"] copy];
        self.title = [item objectForKey:@"t"];
    }
    return self;
}

- (void)dealloc
{
    for (int i = 0; i < REQUESTS; i++) if (_requests[i]) _requests[i]->value = 1;
    [_photo cancel];
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    CGFloat w = self.view.bounds.size.width;
    _header = [[MPArtistHeader alloc] initWithFrame:CGRectMake(0, 0, w, HEADER_H)];
    _header->name.text = [_item objectForKey:@"t"];
    UIButton *play = MPBigButton(L(@"play"), YES), *shuffle = MPBigButton(L(@"shuffle"), NO),
             *radio = MPBigButton(L(@"radio.name"), NO);
    [play addTarget:self action:@selector(playAll:) forControlEvents:UIControlEventTouchUpInside];
    [shuffle addTarget:self action:@selector(random:) forControlEvents:UIControlEventTouchUpInside];
    [radio addTarget:self action:@selector(startRadio) forControlEvents:UIControlEventTouchUpInside];
    for (UIButton *b in [NSArray arrayWithObjects:play, shuffle, radio, nil]) {
        [_header addSubview:b];
        [_header->buttons addObject:b];
    }
    self.tableView.tableHeaderView = _header;
    _footer = [UIButton buttonWithType:UIButtonTypeCustom];
    _footer.frame = CGRectMake(0, 0, w, 60);
    _footer.titleLabel.font = [UIFont systemFontOfSize:14];
    _footer.titleLabel.numberOfLines = 2;
    _footer.titleLabel.textAlignment = NSTextAlignmentCenter;
    [_footer setTitleColor:MPSubColor() forState:UIControlStateNormal];
    [_footer addTarget:self action:@selector(load) forControlEvents:UIControlEventTouchUpInside];
    _spin = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleWhite];
    _spin.center = CGPointMake(w / 2, 30);
    _spin.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin;
    [_footer addSubview:_spin];
    self.tableView.tableFooterView = _footer;
    [self load];
}

- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    [self loadPhoto];
}

- (void)didReceiveMemoryWarning
{
    [super didReceiveMemoryWarning];
    if (![self isViewLoaded] || self.view.window) return;
    [_photo cancel];
    _photo = nil;
    _header->photo.image = nil;         // loaded again when the page is back
}

- (void)viewDidLayoutSubviews
{
    [super viewDidLayoutSubviews];
    // the height of the excerpt depends on the width
    if (_width != self.tableView.bounds.size.width) {
        _width = self.tableView.bounds.size.width;
        if (_preview) [self.tableView reloadData];
    }
}

- (void)loadPhoto
{
    if (_header->photo.image.size.width >= PHOTO) return;
    _header->photo.image = MPIcon(@"artist", 40, [UIColor colorWithWhite:0.38 alpha:1]);
    __weak MPArtistController *weak = self;
    [_photo cancel];
    _photo = [[MPImages shared] load:[_item objectForKey:@"thumb"] points:PHOTO done:^(UIImage *img) {
        MPArtistController *me = weak;
        if (me && img) me->_header->photo.image = img;
    }];
}

#pragma mark requests

// what has not arrived yet is asked for
- (void)load
{
    if (![MPConnection shared].server) {
        if (!_gotAlbums) { _error = [MPConnection shared].status; [self updateFooter]; }
        return;
    }
    __weak MPArtistController *weak = self;
    _error = nil;
    [self loadAlbums];
    NSString *top = MPTopPath(_key);
    if ((!_gotTop || _topFailed) && !_requests[REQ_TOP] && top)
        _requests[REQ_TOP] = MPArtistFetch(top, 0, TOP + 1, ^(NSDictionary *mc, NSArray *items, NSString *error) {
            [weak topArrived:mc ? items : nil];
        });
    if (!_gotBio && !_requests[REQ_ABOUT])
        _requests[REQ_ABOUT] = MPArtistFetch([@"/library/metadata/" stringByAppendingString:_key], 0, 1,
                                             ^(NSDictionary *mc, NSArray *items, NSString *error) { [weak aboutArrived:mc]; });
    else [self loadSimilar];
    [self updateFooter];
}

- (void)loadAlbums
{
    if (_gotAlbums || _requests[REQ_ALBUMS]) return;
    __weak MPArtistController *weak = self;
    _requests[REQ_ALBUMS] = MPArtistFetch([NSString stringWithFormat:@"/library/metadata/%@/children", _key], _offset, ALBUM_PAGE,
                                          ^(NSDictionary *mc, NSArray *items, NSString *error) {
        [weak albumsArrived:mc items:items error:error];
    });
}

- (void)albumsArrived:(NSDictionary *)mc items:(NSArray *)items error:(NSString *)error
{
    _requests[REQ_ALBUMS] = nil;
    if (!mc) { _error = error; [self updateFooter]; return; }
    if (!_pages) _pages = [NSMutableArray array];
    [_pages addObjectsFromArray:items];
    NSUInteger count = [MPArray(MPGet(mc, @"Metadata")) count];
    long total = [MPStr(MPGet(mc, @"totalSize")) intValue];
    _offset += count;
    if (count && _offset < ALBUM_MAX && (total > 0 ? (long)_offset < total : count == ALBUM_PAGE)) { [self loadAlbums]; return; }
    _gotAlbums = MPNewestFirst(_pages);
    _pages = nil;
    [self refresh];
}

- (void)topArrived:(NSArray *)items
{
    _requests[REQ_TOP] = nil;
    NSArray *played = MPPlayed(items, _key);
    _gotSeeAll = [played count] > TOP;
    if (_gotSeeAll) played = [played subarrayWithRange:NSMakeRange(0, TOP)];
    _gotTop = played;               // empty also after a failure: the places kept for it are given back
    _topFailed = !items;            // and it is asked again at the next connection
    [self refresh];
}

- (void)aboutArrived:(NSDictionary *)mc
{
    _requests[REQ_ABOUT] = nil;
    id m = [MPArray(MPGet(mc, @"Metadata")) count] ? [MPGet(mc, @"Metadata") objectAtIndex:0] : nil;
    if (!m) return;
    _gotBio = MPHead([MPStr(MPGet(m, @"summary")) stringByTrimmingCharactersInSet:
                      [NSCharacterSet whitespaceAndNewlineCharacterSet]], BIO_MAX);
    _gotGenres = MPTags(m, @"Genre", 3);
    _gotCountry = MPTags(m, @"Country", 2);
    _wantSimilar = [MPArray(MPGet(m, @"Similar")) count] > 0;
    [self loadSimilar];
    [self refresh];
}

// the server matches the names of the "Similar" tags with its own artists
- (void)loadSimilar
{
    if (!_wantSimilar || _gotSimilar || _requests[REQ_SIMILAR]) return;
    __weak MPArtistController *weak = self;
    _requests[REQ_SIMILAR] = MPArtistFetch([NSString stringWithFormat:@"/library/metadata/%@/similar?count=%d", _key, SIMILAR],
                                           0, SIMILAR, ^(NSDictionary *mc, NSArray *items, NSString *error) {
        [weak similarArrived:mc ? items : nil];
    });
}

- (void)similarArrived:(NSArray *)items
{
    _requests[REQ_SIMILAR] = nil;
    if (!items) return;
    NSMutableArray *a = [NSMutableArray array];
    for (NSDictionary *d in items)
        if ([[d objectForKey:@"type"] isEqualToString:@"artist"] && ![[d objectForKey:@"k"] isEqualToString:_key]
            && [a count] < SIMILAR) [a addObject:d];
    _gotSimilar = a;
    [self refresh];
}

- (void)connectionReady { [self load]; }

#pragma mark display

- (void)updateFooter
{
    NSString *t = @"";
    BOOL busy = !_gotAlbums && _requests[REQ_ALBUMS];
    if (busy) [_spin startAnimating]; else [_spin stopAnimating];
    if (!busy) {
        if (_error && !_gotAlbums) t = [NSString stringWithFormat:@"%@\n%@", _error, L(@"tapRetry")];
        else if (_gotAlbums && ![_gotAlbums count]) t = L(@"empty");
    }
    [_footer setTitle:t forState:UIControlStateNormal];
    // no blank space under a complete page
    CGFloat h = busy || [t length] ? 60 : 0;
    if (_footer.frame.size.height != h) {
        _footer.frame = CGRectMake(0, 0, self.tableView.bounds.size.width, h);
        self.tableView.tableFooterView = _footer;
    }
}

// puts on screen what has arrived, without moving the rows that are being looked at or touched
- (void)refresh
{
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(refresh) object:nil];
    if ([_gotGenres length]) _header->genres.text = _gotGenres;         // inside the header: nothing moves
    if ([_gotCountry length]) _header->country.text = _gotCountry;
    [self updateFooter];
    if (!_gotAlbums) return;            // the rest waits for the albums, which go in between
    UITableView *tv = self.tableView;
    if (tv.tracking || tv.dragging || tv.decelerating) {
        [self performSelector:@selector(refresh) withObject:nil afterDelay:0.3];
        return;
    }
    // the first album or later row on screen stays where it is
    NSIndexPath *anchor = nil;
    for (NSIndexPath *ip in [tv indexPathsForVisibleRows]) if (ip.section != SEC_TOP) { anchor = ip; break; }
    CGFloat was = anchor ? [tv rectForRowAtIndexPath:anchor].origin.y : 0;

    BOOL first = !_albums;
    _albums = _gotAlbums;
    if (_gotTop) { _top = _gotTop; _seeAll = _gotSeeAll; _places = 0; }
    else if (first && _requests[REQ_TOP]) {
        // an album that was played announces tracks to come: their room is taken at once
        NSUInteger plays = 0;
        for (NSDictionary *d in _albums) plays += [[d objectForKey:@"plays"] intValue];
        _places = MIN(plays, (NSUInteger)TOP);
    }
    if (_gotSimilar) _similar = _gotSimilar;
    if ([_gotBio length] && ![_bio isEqualToString:_gotBio]) {
        _bio = _gotBio;
        _preview = [[MPHead(_bio, BIO_PREVIEW) componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]
                    componentsJoinedByString:@" "];
    }
    [tv reloadData];
    if (anchor && tv.contentOffset.y >= HEADER_H) {             // with the header in sight the new rows just appear under it
        CGFloat moved = [tv rectForRowAtIndexPath:anchor].origin.y - was;
        if (moved) tv.contentOffset = CGPointMake(0, MAX(0, tv.contentOffset.y + moved));
    }
}

#pragma mark table

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv { return SECTIONS; }

- (NSArray *)itemsInSection:(NSInteger)s
{
    return s == SEC_TOP ? _top : s == SEC_ALBUMS ? _albums : s == SEC_SIMILAR ? _similar : nil;
}

- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s
{
    if (s == SEC_TOP) return _top ? [_top count] : _places;
    if (s == SEC_BIO) return _preview ? 1 : 0;
    return [[self itemsInSection:s] count];
}

// width: 1 if there is more to read than the excerpt, else 0; height: of the excerpt
- (CGSize)measureBio
{
    UIFont *f = [UIFont systemFontOfSize:BIO_FONT];
    CGFloat four = f.lineHeight * 4;
    CGSize s = [_preview sizeWithFont:f constrainedToSize:CGSizeMake(self.tableView.bounds.size.width - 20, four + f.lineHeight)
                        lineBreakMode:NSLineBreakByWordWrapping];
    BOOL more = s.height > four + 1 || [_bio length] > BIO_PREVIEW;
    return CGSizeMake(more ? 1 : 0, ceil(MIN(s.height, four)) + 1);
}

- (CGFloat)tableView:(UITableView *)tv heightForRowAtIndexPath:(NSIndexPath *)ip
{
    if (ip.section != SEC_BIO) return ROW_H;
    CGSize s = [self measureBio];
    return s.width ? s.height + 40 : s.height + 16;
}

- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip
{
    if (ip.section == SEC_BIO) {
        MPBioCell *c = [tv dequeueReusableCellWithIdentifier:@"bio"]
            ?: [[MPBioCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"bio"];
        BOOL more = [self measureBio].width > 0;
        c->text.text = _preview;
        c->more.hidden = !more;
        c.accessibilityLabel = more ? [NSString stringWithFormat:@"%@, %@", _preview, L(@"artist.more")] : _preview;
        c.accessibilityTraits = more ? UIAccessibilityTraitButton : UIAccessibilityTraitStaticText;
        [c setNeedsLayout];
        return c;
    }
    if (ip.section == SEC_TOP && !_top) {
        UITableViewCell *c = [tv dequeueReusableCellWithIdentifier:@"place"]
            ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"place"];
        c.selectionStyle = UITableViewCellSelectionStyleNone;
        c.isAccessibilityElement = NO;
        return c;
    }
    return [super tableView:tv cellForRowAtIndexPath:ip];
}

- (NSString *)tableView:(UITableView *)tv titleForHeaderInSection:(NSInteger)s
{
    if (![self tableView:tv numberOfRowsInSection:s]) return nil;
    return L(s == SEC_TOP ? @"artist.popular" : s == SEC_ALBUMS ? @"menu.albums" : s == SEC_BIO ? @"artist.about"
             : @"artist.similar");
}

// the first header is taller from the start: "See all" appears in it without moving anything
- (CGFloat)tableView:(UITableView *)tv heightForHeaderInSection:(NSInteger)s
{
    CGFloat h = [super tableView:tv heightForHeaderInSection:s];
    return h && s == SEC_TOP ? 36 : h;
}

- (UIView *)tableView:(UITableView *)tv viewForHeaderInSection:(NSInteger)s
{
    UIView *v = [super tableView:tv viewForHeaderInSection:s];
    if (!v || s != SEC_TOP) return v;
    CGFloat w = v.bounds.size.width;
    v.frame = CGRectMake(0, 0, w, 36);
    UILabel *l = [v.subviews objectAtIndex:0];
    l.frame = CGRectMake(10, 0, w - 140, 36);
    if (_seeAll) {
        UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
        b.frame = CGRectMake(w - 130, 0, 120, 36);
        b.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin;
        b.contentHorizontalAlignment = UIControlContentHorizontalAlignmentRight;
        b.titleLabel.font = [UIFont boldSystemFontOfSize:13];
        b.titleLabel.adjustsFontSizeToFitWidth = YES;
        [b setTitle:L(@"artist.seeAll") forState:UIControlStateNormal];
        [b setTitleColor:MPTextColor() forState:UIControlStateNormal];
        [b addTarget:self action:@selector(seeAll) forControlEvents:UIControlEventTouchUpInside];
        [v addSubview:b];
    }
    return v;
}

- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip
{
    if (ip.section != SEC_BIO) { [super tableView:tv didSelectRowAtIndexPath:ip]; return; }
    if (![self measureBio].width) return;
    MPBioController *c = [MPBioController new];
    c.title = self.title;
    c.text = _bio;
    [self.navigationController pushViewController:c animated:YES];
}

#pragma mark buttons

- (void)seeAll
{
    MPTopController *c = [[MPTopController alloc] initWithStyle:UITableViewStylePlain];
    c.title = L(@"artist.popular");
    c.key = _key;
    [self.navigationController pushViewController:c animated:YES];
}

- (void)startRadio { MPRadioStart(_item); }

- (void)random:(UIButton *)b
{
    MPStartRandom([NSString stringWithFormat:@"/library/metadata/%@/allLeaves", _key], NO, b);
}

// every track in the server's order; the queue is refilled along the way
- (void)playAll:(UIButton *)b
{
    NSString *path = [NSString stringWithFormat:@"/library/metadata/%@/allLeaves", _key];
    b.enabled = NO;
    MPFetchPage(path, 0, 100, ^(NSArray *items, NSArray *raw, long total, NSString *error) {
        b.enabled = YES;
        NSMutableArray *tracks = [NSMutableArray array];
        for (NSDictionary *d in items) if ([[d objectForKey:@"type"] isEqualToString:@"track"]) [tracks addObject:d];
        if (![tracks count]) {
            if (error) [[[UIAlertView alloc] initWithTitle:error message:nil delegate:nil cancelButtonTitle:L(@"ok")
                                         otherButtonTitles:nil] show];
            return;
        }
        [[MPPlayback shared] playTracks:tracks index:0 continuing:path at:(long)[raw count] total:total];
        [[NSNotificationCenter defaultCenter] postNotificationName:MPShowNowPlayingNotification object:nil];
    });
}
@end
