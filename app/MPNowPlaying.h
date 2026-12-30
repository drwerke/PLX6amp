// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
#import <UIKit/UIKit.h>

@interface MPNowPlayingController : UIViewController
// the fixed column of the iPad in landscape: no navigation bar, the queue under the controls. Set before the view loads.
@property (nonatomic) BOOL panel;
@property (nonatomic) BOOL lyricsOn;                  // lyrics in place of the artwork
@property (nonatomic, readonly) BOOL busy;            // its menu is open
@end
