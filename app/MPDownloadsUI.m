// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
#import "MPDownloadsUI.h"
#import "MPDownloads.h"
#import "MPDownloadsSearch.h"
#import "MPGoTo.h"
#import "MPLanguage.h"
#import "MPPlayback.h"
#import "MPSettings.h"
#import "MPTheme.h"
#include "mp_fmt.h"

static BOOL MPPad(void) { return UI_USER_INTERFACE_IDIOM() == UIUserInterfaceIdiomPad; }

static void MPShowPlaying(void)
{
    [[NSNotificationCenter defaultCenter] postNotificationName:MPShowNowPlayingNotification object:nil];
}

#pragma mark - tap and menu

void MPDownloadOpen(NSDictionary *item, NSArray *items, UIViewController *from)
{
    [from.view endEditing:YES];
    if (![[item objectForKey:@"type"] isEqualToString:@"track"]) {
        [from.navigationController pushViewController:[[MPDownloadsController alloc] initWithCollection:item] animated:YES];
        return;
    }
    NSArray *ready = [[MPDownloads shared] playable:items];
    NSUInteger at = [ready indexOfObjectIdenticalTo:item];
    if (at == NSNotFound) return;                       // not on the device (any more)
    [[MPPlayback shared] playTracks:ready index:(int)at];
    MPShowPlaying();
}

@interface MPDownloadMenu : NSObject <UIActionSheetDelegate>
@end

@implementation MPDownloadMenu {
@public
    NSDictionary *_item;
    NSArray *_actions;
    void (^_removing)(void);
}

- (void)actionSheet:(UIActionSheet *)s clickedButtonAtIndex:(NSInteger)i
{
    if (i == s.cancelButtonIndex || i < 0 || i >= (NSInteger)[_actions count]) return;
    NSDictionary *d = _item;
    NSString *what = [_actions objectAtIndex:i];
    MPDownloads *store = [MPDownloads shared];
    if ([what isEqualToString:@"dl.remove"]) {
        if (_removing) _removing();
        [store remove:d];
        return;
    }
    if ([what isEqualToString:@"goto.album"]) { MPGoTo(d, NO); return; }
    BOOL track = [[d objectForKey:@"type"] isEqualToString:@"track"];
    NSArray *t = [store playable:track ? [NSArray arrayWithObject:d] : [store tracksOf:d]];
    if (![t count]) return;
    MPPlayback *p = [MPPlayback shared];
    if ([what isEqualToString:@"queue.playNext"]) [p playNext:t];
    else if ([what isEqualToString:@"queue.add"]) [p addToQueue:t];
    else if (!track || p.currentItem < 0) [p playTracks:t index:0];
    else { [p playNext:t]; [p next]; [p resume]; }
}
@end

void MPDownloadActions(NSDictionary *item, UIViewController *from, void (^removing)(void))
{
    static MPDownloadMenu *menu;                        // the sheet does not retain its delegate
    if (!item) return;
    [from.view endEditing:YES];
    NSMutableArray *actions = [NSMutableArray arrayWithObjects:@"queue.playNow", @"queue.playNext", @"queue.add", nil];
    NSString *type = [item objectForKey:@"type"];
    if ([type isEqualToString:@"track"]) [actions addObject:@"goto.album"];
    // an artist is only a way of looking at the tracks: nothing of its own to remove
    if (![type isEqualToString:@"artist"]) [actions addObject:@"dl.remove"];
    menu = [MPDownloadMenu new];
    menu->_item = item;
    menu->_actions = actions;
    menu->_removing = [removing copy];
    UIActionSheet *s = [[UIActionSheet alloc] initWithTitle:[item objectForKey:@"t"] delegate:menu cancelButtonTitle:nil
        destructiveButtonTitle:nil otherButtonTitles:nil];
    for (NSString *a in actions) {
        NSInteger i = [s addButtonWithTitle:L(a)];
        if ([a isEqualToString:@"dl.remove"]) s.destructiveButtonIndex = i;
    }
    s.cancelButtonIndex = [s addButtonWithTitle:L(@"cancel")];
    s.actionSheetStyle = UIActionSheetStyleBlackTranslucent;
    [s showInView:from.view.window.rootViewController.view];
}

#pragma mark - pages

#define SEARCH_HEIGHT 44

@implementation MPDownloadsController {
    NSDictionary *_collection;
    NSArray *_rows[3];
    UISearchBar *_bar;                              // first page only
    MPDownloadsSearch *_search;
    UILabel *_none;
    UILabel *_status;
    UIButton *_pause;
    unsigned _version;
}

