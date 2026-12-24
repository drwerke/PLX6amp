// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
#import "MPBrowse.h"
#import "MPConnection.h"
#import "MPDownloads.h"
#import "MPDownloadsSearch.h"
#import "MPDownloadsUI.h"
#import "MPGoTo.h"
#import "MPImages.h"
#import "MPLanguage.h"
#import "MPPlayback.h"
#import "MPPlaylists.h"
#import "MPRating.h"
#import "MPRow.h"
#import "MPTheme.h"

NSString *const MPShowNowPlayingNotification = @"MPShowNowPlaying";

#define PAGE 100
#define MAX_ALL 3000

NSDictionary *MPItemFromMetadata(id m)
{
    NSString *type = MPStr(MPGet(m, @"type")), *key = MPStr(MPGet(m, @"ratingKey"));
    if (!MPSafeKey(key)) return nil;
    NSString *title = MPStr(MPGet(m, @"title")), *thumb = MPStr(MPGet(m, @"thumb"));
    if (![thumb length]) thumb = MPStr(MPGet(m, @"composite"));
    if (![thumb length]) thumb = MPStr(MPGet(m, @"parentThumb"));
    NSMutableDictionary *d = [NSMutableDictionary dictionaryWithObjectsAndKeys:type, @"type", key, @"k", title, @"t",
                              thumb, @"thumb", nil];
    if ([type isEqualToString:@"track"]) {
        id media = [MPArray(MPGet(m, @"Media")) count] ? [MPGet(m, @"Media") objectAtIndex:0] : nil;
        id part = [MPArray(MPGet(media, @"Part")) count] ? [MPGet(media, @"Part") objectAtIndex:0] : nil;
        NSString *artist = MPStr(MPGet(m, @"originalTitle"));
        if (![artist length]) artist = MPStr(MPGet(m, @"grandparentTitle"));
        NSString *cont = MPStr(MPGet(media, @"container"));
        if (![cont length]) cont = MPStr(MPGet(part, @"container"));
        [d setObject:artist forKey:@"a"];
        [d setObject:MPStr(MPGet(m, @"parentTitle")) forKey:@"al"];
        [d setObject:MPStr(MPGet(part, @"key")) forKey:@"part"];
        [d setObject:[MPStr(MPGet(media, @"audioCodec")) lowercaseString] forKey:@"codec"];
        [d setObject:[cont lowercaseString] forKey:@"cont"];
        [d setObject:[NSNumber numberWithInt:[MPStr(MPGet(media, @"bitrate")) intValue]] forKey:@"br"];
        [d setObject:[NSNumber numberWithLongLong:[MPStr(MPGet(m, @"duration")) longLongValue]] forKey:@"dur"];
        [d setObject:MPStr(MPGet(m, @"index")) forKey:@"idx"];
        // an entry of an ordinary playlist: what removing and reordering refer to
        if (MPSafeKey(MPStr(MPGet(m, @"playlistItemID")))) [d setObject:MPStr(MPGet(m, @"playlistItemID")) forKey:@"pid"];
        [d setObject:[NSNumber numberWithLongLong:[MPStr(MPGet(part, @"size")) longLongValue]] forKey:@"size"];
        [d setObject:MPStr(MPGet(m, @"parentRatingKey")) forKey:@"pk"];
        [d setObject:MPStr(MPGet(m, @"grandparentRatingKey")) forKey:@"gk"];
        NSString *rate = MPStr(MPGet(m, @"userRating"));
        if ([rate length]) [d setObject:[NSNumber numberWithFloat:[rate floatValue]] forKey:@"rate"];
        // loudness of the audio stream, when the server happens to send it
        for (id st in MPArray(MPGet(part, @"Stream"))) {
            if ([MPStr(MPGet(st, @"streamType")) intValue] != 2) continue;
            NSArray *rg = [NSArray arrayWithObjects:MPStr(MPGet(st, @"gain")), MPStr(MPGet(st, @"peak")),
                           MPStr(MPGet(st, @"albumGain")), MPStr(MPGet(st, @"albumPeak")), nil];
            if (![[rg componentsJoinedByString:@""] isEqualToString:@""]) [d setObject:rg forKey:@"rg"];
            break;
        }
    } else if ([type isEqualToString:@"album"]) {
        NSString *year = MPStr(MPGet(m, @"year"));
        [d setObject:MPStr(MPGet(m, @"parentTitle")) forKey:@"a"];
        [d setObject:year forKey:@"year"];
    } else if ([type isEqualToString:@"playlist"]) {
        [d setObject:MPStr(MPGet(m, @"leafCount")) forKey:@"count"];
        if ([MPStr(MPGet(m, @"smart")) intValue]) [d setObject:@"1" forKey:@"smart"];
    } else if (![type isEqualToString:@"artist"]) return nil;
    return d;
}

