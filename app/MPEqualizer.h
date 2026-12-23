// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
// Equaliser and crossfade: the stored settings and the equaliser screen.
#import <UIKit/UIKit.h>
#include "mp_player.h"

extern NSString *const MPEffectsChanged;

void MPEqualizerApply(mp_player *p);        // main thread
NSString *MPEqualizerSummary(void);         // name of the preset, or "off"
int MPCrossfadeSeconds(void);               // 0 = off (the default)
void MPSetCrossfadeSeconds(int s);
NSString *MPCrossfadeName(int seconds);

@interface MPEqualizerController : UIViewController <UIActionSheetDelegate>
@end
