// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
// Queue (mp_queue) + engine (mp_player) + system controls. Every method must be called on the main thread.
#import "MPCore.h"
#include "mp_player.h"

extern NSString *const MPPlaybackChanged;     // track or state
extern NSString *const MPQueueChanged;

// track (plist): k, t, a, al, part, codec, cont, br, dur, thumb
@interface MPPlayback : NSObject
+ (MPPlayback *)shared;
@property (nonatomic, readonly) BOOL playing;
@property (nonatomic, readonly) NSString *lastError;
@property (nonatomic, readonly) int currentItem;          // id in the queue, -1 = empty queue
@property (nonatomic, readonly) BOOL shuffle;
@property (nonatomic, readonly) int repeatMode;
- (void)playTracks:(NSArray *)tracks index:(int)index;
- (void)playShuffled:(NSArray *)tracks;
// shuffle over a server list of tracks of any size; endless = start over once finished
- (void)playRandom:(NSString *)path endless:(BOOL)endless done:(void (^)(NSString *error))done;
// plays `tracks`, then continues with the list `path` from position `next`
- (void)playTracks:(NSArray *)tracks index:(int)index continuing:(NSString *)path at:(long)next total:(long)total;
- (void)playNext:(NSArray *)tracks;
- (void)addToQueue:(NSArray *)tracks;
- (NSArray *)queueItems;                                  // ids in play order
- (NSDictionary *)trackForItem:(int)item;
- (NSDictionary *)currentTrack;
- (void)jumpTo:(int)item;
- (void)removeItem:(int)item;
- (void)moveFrom:(int)from to:(int)to;
- (void)toggleShuffle;
- (void)cycleRepeat;
- (void)toggle;
- (void)pause;
- (void)resume;
- (void)next;
- (void)previous;
- (void)seekTo:(long long)ms;
- (long long)positionMs;
- (BOOL)buffering;
- (NSString *)formatText;                                 // "Original FLAC", "MP3 320"...
- (NSString *)statsText;
- (void)saveState;
- (void)clear;                                            // signing out
@end
