// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
#import "MPNowPlaying.h"
#import "MPImages.h"
#import "MPPlayback.h"
#import "MPRow.h"
#import "MPTheme.h"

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
    [self.tableView reloadData];
}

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

#pragma mark - now playing

@implementation MPNowPlayingController {
    UIImageView *_cover;
    UILabel *_title, *_artist, *_elapsed, *_total, *_info;
    UISlider *_slider;
    UIButton *_play, *_prev, *_next, *_shuffle, *_repeat;
    NSTimer *_timer;
    NSString *_thumb;
    BOOL _dragging;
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
    self.navigationItem.rightBarButtonItem = MPIconItem(@"queue", self, @selector(queue));
    _cover = [UIImageView new];
    _cover.backgroundColor = MPRowColor();
    _cover.contentMode = UIViewContentModeCenter;
    [self.view addSubview:_cover];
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
}

- (void)viewWillLayoutSubviews
{
    [super viewWillLayoutSubviews];
    CGFloat w = self.view.bounds.size.width, h = self.view.bounds.size.height;
    // the artwork takes the space left under the controls
    CGFloat side = MIN(w - 24, h - 168);
    if (side < 80) side = 80;
    CGFloat spare = MAX(0, h - 168 - side);
    _cover.frame = CGRectMake(floor((w - side) / 2), floor(8 + spare / 4), side, side);
    CGFloat y = CGRectGetMaxY(_cover.frame) + floor(spare / 4) + 6;
    _title.frame = CGRectMake(12, y, w - 24, 22);
    _artist.frame = CGRectMake(12, y + 22, w - 24, 17);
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
    _info.frame = CGRectMake(12, MIN(h - 17, cy + 36), w - 24, 15);
    [self refresh];
}

- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(refresh) name:MPPlaybackChanged object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(refresh) name:MPQueueChanged object:nil];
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
    _info.text = !t ? @"" : p.lastError ?: [p buffering] ? L(@"now.buffering") : [p formatText];
    _info.textColor = p.lastError ? MPAccentColor() : MPSubColor();
    [_play setImage:MPIcon(p.playing ? @"pause" : @"play", 26, [UIColor blackColor]) forState:UIControlStateNormal];
    [_shuffle setImage:MPIcon(@"shuffle", 24, p.shuffle ? MPAccentColor() : MPSubColor()) forState:UIControlStateNormal];
    int r = p.repeatMode;
    [_repeat setImage:MPIcon(r == 2 ? @"repeat1" : @"repeat", 24, r ? MPAccentColor() : MPSubColor()) forState:UIControlStateNormal];
    NSString *thumb = [t objectForKey:@"thumb"];
    CGFloat side = _cover.bounds.size.width;
    if (side > 0 && ![thumb isEqualToString:_thumb]) {
        _thumb = [thumb copy];
        _cover.image = MPIcon(@"disc", 90, [UIColor colorWithWhite:0.32 alpha:1]);
        __weak MPNowPlayingController *weak = self;
        [[MPImages shared] load:thumb points:side done:^(UIImage *img) {
            MPNowPlayingController *me = weak;
            if (me && img && [me->_thumb isEqualToString:thumb]) me->_cover.image = img;
        }];
    }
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
- (void)close { [self.navigationController dismissViewControllerAnimated:YES completion:nil]; }
- (void)queue { [self.navigationController pushViewController:[MPQueueController new] animated:YES]; }
- (void)toggle { [[MPPlayback shared] toggle]; [self refresh]; }
- (void)prev { [[MPPlayback shared] previous]; [self refresh]; }
- (void)next { [[MPPlayback shared] next]; [self refresh]; }
- (void)shuffle { [[MPPlayback shared] toggleShuffle]; [self refresh]; }
- (void)repeat { [[MPPlayback shared] cycleRepeat]; [self refresh]; }
- (BOOL)shouldAutorotateToInterfaceOrientation:(UIInterfaceOrientation)o { return UI_USER_INTERFACE_IDIOM() == UIUserInterfaceIdiomPad || o == UIInterfaceOrientationPortrait; }
@end