// requests one page; the block runs on the main thread with the items (nil = error)
void MPFetchPage(NSString *path, NSUInteger start, NSUInteger size,
                        void (^done)(NSArray *items, NSArray *raw, long total, NSString *error))
{
    MPServer *srv = [MPConnection shared].server;
    if (!srv) { done(nil, nil, 0, [MPConnection shared].status); return; }
    NSString *url = [srv.base stringByAppendingString:path];
    NSString *headers = [MPHeaders(srv.token) stringByAppendingFormat:
                         @"X-Plex-Container-Start: %lu\r\nX-Plex-Container-Size: %lu\r\n", (unsigned long)start, (unsigned long)size];
    MPRunNet(^{
        NSString *error = nil;
        int status = 0;
        id json = MPRequest(@"server (library)", @"GET", url, headers, 0, &status, &error);
        NSDictionary *mc = MPGet(json, @"MediaContainer");
        NSArray *raw = MPArray(MPGet(mc, @"Metadata"));
        NSMutableArray *items = [NSMutableArray array];
        for (id m in raw) { NSDictionary *d = MPItemFromMetadata(m); if (d) [items addObject:d]; }
        long total = [MPStr(MPGet(mc, @"totalSize")) intValue];
        MPMain(^{
            if (!json && !status) [[MPConnection shared] reconnect];
            done(json ? items : nil, raw, total, error);
        });
    });
}

NSString *const MPAllTracksPath = @"/library/sections/{s}/all?type=10&sort=addedAt";

static void MPAlert(NSString *message)
{
    [[[UIAlertView alloc] initWithTitle:message message:nil delegate:nil cancelButtonTitle:L(@"ok")
                      otherButtonTitles:nil] show];
}

void MPStartRandom(NSString *path, BOOL endless, UIButton *button)
{
    if ([path rangeOfString:@"{s}"].location != NSNotFound) {
        NSString *section = [MPConnection shared].section;
        if (!section) { MPAlert([MPConnection shared].status); return; }
        path = [path stringByReplacingOccurrencesOfString:@"{s}" withString:section];
    }
    button.enabled = NO;
    [[MPPlayback shared] playRandom:path endless:endless done:^(NSString *error) {
        button.enabled = YES;
        if (error) MPAlert(error);
        else [[NSNotificationCenter defaultCenter] postNotificationName:MPShowNowPlayingNotification object:nil];
    }];
    // if something else is chosen meanwhile the block never runs: the button is enabled again anyway
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ button.enabled = YES; });
}

// all the tracks of an album, artist or playlist
static void MPFetchTracks(NSDictionary *item, void (^done)(NSArray *tracks))
{
    NSString *type = [item objectForKey:@"type"], *k = [item objectForKey:@"k"];
    NSString *path = [type isEqualToString:@"playlist"] ? [NSString stringWithFormat:@"/playlists/%@/items", k] :
                     [NSString stringWithFormat:@"/library/metadata/%@/%@", k, [type isEqualToString:@"artist"] ? @"allLeaves" : @"children"];
    MPFetchPage(path, 0, 1000, ^(NSArray *items, NSArray *raw, long total, NSString *error) {
        NSMutableArray *tracks = [NSMutableArray array];
        for (NSDictionary *d in items) if ([[d objectForKey:@"type"] isEqualToString:@"track"]) [tracks addObject:d];
        done(tracks);
    });
}

static void MPPlayFrom(NSArray *items, NSDictionary *chosen)
{
    NSMutableArray *tracks = [NSMutableArray array];
    int index = 0;
    for (NSDictionary *d in items) {
        if (![[d objectForKey:@"type"] isEqualToString:@"track"]) continue;
        if (d == chosen) index = (int)[tracks count];
        [tracks addObject:d];
    }
    [[MPPlayback shared] playTracks:tracks index:index];
}

// albums of an artist, with shuffle over all their tracks
@interface MPArtistController : MPListController
@property (nonatomic, copy) NSString *key;
@end

UIViewController *MPControllerFor(NSDictionary *d)
{
    NSString *type = [d objectForKey:@"type"], *k = [d objectForKey:@"k"], *title = [d objectForKey:@"t"];
    if ([d objectForKey:@"sid"] && ![type isEqualToString:@"artist"])       // an album on the device
        return [[MPDownloadsController alloc] initWithCollection:d];
    if ([type isEqualToString:@"artist"]) {
        MPArtistController *c = [[MPArtistController alloc] initWithPath:[NSString stringWithFormat:@"/library/metadata/%@/children", k]
                                                                   title:title];
        c.key = k;
        return c;
    }
    BOOL album = [type isEqualToString:@"album"];
    BOOL editable = [type isEqualToString:@"playlist"] && ![d objectForKey:@"path"] && ![[d objectForKey:@"smart"] boolValue];
    MPAlbumController *c = [[editable ? [MPPlaylistController class] : [MPAlbumController class] alloc] initWithPath:album
        ? [NSString stringWithFormat:@"/library/metadata/%@/children", k]
        : [NSString stringWithFormat:@"/playlists/%@/items", k] title:title];
    c.item = d;
    c.loadAll = YES;
    c.numbered = album;
    return c;
}

#pragma mark - base

@implementation MPTableController {
    NSDictionary *_sheetItem;
    NSArray *_sheetActions;
    NSString *_marks;
}

- (NSArray *)itemsInSection:(NSInteger)section { return [NSArray array]; }
- (void)connectionReady {}

