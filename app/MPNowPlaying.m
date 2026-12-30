// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
#import "MPNowPlaying.h"
#import "MPGoTo.h"
#import "MPImages.h"
#import "MPLyrics.h"
#import "MPPlayback.h"
#import "MPPlaylists.h"
#import "MPRadio.h"
#import "MPRating.h"
#import "MPRow.h"
#import "MPSleep.h"
#import "MPSwipeCover.h"
#import "MPTheme.h"
#import <MediaPlayer/MediaPlayer.h>

#pragma mark - queue

#define QUEUE_ROW 53

@interface MPQueueController : UITableViewController
// in the iPad column: the current track is kept on top, and nothing is redrawn while the app is not in front
@property (nonatomic) BOOL follow;
@end

@implementation MPQueueController {
    NSMutableArray *_items;
    BOOL _moving;
    int _followed;                  // item already brought on top
    CGFloat _height;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = L(@"queue.title");
    MPStyleTable(self.tableView);
    self.tableView.rowHeight = QUEUE_ROW;
    self.navigationItem.rightBarButtonItem = self.editButtonItem;
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserver:self selector:@selector(reload) name:MPQueueChanged object:nil];
    [nc addObserver:self selector:@selector(reload) name:MPPlaybackChanged object:nil];
    _followed = -1;
    if (_follow) [nc addObserver:self selector:@selector(reload) name:UIApplicationDidBecomeActiveNotification object:nil];
    [self reload];
    if (_follow) return;            // done by followCurrent, once the table has a size
    NSUInteger at = [_items indexOfObject:[NSNumber numberWithInt:[MPPlayback shared].currentItem]];
    if (at != NSNotFound)
        [self.tableView scrollToRowAtIndexPath:[NSIndexPath indexPathForRow:at inSection:0]
                              atScrollPosition:UITableViewScrollPositionTop animated:NO];
}

- (void)dealloc { [[NSNotificationCenter defaultCenter] removeObserver:self]; }

- (void)reload
{
    if (_moving) return;
    // the column: nothing to redraw while the app is not in front, or under the full screen player
    if (_follow && _items && ([UIApplication sharedApplication].applicationState != UIApplicationStateActive
                              || !self.view.window)) return;
    _items = [[[MPPlayback shared] queueItems] mutableCopy];
    [self radioHeader];
    [self.tableView reloadData];
    [self followCurrent];
}

// only when the track changes, and never under the finger or while the queue is being edited
- (void)followCurrent
{
    UITableView *tv = self.tableView;
    int current = [MPPlayback shared].currentItem;
    if (!_follow || current == _followed || tv.editing || tv.dragging || tv.decelerating || tv.bounds.size.height < 1) return;
    NSUInteger at = [_items indexOfObject:[NSNumber numberWithInt:current]];
    if (at == NSNotFound) return;
    [tv scrollToRowAtIndexPath:[NSIndexPath indexPathForRow:at inSection:0] atScrollPosition:UITableViewScrollPositionTop
                      animated:NO];
    _followed = current;
}

- (void)viewDidLayoutSubviews
{
    [super viewDidLayoutSubviews];
    if (_height != self.tableView.bounds.size.height) { _height = self.tableView.bounds.size.height; _followed = -1; }
    [self followCurrent];
}

// back on screen (the iPad turned to landscape again, or the full screen player closed)
- (void)viewDidAppear:(BOOL)animated
{
    [super viewDidAppear:animated];
    if (!_follow) return;
    _followed = -1;
    [self reload];
}

// while the radio adds to the queue: a line saying so, with the button that stops it
- (void)radioHeader
{
    if (MPRadioActive() == (self.tableView.tableHeaderView != nil)) return;
    if (!MPRadioActive()) { self.tableView.tableHeaderView = nil; return; }
    CGFloat w = self.tableView.bounds.size.width;
    UIView *h = [[UIView alloc] initWithFrame:CGRectMake(0, 0, w, 44)];
    h.backgroundColor = MPBackColor();
    UILabel *l = MPLabel(CGRectMake(10, 0, w - 140, 44), 13, YES, MPAccentColor());
    l.text = L(@"radio.on");
    l.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    [h addSubview:l];
    UIButton *stop = MPBigButton(L(@"radio.stop"), NO);
    stop.frame = CGRectMake(w - 126, 6, 116, 32);
    stop.titleLabel.adjustsFontSizeToFitWidth = YES;
    stop.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin;
    [stop addTarget:self action:@selector(stopRadio) forControlEvents:UIControlEventTouchUpInside];
    [h addSubview:stop];
    self.tableView.tableHeaderView = h;
}

- (void)stopRadio { MPRadioStop(); }

- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return [_items count]; }

- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip
{
    MPRow *row = [MPRow rowFor:tv];
    int item = [[_items objectAtIndex:ip.row] intValue];
    NSDictionary *t = [[MPPlayback shared] trackForItem:item];
    BOOL cur = item == [MPPlayback shared].currentItem;
    [row setTitle:[t objectForKey:@"t"] subtitle:[t objectForKey:@"a"] detail:tv.editing ? nil : MPDuration([[t objectForKey:@"dur"] longLongValue])
            thumb:[t objectForKey:@"thumb"] number:nil placeholder:@"disc" current:cur];
    return row;
}

- (void)tableView:(UITableView *)tv willDisplayCell:(UITableViewCell *)cell forRowAtIndexPath:(NSIndexPath *)ip
{
    cell.backgroundColor = MPRowColor();
}

- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip
{
    [tv deselectRowAtIndexPath:ip animated:YES];
    [[MPPlayback shared] jumpTo:[[_items objectAtIndex:ip.row] intValue]];
}

- (void)tableView:(UITableView *)tv commitEditingStyle:(UITableViewCellEditingStyle)style forRowAtIndexPath:(NSIndexPath *)ip
{
    if (style != UITableViewCellEditingStyleDelete) return;
    int item = [[_items objectAtIndex:ip.row] intValue];
    _moving = YES;
    [_items removeObjectAtIndex:ip.row];
    [tv deleteRowsAtIndexPaths:[NSArray arrayWithObject:ip] withRowAnimation:UITableViewRowAnimationAutomatic];
    [[MPPlayback shared] removeItem:item];
    _moving = NO;
}

- (BOOL)tableView:(UITableView *)tv canMoveRowAtIndexPath:(NSIndexPath *)ip { return YES; }

- (void)tableView:(UITableView *)tv moveRowAtIndexPath:(NSIndexPath *)a toIndexPath:(NSIndexPath *)b
{
    _moving = YES;
    id o = [_items objectAtIndex:a.row];
    [_items removeObjectAtIndex:a.row];
    [_items insertObject:o atIndex:b.row];
    [[MPPlayback shared] moveFrom:(int)a.row to:(int)b.row];
    _moving = NO;
}
@end

#pragma mark - audio output

// The system's AirPlay / Bluetooth picker: iOS shows its button only while there is another output to choose.
@interface MPOutputButton : MPVolumeView
@end

@implementation MPOutputButton
- (CGRect)routeButtonRectForBounds:(CGRect)bounds { return bounds; }      // the whole view is the touch area
@end

#pragma mark - now playing

@interface MPNowPlayingController () <UIActionSheetDelegate>
// the whole screen of the iPad in landscape, opened from the column: large artwork, controls and lyrics
@property (nonatomic) BOOL full;
@end

@implementation MPNowPlayingController {
    MPSwipeCover *_stage;
    UIImageView *_cover;            // inside _stage
    MPLyricsView *_lyricsView;      // shown in place of the artwork
    MPLyrics *_lyrics;
    NSString *_lyricsKey;           // track whose lyrics were asked for
    BOOL _lyricsPending, _visible;
    NSTimer *_lyricsTimer;
    UIBarButtonItem *_queueItem, *_lyricsItem;
    UILabel *_title, *_artist, *_elapsed, *_total, *_info;
    UISlider *_slider;
    UIButton *_play, *_prev, *_next, *_shuffle, *_repeat;
    NSTimer *_timer;
    NSString *_thumb;
    BOOL _dragging;
    UIButton *_heart, *_more;
    NSString *_ratedKey;            // track whose rating was asked to the server
    NSDictionary *_sheetTrack;
    MPOutputButton *_output;
    BOOL _external;                 // the sound goes to AirPlay, Bluetooth...: amber button
    UIActionSheet *_sheet;
    // only in the iPad column
    UINavigationController *_queueNav;
    UIButton *_lyricsButton, *_expand;
    // full screen only
    UIButton *_close;
    BOOL _split;                    // there are lyrics: artwork on the left, everything else on the right
    UIImageView *_emptyIcon;
    UILabel *_emptyTitle, *_emptyHint;
}

- (id)init
{
    if ((self = [super init])) self.title = L(@"menu.now");
    return self;
}

- (UIButton *)control:(NSString *)label action:(SEL)a
{
    UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.accessibilityLabel = L(label);
    b.showsTouchWhenHighlighted = YES;
    [b addTarget:self action:a forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:b];
    return b;
}

- (void)outputColor:(UIColor *)color
{
    UIImage *img = MPIcon(@"output", 22, color);
    [_output setRouteButtonImage:img forState:UIControlStateNormal];
    [_output setRouteButtonImage:img forState:UIControlStateHighlighted];
    [_output setRouteButtonImage:img forState:UIControlStateSelected];
}

