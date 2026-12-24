// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
// Queue (mp_queue) + engine (mp_player) + system controls. Every method must be called on the main thread.
#import "MPCore.h"
#include "mp_player.h"

@class MPServer;
// format of a track: its decoder if it can be played as it is at quality kbps (0 = original), otherwise NULL
const mp_codec *MPDirectCodec(NSDictionary *track, int kbps);
// address of a track on the server (also used for downloads; any thread). attempt > 0 asks for conversion.
// loudness sent by the server, merged into what rg already has
void MPServerGains(NSDictionary *t, mp_rg *rg);
// address of the original whose tags can be read alone, nil if none; kind = MP_TAGS_*
NSString *MPOriginalTagsURL(NSDictionary *t, MPServer *srv, int *kind);
// 1 = ready, -1 = refused, -2 = network. aacServer: identifier of the server if a conversion should be AAC, nil = MP3
int MPResolveTrack(NSDictionary *track, MPServer *srv, int kbps, int attempt, long long startMs, NSString *session,
                   NSString *aacServer, mp_track *out, int *cancel);

extern NSString *const MPPlaybackChanged;     // track or state
extern NSString *const MPQueueChanged;
extern NSString *const MPCompressedAACKey;    // setting: AAC instead of MP3 when the server converts (off)
extern NSString *const MPPrepareNextKey;      // setting: fetch in advance the beginning of the next track (on)

// track (plist): k, t, a, al, part, codec, cont, br, dur, thumb
@interface MPPlayback : NSObject
+ (MPPlayback *)shared;
@property (nonatomic, readonly) BOOL playing;
@property (nonatomic, readonly) BOOL slow;                // 5 s after the start and still no sound, with the network there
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
// radio from a track, album, artist or genre (see MPRadio.h, which has the calls for the screens)
- (void)startRadio:(NSDictionary *)item done:(void (^)(NSString *error))done;
- (void)stopRadio;
@property (nonatomic, readonly) BOOL radio;
- (void)playNext:(NSArray *)tracks;
- (void)addToQueue:(NSArray *)tracks;
- (NSArray *)queueItems;                                  // ids in play order
- (NSDictionary *)trackForItem:(int)item;
- (NSDictionary *)currentTrack;
// the other track that next (dir 1) or previous (-1) would start now; nil at the end, or if previous would only rewind
- (NSDictionary *)neighbourTrack:(int)dir;
- (void)jumpTo:(int)item;
- (void)removeItem:(int)item;
- (void)moveFrom:(int)from to:(int)to;
- (void)toggleShuffle;
- (void)cycleRepeat;
- (void)toggle;
- (void)dropPrepared;                        // memory warning, or suspended while paused
- (void)pause;
- (void)resume;
- (void)next;
- (void)previous;
- (void)seekTo:(long long)ms;
- (long long)positionMs;
- (BOOL)buffering;
- (NSString *)formatText;                                 // "Original FLAC", "MP3 320"...
// name the system gives to the active output; nil for the speaker, the receiver and wired headphones
- (NSString *)externalOutputName;
- (NSString *)statsText;
- (void)saveState;
// sleep timer: fade to silence in ms (0 = full volume again); pause before the next track
- (void)fadeOut:(int)ms;
- (void)stopAfterTrack:(BOOL)on;
- (void)clear;                                            // signing out
@end
