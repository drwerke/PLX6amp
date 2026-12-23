// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
#import "MPRow.h"
#import "MPImages.h"
#import "MPTheme.h"

#define COVER 52

NSString *MPDuration(long long ms)
{
    long long s = ms > 0 ? ms / 1000 : 0;
    if (s >= 3600) return [NSString stringWithFormat:@"%lld:%02lld:%02lld", s / 3600, s / 60 % 60, s % 60];
    return [NSString stringWithFormat:@"%lld:%02lld", s / 60, s % 60];
}

@interface MPRowView : UIView {
@public
    NSString *title, *subtitle, *detail, *number, *icon;
    UIImage *cover;
    BOOL current, lit, hasCover;
}
@end

@implementation MPRowView
- (void)drawRect:(CGRect)rect
{
    CGFloat w = self.bounds.size.width, h = self.bounds.size.height;
    CGContextRef c = UIGraphicsGetCurrentContext();
    CGContextSetFillColorWithColor(c, lit ? [UIColor colorWithWhite:0.22 alpha:1].CGColor : MPRowColor().CGColor);
    CGContextFillRect(c, self.bounds);
    CGFloat x = 10;
    if (hasCover) {
        if (cover) [cover drawInRect:CGRectMake(0, 0, COVER, COVER)];
        else {
            CGContextSetFillColorWithColor(c, [UIColor colorWithWhite:0.17 alpha:1].CGColor);
            CGContextFillRect(c, CGRectMake(0, 0, COVER, COVER));
            [MPIcon(icon ?: @"disc", 26, [UIColor colorWithWhite:0.38 alpha:1]) drawAtPoint:CGPointMake(13, 13)];
        }
        x = COVER + 10;
    } else if (number) {
        [(current ? MPAccentColor() : MPSubColor()) set];
        [number drawInRect:CGRectMake(0, (h - 18) / 2, 32, 18) withFont:[UIFont systemFontOfSize:14]
             lineBreakMode:NSLineBreakByClipping alignment:NSTextAlignmentRight];
        x = 42;
    }
    CGFloat right = w - 6;
    if (detail) {
        UIFont *f = [UIFont systemFontOfSize:12];
        CGSize s = [detail sizeWithFont:f];
        [MPSubColor() set];
        [detail drawAtPoint:CGPointMake(right - s.width, (h - s.height) / 2) withFont:f];
        right -= s.width + 8;
    }
    BOOL two = [subtitle length] > 0;
    [(current ? MPAccentColor() : MPTextColor()) set];
    [title drawInRect:CGRectMake(x, two ? 8 : (h - 20) / 2, right - x, 20) withFont:[UIFont boldSystemFontOfSize:15]
        lineBreakMode:NSLineBreakByTruncatingTail];
    if (two) {
        [MPSubColor() set];
        [subtitle drawInRect:CGRectMake(x, 29, right - x, 17) withFont:[UIFont systemFontOfSize:12]
               lineBreakMode:NSLineBreakByTruncatingTail];
    }
}
@end

@implementation MPRow {
    MPRowView *_view;
    NSString *_thumb;
    NSOperation *_op;
}

+ (MPRow *)rowFor:(UITableView *)tv
{
    return [tv dequeueReusableCellWithIdentifier:@"row"]
        ?: [[MPRow alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"row"];
}

- (id)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)rid
{
    if ((self = [super initWithStyle:style reuseIdentifier:rid])) {
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        _view = [[MPRowView alloc] initWithFrame:self.contentView.bounds];
        _view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        _view.opaque = YES;
        _view.contentMode = UIViewContentModeRedraw;
        [self.contentView addSubview:_view];
        self.backgroundColor = MPRowColor();
        self.isAccessibilityElement = YES;
    }
    return self;
}

- (void)setHighlighted:(BOOL)h animated:(BOOL)a { [super setHighlighted:h animated:a]; _view->lit = h; [_view setNeedsDisplay]; }
- (void)setSelected:(BOOL)s animated:(BOOL)a { [super setSelected:s animated:a]; _view->lit = s; [_view setNeedsDisplay]; }

- (void)setTitle:(NSString *)title subtitle:(NSString *)subtitle detail:(NSString *)detail thumb:(NSString *)thumb
          number:(NSString *)number placeholder:(NSString *)icon current:(BOOL)current
{
    [_op cancel];
    _op = nil;
    _view->title = title; _view->subtitle = subtitle; _view->detail = detail; _view->number = number;
    _view->icon = icon; _view->current = current;
    _view->hasCover = thumb != nil;
    _thumb = thumb;
    _view->cover = [[MPImages shared] cached:thumb points:COVER];
    if (thumb && !_view->cover) {
        __weak MPRow *weak = self;
        _op = [[MPImages shared] load:thumb points:COVER done:^(UIImage *img) {
            MPRow *me = weak;
            if (me && img && [me->_thumb isEqualToString:thumb]) { me->_view->cover = img; [me->_view setNeedsDisplay]; }
        }];
    }
    self.accessibilityLabel = [subtitle length] ? [NSString stringWithFormat:@"%@, %@", title, subtitle] : title;
    [_view setNeedsDisplay];
}
@end