// thin bar: elapsed part amber, rest grey, small knob
- (UIImage *)bar:(UIColor *)color
{
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(5, 3), NO, 0);
    [color setFill];
    UIRectFill(CGRectMake(0, 0, 5, 3));
    UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return [img resizableImageWithCapInsets:UIEdgeInsetsMake(0, 2, 0, 2)];
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.view.backgroundColor = MPBackColor();
    if (!_panel && !_full) {
        self.navigationItem.leftBarButtonItem = MPIconItem(@"down", self, @selector(close));
        _queueItem = MPIconItem(@"queue", self, @selector(queue));
        _lyricsItem = MPIconItem(@"lyrics", self, @selector(toggleLyrics));
        self.navigationItem.rightBarButtonItem = _queueItem;
    }
    _stage = [[MPSwipeCover alloc] initWithFrame:CGRectZero];
    _stage.accessibilityLabel = L(@"ax.cover");
    _stage.accessibilityHint = L(@"ax.cover.hint");
    _cover = _stage.cover;
    [self.view addSubview:_stage];
    _lyricsView = [[MPLyricsView alloc] initWithFrame:CGRectZero];
    _lyricsView.hidden = YES;
    [self.view addSubview:_lyricsView];
    __weak MPNowPlayingController *weak = self;
    _stage.neighbour = ^(int dir) { return [[MPPlayback shared] neighbourTrack:dir]; };
    _stage.go = ^(int dir) { if (dir > 0) [weak next]; else [weak prev]; };
    _stage.tap = ^{ [weak openLyrics]; };
    _lyricsView.close = ^{ [weak toggleLyrics]; };
    _lyricsView.seek = ^(long long ms) { [weak seekToLine:ms]; };
    _title = MPLabel(CGRectZero, 17, YES, MPTextColor());
    _artist = MPLabel(CGRectZero, 13, NO, MPSubColor());
    _title.textAlignment = _artist.textAlignment = NSTextAlignmentCenter;
    _elapsed = MPLabel(CGRectZero, 11, NO, MPSubColor());
    _total = MPLabel(CGRectZero, 11, NO, MPSubColor());
    _total.textAlignment = NSTextAlignmentRight;
    _info = MPLabel(CGRectZero, 11, NO, MPSubColor());
    _info.textAlignment = NSTextAlignmentCenter;
    for (UILabel *l in [NSArray arrayWithObjects:_title, _artist, _elapsed, _total, _info, nil]) [self.view addSubview:l];
    _slider = [UISlider new];
    [_slider setMinimumTrackImage:[self bar:MPAccentColor()] forState:UIControlStateNormal];
    [_slider setMaximumTrackImage:[self bar:[UIColor colorWithWhite:0.33 alpha:1]] forState:UIControlStateNormal];
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(15, 15), NO, 0);
    [MPTextColor() setFill];
    [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(1, 1, 13, 13)] fill];
    UIImage *knob = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    [_slider setThumbImage:knob forState:UIControlStateNormal];
    _slider.accessibilityLabel = L(@"ax.position");
    [_slider addTarget:self action:@selector(dragStart) forControlEvents:UIControlEventTouchDown];
    [_slider addTarget:self action:@selector(drag) forControlEvents:UIControlEventValueChanged];
    [_slider addTarget:self action:@selector(dragEnd)
      forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
    [self.view addSubview:_slider];
    _shuffle = [self control:@"shuffle" action:@selector(shuffle)];
    _prev = [self control:@"ax.prev" action:@selector(prev)];
    _play = [self control:@"ax.play" action:@selector(toggle)];
    _next = [self control:@"ax.next" action:@selector(next)];
    _repeat = [self control:@"ax.repeat" action:@selector(repeat)];
    [_prev setImage:MPIcon(@"prev", 32, MPTextColor()) forState:UIControlStateNormal];
    [_next setImage:MPIcon(@"next", 32, MPTextColor()) forState:UIControlStateNormal];
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(62, 62), NO, 0);
    [MPAccentColor() setFill];
    [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(0, 0, 62, 62)] fill];
    UIImage *disc = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    [_play setBackgroundImage:disc forState:UIControlStateNormal];
    _heart = [self control:@"ax.favorite" action:@selector(heart)];
    _more = [self control:@"ax.more" action:@selector(more)];
    [_more setImage:MPIcon(@"more", 22, MPSubColor()) forState:UIControlStateNormal];
    _info.adjustsFontSizeToFitWidth = YES;      // it leaves room for the output button
    _info.minimumScaleFactor = 0.75;
    _output = [[MPOutputButton alloc] initWithFrame:CGRectZero];
    _output.showsVolumeSlider = NO;
    _output.showsRouteButton = YES;
    [self outputColor:MPSubColor()];
    [self.view addSubview:_output];
    if (_panel) [self buildPanel];
    if (_full) [self buildFull];
}

