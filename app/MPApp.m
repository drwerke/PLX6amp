// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
// Main container: side menu (always visible on iPad), content, mini player at the bottom. On the iPad in landscape a
// column with "Now Playing" and the queue takes the place of the mini player.
#import "MPApp.h"
#import "MPBrowse.h"
#import "MPConnection.h"
#import "MPGenres.h"
#import "MPDownloads.h"
#import "MPDownloadsUI.h"
#import "MPGoTo.h"
#import "MPHistory.h"
#import "MPImages.h"
#import "MPNowPlaying.h"
#import "MPPlayback.h"
#import "MPPlaylists.h"
#import "MPSettings.h"
#import "MPTheme.h"
#include "mp_net.h"

#define MENU_W 260
#define MENU_WIDE_W 200             // iPad in landscape: room for the column on the right
#define PANEL_W 320
#define MINI_H 54

static BOOL MPPad(void) { return UI_USER_INTERFACE_IDIOM() == UIUserInterfaceIdiomPad; }

#pragma mark - mini player

@interface MPMiniPlayer : UIControl
- (void)refresh;
- (void)retryCover;
@end

@implementation MPMiniPlayer {
    UIImage *_cover;
    NSString *_thumb;
    UIButton *_toggle;
    CGFloat _progress;
}

- (id)initWithFrame:(CGRect)f
{
    if ((self = [super initWithFrame:f])) {
        self.opaque = YES;
        self.contentMode = UIViewContentModeRedraw;
        _toggle = [UIButton buttonWithType:UIButtonTypeCustom];
        _toggle.frame = CGRectMake(f.size.width - 58, 0, 58, MINI_H);
        _toggle.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin;
        _toggle.showsTouchWhenHighlighted = YES;
        [_toggle addTarget:self action:@selector(toggle) forControlEvents:UIControlEventTouchUpInside];
        [self addSubview:_toggle];
    }
    return self;
}

- (void)toggle { [[MPPlayback shared] toggle]; }
- (void)retryCover { if (!_cover) _thumb = nil; [self refresh]; }

- (void)refresh
{
    MPPlayback *p = [MPPlayback shared];
    NSDictionary *t = [p currentTrack];
    [_toggle setImage:MPIcon(p.playing ? @"pause" : @"play", 24, MPTextColor()) forState:UIControlStateNormal];
    _toggle.accessibilityLabel = L(@"ax.play");
    long long dur = [[t objectForKey:@"dur"] longLongValue];
    _progress = dur > 0 ? (CGFloat)[p positionMs] / dur : 0;
    NSString *thumb = [t objectForKey:@"thumb"];
    if (![thumb isEqualToString:_thumb]) {
        _thumb = [thumb copy];
        _cover = nil;
        __weak MPMiniPlayer *weak = self;
        [[MPImages shared] load:thumb points:MINI_H done:^(UIImage *img) {
            MPMiniPlayer *me = weak;
            if (me && [me->_thumb isEqualToString:thumb]) { me->_cover = img; [me setNeedsDisplay]; }
        }];
    }
    [self setNeedsDisplay];
}

- (void)drawRect:(CGRect)r
{
    CGFloat w = self.bounds.size.width;
    CGContextRef c = UIGraphicsGetCurrentContext();
    CGContextSetFillColorWithColor(c, [UIColor colorWithWhite:self.highlighted ? 0.2 : 0.14 alpha:1].CGColor);
    CGContextFillRect(c, self.bounds);
    if (_cover) [_cover drawInRect:CGRectMake(0, 0, MINI_H, MINI_H)];
    else [MPIcon(@"disc", 28, [UIColor colorWithWhite:0.4 alpha:1]) drawAtPoint:CGPointMake(13, 13)];
    NSDictionary *t = [[MPPlayback shared] currentTrack];
    [MPTextColor() set];
    [[t objectForKey:@"t"] drawInRect:CGRectMake(MINI_H + 10, 9, w - MINI_H - 72, 19) withFont:[UIFont boldSystemFontOfSize:14]
                        lineBreakMode:NSLineBreakByTruncatingTail];
    [MPSubColor() set];
    [[t objectForKey:@"a"] drawInRect:CGRectMake(MINI_H + 10, 29, w - MINI_H - 72, 17) withFont:[UIFont systemFontOfSize:12]
                        lineBreakMode:NSLineBreakByTruncatingTail];
    CGContextSetFillColorWithColor(c, [UIColor blackColor].CGColor);
    CGContextFillRect(c, CGRectMake(0, 0, w, 2));
    CGContextSetFillColorWithColor(c, MPAccentColor().CGColor);
    CGContextFillRect(c, CGRectMake(0, 0, floor(w * MIN(1, _progress)), 2));
}

