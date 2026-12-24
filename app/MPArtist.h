// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
// The page of an artist: header, most played tracks, albums (newest first), biography and similar artists.
#import "MPBrowse.h"

@interface MPArtistController : MPTableController
- (id)initWithItem:(NSDictionary *)item;       // {type: artist, k, t, thumb}
@end