// what the column has instead of a navigation bar: a lyrics button, the queue below, and a quiet empty state
- (void)buildPanel
{
    _lyricsButton = [self control:@"ax.lyrics" action:@selector(toggleLyrics)];
    [_lyricsButton setImage:MPIcon(@"lyrics", 22, MPSubColor()) forState:UIControlStateNormal];
    _lyricsButton.hidden = YES;
    _expand = [self control:@"ax.fullscreen" action:@selector(expand)];
    [_expand setImage:MPIcon(@"expand", 18, MPSubColor()) forState:UIControlStateNormal];
    MPQueueController *queue = [MPQueueController new];
    queue.follow = YES;
    _queueNav = [[UINavigationController alloc] initWithRootViewController:queue];
    [self addChildViewController:_queueNav];
    [self.view addSubview:_queueNav.view];
    [_queueNav didMoveToParentViewController:self];
    [self buildEmpty];
}

- (void)buildEmpty
{
    _emptyIcon = [[UIImageView alloc] initWithImage:MPIcon(@"disc", 90, [UIColor colorWithWhite:0.28 alpha:1])];
    _emptyTitle = MPLabel(CGRectZero, 15, YES, MPSubColor());
    _emptyTitle.text = L(@"now.nothing");
    _emptyHint = MPLabel(CGRectZero, 13, NO, MPSubColor());
    _emptyHint.text = L(@"now.hint");
    _emptyHint.numberOfLines = 2;
    _emptyTitle.textAlignment = _emptyHint.textAlignment = NSTextAlignmentCenter;
    for (UIView *v in [NSArray arrayWithObjects:_emptyIcon, _emptyTitle, _emptyHint, nil]) [self.view addSubview:v];
}

- (void)buildFull
{
    _close = [self control:@"ax.down" action:@selector(close)];
    [_close setImage:MPIcon(@"down", 24, MPSubColor()) forState:UIControlStateNormal];
    _lyricsView.large = YES;
    _lyricsView.close = nil;
    _stage.tap = nil;
    _title.font = [UIFont boldSystemFontOfSize:28];
    _artist.font = [UIFont systemFontOfSize:18];
    _elapsed.font = _total.font = _info.font = [UIFont systemFontOfSize:13];
    [self buildEmpty];
}

- (void)layoutEmpty
{
    CGFloat w = self.view.bounds.size.width, y = floor(self.view.bounds.size.height / 2) - 90;
    _emptyIcon.center = CGPointMake(floor(w / 2), y + 45);
    _emptyTitle.frame = CGRectMake(20, y + 108, w - 40, 20);
    _emptyHint.frame = CGRectMake(20, y + 132, w - 40, 36);
}

// title and controls form one column: beside the artwork with the lyrics in between, or centred under it
- (void)layoutFull
{
    CGFloat w = self.view.bounds.size.width, h = self.view.bounds.size.height;
    CGFloat side, cx, cw, ty, y;
    if (_split) {
        side = MIN(floor(h * 0.66f), floor(w * 0.47f));
        _stage.frame = CGRectMake(32, floor((h - side) / 2), side, side);
        cx = side + 64;
        cw = w - cx - 24;
        ty = 24;
        y = h - 180;
    } else {
        cw = MIN(w - 48, 560);
        cx = floor((w - cw) / 2);
        side = MIN(floor(h * 0.6f), cw);
        CGFloat top = MAX(8, floor((h - side - 220) / 2));
        _stage.frame = CGRectMake(0, top, w, side);
        ty = top + side + 14;
        y = ty + 70;
    }
    [_stage layoutIfNeeded];
    _close.frame = CGRectMake(8, 8, 44, 44);
    _title.frame = CGRectMake(cx + 50, ty, cw - 100, 36);
    _artist.frame = CGRectMake(cx + 50, ty + 38, cw - 100, 24);
    _heart.frame = CGRectMake(cx, ty + 8, 44, 44);
    _more.frame = CGRectMake(cx + cw - 44, ty + 8, 44, 44);
    _lyricsView.frame = CGRectMake(cx, ty + 76, cw, MAX(0, y - ty - 86));
    _elapsed.frame = CGRectMake(cx, y, 56, 30);
    _total.frame = CGRectMake(cx + cw - 56, y, 56, 30);
    _slider.frame = CGRectMake(cx + 62, y, cw - 124, 30);
    CGFloat mid = cx + floor(cw / 2), cy = y + 76;
    _play.frame = CGRectMake(mid - 31, cy - 31, 62, 62);
    _prev.frame = CGRectMake(mid - 115, cy - 25, 50, 50);
    _next.frame = CGRectMake(mid + 65, cy - 25, 50, 50);
    _shuffle.frame = CGRectMake(cx + 8, cy - 22, 44, 44);
    _repeat.frame = CGRectMake(cx + cw - 52, cy - 22, 44, 44);
    _info.frame = CGRectMake(cx + 54, cy + 42, cw - 108, 18);
    _output.frame = CGRectMake(cx + cw - 52, MIN(h - 32, cy + 35), 44, 32);
    [self layoutEmpty];
}

