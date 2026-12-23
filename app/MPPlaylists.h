// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
// Editing of audio playlists. Only ordinary playlists are changed: smart ones belong to their rules.
#import "MPBrowse.h"

extern NSString *const MPPlaylistsChanged;     // userInfo: "k" of the playlist, "deleted" or "title"

@interface MPPlaylists : NSObject
// asks which playlist (or a new one) and adds; `item` is a track or an album
+ (void)addItem:(NSDictionary *)item;
+ (void)addTracks:(NSArray *)tracks;
+ (void)rename:(NSDictionary *)playlist;
+ (void)remove:(NSDictionary *)playlist;       // asks for confirmation
@end

// the list of playlists, with "+" and swipe to delete
@interface MPPlaylistsController : MPListController
- (id)init;
@end

// one ordinary playlist: play as an album page does, plus remove and reorder
@interface MPPlaylistController : MPAlbumController
@end
