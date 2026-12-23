// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
#import "MPPlaylists.h"
#import "MPConnection.h"
#import "MPCore.h"
#import "MPDownloads.h"
#import "MPLanguage.h"
#import "MPPlayback.h"
#import "MPTheme.h"

NSString *const MPPlaylistsChanged = @"MPPlaylistsChanged";

#define KEYS_PER_REQUEST 100
#define MOST 3000                   // entries of one playlist shown and reordered
#define LISTS @"/playlists?playlistType=audio"

static void MPSay(NSString *title, NSString *message)
{
    [[[UIAlertView alloc] initWithTitle:title message:message delegate:nil cancelButtonTitle:L(@"ok")
                      otherButtonTitles:nil] show];
}

static void MPChanged(NSString *key, NSDictionary *more)
{
    NSMutableDictionary *d = [NSMutableDictionary dictionaryWithDictionary:more ?: [NSDictionary dictionary]];
    if (key) [d setObject:key forKey:@"k"];
    [[NSNotificationCenter defaultCenter] postNotificationName:MPPlaylistsChanged object:nil userInfo:d];
}

// the page on top, where a sheet or a modal page can be shown from
static UIViewController *MPTop(void)
{
    UIViewController *v = [UIApplication sharedApplication].keyWindow.rootViewController;
    if (!v) v = [[[[UIApplication sharedApplication] windows] objectAtIndex:0] rootViewController];
    while (v.presentedViewController) v = v.presentedViewController;
    return v;
}

// one change on the server. The block runs on the main thread; on failure `why` is ready to be shown.
static void MPSend(NSString *method, NSString *path, void (^done)(id json, NSString *why))
{
    MPServer *srv = [MPConnection shared].server;
    if (!srv) { done(nil, [MPConnection shared].status); return; }
    NSString *url = [srv.base stringByAppendingString:path], *headers = MPHeaders(srv.token);
    MPRunNet(^{
        int status = 0;
        NSString *error = nil;
        id json = MPRequest(@"server (playlist)", method, url, headers, 0, &status, &error);
        NSString *why = json ? nil : status == 404 ? L(@"playlist.gone")
                      : status >= 400 && status < 500 ? L(@"playlist.refused") : error ?: L(@"err.network");
        MPMain(^{
            if (!json && !status) [[MPConnection shared] reconnect];
            done(json, why);
        });
    });
}

// the identifier of the server in use, needed to name its items
static void MPMachine(void (^done)(NSString *machine, NSString *why))
{
    static NSString *base, *known;
    MPServer *srv = [MPConnection shared].server;
    if (srv && [srv.base isEqualToString:base]) { done(known, nil); return; }
    NSString *asked = srv.base;
    MPSend(@"GET", @"/identity", ^(id json, NSString *why) {
        NSString *m = MPStr(MPGet(MPGet(json, @"MediaContainer"), @"machineIdentifier"));
        if (![m length]) { done(nil, why ?: L(@"err.proto")); return; }
        base = [asked copy];
        known = [m copy];
        done(known, nil);
    });
}

// ratingKeys of the tracks that belong to the server in use
static NSArray *MPKeys(NSArray *tracks)
{
    NSString *here = [MPDownloads serverId];
    NSMutableArray *a = [NSMutableArray array];
    for (NSDictionary *t in tracks) {
        NSString *sid = [t objectForKey:@"sid"], *k = [t objectForKey:@"k"];
        if ((!sid || [sid isEqualToString:here]) && MPSafeKey(k)) [a addObject:k];
    }
    return a;
}

static NSString *MPItemsURI(NSString *machine, NSArray *keys, NSUInteger from)
{
    NSArray *part = [keys subarrayWithRange:NSMakeRange(from, MIN((NSUInteger)KEYS_PER_REQUEST, [keys count] - from))];
    NSString *uri = [NSString stringWithFormat:@"server://%@/com.plexapp.plugins.library/library/metadata/%@", machine,
                     [part componentsJoinedByString:@","]];
    return MPEscape(uri);
}

// adds keys[from...] to a playlist, a block at a time
static void MPAppend(NSString *playlist, NSString *machine, NSArray *keys, NSUInteger from, void (^done)(NSString *why))
{
    if (from >= [keys count]) { done(nil); return; }
    MPSend(@"PUT", [NSString stringWithFormat:@"/playlists/%@/items?uri=%@", playlist, MPItemsURI(machine, keys, from)],
           ^(id json, NSString *why) {
        if (why) done(why);
        else MPAppend(playlist, machine, keys, from + KEYS_PER_REQUEST, done);
    });
}

