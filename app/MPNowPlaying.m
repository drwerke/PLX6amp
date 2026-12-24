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

@interface MPQueueController : UITableViewController
@end

@implementation MPQueueController {
    NSMutableArray *_items;
    BOOL _moving;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = L(@"queue.title");
    MPStyleTable(self.tableView);
    self.tableView.rowHeight = 53;
    self.navigationItem.rightBarButtonItem = self.editButtonItem;
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserver:self selector:@selector(reload) name:MPQueueChanged object:nil];
    [nc addObserver:self selector:@selector(reload) name:MPPlaybackChanged object:nil];
    [self reload];
    NSUInteger at = [_items indexOfObject:[NSNumber numberWithInt:[MPPlayback shared].currentItem]];
    if (at != NSNotFound)
        [self.tableView scrollToRowAtIndexPath:[NSIndexPath indexPathForRow:at inSection:0]
                              atScrollPosition:UITableViewScrollPositionTop animated:NO];
}

- (void)dealloc { [[NSNotificationCenter defaultCenter] removeObserver:self]; }

- (void)reload
{
    if (_moving) return;
    _items = [[[MPPlayback shared] queueItems] mutableCopy];
    [self radioHeader];
    [self.tableView reloadData];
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
@end

@implementation MPNowPlayingController {
    MPSwipeCover *_stage;
    UIImageView *_cover;            // inside _stage
    MPLyricsView *_lyricsView;      // shown in place of the artwork
    MPLyrics *_lyrics;
    NSString *_lyricsKey;           // track whose lyrics were asked for
    BOOL _lyricsOn, _lyricsPending, _visible;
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
    self.navigationItem.leftBarButtonItem = MPIconItem(@"down", self, @selector(close));
    _queueItem = MPIconItem(@"queue", self, @selector(queue));
    _lyricsItem = MPIconItem(@"lyrics", self, @selector(toggleLyrics));
    self.navigationItem.rightBarButtonItem = _queueItem;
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
}

- (void)viewWillLayoutSubviews
{
    [super viewWillLayoutSubviews];
    CGFloat w = self.view.bounds.size.width, h = self.view.bounds.size.height;
    // the artwork takes the space left under the controls
    CGFloat side = MIN(w - 24, h - 168);
    if (side < 80) side = 80;
    CGFloat spare = MAX(0, h - 168 - side);
    _stage.frame = CGRectMake(0, floor(8 + spare / 4), w, side);
    [_stage layoutIfNeeded];
    CGFloat textWidth = MIN(w - 24, 560);
    _lyricsView.frame = CGRectMake(floor((w - textWidth) / 2), _stage.frame.origin.y, textWidth, side);
    CGFloat y = CGRectGetMaxY(_stage.frame) + floor(spare / 4) + 6;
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
    [self refresh];
}

- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(refresh) name:MPPlaybackChanged object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(refresh) name:MPQueueChanged object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(refresh) name:MPRatingChanged object:nil];
    _ratedKey = nil;
    _lyricsKey = nil;
    _visible = YES;
    _timer = [NSTimer timerWithTimeInterval:0.5 target:self selector:@selector(refresh) userInfo:nil repeats:YES];
    [[NSRunLoop mainRunLoop] addTimer:_timer forMode:NSRunLoopCommonModes];
    [self refresh];
}

- (void)viewWillDisappear:(BOOL)animated
{
    [super viewWillDisappear:animated];
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [_timer invalidate];
    _timer = nil;
    _visible = NO;
    [self followLyrics];
}

- (void)refresh
{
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
    _stage.hidden = _lyricsOn;
    _lyricsView.hidden = !_lyricsOn;
    if (_lyricsOn)
        [_lyricsView show:_lyrics message:_lyrics ? nil : _lyricsPending ? L(@"lyrics.loading") : L(@"lyrics.none")];
    else [_lyricsView show:nil message:nil];
    // the button is there when there is something to show, or to go back to the artwork
    BOOL button = _lyrics || _lyricsOn;
    if (button != ([self.navigationItem.rightBarButtonItems count] > 1))
        self.navigationItem.rightBarButtonItems = [NSArray arrayWithObjects:_queueItem, button ? _lyricsItem : nil, nil];
    [self followLyrics];
}

// a faster timer only while timed lines are on screen
- (void)followLyrics
{
    BOOL want = _visible && _lyricsOn && _lyrics && _lyrics.lines->timed;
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
    [MPRating heart:[[MPPlayback shared] currentTrack] from:self.navigationController.view];
    [self refresh];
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
    [s showInView:self.navigationController.view];
}

- (void)actionSheet:(UIActionSheet *)s clickedButtonAtIndex:(NSInteger)i
{
    NSDictionary *t = _sheetTrack;
    _sheetTrack = nil;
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
    UIView *v = self.navigationController.view;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC * 2 / 5), dispatch_get_main_queue(), ^{
        if (i == 2) [MPRating choose:t from:v];
        else [[MPSleep shared] chooseFrom:v];
    });
}

- (void)close { [self.navigationController dismissViewControllerAnimated:YES completion:nil]; }
- (void)queue { [self.navigationController pushViewController:[MPQueueController new] animated:YES]; }
- (void)toggle { [[MPPlayback shared] toggle]; [self refresh]; }
- (void)prev { [[MPPlayback shared] previous]; [self refresh]; }
- (void)next { [[MPPlayback shared] next]; [self refresh]; }
- (void)shuffle { [[MPPlayback shared] toggleShuffle]; [self refresh]; }
- (void)repeat { [[MPPlayback shared] cycleRepeat]; [self refresh]; }
- (BOOL)shouldAutorotateToInterfaceOrientation:(UIInterfaceOrientation)o { return UI_USER_INTERFACE_IDIOM() == UIUserInterfaceIdiomPad || o == UIInterfaceOrientationPortrait; }
@end
