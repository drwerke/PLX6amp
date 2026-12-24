// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
// Radio: endless playback of tracks close to what it was started on, from what every server gives (genres, styles,
// moods, similar artists, years, ratings, play dates). No sonic analysis. Main thread only.
#import <Foundation/Foundation.h>

// item: a track, album or artist as the lists have them, or {type: "genre", k: the server's genre id, t: name}
void MPRadioStart(NSDictionary *item);      // then shows "Now playing"
void MPRadioStop(void);                     // the queue stays
BOOL MPRadioActive(void);
BOOL MPRadioContinues(void);                // the setting: go on with the radio at the end of the queue
void MPSetRadioContinues(BOOL on);

// one radio, used by MPPlayback
@interface MPRadio : NSObject
- (id)initWithSeed:(NSDictionary *)item;
- (id)initWithState:(NSDictionary *)state;          // nil if it cannot be read
- (NSDictionary *)state;                            // plist
// up to `want` tracks to follow `queue`. The requests run off the main thread, `done` on it. downloads = without an
// answer from the server, choose among the downloaded tracks. answered = the server or the downloads had something to say.
- (void)next:(int)want after:(NSArray *)queue downloads:(BOOL)downloads done:(void (^)(NSArray *tracks, BOOL answered))done;
@end
