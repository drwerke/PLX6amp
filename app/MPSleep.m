// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
#import "MPSleep.h"
#import "MPCore.h"
#import "MPPlayback.h"
#import "MPRow.h"

#define FADE_MS 8000

static const int MPSleepMinutes[] = { 15, 30, 45, 60 };

@implementation MPSleep {
    NSTimer *_timer;                // runs while a timer is set; audio keeps the app alive with the screen locked
    CFAbsoluteTime _deadline;       // 0 = end of the track
    BOOL _fading;
}

+ (MPSleep *)shared
{
    static MPSleep *s;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [MPSleep new]; });
    return s;
}

- (void)start:(int)minutes                  // 0 = end of the track
{
    [self cancel];
    _deadline = minutes ? CFAbsoluteTimeGetCurrent() + minutes * 60 : 0;
    _timer = [NSTimer timerWithTimeInterval:0.5 target:self selector:@selector(tick) userInfo:nil repeats:YES];
    [[NSRunLoop mainRunLoop] addTimer:_timer forMode:NSRunLoopCommonModes];
    MPDiag(@"sleep timer: %d min", minutes);
    [self tick];
}

- (void)cancel
{
    if (!_timer) return;
    [_timer invalidate];
    _timer = nil;
    _fading = NO;
    [[MPPlayback shared] stopAfterTrack:NO];
    [[MPPlayback shared] fadeOut:0];
}

- (BOOL)playbackStopped
{
    if (!_timer || _deadline) return NO;
    MPDiag(@"sleep timer: end of the track");
    [self cancel];
    return YES;
}

- (long long)trackLeftMs
{
    MPPlayback *p = [MPPlayback shared];
    long long dur = [[[p currentTrack] objectForKey:@"dur"] longLongValue];
    return dur > 0 ? MAX(0, dur - [p positionMs]) : -1;
}

- (void)tick
{
    MPPlayback *p = [MPPlayback shared];
    long long left;
    if (_deadline) {
        double s = _deadline - CFAbsoluteTimeGetCurrent();
        if (s <= 0) {
            // a timer that ran out long ago (app suspended while paused) does not stop what is started now
            if (p.playing && s > -10) { [p pause]; MPDiag(@"sleep timer: playback stopped"); }
            [self cancel];
            return;
        }
        left = (long long)(s * 1000);
    } else {
        [p stopAfterTrack:YES];
        left = [self trackLeftMs];
        if (_fading && left > FADE_MS + 2000) {             // sought back or another track: full volume again
            _fading = NO;
            [p fadeOut:0];
        }
    }
    if (!_fading && p.playing && left >= 0 && left <= FADE_MS) {
        _fading = YES;
        [p fadeOut:(int)MAX(left, 500)];
    }
}

- (NSString *)status
{
    if (!_timer) return nil;
    if (!_deadline) return L(@"sleep.statusTrack");
    long long ms = (long long)((_deadline - CFAbsoluteTimeGetCurrent()) * 1000);
    return [NSString stringWithFormat:L(@"sleep.status"), MPDuration(ms + 999)];
}

- (void)chooseFrom:(UIView *)view
{
    if (!view) return;
    UIActionSheet *s = [[UIActionSheet alloc] initWithTitle:[self status] ?: L(@"sleep.title") delegate:self cancelButtonTitle:nil
                                     destructiveButtonTitle:nil otherButtonTitles:nil];
    for (int i = 0; i < 4; i++) [s addButtonWithTitle:[NSString stringWithFormat:L(@"sleep.minutes"), (long)MPSleepMinutes[i]]];
    [s addButtonWithTitle:L(@"sleep.endOfTrack")];
    if (_timer) s.destructiveButtonIndex = [s addButtonWithTitle:L(@"sleep.off")];
    s.cancelButtonIndex = [s addButtonWithTitle:L(@"cancel")];
    s.actionSheetStyle = UIActionSheetStyleBlackTranslucent;
    [s showInView:view];
}

- (void)actionSheet:(UIActionSheet *)s clickedButtonAtIndex:(NSInteger)i
{
    if (i < 0 || i == s.cancelButtonIndex) return;
    if (i < 4) [self start:MPSleepMinutes[i]];
    else if (i == 4) [self start:0];
    else [self cancel];
}
@end