- (void)viewWillLayoutSubviews
{
    [super viewWillLayoutSubviews];
    if (_full) {
        [self layoutFull];
        [self refresh];
        return;
    }
    CGFloat w = self.view.bounds.size.width, h = self.view.bounds.size.height;
    // the artwork takes the space left under the controls; in the column it leaves room for the queue
    CGFloat side = _panel ? MIN(w - 40, floor(h * 0.33f)) : MIN(w - 24, h - 168);
    if (side < 80) side = 80;
    CGFloat spare = _panel ? 0 : MAX(0, h - 168 - side);
    _stage.frame = CGRectMake(0, _panel ? 12 : floor(8 + spare / 4), w, side);
    [_stage layoutIfNeeded];
    CGFloat textWidth = MIN(w - 24, 560);
    _lyricsView.frame = CGRectMake(floor((w - textWidth) / 2), _stage.frame.origin.y, textWidth, side);
    CGFloat y = CGRectGetMaxY(_stage.frame) + floor(spare / 4) + (_panel ? 10 : 6);
    _title.frame = CGRectMake(50, y, w - 100, 22);
    _artist.frame = CGRectMake(50, y + 22, w - 100, 17);
    _heart.frame = CGRectMake(floor((w - MIN(w, 480)) / 2) + 4, y - 2, 44, 44);
    _more.frame = CGRectMake(floor((w + MIN(w, 480)) / 2) - 48, y - 2, 44, 44);
    CGFloat mw = MIN(w, 480), mx = floor((w - mw) / 2);
    _elapsed.frame = CGRectMake(mx + 6, y + 44, 40, 22);
    _total.frame = CGRectMake(mx + mw - 46, y + 44, 40, 22);
    _slider.frame = CGRectMake(mx + 50, y + 44, mw - 100, 22);
    CGFloat cy = y + 100;
    _play.frame = CGRectMake(floor(w / 2) - 31, cy - 31, 62, 62);
    _prev.frame = CGRectMake(floor(w / 2) - 96, cy - 25, 50, 50);
    _next.frame = CGRectMake(floor(w / 2) + 46, cy - 25, 50, 50);
    _shuffle.frame = CGRectMake(mx + 8, cy - 22, 44, 44);
    _repeat.frame = CGRectMake(mx + mw - 52, cy - 22, 44, 44);
    // the output button sits at the end of the info line, under "repeat"; nothing moves when iOS hides it
    _info.frame = CGRectMake(mx + 54, MIN(h - 17, cy + 36), mw - 108, 15);
    _output.frame = CGRectMake(mx + mw - 52, MIN(h - 32, _info.frame.origin.y - 8), 44, 32);
    if (_panel) {
        _lyricsButton.frame = CGRectMake(mx + 8, _info.frame.origin.y - 8, 44, 32);
        // a whole number of rows under the 44 points of the bar: the row on top is never cut, not even at the end
        CGFloat rows = MAX(0, floor((h - cy - 60 - 44) / QUEUE_ROW)), queue = 44 + rows * QUEUE_ROW;
        _queueNav.view.frame = CGRectMake(0, h - queue, w, queue);
        _expand.frame = CGRectMake(w - 36, 4, 34, 34);
        [self layoutEmpty];
    }
    [self refresh];
}

- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc removeObserver:self];
    [nc addObserver:self selector:@selector(refresh) name:MPPlaybackChanged object:nil];
    [nc addObserver:self selector:@selector(refresh) name:MPQueueChanged object:nil];
    [nc addObserver:self selector:@selector(refresh) name:MPRatingChanged object:nil];
    // the column and the full screen stay for a long time: they stop with the screen off or the app in the background
    BOOL stays = _panel || _full;
    if (stays) {
        [nc addObserver:self selector:@selector(stopRefreshing) name:UIApplicationWillResignActiveNotification object:nil];
        [nc addObserver:self selector:@selector(startRefreshing) name:UIApplicationDidBecomeActiveNotification object:nil];
    }
    _ratedKey = nil;
    _lyricsKey = nil;
    if (!stays || [UIApplication sharedApplication].applicationState != UIApplicationStateBackground) [self startRefreshing];
}

