// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
// Artwork: /photo/:/transcode sized for the screen, disk (bounded) and RAM caches, decoding off the main
// thread. Methods must be called on the main thread.
#import <UIKit/UIKit.h>

@interface MPImages : NSObject
+ (MPImages *)shared;
- (UIImage *)cached:(NSString *)thumb points:(CGFloat)points;
// done runs on the main thread (nil if it failed). The result can be cancelled (cell reuse).
- (NSOperation *)load:(NSString *)thumb points:(CGFloat)points done:(void (^)(UIImage *image))done;
- (void)purgeMemory;
- (NSUInteger)memoryBytes;                 // of the decoded covers in the RAM cache
- (void)purgeDisk:(void (^)(void))done;
- (void)diskBytes:(void (^)(unsigned long long bytes))done;
@property (nonatomic) NSUInteger limitMB;
@end