- (id)initWithCollection:(NSDictionary *)collection
{
    if ((self = [super initWithStyle:UITableViewStylePlain])) {
        _collection = collection;
        self.title = collection ? [collection objectForKey:@"t"] : L(@"menu.downloads");
    }
    return self;
}

- (id)init { return [self initWithCollection:nil]; }

- (void)viewDidLoad
{
    [super viewDidLoad];
    CGFloat w = self.view.bounds.size.width;
    CGFloat top = _collection ? 0 : SEARCH_HEIGHT;
    UIView *h = [[UIView alloc] initWithFrame:CGRectMake(0, 0, w, _collection ? 58 : top + 168)];
    h.backgroundColor = MPBackColor();
    UIButton *play = MPBigButton(L(@"play"), YES), *shuffle = MPBigButton(L(@"shuffle"), NO);
    play.frame = CGRectMake(10, top + 10, (w - 30) / 2, 38);
    shuffle.frame = CGRectMake(20 + (w - 30) / 2, top + 10, (w - 30) / 2, 38);
    play.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleRightMargin;
    shuffle.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleLeftMargin;
    [play addTarget:self action:@selector(playAll) forControlEvents:UIControlEventTouchUpInside];
    [shuffle addTarget:self action:@selector(shuffleAll) forControlEvents:UIControlEventTouchUpInside];
    [h addSubview:play];
    [h addSubview:shuffle];
    if (!_collection) {
        _status = MPLabel(CGRectMake(10, top + 54, w - 20, 64), 13, NO, MPSubColor());
        _status.numberOfLines = 4;
        _status.textAlignment = NSTextAlignmentCenter;
        _status.autoresizingMask = UIViewAutoresizingFlexibleWidth;
        [h addSubview:_status];
        _pause = MPBigButton(@"", NO);
        _pause.frame = CGRectMake(10, top + 122, w - 20, 36);
        _pause.autoresizingMask = UIViewAutoresizingFlexibleWidth;
        [_pause addTarget:self action:@selector(pauseOrRetry) forControlEvents:UIControlEventTouchUpInside];
        [h addSubview:_pause];
        _bar = [[UISearchBar alloc] initWithFrame:CGRectMake(0, 0, w, SEARCH_HEIGHT)];
        _bar.delegate = self;
        _bar.placeholder = L(@"dl.search");
        _bar.autocorrectionType = UITextAutocorrectionTypeNo;
        _bar.autoresizingMask = UIViewAutoresizingFlexibleWidth;
        [h addSubview:_bar];
        _none = MPLabel(CGRectMake(0, 0, w, 80), 14, NO, MPSubColor());
        _none.textAlignment = NSTextAlignmentCenter;
        _none.autoresizingMask = UIViewAutoresizingFlexibleWidth;
        _search = [MPDownloadsSearch new];
        __weak MPDownloadsController *weak = self;
        _search.changed = ^{ [weak found]; };
    }
    self.tableView.tableHeaderView = h;
    [self rebuild];
}

- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    [self downloadsChanged];
}

- (void)viewWillDisappear:(BOOL)animated { [super viewWillDisappear:animated]; [_bar resignFirstResponder]; }
- (void)scrollViewWillBeginDragging:(UIScrollView *)s { [_bar resignFirstResponder]; }
- (void)searchBarSearchButtonClicked:(UISearchBar *)b { [b resignFirstResponder]; }

- (BOOL)searching
{
    return [[_bar.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]] length] > 0;
}

// while searching only the field stays above the results
- (void)searchBar:(UISearchBar *)b textDidChange:(NSString *)text
{
    BOOL on = [self searching];
    UIView *h = self.tableView.tableHeaderView;
    CGRect f = h.frame;
    f.size.height = on ? SEARCH_HEIGHT : SEARCH_HEIGHT + 168;
    if (f.size.height != h.frame.size.height) {
        for (UIView *v in h.subviews) if (v != _bar) v.hidden = on;
        h.frame = f;
        self.tableView.tableHeaderView = h;         // the same view: the field keeps the keyboard
        self.tableView.tableFooterView = on ? _none : nil;
    }
    [_search search:on ? text : @""];
}

- (void)found
{
    if ([self searching]) _none.text = ![_search ready] ? L(@"loading") : [_search count] ? @"" : L(@"search.none");
    self.tableView.editing = NO;                // a row being swiped may not be the same any more
    [self.tableView reloadData];
}

- (void)rebuild
{
    MPDownloads *d = [MPDownloads shared];
    _version = [d version];
    _rows[0] = _collection ? [NSArray array] : [d collectionsOfType:@"album"];
    _rows[1] = _collection ? [NSArray array] : [d collectionsOfType:@"playlist"];
    _rows[2] = _collection ? [d tracksOf:_collection] : [d singles];
    [self updateHeader];
    [self.tableView reloadData];
}

