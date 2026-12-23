// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
// Sleep timer: after some minutes or at the end of the track, with a fade. Main thread only.
#import <UIKit/UIKit.h>

@interface MPSleep : NSObject <UIActionSheetDelegate>
+ (MPSleep *)shared;
- (void)chooseFrom:(UIView *)view;
- (NSString *)status;           // localized text with the time left, nil = no timer
- (void)cancel;                 // also restores the volume
- (BOOL)playbackStopped;        // the engine reached the end of the track or of the queue; YES = it was asked to stop there
@end