- (void)setHighlighted:(BOOL)h { [super setHighlighted:h]; [self setNeedsDisplay]; }
@end

#pragma mark - menu

@interface MPMenuController : UITableViewController
@property (nonatomic, copy) void (^pick)(int index);
@property (nonatomic) int current;
@property (nonatomic) BOOL hidesNow;          // "Now Playing" is already on screen
@end

@implementation MPMenuController

// the number of the page shown by each row; genres (9) and decades (10) sit after the albums, history (11) after playlists
static int MPEntryAt(NSInteger row) { static const int e[] = { 0, 1, 2, 3, 4, 9, 10, 5, 11, 6, 7, 8 }; return e[row]; }
#define NOW_ROW 9
// the row of MPEntryAt shown at a row of the table
- (NSInteger)rowAt:(NSIndexPath *)ip { return _hidesNow && ip.row >= NOW_ROW ? ip.row + 1 : ip.row; }
- (void)setHidesNow:(BOOL)hides
{
    if (hides == _hidesNow) return;
    _hidesNow = hides;
    if (self.isViewLoaded) [self.tableView reloadData];
}

- (NSArray *)entries
{
    return [NSArray arrayWithObjects:@"home", @"menu.home", @"search", @"menu.search", @"songs", @"menu.songs", @"artist", @"menu.artists",
            @"album", @"menu.albums", @"tag", @"menu.genres", @"calendar", @"menu.decades", @"playlist", @"menu.playlists", @"clock", @"menu.history", @"play", @"menu.now",
            @"download", @"menu.downloads", @"gear", @"menu.settings", nil];
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    MPStyleTable(self.tableView);
    self.tableView.backgroundColor = [UIColor colorWithWhite:0.19 alpha:1];
    self.tableView.rowHeight = 48;
    UIView *h = [[UIView alloc] initWithFrame:CGRectMake(0, 0, MENU_W, 44)];
    UILabel *l = MPLabel(CGRectMake(14, 0, MENU_W - 20, 44), 18, YES, MPAccentColor());
    l.text = MPAppName();
    [h addSubview:l];
    self.tableView.tableHeaderView = h;
    self.tableView.tableFooterView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 1, 1)];
}

- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return [[self entries] count] / 2 - (_hidesNow ? 1 : 0); }

- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip
{
    UITableViewCell *c = [tv dequeueReusableCellWithIdentifier:@"m"];
    if (!c) {
        c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"m"];
        c.selectionStyle = UITableViewCellSelectionStyleGray;
        c.textLabel.font = [UIFont boldSystemFontOfSize:15];
        c.textLabel.backgroundColor = [UIColor clearColor];
    }
    NSInteger row = [self rowAt:ip];
    BOOL on = MPEntryAt(row) == _current;
    c.textLabel.text = L([[self entries] objectAtIndex:row * 2 + 1]);
    c.textLabel.textColor = on ? MPAccentColor() : [UIColor colorWithWhite:0.82 alpha:1];
    c.imageView.image = MPIcon([[self entries] objectAtIndex:row * 2], 22, on ? MPAccentColor() : [UIColor colorWithWhite:0.75 alpha:1]);
    return c;
}

- (void)tableView:(UITableView *)tv willDisplayCell:(UITableViewCell *)c forRowAtIndexPath:(NSIndexPath *)ip
{
    c.backgroundColor = [UIColor colorWithWhite:0.19 alpha:1];
}

- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip
{
    [tv deselectRowAtIndexPath:ip animated:NO];
    _pick(MPEntryAt([self rowAt:ip]));
}
@end

#pragma mark - container

@interface MPRootController : UIViewController <UIGestureRecognizerDelegate>
@end