static void MPAdded(NSString *playlist, NSString *title, NSUInteger count, NSString *why)
{
    if (why) MPSay(why, nil);
    else MPSay(title, MPPlural(@"playlist.added", (int)count));
    MPChanged(playlist, nil);                   // also after a failure: part of the blocks may have arrived
}

static void MPCreate(NSString *title, NSArray *keys)
{
    MPMachine(^(NSString *machine, NSString *why) {
        if (!machine) { MPSay(why, nil); return; }
        NSString *path = [NSString stringWithFormat:@"/playlists?type=audio&smart=0&title=%@&uri=%@", MPEscape(title),
                          MPItemsURI(machine, keys, 0)];
        MPSend(@"POST", path, ^(id json, NSString *bad) {
            if (bad) { MPSay(bad, nil); return; }
            NSArray *m = MPArray(MPGet(MPGet(json, @"MediaContainer"), @"Metadata"));
            NSString *k = [m count] ? MPStr(MPGet([m objectAtIndex:0], @"ratingKey")) : @"";
            if (!MPSafeKey(k)) { MPSay(L(@"err.proto"), nil); MPChanged(nil, nil); return; }
            MPAppend(k, machine, keys, KEYS_PER_REQUEST, ^(NSString *rest) { MPAdded(k, title, [keys count], rest); });
        });
    });
}

#pragma mark - questions

// one object per question keeps what the answer needs
@interface MPQuestion : NSObject <UIAlertViewDelegate>
@property (nonatomic, copy) void (^answer)(NSString *text);
@end

static NSMutableSet *MPAsked;

@implementation MPQuestion
+ (void)ask:(NSString *)title message:(NSString *)message text:(NSString *)text button:(NSString *)button
     answer:(void (^)(NSString *))answer
{
    MPQuestion *q = [MPQuestion new];
    q.answer = answer;
    if (!MPAsked) MPAsked = [NSMutableSet set];
    [MPAsked addObject:q];
    UIAlertView *a = [[UIAlertView alloc] initWithTitle:title message:message delegate:q cancelButtonTitle:L(@"cancel")
                                      otherButtonTitles:button, nil];
    if (text) {
        a.alertViewStyle = UIAlertViewStylePlainTextInput;
        [a textFieldAtIndex:0].text = text;
        [a textFieldAtIndex:0].autocapitalizationType = UITextAutocapitalizationTypeSentences;
    }
    [a show];
}

- (void)alertView:(UIAlertView *)a didDismissWithButtonIndex:(NSInteger)i
{
    NSString *text = a.alertViewStyle == UIAlertViewStylePlainTextInput ? [a textFieldAtIndex:0].text : @"";
    text = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (i != a.cancelButtonIndex && (a.alertViewStyle != UIAlertViewStylePlainTextInput || [text length])) _answer(text);
    [MPAsked removeObject:self];
}
@end

#pragma mark - which playlist

@interface MPPicker : UITableViewController
@property (nonatomic, strong) NSArray *keys;
@end

@implementation MPPicker {
    NSArray *_lists;
    NSString *_note;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = L(@"playlist.add");
    MPStyleTable(self.tableView);
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:L(@"cancel") style:UIBarButtonItemStyleBordered
                                                                            target:self action:@selector(close)];
    _lists = [NSArray array];
    _note = L(@"loading");
    __weak MPPicker *weak = self;
    MPFetchPage(LISTS, 0, 500, ^(NSArray *items, NSArray *raw, long total, NSString *error) {
        MPPicker *me = weak;
        if (!me) return;
        NSMutableArray *a = [NSMutableArray array];
        for (NSDictionary *d in items)
            if ([[d objectForKey:@"type"] isEqualToString:@"playlist"] && ![[d objectForKey:@"smart"] boolValue]) [a addObject:d];
        me->_lists = a;
        me->_note = items ? nil : error;
        [me.tableView reloadData];
    });
}

- (void)close { [self.navigationController dismissViewControllerAnimated:YES completion:nil]; }

- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return [_lists count] + 1; }
- (NSString *)tableView:(UITableView *)tv titleForFooterInSection:(NSInteger)s { return _note; }

- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip
{
    UITableViewCell *c = [tv dequeueReusableCellWithIdentifier:@"p"];
    if (!c) {
        c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"p"];
        c.textLabel.font = [UIFont boldSystemFontOfSize:15];
        c.textLabel.backgroundColor = [UIColor clearColor];
    }
    c.textLabel.textColor = ip.row ? MPTextColor() : MPAccentColor();
    c.textLabel.text = ip.row ? [[_lists objectAtIndex:ip.row - 1] objectForKey:@"t"] : L(@"playlist.new");
    return c;
}

