// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
#import "MPTheme.h"
#pragma clang diagnostic ignored "-Wdeprecated-declarations"   // the UITextAttribute* keys are the only way on iOS 6

#define GRAY(v) [UIColor colorWithWhite:(v) / 255.0 alpha:1]
UIColor *MPBackColor(void) { return GRAY(27); }
UIColor *MPRowColor(void) { return GRAY(33); }
UIColor *MPLineColor(void) { return GRAY(17); }
UIColor *MPTextColor(void) { return GRAY(242); }
UIColor *MPSubColor(void) { return GRAY(143); }
UIColor *MPAccentColor(void) { return [UIColor colorWithRed:1.0 green:0.67 blue:0.10 alpha:1]; }

static void MPTri(CGContextRef c, CGFloat x1, CGFloat y1, CGFloat x2, CGFloat y2, CGFloat x3, CGFloat y3)
{
    CGContextMoveToPoint(c, x1, y1);
    CGContextAddLineToPoint(c, x2, y2);
    CGContextAddLineToPoint(c, x3, y3);
    CGContextClosePath(c);
    CGContextFillPath(c);
}

static void MPLineTo(CGContextRef c, const CGFloat *p, int n)
{
    CGContextMoveToPoint(c, p[0], p[1]);
    for (int i = 1; i < n; i++) CGContextAddLineToPoint(c, p[2 * i], p[2 * i + 1]);
    CGContextStrokePath(c);
}