- (void)viewWillDisappear:(BOOL)animated
{
    [super viewWillDisappear:animated];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [self stopRefreshing];
}

- (void)startRefreshing
{
    _visible = YES;
    [_timer invalidate];
    _timer = [NSTimer timerWithTimeInterval:0.5 target:self selector:@selector(refresh) userInfo:nil repeats:YES];
    [[NSRunLoop mainRunLoop] addTimer:_timer forMode:NSRunLoopCommonModes];
    [self refresh];
}

- (void)stopRefreshing
{
    [_timer invalidate];
    _timer = nil;
    _visible = NO;
    [self followLyrics];
}

- (void)refresh
{
    if ((_panel || _full) && !_visible) return;
    MPPlayback *p = [MPPlayback shared];
    NSDictionary *t = [p currentTrack];
    long long dur = [[t objectForKey:@"dur"] longLongValue], pos = [p positionMs];
    _title.text = t ? [t objectForKey:@"t"] : L(@"now.nothing");
    _artist.text = t ? [NSString stringWithFormat:@"%@ — %@", [t objectForKey:@"a"], [t objectForKey:@"al"]] : L(@"now.hint");
    if (!_dragging) {
        _slider.value = dur > 0 ? (float)pos / dur : 0;
        _elapsed.text = MPDuration(pos);
    }
    _total.text = MPDuration(dur);
    _slider.enabled = t != nil;
    BOOL slow = t && !p.lastError && [p slow];
    _info.text = !t ? @"" : p.lastError ?: slow ? L(@"now.slow") : [p buffering] ? L(@"now.buffering") : [p formatText];
    _info.textColor = p.lastError || slow ? MPAccentColor() : MPSubColor();
    NSString *sleep = slow ? nil : [[MPSleep shared] status];          // the warning has the whole line
    if (sleep && !p.lastError) {
        _info.text = [_info.text length] ? [NSString stringWithFormat:@"%@ · %@", sleep, _info.text] : sleep;
        _info.textColor = MPAccentColor();
    }
    if (t && MPRadioActive() && !p.lastError && !slow) {
        _info.text = [_info.text length] ? [NSString stringWithFormat:@"%@ · %@", L(@"radio.name"), _info.text] : L(@"radio.name");
    }
    NSString *output = [p externalOutputName];
    if (t && output && !p.lastError && !slow) {
        NSString *on = [NSString stringWithFormat:L(@"output.on"), output];
        _info.text = [_info.text length] ? [NSString stringWithFormat:@"%@ · %@", _info.text, on] : on;
    }
    if (_external != (output != nil)) {
        _external = output != nil;
        [self outputColor:_external ? MPAccentColor() : MPSubColor()];
    }
    for (UIView *v in _output.subviews)         // VoiceOver: our icon has no name of its own
        if ([v isKindOfClass:[UIButton class]]) { v.accessibilityLabel = L(@"ax.output"); v.accessibilityValue = output; }
    _heart.hidden = _more.hidden = !t;
    if (t && ![[t objectForKey:@"k"] isEqualToString:_ratedKey]) {
        _ratedKey = [[t objectForKey:@"k"] copy];
        [MPRating refresh:t];
    }
    float rating = [MPRating ratingFor:t];
    [_heart setImage:[MPRating heartImage:rating] forState:UIControlStateNormal];
    _heart.accessibilityValue = rating > 0 ? [NSString stringWithFormat:@"%g/5", rating / 2] : nil;
    [_play setImage:MPIcon(p.playing ? @"pause" : @"play", 26, [UIColor blackColor]) forState:UIControlStateNormal];
    [_shuffle setImage:MPIcon(@"shuffle", 24, p.shuffle ? MPAccentColor() : MPSubColor()) forState:UIControlStateNormal];
    int r = p.repeatMode;
    [_repeat setImage:MPIcon(r == 2 ? @"repeat1" : @"repeat", 24, r ? MPAccentColor() : MPSubColor()) forState:UIControlStateNormal];
    NSString *thumb = [t objectForKey:@"thumb"];
    CGFloat side = _cover.bounds.size.width;
    _stage.thumb = thumb;
    if (side > 0 && ![thumb isEqualToString:_thumb]) {
        _thumb = [thumb copy];
        _cover.image = MPIcon(@"disc", 90, [UIColor colorWithWhite:0.32 alpha:1]);
        __weak MPNowPlayingController *weak = self;
        [[MPImages shared] load:thumb points:side done:^(UIImage *img) {
            MPNowPlayingController *me = weak;
            if (me && img && [me->_thumb isEqualToString:thumb]) me->_cover.image = img;
        }];
    }
    [self refreshLyrics:t];
    if (_panel || _full) [self showEmpty:!t];
}