- (void)tableView:(UITableView *)tv willDisplayCell:(UITableViewCell *)cell forRowAtIndexPath:(NSIndexPath *)ip
{
    cell.backgroundColor = MPRowColor();
}

- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip
{
    [tv deselectRowAtIndexPath:ip animated:YES];
    NSArray *keys = _keys;
    if (!ip.row) {
        [MPQuestion ask:L(@"playlist.new") message:nil text:@"" button:L(@"playlist.create")
                 answer:^(NSString *title) { MPCreate(title, keys); }];
    } else {
        NSDictionary *d = [_lists objectAtIndex:ip.row - 1];
        NSString *k = [d objectForKey:@"k"], *title = [d objectForKey:@"t"];
        MPMachine(^(NSString *machine, NSString *why) {
            if (!machine) { MPSay(why, nil); return; }
            MPAppend(k, machine, keys, 0, ^(NSString *bad) { MPAdded(k, title, [keys count], bad); });
        });
    }
    [self close];
}

- (BOOL)shouldAutorotateToInterfaceOrientation:(UIInterfaceOrientation)o
{
    return UI_USER_INTERFACE_IDIOM() == UIUserInterfaceIdiomPad || o == UIInterfaceOrientationPortrait;
}
@end

@implementation MPPlaylists

+ (void)addTracks:(NSArray *)tracks
{
    NSArray *keys = MPKeys(tracks);
    if (![keys count]) { MPSay(L(@"playlist.nothing"), nil); return; }
    // the menu that led here is still closing
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC * 2 / 5), dispatch_get_main_queue(), ^{
        MPPicker *p = [MPPicker new];
        p.keys = keys;
        UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:p];
        nav.modalPresentationStyle = UIModalPresentationFormSheet;
        [MPTop() presentViewController:nav animated:YES completion:nil];
    });
}

+ (void)addItem:(NSDictionary *)item
{
    if ([[item objectForKey:@"type"] isEqualToString:@"track"]) { [self addTracks:[NSArray arrayWithObject:item]]; return; }
    NSString *k = [item objectForKey:@"k"];
    if (!MPSafeKey(k)) return;
    MPFetchPage([NSString stringWithFormat:@"/library/metadata/%@/children", k], 0, 1000,
                ^(NSArray *items, NSArray *raw, long total, NSString *error) {
        if (!items) MPSay(error ?: L(@"err.network"), nil);
        else [self addTracks:items];
    });
}

+ (void)rename:(NSDictionary *)playlist
{
    NSString *k = [playlist objectForKey:@"k"];
    if (!MPSafeKey(k)) return;
    [MPQuestion ask:L(@"playlist.rename") message:nil text:[playlist objectForKey:@"t"] ?: @"" button:L(@"playlist.rename")
             answer:^(NSString *title) {
        MPSend(@"PUT", [NSString stringWithFormat:@"/playlists/%@?title=%@", k, MPEscape(title)], ^(id json, NSString *why) {
            if (why) MPSay(why, nil);
            MPChanged(k, why ? nil : [NSDictionary dictionaryWithObject:title forKey:@"title"]);
        });
    }];
}

+ (void)remove:(NSDictionary *)playlist
{
    NSString *k = [playlist objectForKey:@"k"];
    if (!MPSafeKey(k)) return;
    [MPQuestion ask:L(@"playlist.delete") message:[NSString stringWithFormat:L(@"playlist.deleteConfirm"), [playlist objectForKey:@"t"]]
               text:nil button:L(@"playlist.delete") answer:^(NSString *ignored) {
        MPSend(@"DELETE", [@"/playlists/" stringByAppendingString:k], ^(id json, NSString *why) {
            if (why) MPSay(why, nil);
            MPChanged(k, why ? nil : [NSDictionary dictionaryWithObject:@"1" forKey:@"deleted"]);
        });
    }];
}
@end

#pragma mark - the list of playlists

@implementation MPPlaylistsController

- (id)init { return [super initWithPath:LISTS title:L(@"menu.playlists")]; }

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAdd
                                                                                           target:self action:@selector(add)];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(changed) name:MPPlaylistsChanged object:nil];
}

- (void)changed { [self resetPath:LISTS]; }