// coordinates in a square of side 100
static void MPDrawIcon(CGContextRef c, NSString *n)
{
    CGContextSetLineWidth(c, 9);
    CGContextSetLineCap(c, kCGLineCapRound);
    CGContextSetLineJoin(c, kCGLineJoinRound);
    if ([n isEqualToString:@"menu"]) {
        for (int i = 0; i < 3; i++) CGContextFillRect(c, CGRectMake(10, 20 + 26 * i, 80, 11));
    } else if ([n isEqualToString:@"play"]) {
        MPTri(c, 24, 12, 24, 88, 88, 50);
    } else if ([n isEqualToString:@"pause"]) {
        CGContextFillRect(c, CGRectMake(22, 14, 20, 72));
        CGContextFillRect(c, CGRectMake(58, 14, 20, 72));
    } else if ([n isEqualToString:@"next"] || [n isEqualToString:@"prev"]) {
        if ([n isEqualToString:@"prev"]) { CGContextTranslateCTM(c, 100, 0); CGContextScaleCTM(c, -1, 1); }
        MPTri(c, 8, 22, 8, 78, 46, 50);
        MPTri(c, 46, 22, 46, 78, 84, 50);
        CGContextFillRect(c, CGRectMake(83, 22, 10, 56));
    } else if ([n isEqualToString:@"shuffle"]) {
        const CGFloat a[] = { 8, 28, 28, 28, 62, 72, 82, 72 }, b[] = { 8, 72, 28, 72, 62, 28, 82, 28 };
        MPLineTo(c, a, 4); MPLineTo(c, b, 4);
        MPTri(c, 76, 14, 76, 42, 97, 28);
        MPTri(c, 76, 58, 76, 86, 97, 72);
    } else if ([n isEqualToString:@"repeat"] || [n isEqualToString:@"repeat1"]) {
        const CGFloat a[] = { 12, 52, 12, 30, 74, 30 }, b[] = { 88, 48, 88, 70, 26, 70 };
        MPLineTo(c, a, 3); MPLineTo(c, b, 3);
        MPTri(c, 70, 14, 70, 46, 94, 30);
        MPTri(c, 30, 54, 30, 86, 6, 70);
        if ([n hasSuffix:@"1"]) { const CGFloat one[] = { 44, 45, 52, 40, 52, 61 }; CGContextSetLineWidth(c, 7); MPLineTo(c, one, 3); }
    } else if ([n isEqualToString:@"home"]) {
        MPTri(c, 4, 50, 50, 10, 96, 50);
        CGContextFillRect(c, CGRectMake(20, 46, 22, 42));
        CGContextFillRect(c, CGRectMake(58, 46, 22, 42));
        CGContextFillRect(c, CGRectMake(40, 46, 20, 16));
    } else if ([n isEqualToString:@"songs"]) {          // two beamed notes
        CGContextFillEllipseInRect(c, CGRectMake(10, 66, 30, 24));
        CGContextFillEllipseInRect(c, CGRectMake(60, 56, 30, 24));
        CGContextFillRect(c, CGRectMake(32, 22, 8, 56));
        CGContextFillRect(c, CGRectMake(82, 12, 8, 56));
        CGContextMoveToPoint(c, 32, 22); CGContextAddLineToPoint(c, 90, 12);
        CGContextAddLineToPoint(c, 90, 28); CGContextAddLineToPoint(c, 32, 38);
        CGContextFillPath(c);
    } else if ([n isEqualToString:@"search"]) {
        CGContextSetLineWidth(c, 11);
        CGContextStrokeEllipseInRect(c, CGRectMake(14, 14, 52, 52));
        const CGFloat a[] = { 60, 60, 86, 86 }; MPLineTo(c, a, 2);
    } else if ([n isEqualToString:@"artist"]) {
        CGContextFillEllipseInRect(c, CGRectMake(32, 8, 36, 42));
        CGContextMoveToPoint(c, 12, 92);
        CGContextAddCurveToPoint(c, 14, 45, 86, 45, 88, 92);
        CGContextFillPath(c);
    } else if ([n isEqualToString:@"album"] || [n isEqualToString:@"disc"]) {
        CGContextSetLineWidth(c, 8);
        CGContextStrokeEllipseInRect(c, CGRectMake(9, 9, 82, 82));
        CGContextStrokeEllipseInRect(c, CGRectMake(39, 39, 22, 22));
    } else if ([n isEqualToString:@"playlist"]) {
        for (int i = 0; i < 3; i++) CGContextFillRect(c, CGRectMake(8, 16 + 22 * i, i < 2 ? 62 : 40, 10));
        CGContextFillEllipseInRect(c, CGRectMake(54, 68, 24, 20));
        CGContextFillRect(c, CGRectMake(72, 36, 8, 44));
        CGContextFillRect(c, CGRectMake(72, 36, 22, 10));
    } else if ([n isEqualToString:@"tag"]) {
        CGContextSetLineWidth(c, 8);
        CGContextMoveToPoint(c, 10, 14);
        CGContextAddLineToPoint(c, 50, 14);
        CGContextAddLineToPoint(c, 90, 54);
        CGContextAddLineToPoint(c, 52, 92);
        CGContextAddLineToPoint(c, 10, 50);
        CGContextClosePath(c);
        CGContextStrokePath(c);
        CGContextFillEllipseInRect(c, CGRectMake(23, 27, 16, 16));
    } else if ([n isEqualToString:@"calendar"]) {
        CGContextSetLineWidth(c, 8);
        CGContextStrokeRect(c, CGRectMake(12, 18, 76, 70));
        CGContextFillRect(c, CGRectMake(12, 18, 76, 18));
        CGContextFillRect(c, CGRectMake(27, 6, 10, 20));
        CGContextFillRect(c, CGRectMake(63, 6, 10, 20));
        for (int i = 0; i < 6; i++) CGContextFillRect(c, CGRectMake(26 + 18 * (i % 3), 49 + 18 * (i / 3), 12, 10));
    } else if ([n isEqualToString:@"clock"]) {
        CGContextSetLineWidth(c, 9);
        CGContextStrokeEllipseInRect(c, CGRectMake(10, 10, 80, 80));
        const CGFloat a[] = { 50, 28, 50, 52, 68, 60 }; MPLineTo(c, a, 3);
    } else if ([n isEqualToString:@"queue"]) {
        for (int i = 0; i < 3; i++) {
            CGContextFillRect(c, CGRectMake(30, 19 + 26 * i, 62, 10));
            CGContextFillEllipseInRect(c, CGRectMake(8, 18 + 26 * i, 12, 12));
        }
    } else if ([n isEqualToString:@"gear"]) {
        CGContextSetLineWidth(c, 16);
        CGContextStrokeEllipseInRect(c, CGRectMake(28, 28, 44, 44));
        CGContextSetLineWidth(c, 14);
        for (int i = 0; i < 8; i++) {
            CGFloat a = i * (CGFloat)M_PI / 4;
            const CGFloat t[] = { 50 + 30 * cos(a), 50 + 30 * sin(a), 50 + 41 * cos(a), 50 + 41 * sin(a) };
            MPLineTo(c, t, 2);
        }
    } else if ([n isEqualToString:@"lyrics"]) {
        static const CGFloat w[] = { 64, 82, 52, 72 };
        for (int i = 0; i < 4; i++) CGContextFillRect(c, CGRectMake(50 - w[i] / 2, 14 + 21 * i, w[i], 10));
    } else if ([n isEqualToString:@"more"]) {
        for (int i = 0; i < 3; i++) CGContextFillEllipseInRect(c, CGRectMake(10 + 32 * i, 42, 16, 16));
    } else if ([n isEqualToString:@"download"]) {
        CGContextSetLineWidth(c, 11);
        const CGFloat a[] = { 26, 40, 50, 64, 74, 40 }, b[] = { 50, 10, 50, 62 }, t[] = { 14, 68, 14, 88, 86, 88, 86, 68 };
        MPLineTo(c, a, 3); MPLineTo(c, b, 2); MPLineTo(c, t, 4);
    } else if ([n isEqualToString:@"output"]) {         // audio output: a loudspeaker with two waves
        CGContextFillRect(c, CGRectMake(6, 35, 18, 30));
        MPTri(c, 10, 50, 48, 12, 48, 88);
        CGContextSetLineWidth(c, 8);
        for (int i = 0; i < 2; i++) {
            CGContextAddArc(c, 46, 50, 22 + 20 * i, (CGFloat)-M_PI / 4, (CGFloat)M_PI / 4, 0);
            CGContextStrokePath(c);
        }
    } else if ([n isEqualToString:@"expand"]) {         // full screen: two corners pulled apart
        CGContextSetLineWidth(c, 9);
        const CGFloat a[] = { 58, 16, 84, 16, 84, 42 }, b[] = { 16, 58, 16, 84, 42, 84 };
        const CGFloat d[] = { 82, 18, 58, 42 }, e[] = { 18, 82, 42, 58 };
        MPLineTo(c, a, 3); MPLineTo(c, b, 3); MPLineTo(c, d, 2); MPLineTo(c, e, 2);
    } else if ([n isEqualToString:@"down"]) {
        CGContextSetLineWidth(c, 12);
        const CGFloat a[] = { 18, 36, 50, 68, 82, 36 }; MPLineTo(c, a, 3);
    }
}