- (void)updateHeader
{
    MPDownloads *d = [MPDownloads shared];
    NSString *text = [d statusText];
    if (![_rows[0] count] && ![_rows[1] count] && ![_rows[2] count]) text = [L(@"dl.none") stringByAppendingFormat:@"\n%@", text];
    _status.text = text;
    [_pause setTitle:L([d hasFailures] ? @"dl.retry" : d.paused ? @"dl.resume" : @"dl.pause") forState:UIControlStateNormal];
}

- (void)downloadsChanged
{
    if (self.tableView.editing) return;
    if ([self searching]) [_search refresh];
    if (_version != [[MPDownloads shared] version]) [self rebuild];
    else { [self updateHeader]; [super downloadsChanged]; }
}

- (void)connectionReady {}

- (NSArray *)itemsInSection:(NSInteger)s { return [self searching] ? [_search itemsInSection:s] : s < 3 ? _rows[s] : nil; }
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv { return [self searching] ? MPFoundSections : 3; }
- (NSString *)tableView:(UITableView *)tv titleForHeaderInSection:(NSInteger)s
{
    if ([self searching]) return [_search titleForSection:s];
    if (_collection || ![_rows[s] count]) return nil;
    return L(s == 0 ? @"menu.albums" : s == 1 ? @"menu.playlists" : @"tracks");
}

// what "Play" covers: the tracks of the page, on the first page every track on the device once
- (NSArray *)everything
{
    MPDownloads *d = [MPDownloads shared];
    if (_collection) return [d playable:_rows[2]];
    NSMutableArray *out = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    NSMutableArray *all = [NSMutableArray array];
    for (int s = 0; s < 2; s++) for (NSDictionary *c in _rows[s]) [all addObjectsFromArray:[d tracksOf:c]];
    [all addObjectsFromArray:_rows[2]];
    for (NSDictionary *t in [d playable:all]) {
        NSString *k = [NSString stringWithFormat:@"%@/%@", [t objectForKey:@"sid"], [t objectForKey:@"k"]];
        if ([seen containsObject:k]) continue;
        [seen addObject:k];
        [out addObject:t];
    }
    return out;
}

- (void)playAll
{
    NSArray *t = [self everything];
    if (![t count]) return;
    if ([MPPlayback shared].shuffle) [[MPPlayback shared] toggleShuffle];
    [[MPPlayback shared] playTracks:t index:0];
    MPShowPlaying();
}

- (void)shuffleAll
{
    NSArray *t = [self everything];
    if (![t count]) return;
    [[MPPlayback shared] playShuffled:t];
    MPShowPlaying();
}

- (void)pauseOrRetry
{
    MPDownloads *d = [MPDownloads shared];
    if ([d hasFailures]) [d retry];
    else d.paused = !d.paused;
    [self updateHeader];
}

- (void)open:(NSDictionary *)item in:(NSArray *)items { MPDownloadOpen(item, items, self); }
- (void)showActions:(NSDictionary *)item
{
    __weak MPDownloadsController *weak = self;
    MPDownloadActions(item, self, ^{
        MPDownloadsController *me = weak;
        if (!me || ![me searching]) return;
        [me->_search drop:item];
        [me.tableView reloadData];
    });
}

- (BOOL)tableView:(UITableView *)tv canEditRowAtIndexPath:(NSIndexPath *)ip
{
    return ![[[self itemAt:ip] objectForKey:@"type"] isEqualToString:@"artist"];
}

- (void)tableView:(UITableView *)tv commitEditingStyle:(UITableViewCellEditingStyle)style forRowAtIndexPath:(NSIndexPath *)ip
{
    NSDictionary *d = [self itemAt:ip];
    if (style != UITableViewCellEditingStyleDelete || !d) return;
    if ([self searching]) {
        [_search drop:d];
        [tv reloadData];
    } else {
        NSMutableArray *a = [_rows[ip.section] mutableCopy];
        [a removeObjectAtIndex:ip.row];
        _rows[ip.section] = a;
        [tv deleteRowsAtIndexPaths:[NSArray arrayWithObject:ip] withRowAnimation:UITableViewRowAnimationAutomatic];
    }
    [[MPDownloads shared] remove:d];
}
@end

#pragma mark - settings

@implementation MPDownloadSettingsController

- (id)init
{
    if ((self = [super initWithStyle:UITableViewStyleGrouped])) self.title = L(@"menu.downloads");
    return self;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    MPStyleTable(self.tableView);
    [[NSNotificationCenter defaultCenter] addObserver:self.tableView selector:@selector(reloadData) name:MPDownloadsChanged object:nil];
}