// a new playlist starts with what is in the queue
- (void)add
{
    MPPlayback *p = [MPPlayback shared];
    NSMutableArray *tracks = [NSMutableArray array];
    for (NSNumber *i in [p queueItems]) {
        NSDictionary *t = [p trackForItem:[i intValue]];
        if (t) [tracks addObject:t];
    }
    NSArray *keys = MPKeys(tracks);
    // servers do not make empty playlists
    if (![keys count]) { MPSay(L(@"playlist.new"), L(@"playlist.needQueue")); return; }
    [MPQuestion ask:L(@"playlist.new") message:MPPlural(@"playlist.fromQueue", (int)[keys count]) text:@""
             button:L(@"playlist.create") answer:^(NSString *title) { MPCreate(title, keys); }];
}

- (BOOL)tableView:(UITableView *)tv canEditRowAtIndexPath:(NSIndexPath *)ip
{
    NSArray *a = [self itemsInSection:0];
    return ip.row < (NSInteger)[a count] && ![[[a objectAtIndex:ip.row] objectForKey:@"smart"] boolValue];
}

- (void)tableView:(UITableView *)tv commitEditingStyle:(UITableViewCellEditingStyle)style forRowAtIndexPath:(NSIndexPath *)ip
{
    NSArray *a = [self itemsInSection:0];
    if (style != UITableViewCellEditingStyleDelete || ip.row >= (NSInteger)[a count]) return;
    [tv setEditing:NO animated:YES];
    [MPPlaylists remove:[a objectAtIndex:ip.row]];       // the row goes only when the server has agreed
}
@end

#pragma mark - one playlist

@interface MPPlaylistController () <UIActionSheetDelegate>
@end

@implementation MPPlaylistController {
    NSMutableArray *_mine;
    int _round;
    BOOL _busy;
    UILabel *_bottom;
    UIActionSheet *_tools;
}

- (NSString *)itemsPath { return [NSString stringWithFormat:@"/playlists/%@/items", [self.item objectForKey:@"k"]]; }

- (void)viewDidLoad
{
    [super viewDidLoad];
    _bottom = MPLabel(CGRectMake(0, 0, self.view.bounds.size.width, 60), 14, NO, MPSubColor());
    _bottom.numberOfLines = 2;
    _bottom.textAlignment = NSTextAlignmentCenter;
    if (!_mine) _bottom.text = L(@"loading");
    self.tableView.tableFooterView = _bottom;
    UIBarButtonItem *tools = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAction target:self
                                                                            action:@selector(tools)];
    self.navigationItem.rightBarButtonItems = [NSArray arrayWithObjects:self.editButtonItem, tools, nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(changed:) name:MPPlaylistsChanged object:nil];
}

- (NSArray *)itemsInSection:(NSInteger)section { return _mine ?: [NSArray array]; }
- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return [_mine count]; }
- (void)connectionReady { if (!_mine) [self load]; }

// all the pages, then the rows are replaced at once: on failure what is on screen stays
- (void)load
{
    int round = ++_round;
    if (!_mine) _bottom.text = L(@"loading");
    [self loadFrom:0 into:[NSMutableArray array] round:round];
}

- (void)loadFrom:(NSUInteger)start into:(NSMutableArray *)got round:(int)round
{
    __weak MPPlaylistController *weak = self;
    MPFetchPage([self itemsPath], start, 500, ^(NSArray *items, NSArray *raw, long total, NSString *error) {
        MPPlaylistController *me = weak;
        if (!me || round != me->_round) return;
        if (!items) { me->_bottom.text = error; return; }
        [got addObjectsFromArray:items];
        NSUInteger next = start + [raw count];
        if ([raw count] && (long)next < total && next < MOST) { [me loadFrom:next into:got round:round]; return; }
        [me show:got];
    });
}

- (void)show:(NSMutableArray *)rows
{
    _mine = rows;
    _bottom.text = [rows count] ? @"" : L(@"empty");
    for (UIView *v in self.tableView.tableHeaderView.subviews)
        if (v.tag == MPAlbumSubtitleTag) ((UILabel *)v).text = MPPlural(@"tracks.count", (int)[rows count]);
    [self.tableView reloadData];
}

- (void)tableView:(UITableView *)tv willDisplayCell:(UITableViewCell *)cell forRowAtIndexPath:(NSIndexPath *)ip
{
    cell.backgroundColor = MPRowColor();            // no paging here: not the behaviour of the superclass
}

- (void)changed:(NSNotification *)n
{
    NSString *k = [n.userInfo objectForKey:@"k"];
    if (![k isEqualToString:[self.item objectForKey:@"k"]]) return;
    if ([n.userInfo objectForKey:@"deleted"]) { [self.navigationController popViewControllerAnimated:YES]; return; }
    NSString *title = [n.userInfo objectForKey:@"title"];
    if (title) {
        NSMutableDictionary *d = [self.item mutableCopy];
        [d setObject:title forKey:@"t"];
        self.item = d;
        self.title = title;
        for (UIView *v in self.tableView.tableHeaderView.subviews)
            if (v.tag == MPAlbumTitleTag) ((UILabel *)v).text = title;
    }
    [self load];
}