@implementation MPRootController {
    MPMenuController *_menu;
    UINavigationController *_content;
    UIView *_slide;
    UIControl *_shield;
    MPMiniPlayer *_mini;
    MPNowPlayingController *_panel;         // iPad only, on screen in landscape
    NSTimer *_timer;
    BOOL _open, _asked, _chose, _wide;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor blackColor];
    CGRect b = self.view.bounds;
    __weak MPRootController *weak = self;
    _menu = [MPMenuController new];
    _menu.pick = ^(int i) {
        MPRootController *me = weak;
        if (!me) return;
        me->_chose = YES;
        [me selectEntry:i];
    };
    [self addChildViewController:_menu];
    _menu.view.frame = CGRectMake(0, 0, MENU_W, b.size.height);
    _menu.view.autoresizingMask = UIViewAutoresizingFlexibleHeight;
    [self.view addSubview:_menu.view];
    [_menu didMoveToParentViewController:self];
    _slide = [[UIView alloc] initWithFrame:b];
    _slide.backgroundColor = MPBackColor();
    [self.view addSubview:_slide];
    _content = [UINavigationController new];
    [self addChildViewController:_content];
    [_slide addSubview:_content.view];
    [_content didMoveToParentViewController:self];
    _mini = [[MPMiniPlayer alloc] initWithFrame:CGRectMake(0, b.size.height - MINI_H, b.size.width, MINI_H)];
    _mini.accessibilityLabel = L(@"menu.now");
    [_mini addTarget:self action:@selector(nowPlaying) forControlEvents:UIControlEventTouchUpInside];
    [_slide addSubview:_mini];
    _shield = [[UIControl alloc] initWithFrame:b];
    _shield.hidden = YES;
    [_shield addTarget:self action:@selector(closeMenu) forControlEvents:UIControlEventTouchUpInside];
    [_slide addSubview:_shield];
    if (MPPad()) {
        _panel = [MPNowPlayingController new];
        _panel.panel = YES;
        [self addChildViewController:_panel];
        [_panel didMoveToParentViewController:self];
    }
    if (!MPPad()) {
        UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(pan:)];
        pan.delegate = self;
        [_slide addGestureRecognizer:pan];
    }
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserver:self selector:@selector(playbackChanged) name:MPPlaybackChanged object:nil];
    [nc addObserver:self selector:@selector(playbackChanged) name:MPQueueChanged object:nil];
    [nc addObserver:self selector:@selector(nowPlaying) name:MPShowNowPlayingNotification object:nil];
    [nc addObserver:self selector:@selector(goTo:) name:MPGoToNotification object:nil];
    [nc addObserver:_mini selector:@selector(retryCover) name:MPConnectionChanged object:nil];
    _timer = [NSTimer scheduledTimerWithTimeInterval:1 target:self selector:@selector(tick) userInfo:nil repeats:YES];
    // without a network there is nothing to wait for: offer what is on the device
    BOOL offline = ![[MPDownloads shared] networkReachable] && [[MPDownloads shared] hasDownloads];
    [self selectEntry:offline ? 7 : 0];
    _chose = offline;
    [nc addObserver:self selector:@selector(offerDownloads) name:MPConnectionChanged object:nil];
    [self playbackChanged];
}

- (void)layoutColumns
{
    CGRect b = self.view.bounds;
    _wide = MPPad() && b.size.width > b.size.height;
    CGFloat menu = _wide ? MENU_WIDE_W : MENU_W, column = _wide ? PANEL_W + 1 : 0;
    CGFloat x = MPPad() ? menu + 1 : _open ? MENU_W : 0, w = MPPad() ? b.size.width - menu - 1 - column : b.size.width;
    if (MPPad()) [self layoutPanel:menu];
    _slide.frame = CGRectMake(x, 0, w, b.size.height);
    CGFloat mini = !_wide && [[MPPlayback shared] currentTrack] ? MINI_H : 0;
    _content.view.frame = CGRectMake(0, 0, w, b.size.height - mini);
    _mini.frame = CGRectMake(0, b.size.height - mini, w, MINI_H);
    _mini.hidden = !mini;
    _shield.frame = CGRectMake(0, 0, w, b.size.height);
    _shield.hidden = !_open || MPPad();
}

// only frames change and the column comes and goes: the page, its scroll position and the queue stay as they are
- (void)layoutPanel:(CGFloat)menu
{
    CGRect b = self.view.bounds;
    _menu.view.frame = CGRectMake(0, 0, menu, b.size.height);
    _menu.hidesNow = _wide;
    if (_wide) {
        _panel.view.frame = CGRectMake(b.size.width - PANEL_W, 0, PANEL_W, b.size.height);
        if (!_panel.view.superview) [self.view addSubview:_panel.view];
        [self closeNowPlayingSheet];
    } else if (_panel.isViewLoaded) [_panel.view removeFromSuperview];
}

