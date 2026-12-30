// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
// Lyrics of a track: asked to the server (never to other services), kept for offline use, and the view that shows them.
#import "MPCore.h"
#include "mp_lrc.h"

@interface MPLyrics : NSObject
@property (nonatomic, readonly) mp_lrc *lines;
// identifies the lyrics of a track; also the name of its file. nil if the track cannot be identified
+ (NSString *)keyFor:(NSDictionary *)track server:(NSString *)sid;
// main thread; done is called on the main thread, nil = there are none (or they cannot be had now)
+ (void)load:(NSDictionary *)track done:(void (^)(MPLyrics *lyrics))done;
// network thread. 1 = *out is what the server sent, 0 = the server has none, -1 = could not be asked
+ (int)ask:(MPServer *)srv key:(NSString *)ratingKey data:(NSData **)out;
// where the lyrics of downloaded tracks are kept
+ (NSString *)downloadDir;
@end

@interface MPLyricsView : UIView
@property (nonatomic, copy) void (^seek)(long long ms);   // a timed line was tapped
@property (nonatomic, copy) void (^close)(void);          // tap on lyrics without times, or on the message
@property (nonatomic) BOOL large;                         // full screen: read from a distance. Set before showing
- (void)show:(MPLyrics *)lyrics message:(NSString *)message;
- (void)position:(long long)ms;                           // highlights and scrolls only when the line changes
@end