- (void)viewDidLoad
{
    [super viewDidLoad];
    MPStyleTable(self.tableView);
    self.tableView.rowHeight = 53;
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserver:self selector:@selector(connectionChanged) name:MPConnectionChanged object:nil];
    [nc addObserver:self.tableView selector:@selector(reloadData) name:MPPlaybackChanged object:nil];
    [nc addObserver:self selector:@selector(downloadsChanged) name:MPDownloadsChanged object:nil];
    UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(longPress:)];
    [self.tableView addGestureRecognizer:lp];
}

- (void)dealloc
{
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    if ([self isViewLoaded]) [[NSNotificationCenter defaultCenter] removeObserver:self.tableView];
}

- (BOOL)shouldAutorotateToInterfaceOrientation:(UIInterfaceOrientation)o { return UI_USER_INTERFACE_IDIOM() == UIUserInterfaceIdiomPad || o == UIInterfaceOrientationPortrait; }
- (void)connectionChanged { if ([MPConnection shared].server) [self connectionReady]; }

// progress arrives about once a second: redraw only when something on screen changed, so touches are not interrupted
- (void)downloadsChanged
{
    if (self.tableView.editing) return;
    NSMutableString *marks = [NSMutableString string];
    for (NSIndexPath *ip in [self.tableView indexPathsForVisibleRows])
        [marks appendFormat:@"%@|", [[MPDownloads shared] markFor:[self itemAt:ip]] ?: @""];
    if ([marks isEqualToString:_marks]) return;
    _marks = marks;
    [self.tableView reloadData];
}

- (NSDictionary *)itemAt:(NSIndexPath *)ip
{
    NSArray *a = [self itemsInSection:ip.section];
    return ip.row < (NSInteger)[a count] ? [a objectAtIndex:ip.row] : nil;
}

- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return [[self itemsInSection:s] count]; }

- (BOOL)numberedRows { return NO; }

- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip
{
    MPRow *row = [MPRow rowFor:tv];
    NSDictionary *d = [self itemAt:ip];
    NSString *type = [d objectForKey:@"type"], *sub = nil, *detail = nil, *thumb = [d objectForKey:@"thumb"], *number = nil;
    NSString *icon = @"disc";
    BOOL current = NO;
    if ([type isEqualToString:@"track"]) {
        sub = [d objectForKey:@"a"];
        detail = MPDuration([[d objectForKey:@"dur"] longLongValue]);
        current = [[[[MPPlayback shared] currentTrack] objectForKey:@"k"] isEqualToString:[d objectForKey:@"k"]];
        if ([self numberedRows]) { number = [d objectForKey:@"idx"]; thumb = nil; }
    } else if ([type isEqualToString:@"album"]) {
        sub = [[d objectForKey:@"year"] length] ? [NSString stringWithFormat:@"%@ · %@", [d objectForKey:@"a"],
                                                   [d objectForKey:@"year"]] : [d objectForKey:@"a"];
    } else if ([type isEqualToString:@"artist"]) {
        icon = @"artist";
    } else if ([type isEqualToString:@"playlist"]) {
        icon = @"playlist";
        sub = MPPlural(@"tracks.count", [[d objectForKey:@"count"] intValue]);
    }
    NSString *mark = [[MPDownloads shared] markFor:d];
    if (mark) detail = detail ? [NSString stringWithFormat:@"%@  %@", mark, detail] : mark;
    [row setTitle:[d objectForKey:@"t"] subtitle:sub detail:detail thumb:thumb number:number placeholder:icon current:current];
    if ([type isEqualToString:@"track"]) {
        UIButton *b = (UIButton *)row.accessoryView;
        if (!b) {
            b = [UIButton buttonWithType:UIButtonTypeCustom];
            b.frame = CGRectMake(0, 0, 38, 52);
            [b setImage:MPIcon(@"more", 18, MPSubColor()) forState:UIControlStateNormal];
            b.accessibilityLabel = L(@"ax.more");
            [b addTarget:self action:@selector(more:event:) forControlEvents:UIControlEventTouchUpInside];
            row.accessoryView = b;
        }
    } else row.accessoryView = nil;
    return row;
}

- (void)tableView:(UITableView *)tv willDisplayCell:(UITableViewCell *)cell forRowAtIndexPath:(NSIndexPath *)ip
{
    cell.backgroundColor = MPRowColor();
}

- (UIView *)tableView:(UITableView *)tv viewForHeaderInSection:(NSInteger)s
{
    NSString *t = [self tableView:tv titleForHeaderInSection:s];
    if (![t length]) return nil;
    UIView *v = [[UIView alloc] initWithFrame:CGRectMake(0, 0, tv.bounds.size.width, 26)];
    v.backgroundColor = MPBackColor();
    UILabel *l = MPLabel(CGRectMake(10, 0, v.bounds.size.width - 20, 26), 13, YES, MPAccentColor());
    l.text = [t uppercaseString];
    l.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    [v addSubview:l];
    return v;
}