UIImage *MPIcon(NSString *name, CGFloat size, UIColor *color)
{
    static NSCache *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cache = [NSCache new]; });
    NSString *key = [NSString stringWithFormat:@"%@|%g|%u", name, size, (unsigned)[color hash]];
    UIImage *img = [cache objectForKey:key];
    if (img) return img;
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(size, size), NO, 0);
    CGContextRef c = UIGraphicsGetCurrentContext();
    CGContextScaleCTM(c, size / 100, size / 100);
    CGContextSetFillColorWithColor(c, color.CGColor);
    CGContextSetStrokeColorWithColor(c, color.CGColor);
    MPDrawIcon(c, name);
    img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    [cache setObject:img forKey:key];
    return img;
}

// stretchable image with a vertical gradient, light line on top and dark line at the bottom
static UIImage *MPGradient(CGFloat w, CGFloat h, int top, int bottom, CGFloat radius)
{
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(w, h), NO, 0);
    CGContextRef c = UIGraphicsGetCurrentContext();
    CGRect r = CGRectMake(0, 0, w, h);
    if (radius > 0) [[UIBezierPath bezierPathWithRoundedRect:CGRectInset(r, 0.5, 0.5) cornerRadius:radius] addClip];
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGFloat comps[] = { top / 255.0, top / 255.0, (top + 3) / 255.0, 1, bottom / 255.0, bottom / 255.0, (bottom + 2) / 255.0, 1 };
    CGGradientRef g = CGGradientCreateWithColorComponents(cs, comps, NULL, 2);
    CGContextDrawLinearGradient(c, g, CGPointZero, CGPointMake(0, h), 0);
    CGGradientRelease(g);
    CGColorSpaceRelease(cs);
    CGContextSetRGBFillColor(c, 1, 1, 1, 0.10);
    CGContextFillRect(c, CGRectMake(0, radius > 0 ? 1 : 0, w, 1));
    CGContextSetRGBFillColor(c, 0, 0, 0, 0.85);
    CGContextFillRect(c, CGRectMake(0, h - 1, w, 1));
    if (radius > 0) {
        CGContextSetRGBStrokeColor(c, 0, 0, 0, 0.7);
        [[UIBezierPath bezierPathWithRoundedRect:CGRectInset(r, 0.5, 0.5) cornerRadius:radius] stroke];
    }
    UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return img;
}

static UIImage *MPBack(int top, int bottom)
{
    CGFloat w = 30, h = 30;
    UIGraphicsBeginImageContextWithOptions(CGSizeMake(w, h), NO, 0);
    UIBezierPath *p = [UIBezierPath bezierPath];
    [p moveToPoint:CGPointMake(0.5, h / 2)];
    [p addLineToPoint:CGPointMake(11, 1)];
    [p addLineToPoint:CGPointMake(w - 1, 1)];
    [p addLineToPoint:CGPointMake(w - 1, h - 1)];
    [p addLineToPoint:CGPointMake(11, h - 1)];
    [p closePath];
    [[UIColor colorWithWhite:(top + bottom) / 510.0 alpha:1] setFill];
    [p fill];
    [[UIColor blackColor] setStroke];
    [p stroke];
    UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return [img resizableImageWithCapInsets:UIEdgeInsetsMake(0, 14, 0, 6)];
}