// nothing playing: the column and the full screen show only a disc and two lines
- (void)showEmpty:(BOOL)empty
{
    _emptyIcon.hidden = _emptyTitle.hidden = _emptyHint.hidden = !empty;
    for (UIView *v in [NSArray arrayWithObjects:_title, _artist, _elapsed, _total, _info, _slider, _shuffle, _prev, _play,
                       _next, _repeat, _output, _queueNav.view, _expand, nil])     // the last two are nil in full screen
        v.hidden = empty;
    if (empty) _stage.hidden = _lyricsView.hidden = _lyricsButton.hidden = YES;
}

#pragma mark - lyrics

// asked once per track, and only while this screen is in front of the user
- (void)refreshLyrics:(NSDictionary *)t
{
    BOOL seen = _visible && [UIApplication sharedApplication].applicationState == UIApplicationStateActive;
    NSString *key = t ? [NSString stringWithFormat:@"%@/%@", [t objectForKey:@"sid"], [t objectForKey:@"k"]] : nil;
    if (!key || ![key isEqualToString:_lyricsKey]) {
        _lyrics = nil;
        _lyricsKey = nil;
        _lyricsPending = NO;
        if (key && seen) {
            _lyricsKey = key;
            _lyricsPending = YES;
            __weak MPNowPlayingController *weak = self;
            [MPLyrics load:t done:^(MPLyrics *l) {
                MPNowPlayingController *me = weak;
                if (!me || ![me->_lyricsKey isEqualToString:key]) return;
                me->_lyrics = l;
                me->_lyricsPending = NO;
                [me showLyrics];
            }];
        }
    }
    [self showLyrics];
}

- (void)showLyrics
{
    // full screen: the lyrics have a column of their own; while they are being asked the arrangement stays as it is
    if (_full && _lyricsKey && !_lyricsPending && _split != (_lyrics != nil)) {
        _split = _lyrics != nil;
        [self.view setNeedsLayout];
    }
    BOOL words = _full ? _split : _lyricsOn;
    _stage.hidden = !_full && _lyricsOn;
    _lyricsView.hidden = !words;
    if (words)
        [_lyricsView show:_lyrics message:_lyrics ? nil : _lyricsPending ? L(@"lyrics.loading") : L(@"lyrics.none")];
    else [_lyricsView show:nil message:nil];
    // the button is there when there is something to show, or to go back to the artwork
    BOOL button = _lyrics || _lyricsOn;
    if (_panel) {
        _lyricsButton.hidden = !button;
        [_lyricsButton setImage:MPIcon(@"lyrics", 22, _lyricsOn ? MPAccentColor() : MPSubColor()) forState:UIControlStateNormal];
    } else if (!_full && button != ([self.navigationItem.rightBarButtonItems count] > 1))
        self.navigationItem.rightBarButtonItems = [NSArray arrayWithObjects:_queueItem, button ? _lyricsItem : nil, nil];
    [self followLyrics];
}

// a faster timer only while timed lines are on screen
- (void)followLyrics
{
    BOOL want = _visible && (_full ? _split : _lyricsOn) && _lyrics && _lyrics.lines->timed;
    if (want && !_lyricsTimer) {
        _lyricsTimer = [NSTimer timerWithTimeInterval:0.2 target:self selector:@selector(lyricsTick) userInfo:nil repeats:YES];
        [[NSRunLoop mainRunLoop] addTimer:_lyricsTimer forMode:NSRunLoopCommonModes];
        [self lyricsTick];
    } else if (!want && _lyricsTimer) {
        [_lyricsTimer invalidate];
        _lyricsTimer = nil;
    }
}

- (void)lyricsTick
{
    if ([UIApplication sharedApplication].applicationState == UIApplicationStateActive)
        [_lyricsView position:[[MPPlayback shared] positionMs]];
}

- (void)toggleLyrics { _lyricsOn = !_lyricsOn; [self showLyrics]; }
- (void)openLyrics { if (_lyrics) [self toggleLyrics]; }
- (void)seekToLine:(long long)ms
{
    [[MPPlayback shared] seekTo:ms];
    [self refresh];
    [self lyricsTick];
}

- (void)dragStart { _dragging = YES; }
- (void)drag { _elapsed.text = MPDuration((long long)(_slider.value * [[[[MPPlayback shared] currentTrack] objectForKey:@"dur"] longLongValue])); }
- (void)dragEnd
{
    long long dur = [[[[MPPlayback shared] currentTrack] objectForKey:@"dur"] longLongValue];
    [[MPPlayback shared] seekTo:(long long)(_slider.value * dur)];
    _dragging = NO;
    [self refresh];
}
- (void)heart
{
    [MPRating heart:[[MPPlayback shared] currentTrack] from:[self hostView]];
    [self refresh];
}

