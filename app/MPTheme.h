// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
// Dark look: colours, bars and icons, all drawn in code (no third-party images).
#import <UIKit/UIKit.h>

UIColor *MPBackColor(void);      // charcoal
UIColor *MPRowColor(void);
UIColor *MPLineColor(void);
UIColor *MPTextColor(void);
UIColor *MPSubColor(void);
UIColor *MPAccentColor(void);    // amber

// names: menu play pause next prev shuffle repeat repeat1 home search songs artist album playlist disc gear more queue down download lyrics output expand
UIImage *MPIcon(NSString *name, CGFloat size, UIColor *color);
void MPThemeApply(void);
UIBarButtonItem *MPIconItem(NSString *icon, id target, SEL action);
UIButton *MPBigButton(NSString *title, BOOL accent);
UILabel *MPLabel(CGRect frame, CGFloat size, BOOL bold, UIColor *color);
void MPStyleTable(UITableView *tv);
