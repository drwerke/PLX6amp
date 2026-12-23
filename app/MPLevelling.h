// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
// Volume levelling: the stored settings and their screen.
#import <UIKit/UIKit.h>
#include "mp_gain.h"

extern NSString *const MPLevellingChanged;

mp_gain_cfg MPLevellingConfig(void);
void MPLevellingFound(void);          // a track with loudness data has been met (saved)
NSString *MPLevellingSummary(void);       // name of the current mode

@interface MPLevellingController : UITableViewController
@end