// "Now Playing" opened in portrait is not needed beside the column. Left alone while it has a menu or a page over it.
- (void)closeNowPlayingSheet
{
    UINavigationController *nav = (UINavigationController *)self.presentedViewController;
    if (![nav isKindOfClass:[UINavigationController class]] || [nav isBeingDismissed] || nav.presentedViewController) return;
    MPNowPlayingController *now = [nav.viewControllers objectAtIndex:0];
    if (![now isKindOfClass:[MPNowPlayingController class]] || now.busy) return;
    BOOL lyrics = now.lyricsOn;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!_wide || self.presentedViewController != nav || [nav isBeingDismissed]) return;
        _panel.lyricsOn = lyrics;
        [self dismissViewControllerAnimated:YES completion:nil];
    });
}

- (void)viewWillLayoutSubviews { [super viewWillLayoutSubviews]; [self layoutColumns]; }

// under a form sheet the view may not be laid out again by itself
- (void)didRotateFromInterfaceOrientation:(UIInterfaceOrientation)from
{
    [super didRotateFromInterfaceOrientation:from];
    if (MPPad()) [self layoutColumns];
}

- (void)setMenu:(BOOL)open
{
    _open = open;
    [_content.view endEditing:YES];
    if (MPPad()) [self layoutColumns];                  // the menu is always there: nothing slides
    else [UIView animateWithDuration:0.22 animations:^{ [self layoutColumns]; }];
}

- (void)toggleMenu { [self setMenu:!_open]; }
- (void)closeMenu { [self setMenu:NO]; }

// the menu opens by dragging from the left edge and closes by dragging to the left
- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)g
{
    UIPanGestureRecognizer *p = (UIPanGestureRecognizer *)g;
    CGPoint v = [p velocityInView:self.view], at = [p locationInView:_slide];
    if (fabs(v.x) < fabs(v.y)) return NO;
    return _open ? v.x < 0 : v.x > 0 && at.x < 30;
}

- (void)pan:(UIPanGestureRecognizer *)p
{
    CGFloat dx = [p translationInView:self.view].x, x = MAX(0, MIN(MENU_W, (_open ? MENU_W : 0) + dx));
    if (p.state == UIGestureRecognizerStateChanged) {
        CGRect f = _slide.frame;
        f.origin.x = x;
        _slide.frame = f;
    } else if (p.state == UIGestureRecognizerStateEnded || p.state == UIGestureRecognizerStateCancelled) {
        CGFloat v = [p velocityInView:self.view].x;
        [self setMenu:v > 200 ? YES : v < -200 ? NO : x > MENU_W / 2];
    }
}

- (void)selectEntry:(int)i
{
    if (i == 6) { [self closeMenu]; [self nowPlaying]; return; }
    UIViewController *v;
    if (i == 1) v = [MPSearchController new];
    else if (i == 2) v = [MPSongsController new];
    else if (i == 3 || i == 4)
        v = [[MPIndexedController alloc] initWithPath:[NSString stringWithFormat:@"/library/sections/{s}/all?type=%d&sort=titleSort",
                                                    i == 3 ? 8 : 9] title:L(i == 3 ? @"menu.artists" : @"menu.albums")];
    else if (i == 5) v = [MPPlaylistsController new];
    else if (i == 7) v = [MPDownloadsController new];
    else if (i == 8) v = [MPSettingsController new];
    else if (i == 9 || i == 10) v = [[MPTagsController alloc] initWithField:i == 9 ? @"genre" : @"decade"];
    else if (i == 11) v = [MPHistoryController new];
    else v = [MPHomeController new];
    _menu.current = i;
    [_menu.tableView reloadData];
    if (!MPPad()) v.navigationItem.leftBarButtonItem = MPIconItem(@"menu", self, @selector(toggleMenu));
    [_content setViewControllers:[NSArray arrayWithObject:v] animated:NO];
    [self closeMenu];
}

- (void)nowPlaying
{
    if (_wide || self.presentedViewController) return;
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:[MPNowPlayingController new]];
    nav.modalPresentationStyle = UIModalPresentationFormSheet;
    [self presentViewController:nav animated:YES completion:nil];
}