- (void)dealloc { if ([self isViewLoaded]) [[NSNotificationCenter defaultCenter] removeObserver:self.tableView]; }

static const int kQualities[] = { 0, 320, 256, 192, 128 };
static const int kLimits[] = { 250, 500, 1024, 2048, 4096 };
enum { S_QUALITY, S_FORMAT, S_LIMIT, S_CELLULAR, S_SPACE, S_COUNT };

- (void)viewWillAppear:(BOOL)animated { [super viewWillAppear:animated]; [self.tableView reloadData]; }

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv { return S_COUNT; }
- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s
{
    return s == S_QUALITY ? (NSInteger)(sizeof kQualities / sizeof *kQualities) : s == S_LIMIT ? 5 : s == S_SPACE ? 2 : 1;
}

- (NSString *)noteFor:(NSInteger)s
{
    return s == S_QUALITY ? L(@"dl.qualityNote") : s == S_LIMIT ? L(@"dl.limitNote")
        : s == S_CELLULAR ? L(@"dl.cellularNote") : nil;
}

- (NSString *)tableView:(UITableView *)tv titleForHeaderInSection:(NSInteger)s
{
    return s == S_QUALITY ? L(@"settings.quality") : s == S_LIMIT ? L(@"dl.limit") : nil;
}

- (UIView *)tableView:(UITableView *)tv viewForHeaderInSection:(NSInteger)s
{
    NSString *t = [self tableView:tv titleForHeaderInSection:s];
    if (!t) return nil;
    UIView *v = [[UIView alloc] initWithFrame:CGRectMake(0, 0, tv.bounds.size.width, 34)];
    UILabel *l = MPLabel(CGRectMake(18, 8, tv.bounds.size.width - 36, 20), 14, YES, MPSubColor());
    l.text = t;
    [v addSubview:l];
    return v;
}

- (CGFloat)tableView:(UITableView *)tv heightForHeaderInSection:(NSInteger)s { return s == S_QUALITY || s == S_LIMIT ? 34 : 6; }

- (CGFloat)tableView:(UITableView *)tv heightForFooterInSection:(NSInteger)s
{
    NSString *t = [self noteFor:s];
    if (!t) return 8;
    return [t sizeWithFont:[UIFont systemFontOfSize:12] constrainedToSize:CGSizeMake(tv.bounds.size.width - 36, 600)].height + 14;
}

- (UIView *)tableView:(UITableView *)tv viewForFooterInSection:(NSInteger)s
{
    NSString *t = [self noteFor:s];
    if (!t) return nil;
    CGFloat h = [self tableView:tv heightForFooterInSection:s];
    UIView *v = [[UIView alloc] initWithFrame:CGRectMake(0, 0, tv.bounds.size.width, h)];
    UILabel *l = MPLabel(CGRectMake(18, 4, tv.bounds.size.width - 36, h - 12), 12, NO, MPSubColor());
    l.numberOfLines = 0;
    l.text = t;
    [v addSubview:l];
    return v;
}

- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip
{
    UITableViewCell *c = [tv dequeueReusableCellWithIdentifier:@"d"];
    if (!c) {
        c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"d"];
        c.selectionStyle = UITableViewCellSelectionStyleGray;
        c.textLabel.font = [UIFont boldSystemFontOfSize:15];
        c.textLabel.adjustsFontSizeToFitWidth = YES;
    }
    MPDownloads *d = [MPDownloads shared];
    c.backgroundColor = MPRowColor();
    c.textLabel.backgroundColor = c.detailTextLabel.backgroundColor = [UIColor clearColor];
    c.textLabel.textColor = MPTextColor();
    c.detailTextLabel.textColor = MPSubColor();
    c.detailTextLabel.text = nil;
    c.accessoryType = UITableViewCellAccessoryNone;
    BOOL on = NO;
    if (ip.section == S_QUALITY) {
        int k = kQualities[ip.row];
        c.textLabel.text = k ? [NSString stringWithFormat:@"%@ %d", d.aac ? @"AAC" : @"MP3", k] : L(@"quality.original");
        on = d.qualityKbps == k;
    } else if (ip.section == S_FORMAT) {
        c.textLabel.text = L(@"settings.compressed");
        c.detailTextLabel.text = d.aac ? @"AAC" : @"MP3";
        c.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    } else if (ip.section == S_LIMIT) {
        int mb = kLimits[ip.row];
        c.textLabel.text = mb < 1024 ? [NSString stringWithFormat:@"%d MB", mb] : [NSString stringWithFormat:@"%d GB", mb / 1024];
        on = d.limitMB == (NSUInteger)mb;
    } else if (ip.section == S_CELLULAR) {
        c.textLabel.text = L(@"dl.cellular");
        on = d.cellular;
    } else if (ip.row == 0) {
        c.textLabel.text = L(@"dl.space");
        c.detailTextLabel.text = [NSString stringWithFormat:@"%.1f MB", [d usedBytes] / 1048576.0];
    } else c.textLabel.text = L(@"dl.removeAll");
    if (on) c.accessoryType = UITableViewCellAccessoryCheckmark;
    return c;
}

- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip
{
    [tv deselectRowAtIndexPath:ip animated:YES];
    MPDownloads *d = [MPDownloads shared];
    if (ip.section == S_QUALITY) d.qualityKbps = kQualities[ip.row];
    else if (ip.section == S_FORMAT) [self chooseFormat];
    else if (ip.section == S_LIMIT) d.limitMB = kLimits[ip.row];
    else if (ip.section == S_CELLULAR) d.cellular = !d.cellular;
    else if (ip.row == 1)
        [[[UIAlertView alloc] initWithTitle:L(@"dl.removeAll") message:L(@"dl.removeAllMessage") delegate:self
                          cancelButtonTitle:L(@"cancel") otherButtonTitles:L(@"dl.remove"), nil] show];
    [tv reloadData];
}

- (void)chooseFormat
{
    MPChoiceController *format = [MPChoiceController new];
    format.title = L(@"settings.compressed");
    format.labels = [NSArray arrayWithObjects:@"MP3", @"AAC", nil];
    format.values = [NSArray arrayWithObjects:[NSNumber numberWithBool:NO], [NSNumber numberWithBool:YES], nil];
    format.selected = [NSNumber numberWithBool:[MPDownloads shared].aac];
    format.note = L(@"dl.formatNote");
    format.pick = ^(id v) {
        [MPDownloads shared].aac = [v boolValue];
        mp_fmt_forget();            // a server that refused AAC is asked again
        MPDiag(@"download format: %@", [v boolValue] ? @"AAC" : @"MP3");
    };
    [self.navigationController pushViewController:format animated:YES];
}

- (void)alertView:(UIAlertView *)a clickedButtonAtIndex:(NSInteger)i
{
    if (i != a.cancelButtonIndex) [[MPDownloads shared] removeAll];
}

- (BOOL)shouldAutorotateToInterfaceOrientation:(UIInterfaceOrientation)o { return MPPad() || o == UIInterfaceOrientationPortrait; }
@end

#pragma mark - button

@implementation MPDownloadButton {
    NSDictionary *_item;
}

+ (MPDownloadButton *)buttonFor:(NSDictionary *)item
{
    UIButton *look = MPBigButton(@"", NO);
    MPDownloadButton *b = [MPDownloadButton buttonWithType:UIButtonTypeCustom];
    b->_item = item;
    [b setBackgroundImage:[look backgroundImageForState:UIControlStateNormal] forState:UIControlStateNormal];
    [b setBackgroundImage:[look backgroundImageForState:UIControlStateHighlighted] forState:UIControlStateHighlighted];
    [b setTitleColor:MPTextColor() forState:UIControlStateNormal];
    b.titleLabel.font = look.titleLabel.font;
    b.titleLabel.adjustsFontSizeToFitWidth = YES;
    b.titleEdgeInsets = look.titleEdgeInsets;
    [b addTarget:b action:@selector(tapped) forControlEvents:UIControlEventTouchUpInside];
    [[NSNotificationCenter defaultCenter] addObserver:b selector:@selector(update) name:MPDownloadsChanged object:nil];
    [b update];
    return b;
}

- (void)dealloc { [[NSNotificationCenter defaultCenter] removeObserver:self]; }

- (void)update
{
    NSString *mark = [[MPDownloads shared] markFor:_item];
    [self setTitle:!mark ? L(@"dl.download") : [mark isEqualToString:@"✓"] ? L(@"dl.done") : mark forState:UIControlStateNormal];
}

- (void)tapped
{
    MPDownloads *d = [MPDownloads shared];
    if (![d contains:_item]) [d download:_item];
    else [[[UIAlertView alloc] initWithTitle:L(@"dl.remove") message:[_item objectForKey:@"t"] delegate:self
                           cancelButtonTitle:L(@"cancel") otherButtonTitles:L(@"dl.remove"), nil] show];
}

- (void)alertView:(UIAlertView *)a clickedButtonAtIndex:(NSInteger)i
{
    if (i != a.cancelButtonIndex) [[MPDownloads shared] remove:_item];
}
@end