- (NSString *)tableView:(UITableView *)tv titleForHeaderInSection:(NSInteger)s { return nil; }
- (CGFloat)tableView:(UITableView *)tv heightForHeaderInSection:(NSInteger)s
{
    return [[self tableView:tv titleForHeaderInSection:s] length] ? 26 : 0;
}

- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip
{
    [tv deselectRowAtIndexPath:ip animated:YES];
    NSDictionary *d = [self itemAt:ip];
    if (d) [self open:d in:[self itemsInSection:ip.section]];
}

- (void)open:(NSDictionary *)d in:(NSArray *)items
{
    NSString *type = [d objectForKey:@"type"];
    [self.view endEditing:YES];
    if ([type isEqualToString:@"track"]) {
        MPPlayFrom(items, d);
        [[NSNotificationCenter defaultCenter] postNotificationName:MPShowNowPlayingNotification object:nil];
    } else [self.navigationController pushViewController:MPControllerFor(d) animated:YES];
}

- (void)showActions:(NSDictionary *)d
{
    if (!d) return;
    _sheetItem = d;
    // the menu depends on the item: each button is named, its position means nothing
    NSString *type = [d objectForKey:@"type"];
    NSMutableArray *actions = [NSMutableArray arrayWithObjects:@"queue.playNow", @"queue.playNext", @"queue.add", nil];
    if ([type isEqualToString:@"track"])
        [actions addObjectsFromArray:[NSArray arrayWithObjects:@"goto.album", @"goto.artist", @"rating.rate", nil]];
    if (![type isEqualToString:@"artist"])
        [actions addObject:[[MPDownloads shared] contains:d] ? @"dl.remove" : @"dl.download"];
    if ([type isEqualToString:@"track"] || [type isEqualToString:@"album"]) [actions addObject:@"playlist.add"];
    // what is stored on the device ("sid") is not edited: the server's list is
    if ([type isEqualToString:@"playlist"] && ![d objectForKey:@"path"] && ![d objectForKey:@"sid"] &&
        ![[d objectForKey:@"smart"] boolValue])
        [actions addObjectsFromArray:[NSArray arrayWithObjects:@"playlist.rename", @"playlist.delete", nil]];
    if ([type isEqualToString:@"playlist"] && [[MPDownloads shared] contains:d] &&
        (![d objectForKey:@"sid"] || [[d objectForKey:@"sid"] isEqualToString:[MPDownloads serverId]]))
        [actions addObject:@"dl.update"];
    _sheetActions = actions;
    UIActionSheet *s = [[UIActionSheet alloc] initWithTitle:[d objectForKey:@"t"] delegate:self cancelButtonTitle:nil
        destructiveButtonTitle:nil otherButtonTitles:nil];
    for (NSString *a in actions) [s addButtonWithTitle:L(a)];
    s.cancelButtonIndex = [s addButtonWithTitle:L(@"cancel")];     // stays last
    s.actionSheetStyle = UIActionSheetStyleBlackTranslucent;
    [s showInView:self.view.window.rootViewController.view];
}

- (void)more:(UIButton *)b event:(UIEvent *)e
{
    NSIndexPath *ip = [self.tableView indexPathForRowAtPoint:[[[e allTouches] anyObject] locationInView:self.tableView]];
    if (ip) [self showActions:[self itemAt:ip]];
}

- (void)longPress:(UILongPressGestureRecognizer *)g
{
    if (g.state != UIGestureRecognizerStateBegan) return;
    NSIndexPath *ip = [self.tableView indexPathForRowAtPoint:[g locationInView:self.tableView]];
    if (ip) [self showActions:[self itemAt:ip]];
}

- (void)actionSheet:(UIActionSheet *)s clickedButtonAtIndex:(NSInteger)i
{
    NSDictionary *d = _sheetItem;
    _sheetItem = nil;
    if (i == s.cancelButtonIndex || i < 0 || !d) return;
    if (i >= (NSInteger)[_sheetActions count]) return;
    NSString *what = [_sheetActions objectAtIndex:i];
    if ([what isEqualToString:@"dl.download"]) { [[MPDownloads shared] download:d]; return; }
    if ([what isEqualToString:@"dl.remove"]) { [[MPDownloads shared] remove:d]; return; }
    if ([what isEqualToString:@"dl.update"]) { [[MPDownloads shared] download:d]; return; }
    if ([what isEqualToString:@"playlist.add"]) { [MPPlaylists addItem:d]; return; }
    if ([what isEqualToString:@"playlist.rename"]) {    // once this menu is gone
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC * 2 / 5), dispatch_get_main_queue(),
                       ^{ [MPPlaylists rename:d]; });
        return;
    }
    if ([what isEqualToString:@"playlist.delete"]) { [MPPlaylists remove:d]; return; }
    if ([what hasPrefix:@"goto."]) { MPGoTo(d, [what isEqualToString:@"goto.artist"]); return; }
    if ([what isEqualToString:@"rating.rate"]) {       // once this menu is gone
        UIView *v = self.view.window.rootViewController.view;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC * 2 / 5), dispatch_get_main_queue(),
                       ^{ [MPRating choose:d from:v]; });
        return;
    }
    void (^apply)(NSArray *) = ^(NSArray *tracks) {
        MPPlayback *p = [MPPlayback shared];
        if (![tracks count]) return;
        if ([what isEqualToString:@"queue.playNext"]) [p playNext:tracks];
        else if ([what isEqualToString:@"queue.add"]) [p addToQueue:tracks];
        else if (![[d objectForKey:@"type"] isEqualToString:@"track"] || p.currentItem < 0) [p playTracks:tracks index:0];
        else {                                     // a single track: it is inserted and jumped to, the queue stays
            [p playNext:tracks];
            [p next];
            [p resume];
        }
    };
    if ([[d objectForKey:@"type"] isEqualToString:@"track"]) apply([NSArray arrayWithObject:d]);
    else MPFetchTracks(d, apply);
}
@end