void MPThemeApply(void)
{
    NSDictionary *title = [NSDictionary dictionaryWithObjectsAndKeys:MPTextColor(), UITextAttributeTextColor,
        [UIColor blackColor], UITextAttributeTextShadowColor, [NSValue valueWithUIOffset:UIOffsetMake(0, -1)],
        UITextAttributeTextShadowOffset, nil];
    UIEdgeInsets caps = UIEdgeInsetsMake(0, 6, 0, 6);
    [[UINavigationBar appearance] setBackgroundImage:MPGradient(4, 44, 62, 34, 0) forBarMetrics:UIBarMetricsDefault];
    [[UINavigationBar appearance] setTitleTextAttributes:title];
    [[UIBarButtonItem appearance] setBackgroundImage:[MPGradient(14, 30, 78, 46, 4) resizableImageWithCapInsets:caps]
                                            forState:UIControlStateNormal barMetrics:UIBarMetricsDefault];
    [[UIBarButtonItem appearance] setBackgroundImage:[MPGradient(14, 30, 42, 30, 4) resizableImageWithCapInsets:caps]
                                            forState:UIControlStateHighlighted barMetrics:UIBarMetricsDefault];
    [[UIBarButtonItem appearance] setBackButtonBackgroundImage:MPBack(78, 46) forState:UIControlStateNormal
                                                    barMetrics:UIBarMetricsDefault];
    [[UIBarButtonItem appearance] setTitleTextAttributes:title forState:UIControlStateNormal];
    [[UISearchBar appearance] setBackgroundImage:MPGradient(4, 44, 48, 34, 0)];
    [[UISwitch appearance] setOnTintColor:MPAccentColor()];
}

UIBarButtonItem *MPIconItem(NSString *icon, id target, SEL action)
{
    UIBarButtonItem *b = [[UIBarButtonItem alloc] initWithImage:MPIcon(icon, 18, MPTextColor())
                                                          style:UIBarButtonItemStyleBordered target:target action:action];
    b.accessibilityLabel = NSLocalizedString([@"ax." stringByAppendingString:icon], nil);
    return b;
}

UIButton *MPBigButton(NSString *title, BOOL accent)
{
    UIButton *b = [UIButton buttonWithType:UIButtonTypeCustom];
    // caps on all four sides and stretching: the button is not always 40 points high, and tiling would repeat the rounded top
    UIEdgeInsets caps = UIEdgeInsetsMake(8, 8, 8, 8);
    UIImage *normal;
    if (accent) {
        UIGraphicsBeginImageContextWithOptions(CGSizeMake(18, 40), NO, 0);
        [MPAccentColor() setFill];
        [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(0, 0, 18, 40) cornerRadius:5] fill];
        normal = UIGraphicsGetImageFromCurrentImageContext();
        UIGraphicsEndImageContext();
    } else normal = MPGradient(18, 40, 72, 46, 5);
    [b setBackgroundImage:[normal resizableImageWithCapInsets:caps resizingMode:UIImageResizingModeStretch] forState:UIControlStateNormal];
    [b setBackgroundImage:[MPGradient(18, 40, 40, 30, 5) resizableImageWithCapInsets:caps resizingMode:UIImageResizingModeStretch] forState:UIControlStateHighlighted];
    [b setTitle:title forState:UIControlStateNormal];
    b.titleLabel.adjustsFontSizeToFitWidth = YES;          // long translations on 320 points
    b.titleEdgeInsets = UIEdgeInsetsMake(0, 6, 0, 6);
    [b setTitleColor:accent ? [UIColor blackColor] : MPTextColor() forState:UIControlStateNormal];
    [b setTitleColor:MPTextColor() forState:UIControlStateHighlighted];
    b.titleLabel.font = [UIFont boldSystemFontOfSize:15];
    return b;
}

UILabel *MPLabel(CGRect frame, CGFloat size, BOOL bold, UIColor *color)
{
    UILabel *l = [[UILabel alloc] initWithFrame:frame];
    l.backgroundColor = [UIColor clearColor];
    l.font = bold ? [UIFont boldSystemFontOfSize:size] : [UIFont systemFontOfSize:size];
    l.textColor = color;
    return l;
}

void MPStyleTable(UITableView *tv)
{
    tv.backgroundView = nil;
    tv.backgroundColor = MPBackColor();
    tv.separatorColor = MPLineColor();
    tv.indicatorStyle = UIScrollViewIndicatorStyleWhite;
}
