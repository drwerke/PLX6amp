// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
// Offline downloads: the app side of mp_dl (metadata, artwork, network policy, background, deferred scrobbles).
// Methods must be called on the main thread unless noted.
#import "MPCore.h"
#include "mp_player.h"
#include "mp_dl.h"

extern NSString *const MPDownloadsChanged;      // at most about once a second

@interface MPDownloads : NSObject
+ (MPDownloads *)shared;
// identifier of the remembered server, nil before one is chosen
+ (NSString *)serverId;

@property (nonatomic) BOOL paused;
@property (nonatomic) int qualityKbps;          // 0 = original
@property (nonatomic) BOOL aac;                 // new conversions in AAC instead of MP3 (own setting, not streaming's)
@property (nonatomic) BOOL cellular;            // also download on mobile data
@property (nonatomic) NSUInteger limitMB;

// items are the dictionaries of MPBrowse (track, album, playlist); tracks listed here also carry "sid"
- (void)download:(NSDictionary *)item;
- (void)remove:(NSDictionary *)item;
- (BOOL)contains:(NSDictionary *)item;
- (NSString *)markFor:(NSDictionary *)item;     // short state for a row or a button, nil = not downloaded
- (void)retry;
- (void)removeAll;

// the archive as shown in "Downloads"
- (NSArray *)collectionsOfType:(NSString *)type;
- (NSDictionary *)albumOf:(NSDictionary *)track;   // the downloaded album of a track, if any
- (NSArray *)singles;
- (NSArray *)allTracks;                            // every track, complete or not, once each (any thread)
- (NSArray *)tracksOf:(NSDictionary *)collection;  // or of an artist found by the search: {type: artist, fold}
+ (NSString *)foldedName:(NSString *)name;         // as compared by the search
- (NSArray *)playable:(NSArray *)tracks;        // only the complete ones, from the state: the disk is not read
- (BOOL)hasDownloads;
- (unsigned)version;
- (long long)usedBytes;
- (NSString *)statusText;
- (BOOL)hasFailures;
- (BOOL)networkReachable;
- (BOOL)onCellular;

// the rating kept with a downloaded track: nil = not downloaded
- (NSNumber *)storedRating:(NSString *)key server:(NSString *)sid;
// written in the background to the record of the track, if there is one and the value differs
- (void)storeRating:(float)rating track:(NSString *)key server:(NSString *)sid;

// playback (any thread)
- (BOOL)hasTrack:(NSDictionary *)track;
- (int)convertedKbps:(NSDictionary *)track;     // quality of a downloaded conversion, 0 = original
- (BOOL)resolveLocal:(NSDictionary *)track start:(long long)ms into:(mp_track *)out canFallBack:(BOOL)fallback;
- (void)hold:(BOOL)hold;                        // playback needs the network

// artwork saved with the downloads: thumbs of the form "dl:HASH"
+ (NSString *)coverPath:(NSString *)thumb;
- (void)scrobble:(NSString *)key server:(NSString *)sid;       // kept until that server can be told
@end