#pragma mark - paginated list

@implementation MPListController {
    NSString *_path, *_error;
    NSMutableArray *_items;
    NSUInteger _offset;
    BOOL _loading, _more;
    long _total;
    int _generation;
    UIButton *_footer;
    UIActivityIndicatorView *_spin;
}

- (id)initWithPath:(NSString *)path title:(NSString *)title
{
    if ((self = [super initWithStyle:UITableViewStylePlain])) {
        _path = [path copy];
        _items = [NSMutableArray array];
        _more = YES;
        self.title = title;
    }
    return self;
}

- (BOOL)numberedRows { return _numbered; }
- (NSArray *)itemsInSection:(NSInteger)section { return _items; }
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv { return 1; }

- (void)viewDidLoad
{
    [super viewDidLoad];
    _footer = [UIButton buttonWithType:UIButtonTypeCustom];
    _footer.frame = CGRectMake(0, 0, self.view.bounds.size.width, 60);
    _footer.titleLabel.font = [UIFont systemFontOfSize:14];
    _footer.titleLabel.numberOfLines = 2;
    _footer.titleLabel.textAlignment = NSTextAlignmentCenter;
    [_footer setTitleColor:MPSubColor() forState:UIControlStateNormal];
    [_footer addTarget:self action:@selector(load) forControlEvents:UIControlEventTouchUpInside];
    _spin = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleWhite];
    _spin.center = CGPointMake(_footer.bounds.size.width / 2, 30);
    _spin.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin;
    [_footer addSubview:_spin];
    self.tableView.tableFooterView = _footer;
    [self load];
}

- (void)connectionReady { if (![_items count]) [self load]; }

- (void)updateFooter
{
    NSString *t = @"";
    if (_loading) [_spin startAnimating]; else [_spin stopAnimating];
    if (!_loading) {
        if (_error) t = [NSString stringWithFormat:@"%@\n%@", _error, L(@"tapRetry")];
        else if (![_items count] && !_more) t = L(@"empty");
    }
    [_footer setTitle:t forState:UIControlStateNormal];
}

- (void)load
{
    if (_loading || !_more) return;
    _loading = YES;
    _error = nil;
    [self updateFooter];
    // "{s}" = music library in use, known only once connected
    NSString *path = _path, *section = [MPConnection shared].section;
    if ([path rangeOfString:@"{s}"].location != NSNotFound) {
        if (!section) { [self page:nil count:0 total:0 error:[MPConnection shared].status generation:_generation]; return; }
        path = [path stringByReplacingOccurrencesOfString:@"{s}" withString:section];
    }
    __weak MPListController *weak = self;
    int gen = _generation;
    MPFetchPage(path, _offset, PAGE, ^(NSArray *items, NSArray *raw, long total, NSString *error) {
        MPListController *me = weak;
        if (me) [me page:items count:[raw count] total:total error:error generation:gen];
    });
}

- (void)page:(NSArray *)items count:(NSUInteger)count total:(long)total error:(NSString *)error generation:(int)gen
{
    if (gen != _generation) return;
    _loading = NO;
    if (!items) { _error = error ?: L(@"err.generic"); [self updateFooter]; return; }
    [_items addObjectsFromArray:items];
    _offset += count;
    _total = total;
    _more = count > 0 && (total > 0 ? (long)_offset < total : count == PAGE);
    [self updateFooter];
    [self.tableView reloadData];
    [self itemsChanged];
    if (_loadAll && _more && _offset < MAX_ALL) [self load];
}

- (void)itemsChanged {}

- (long)total { return _total; }
- (NSString *)resolvedPath
{
    NSString *section = [MPConnection shared].section;
    return section ? [_path stringByReplacingOccurrencesOfString:@"{s}" withString:section] : _path;
}

- (void)resetPath:(NSString *)path
{
    _path = [path copy];
    _generation++;
    [_items removeAllObjects];
    _offset = 0;
    _total = 0;
    _more = YES;
    _loading = NO;
    _error = nil;
    [self.tableView reloadData];
    [self load];
}

- (void)tableView:(UITableView *)tv willDisplayCell:(UITableViewCell *)cell forRowAtIndexPath:(NSIndexPath *)ip
{
    [super tableView:tv willDisplayCell:cell forRowAtIndexPath:ip];
    if (!_error && ip.row + 20 >= (NSInteger)[_items count]) [self performSelector:@selector(load) withObject:nil afterDelay:0];
}
@end