// the first search for the server failed: once, and only if the user has not gone elsewhere
- (void)offerDownloads
{
    MPConnection *c = [MPConnection shared];
    if (_chose || c.probing || !c.record) return;
    _chose = YES;
    if (!c.server && [[MPDownloads shared] hasDownloads] && _content.viewControllers.count == 1) [self selectEntry:7];
}

// an album or artist page asked from a track: pushed on the current page, so that "back" returns there
- (void)goTo:(NSNotification *)n
{
    [self closeMenu];
    [_content pushViewController:MPControllerFor(n.object) animated:!self.presentedViewController];
    if (self.presentedViewController) [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)playbackChanged { [self layoutColumns]; [_mini refresh]; }
- (void)tick { if ([MPPlayback shared].playing && [UIApplication sharedApplication].applicationState == UIApplicationStateActive) [_mini refresh]; }

- (BOOL)canBecomeFirstResponder { return YES; }
- (void)viewDidAppear:(BOOL)animated
{
    [super viewDidAppear:animated];
    [[UIApplication sharedApplication] beginReceivingRemoteControlEvents];
    [self becomeFirstResponder];
    [self layoutColumns];           // the iPad may have turned under the full screen player
    if (!_asked && ![MPConnection shared].record) [MPSetupController presentFrom:self];
    _asked = YES;
}

- (BOOL)shouldAutorotateToInterfaceOrientation:(UIInterfaceOrientation)o { return MPPad() || o == UIInterfaceOrientationPortrait; }
- (BOOL)shouldAutorotate { return YES; }
- (UIInterfaceOrientationMask)supportedInterfaceOrientations { return MPPad() ? UIInterfaceOrientationMaskAll : UIInterfaceOrientationMaskPortrait; }
@end

#pragma mark - application

@implementation MPAppDelegate

- (BOOL)application:(UIApplication *)app didFinishLaunchingWithOptions:(NSDictionary *)o
{
    NSString *v = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
    MPDiag(@"launch %@, RAM %.1f MB, %s", v, MPResidentMB(), mp_net_tls_library());
    [[NSUserDefaults standardUserDefaults] registerDefaults:[NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithInt:0], @"qualityHome", [NSNumber numberWithInt:320], @"qualityAway",
        [NSNumber numberWithBool:YES], MPPrepareNextKey, nil]];
    app.statusBarStyle = UIStatusBarStyleBlackOpaque;
    MPThemeApply();
    self.window = [[UIWindow alloc] initWithFrame:[[UIScreen mainScreen] bounds]];
    [MPDownloads shared];                                  // reads the downloads: playback may need them
    [MPPlayback shared];                                   // restores the queue, paused
    self.window.rootViewController = [MPRootController new];
    [self.window makeKeyAndVisible];
    [[MPConnection shared] start];
    return YES;
}

// headset and lock screen commands travel up the responder chain to here
- (void)remoteControlReceivedWithEvent:(UIEvent *)e
{
    MPPlayback *p = [MPPlayback shared];
    if (e.type != UIEventTypeRemoteControl) return;
    switch (e.subtype) {
        case UIEventSubtypeRemoteControlPlay: [p resume]; break;
        case UIEventSubtypeRemoteControlPause:
        case UIEventSubtypeRemoteControlStop: [p pause]; break;
        case UIEventSubtypeRemoteControlTogglePlayPause: [p toggle]; break;
        case UIEventSubtypeRemoteControlNextTrack: [p next]; break;
        case UIEventSubtypeRemoteControlPreviousTrack: [p previous]; break;
        default: break;
    }
}

- (void)applicationDidReceiveMemoryWarning:(UIApplication *)app
{
    [[MPImages shared] purgeMemory];
    [[MPPlayback shared] dropPrepared];
    MPDiag(@"memory warning, RAM %.1f MB", MPResidentMB());
}
- (void)applicationDidEnterBackground:(UIApplication *)app
{
    [[MPPlayback shared] saveState];
    if (![MPPlayback shared].playing) [[MPPlayback shared] dropPrepared];
    MPDiag(@"entered background, %@", [[MPPlayback shared] statsText]);
    [[MPImages shared] purgeMemory];
}
- (void)applicationWillEnterForeground:(UIApplication *)app
{
    MPDiag(@"back to foreground, %@", [[MPPlayback shared] statsText]);
    if (![MPConnection shared].server) [[MPConnection shared] reconnect];
}
- (void)applicationWillTerminate:(UIApplication *)app { [[MPPlayback shared] saveState]; }
@end
