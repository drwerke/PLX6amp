// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
// Dense opaque row drawn in drawRect: artwork or number, white title, grey subtitle, duration.
#import <UIKit/UIKit.h>

@interface MPRow : UITableViewCell
+ (MPRow *)rowFor:(UITableView *)tv;
- (void)setTitle:(NSString *)title subtitle:(NSString *)subtitle detail:(NSString *)detail thumb:(NSString *)thumb
          number:(NSString *)number placeholder:(NSString *)icon current:(BOOL)current;
@end

NSString *MPDuration(long long ms);