#pragma mark - albums and playlists

@implementation MPAlbumController {
    UIImageView *_cover;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    BOOL album = [[_item objectForKey:@"type"] isEqualToString:@"album"];
    CGFloat w = self.view.bounds.size.width;
    UIView *h = [[UIView alloc] initWithFrame:CGRectMake(0, 0, w, 178)];
    h.backgroundColor = MPBackColor();
    _cover = [[UIImageView alloc] initWithFrame:CGRectMake(10, 10, 110, 110)];
    _cover.backgroundColor = MPRowColor();
    [h addSubview:_cover];
    UILabel *title = MPLabel(CGRectMake(130, 12, w - 140, 58), 17, YES, MPTextColor());
    title.numberOfLines = 3;
    title.tag = MPAlbumTitleTag;
    title.text = [_item objectForKey:@"t"];
    title.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    [h addSubview:title];
    UILabel *sub = MPLabel(CGRectMake(130, 74, w - 140, 42), 13, NO, MPSubColor());
    sub.numberOfLines = 2;
    sub.tag = MPAlbumSubtitleTag;
    sub.text = album ? [NSString stringWithFormat:@"%@\n%@", [_item objectForKey:@"a"] ?: @"", [_item objectForKey:@"year"] ?: @""]
                     : MPPlural(@"tracks.count", [[_item objectForKey:@"count"] intValue]);
    sub.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    [h addSubview:sub];
    UIButton *play = MPBigButton(L(@"play"), YES), *shuffle = MPBigButton(L(@"shuffle"), NO);
    CGFloat bw = floor((w - 36) / 3);
    play.frame = CGRectMake(10, 130, bw, 38);
    shuffle.frame = CGRectMake(18 + bw, 130, bw, 38);
    play.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleRightMargin;
    shuffle.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleLeftMargin |
                               UIViewAutoresizingFlexibleRightMargin;
    MPDownloadButton *get = [MPDownloadButton buttonFor:_item];
    get.frame = CGRectMake(26 + 2 * bw, 130, bw, 38);
    get.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleLeftMargin;
    [h addSubview:get];
    [play addTarget:self action:@selector(playAll) forControlEvents:UIControlEventTouchUpInside];
    [shuffle addTarget:self action:@selector(shuffleAll) forControlEvents:UIControlEventTouchUpInside];
    [h addSubview:play];
    [h addSubview:shuffle];
    self.tableView.tableHeaderView = h;
    __weak MPAlbumController *weak = self;
    [[MPImages shared] load:[_item objectForKey:@"thumb"] points:110 done:^(UIImage *img) {
        MPAlbumController *me = weak;
        if (me) me->_cover.image = img;
    }];
}

- (NSArray *)tracks
{
    NSMutableArray *a = [NSMutableArray array];
    for (NSDictionary *d in [self itemsInSection:0]) if ([[d objectForKey:@"type"] isEqualToString:@"track"]) [a addObject:d];
    return a;
}

- (void)playAll
{
    NSArray *t = [self tracks];
    if (![t count]) return;
    if ([MPPlayback shared].shuffle) [[MPPlayback shared] toggleShuffle];
    [[MPPlayback shared] playTracks:t index:0];
    [[NSNotificationCenter defaultCenter] postNotificationName:MPShowNowPlayingNotification object:nil];
}

- (void)shuffleAll
{
    NSArray *t = [self tracks];
    if (![t count]) return;
    [[MPPlayback shared] playShuffled:t];
    [[NSNotificationCenter defaultCenter] postNotificationName:MPShowNowPlayingNotification object:nil];
}
@end

#pragma mark - artist

@implementation MPArtistController
- (void)viewDidLoad
{
    [super viewDidLoad];
    CGFloat w = self.view.bounds.size.width;
    UIView *h = [[UIView alloc] initWithFrame:CGRectMake(0, 0, w, 56)];
    h.backgroundColor = MPBackColor();
    UIButton *b = MPBigButton(L(@"shuffle"), YES);
    b.frame = CGRectMake(10, 9, w - 20, 38);
    b.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    [b addTarget:self action:@selector(random:) forControlEvents:UIControlEventTouchUpInside];
    [h addSubview:b];
    self.tableView.tableHeaderView = h;
}

- (void)random:(UIButton *)b
{
    MPStartRandom([NSString stringWithFormat:@"/library/metadata/%@/allLeaves", _key], NO, b);
}
@end

#pragma mark - songs

#define QUEUE_FIRST 8      // queued at once; the rest arrives along the way

@implementation MPSongsController {
    UISegmentedControl *_sort;
}

static NSString *MPSongsPath(NSInteger sort)
{
    NSArray *s = [NSArray arrayWithObjects:@"titleSort", @"artist.titleSort,album.titleSort,index", @"addedAt:desc",
                  @"viewCount:desc", nil];
    return [@"/library/sections/{s}/all?type=10&sort=" stringByAppendingString:[s objectAtIndex:sort]];
}

