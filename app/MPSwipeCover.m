// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
#import "MPSwipeCover.h"
#import "MPImages.h"
#import "MPTheme.h"

#define GAP 12

@interface MPSwipeCover () <UIGestureRecognizerDelegate>
@end

@implementation MPSwipeCover {
    UIImageView *_left, *_right;
    UIPanGestureRecognizer *_pan;
    NSDictionary *_prevTrack, *_nextTrack;
    BOOL _moving;
}

- (UIImageView *)square
{
    UIImageView *v = [UIImageView new];
    v.backgroundColor = MPRowColor();
    v.contentMode = UIViewContentModeCenter;
    [self addSubview:v];
    return v;
}

- (id)initWithFrame:(CGRect)frame
{
    if ((self = [super initWithFrame:frame])) {
        self.clipsToBounds = YES;
        _cover = [self square];
        _pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(pan:)];
        _pan.delegate = self;
        _pan.maximumNumberOfTouches = 1;
        [self addGestureRecognizer:_pan];
        [self addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(tapped)]];
        self.isAccessibilityElement = YES;
        self.accessibilityTraits = UIAccessibilityTraitImage;
    }
    return self;
}

- (CGRect)centre
{
    CGFloat side = self.bounds.size.height;
    return CGRectMake(floor((self.bounds.size.width - side) / 2), 0, side, side);
}

- (void)move:(CGFloat)dx
{
    CGRect c = [self centre];
    CGFloat step = c.size.width + GAP;
    _cover.frame = CGRectOffset(c, dx, 0);
    _left.frame = CGRectOffset(c, dx - step, 0);
    _right.frame = CGRectOffset(c, dx + step, 0);
}

- (void)layoutSubviews
{
    [super layoutSubviews];
    if (!_moving) [self move:0];
}

- (void)settle
{
    [_left removeFromSuperview];
    [_right removeFromSuperview];
    _left = _right = nil;
    _prevTrack = _nextTrack = nil;
    _moving = NO;
    self.userInteractionEnabled = YES;
    [self move:0];
}

// only artwork already in memory: nothing is loaded while the finger moves
- (UIImageView *)side:(NSDictionary *)t
{
    if (!t) return nil;
    UIImageView *v = [self square];
    NSString *thumb = [t objectForKey:@"thumb"];
    UIImage *img = [thumb isEqualToString:_thumb] ? _cover.image
                 : [[MPImages shared] cached:thumb points:self.bounds.size.height];
    v.image = img ?: MPIcon(@"disc", 90, [UIColor colorWithWhite:0.32 alpha:1]);
    return v;
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)g
{
    if (g != _pan) return YES;
    CGPoint v = [_pan velocityInView:self];
    return fabs(v.x) > fabs(v.y);
}

- (void)pan:(UIPanGestureRecognizer *)p
{
    CGFloat dx = [p translationInView:self].x, side = self.bounds.size.height;
    if (p.state == UIGestureRecognizerStateBegan) {
        _moving = YES;
        _prevTrack = _neighbour ? _neighbour(-1) : nil;
        _nextTrack = _neighbour ? _neighbour(1) : nil;
        _left = [self side:_prevTrack];
        _right = [self side:_nextTrack];
    }
    if (!_moving) return;
    BOOL there = dx > 0 ? _prevTrack != nil : _nextTrack != nil;
    CGFloat shown = there ? dx : dx / 3;                   // resistance at the ends of the queue
    if (p.state == UIGestureRecognizerStateBegan || p.state == UIGestureRecognizerStateChanged) {
        [self move:shown];
        return;
    }
    if (p.state != UIGestureRecognizerStateEnded && p.state != UIGestureRecognizerStateCancelled
        && p.state != UIGestureRecognizerStateFailed) return;
    CGFloat v = [p velocityInView:self].x;
    BOOL far = p.state == UIGestureRecognizerStateEnded && dx != 0
            && (fabs(dx) > side / 3 ? v * dx >= 0 : fabs(dx) > 30 && v * dx > 0 && fabs(v) > 500);
    int dir = dx > 0 ? -1 : 1;
    if (there && _neighbour && !_neighbour(dir)) there = NO;      // previous now only rewinds
    CGFloat to = far && there ? (dx > 0 ? side + GAP : -(side + GAP)) : 0;
    self.userInteractionEnabled = NO;
    [UIView animateWithDuration:0.18 delay:0 options:UIViewAnimationOptionCurveEaseOut animations:^{ [self move:to]; }
                     completion:^(BOOL finished) {
        if (to != 0) _cover.image = (dir < 0 ? _left : _right).image;
        [self settle];
        if (far && _go) _go(dir);
    }];
}

- (void)tapped { if (_tap) _tap(); }

// VoiceOver: three-finger swipe
- (BOOL)accessibilityScroll:(UIAccessibilityScrollDirection)direction
{
    if (direction != UIAccessibilityScrollDirectionLeft && direction != UIAccessibilityScrollDirectionRight) return NO;
    if (_go) _go(direction == UIAccessibilityScrollDirectionLeft ? 1 : -1);
    UIAccessibilityPostNotification(UIAccessibilityPageScrolledNotification, nil);
    return YES;
}
@end