// where menus are shown: the column and the full screen have no navigation controller of their own
- (UIView *)hostView
{
    if (_full) return self.view;            // the root view is not on screen under it
    return self.navigationController.view ?: self.view.window.rootViewController.view;
}

- (BOOL)busy { return _sheet.visible; }

- (void)dealloc
{
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    _sheet.delegate = nil;
}

// the menu keeps the track it was opened for, even if the next one starts meanwhile
- (void)more
{
    _sheetTrack = [[MPPlayback shared] currentTrack];
    if (!_sheetTrack) return;
    UIActionSheet *s = [[UIActionSheet alloc] initWithTitle:[_sheetTrack objectForKey:@"t"] delegate:self
        cancelButtonTitle:nil destructiveButtonTitle:nil
        otherButtonTitles:L(@"goto.album"), L(@"goto.artist"), L(@"rating.rate"), L(@"sleep.menu"),
                          L(@"playlist.add"), L(@"playlist.addQueue"),
                          MPRadioActive() ? L(@"radio.stop") : L(@"radio.start"), nil];
    s.cancelButtonIndex = [s addButtonWithTitle:L(@"cancel")];
    s.actionSheetStyle = UIActionSheetStyleBlackTranslucent;
    _sheet = s;
    [s showInView:[self hostView]];
}

- (void)actionSheet:(UIActionSheet *)s clickedButtonAtIndex:(NSInteger)i
{
    NSDictionary *t = _sheetTrack;
    _sheetTrack = nil;
    _sheet = nil;
    if (i < 0 || i == s.cancelButtonIndex || !t) return;
    if (i < 2) { MPGoTo(t, i == 1); return; }
    if (i == 4) { [MPPlaylists addItem:t]; return; }
    if (i == 6) {       // the label as it was shown: the radio may have changed meanwhile
        if ([[s buttonTitleAtIndex:i] isEqualToString:L(@"radio.stop")]) MPRadioStop();
        else MPRadioStart(t);
        [self refresh];
        return;
    }
    if (i == 5) {
        MPPlayback *p = [MPPlayback shared];
        NSMutableArray *queue = [NSMutableArray array];
        for (NSNumber *item in [p queueItems]) {
            NSDictionary *one = [p trackForItem:[item intValue]];
            if (one) [queue addObject:one];
        }
        [MPPlaylists addTracks:queue];
        return;
    }
    UIView *v = [self hostView];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC * 2 / 5), dispatch_get_main_queue(), ^{
        if (i == 2) [MPRating choose:t from:v];
        else [[MPSleep shared] chooseFrom:v];
    });
}

- (void)close
{
    if (_sheet.visible) [_sheet dismissWithClickedButtonIndex:_sheet.cancelButtonIndex animated:NO];
    [(self.navigationController ?: self) dismissViewControllerAnimated:YES completion:nil];
}

- (void)expand
{
    UIViewController *root = self.view.window.rootViewController;
    if (!root || root.presentedViewController) return;
    MPNowPlayingController *full = [MPNowPlayingController new];
    full.full = YES;
    full.modalPresentationStyle = UIModalPresentationFullScreen;
    full.modalTransitionStyle = UIModalTransitionStyleCrossDissolve;
    [root presentViewController:full animated:YES completion:nil];
}

// turned to portrait: back to the normal arrangement. With a page over it, it stays until that is closed.
- (void)leaveIfPortrait
{
    if (_full && UIInterfaceOrientationIsPortrait(self.interfaceOrientation) && !self.presentedViewController
        && ![self isBeingDismissed]) [self close];
}

- (void)didRotateFromInterfaceOrientation:(UIInterfaceOrientation)from
{
    [super didRotateFromInterfaceOrientation:from];
    [self leaveIfPortrait];
}

- (void)viewDidAppear:(BOOL)animated
{
    [super viewDidAppear:animated];
    [self leaveIfPortrait];
}
- (void)queue { [self.navigationController pushViewController:[MPQueueController new] animated:YES]; }
- (void)toggle { [[MPPlayback shared] toggle]; [self refresh]; }
- (void)prev { [[MPPlayback shared] previous]; [self refresh]; }
- (void)next { [[MPPlayback shared] next]; [self refresh]; }
- (void)shuffle { [[MPPlayback shared] toggleShuffle]; [self refresh]; }
- (void)repeat { [[MPPlayback shared] cycleRepeat]; [self refresh]; }
- (BOOL)shouldAutorotateToInterfaceOrientation:(UIInterfaceOrientation)o { return UI_USER_INTERFACE_IDIOM() == UIUserInterfaceIdiomPad || o == UIInterfaceOrientationPortrait; }
@end
