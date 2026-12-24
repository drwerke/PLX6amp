// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
// The artwork of "Now playing": dragged sideways it changes track, following the finger.
#import <UIKit/UIKit.h>

@interface MPSwipeCover : UIView
@property (nonatomic, readonly) UIImageView *cover;       // centred square, as tall as this view
// the track that previous (-1) or next (1) would show, nil if there is no other one to show
@property (nonatomic, copy) NSDictionary *(^neighbour)(int dir);
@property (nonatomic, copy) void (^go)(int dir);          // same as the previous and next buttons
@property (nonatomic, copy) void (^tap)(void);
@property (nonatomic, copy) NSString *thumb;              // of the track shown now
@end