- (id)init
{
    NSInteger sort = [[NSUserDefaults standardUserDefaults] integerForKey:@"songSort"];
    return [super initWithPath:MPSongsPath(sort >= 0 && sort < 4 ? sort : 0) title:L(@"menu.songs")];
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    CGFloat w = self.view.bounds.size.width;
    UIView *h = [[UIView alloc] initWithFrame:CGRectMake(0, 0, w, 96)];
    h.backgroundColor = MPBackColor();
    UIButton *b = MPBigButton(L(@"songs.random"), YES);
    b.frame = CGRectMake(10, 9, w - 20, 38);
    b.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    [b addTarget:self action:@selector(random:) forControlEvents:UIControlEventTouchUpInside];
    [h addSubview:b];
    _sort = [[UISegmentedControl alloc] initWithItems:[NSArray arrayWithObjects:L(@"songs.title"), L(@"songs.artist"),
                                                       L(@"songs.added"), L(@"songs.most"), nil]];
    _sort.segmentedControlStyle = UISegmentedControlStyleBar;
    _sort.tintColor = [UIColor colorWithWhite:0.25 alpha:1];
    [_sort setTitleTextAttributes:[NSDictionary dictionaryWithObject:[UIFont boldSystemFontOfSize:11] forKey:UITextAttributeFont]
                         forState:UIControlStateNormal];
    _sort.frame = CGRectMake(10, 56, w - 20, 30);
    _sort.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    NSInteger sort = [[NSUserDefaults standardUserDefaults] integerForKey:@"songSort"];
    _sort.selectedSegmentIndex = sort >= 0 && sort < 4 ? sort : 0;
    [_sort addTarget:self action:@selector(sortChanged) forControlEvents:UIControlEventValueChanged];
    [h addSubview:_sort];
    self.tableView.tableHeaderView = h;
}

- (void)sortChanged
{
    [[NSUserDefaults standardUserDefaults] setInteger:_sort.selectedSegmentIndex forKey:@"songSort"];
    [self resetPath:MPSongsPath(_sort.selectedSegmentIndex)];
}

- (void)random:(UIButton *)b { MPStartRandom(MPAllTracksPath, YES, b); }

- (void)open:(NSDictionary *)d in:(NSArray *)items
{
    long at = 0;
    NSArray *first = [self runFrom:d max:QUEUE_FIRST at:&at];
    if (![first count]) return;
    [[MPPlayback shared] playTracks:first index:0 continuing:[self resolvedPath]
                                 at:at + (long)[first count] total:[self total]];
    [[NSNotificationCenter defaultCenter] postNotificationName:MPShowNowPlayingNotification object:nil];
}
@end

#pragma mark - search

@implementation MPSearchController {
    NSArray *_sections[3];
    UISearchBar *_bar;
    UILabel *_footer, *_notice;
    int _generation;
    BOOL _local;                                // showing what is in the downloads: the server cannot be reached
    MPDownloadsSearch *_downloads;
}

- (id)init
{
    if ((self = [super initWithStyle:UITableViewStylePlain])) {
        self.title = L(@"menu.search");
        for (int i = 0; i < 3; i++) _sections[i] = [NSArray array];
    }
    return self;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    _bar = [[UISearchBar alloc] initWithFrame:CGRectMake(0, 0, self.view.bounds.size.width, 44)];
    _bar.delegate = self;
    _bar.placeholder = L(@"search.placeholder");
    _bar.autocorrectionType = UITextAutocorrectionTypeNo;
    _bar.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    UIView *h = [[UIView alloc] initWithFrame:_bar.frame];
    _notice = MPLabel(CGRectMake(10, 46, self.view.bounds.size.width - 20, 34), 13, NO, MPAccentColor());
    _notice.numberOfLines = 2;
    _notice.textAlignment = NSTextAlignmentCenter;
    _notice.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    _notice.hidden = YES;
    [h addSubview:_bar];
    [h addSubview:_notice];
    self.tableView.tableHeaderView = h;
    _downloads = [MPDownloadsSearch new];
    __weak MPSearchController *weak = self;
    _downloads.changed = ^{ [weak localResults]; };
    _footer = MPLabel(CGRectMake(0, 0, self.view.bounds.size.width, 80), 14, NO, MPSubColor());
    _footer.numberOfLines = 0;
    _footer.textAlignment = NSTextAlignmentCenter;
    self.tableView.tableFooterView = _footer;
}

- (void)viewDidAppear:(BOOL)animated { [super viewDidAppear:animated]; if (![[_bar text] length]) [_bar becomeFirstResponder]; }
- (void)scrollViewWillBeginDragging:(UIScrollView *)s { [_bar resignFirstResponder]; }
- (void)searchBarSearchButtonClicked:(UISearchBar *)b { [b resignFirstResponder]; }

- (void)searchBar:(UISearchBar *)b textDidChange:(NSString *)text
{
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(search) object:nil];
    _generation++;
    // the downloads answer at once; the server is asked when the typing pauses
    if ([self offline]) { [self search]; return; }
    if (_local) [_downloads search:text];
    [self performSelector:@selector(search) withObject:nil afterDelay:0.5];
}