- (void)tools
{
    if (_tools) return;
    _tools = [[UIActionSheet alloc] initWithTitle:[self.item objectForKey:@"t"] delegate:self cancelButtonTitle:nil
                           destructiveButtonTitle:nil otherButtonTitles:L(@"playlist.rename"), L(@"playlist.delete"), nil];
    if ([[MPDownloads shared] contains:self.item]) [_tools addButtonWithTitle:L(@"dl.update")];
    _tools.cancelButtonIndex = [_tools addButtonWithTitle:L(@"cancel")];
    _tools.actionSheetStyle = UIActionSheetStyleBlackTranslucent;
    [_tools showInView:self.view.window.rootViewController.view];
}

// the superclass handles the sheets of the rows
- (void)actionSheet:(UIActionSheet *)s clickedButtonAtIndex:(NSInteger)i
{
    if (s != _tools) { [super actionSheet:s clickedButtonAtIndex:i]; return; }
    _tools = nil;
    if (i < 0 || i == s.cancelButtonIndex) return;
    if (i == 0) [MPPlaylists rename:self.item];
    else if (i == 1) [MPPlaylists remove:self.item];
    else [[MPDownloads shared] download:self.item];     // the stored list is replaced by the present one
}

- (void)showActions:(NSDictionary *)d { if (!self.editing) [super showActions:d]; }

- (BOOL)tableView:(UITableView *)tv canEditRowAtIndexPath:(NSIndexPath *)ip
{
    return !_busy && ip.row < (NSInteger)[_mine count] && [[_mine objectAtIndex:ip.row] objectForKey:@"pid"] != nil;
}

- (BOOL)tableView:(UITableView *)tv canMoveRowAtIndexPath:(NSIndexPath *)ip { return [self tableView:tv canEditRowAtIndexPath:ip]; }

// sends one change; afterwards the list is read again, and if the change failed the old rows come back at once
- (void)send:(NSString *)method path:(NSString *)path before:(NSArray *)before
{
    _busy = YES;
    _round++;                                       // a reload already on its way is out of date
    self.tableView.userInteractionEnabled = NO;
    __weak MPPlaylistController *weak = self;
    MPSend(method, path, ^(id json, NSString *why) {
        MPPlaylistController *me = weak;
        if (!me) { if (why) MPSay(why, nil); return; }
        me->_busy = NO;
        me.tableView.userInteractionEnabled = YES;
        if (why) {
            MPSay(why, nil);
            [me show:[before mutableCopy]];
        }
        [me load];
    });
}

- (void)tableView:(UITableView *)tv commitEditingStyle:(UITableViewCellEditingStyle)style forRowAtIndexPath:(NSIndexPath *)ip
{
    if (style != UITableViewCellEditingStyleDelete || ![self tableView:tv canEditRowAtIndexPath:ip]) return;
    NSArray *before = [_mine copy];
    NSString *entry = [[_mine objectAtIndex:ip.row] objectForKey:@"pid"];
    [_mine removeObjectAtIndex:ip.row];
    [tv deleteRowsAtIndexPaths:[NSArray arrayWithObject:ip] withRowAnimation:UITableViewRowAnimationAutomatic];
    [self send:@"DELETE" path:[NSString stringWithFormat:@"%@/%@", [self itemsPath], entry] before:before];
}

- (void)tableView:(UITableView *)tv moveRowAtIndexPath:(NSIndexPath *)a toIndexPath:(NSIndexPath *)b
{
    if (a.row == b.row || a.row >= (NSInteger)[_mine count] || b.row >= (NSInteger)[_mine count]) return;
    NSArray *before = [_mine copy];
    id moved = [_mine objectAtIndex:a.row];
    [_mine removeObjectAtIndex:a.row];
    [_mine insertObject:moved atIndex:b.row];
    NSString *path = [NSString stringWithFormat:@"%@/%@/move", [self itemsPath], [moved objectForKey:@"pid"]];
    // "after" names the entry now before it; without it the entry goes to the top
    if (b.row > 0) path = [path stringByAppendingFormat:@"?after=%@", [[_mine objectAtIndex:b.row - 1] objectForKey:@"pid"]];
    [self send:@"PUT" path:path before:before];
}
@end