- (BOOL)offline { return ![MPConnection shared].server || ![[MPDownloads shared] networkReachable]; }

- (void)setLocal:(BOOL)local
{
    _local = local;
    _notice.text = !local ? @"" : L([MPConnection shared].probing ? @"search.localConnecting" : @"search.localOffline");
    UIView *h = self.tableView.tableHeaderView;
    CGRect f = h.frame;
    f.size.height = local ? 82 : 44;
    if (f.size.height == h.frame.size.height) return;
    _notice.hidden = !local;
    h.frame = f;
    self.tableView.tableHeaderView = h;         // the same view: the field keeps the keyboard
}

- (void)searchDownloads:(NSString *)q
{
    for (int i = 0; i < 3; i++) _sections[i] = [NSArray array];
    [self setLocal:YES];
    [_downloads search:q];
}

- (void)localResults
{
    if (!_local) return;
    _footer.text = ![_downloads ready] ? L(@"loading") : [_downloads count] ? @"" : L(@"search.none");
    [self.tableView reloadData];
}

// the server went away or came back: what is typed is searched again where it can be
- (void)connectionChanged
{
    MPConnection *c = [MPConnection shared];
    if (_local) [self setLocal:YES];
    if ([_bar.text length] && !c.probing && (_local || !c.server)) [self search];
}

- (void)downloadsChanged
{
    if (_local) [_downloads refresh];
    [super downloadsChanged];
}

- (void)search
{
    NSString *q = [_bar.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    MPConnection *c = [MPConnection shared];
    MPServer *srv = c.server;
    int gen = ++_generation;
    BOOL offline = [self offline];
    if ([q length] && offline && [[MPDownloads shared] usedBytes] > 0) { [self searchDownloads:q]; return; }
    if ([q length] < 2 || offline) {
        for (int i = 0; i < 3; i++) _sections[i] = [NSArray array];
        [self setLocal:NO];
        _footer.text = srv ? @"" : c.status;
        [self.tableView reloadData];
        return;
    }
    _footer.text = L(@"loading");
    NSString *url = [NSString stringWithFormat:@"%@/hubs/search?query=%@&limit=20%@", srv.base, MPEscape(q),
                     c.section ? [@"&sectionId=" stringByAppendingString:c.section] : @""];
    NSString *headers = MPHeaders(srv.token);
    __weak MPSearchController *weak = self;
    MPRunNet(^{
        NSString *error = nil;
        int status = 0;
        id json = MPRequest(@"server (search)", @"GET", url, headers, 0, &status, &error);
        NSMutableArray *found = [NSMutableArray arrayWithObjects:[NSMutableArray array], [NSMutableArray array],
                                 [NSMutableArray array], nil];
        for (id hub in MPArray(MPGet(MPGet(json, @"MediaContainer"), @"Hub")))
            for (id m in MPArray(MPGet(hub, @"Metadata"))) {
                NSDictionary *d = MPItemFromMetadata(m);
                NSString *type = [d objectForKey:@"type"];
                int k = [type isEqualToString:@"artist"] ? 0 : [type isEqualToString:@"album"] ? 1 :
                        [type isEqualToString:@"track"] ? 2 : -1;
                if (k >= 0) [[found objectAtIndex:k] addObject:d];
            }
        MPMain(^{
            MPSearchController *me = weak;
            if (me) [me results:json ? found : nil unreachable:!json && !status error:error query:q generation:gen];
        });
    });
}

- (void)results:(NSArray *)found unreachable:(BOOL)unreachable error:(NSString *)error query:(NSString *)q generation:(int)gen
{
    if (gen != _generation) return;
    if (unreachable && [[MPDownloads shared] usedBytes] > 0) { [self searchDownloads:q]; return; }
    [self setLocal:NO];
    NSUInteger n = 0;
    for (int i = 0; i < 3; i++) { _sections[i] = found ? [found objectAtIndex:i] : [NSArray array]; n += [_sections[i] count]; }
    _footer.text = !found ? error : n ? @"" : L(@"search.none");
    [self.tableView reloadData];
}

- (NSArray *)itemsInSection:(NSInteger)s { return _local ? [_downloads itemsInSection:s] : s < 3 ? _sections[s] : nil; }
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv { return _local ? MPFoundSections : 3; }
- (NSString *)tableView:(UITableView *)tv titleForHeaderInSection:(NSInteger)s
{
    if (_local) return [_downloads titleForSection:s];
    return [_sections[s] count] ? L(s == 0 ? @"menu.artists" : s == 1 ? @"menu.albums" : @"tracks") : nil;
}

// results from the downloads behave as in "Downloads": only what is on the device is played
- (void)open:(NSDictionary *)d in:(NSArray *)items
{
    if (_local) MPDownloadOpen(d, items, self);
    else [super open:d in:items];
}

- (void)showActions:(NSDictionary *)d
{
    if (!_local) { [super showActions:d]; return; }
    __weak MPSearchController *weak = self;
    MPDownloadActions(d, self, ^{
        MPSearchController *me = weak;
        if (!me) return;
        [me->_downloads drop:d];
        [me.tableView reloadData];
    });
}
@end
