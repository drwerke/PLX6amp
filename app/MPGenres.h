// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
// Browsing and shuffling the albums of one genre or one decade.
#import "MPBrowse.h"

// the genres, or the decades, that the library has
@interface MPTagsController : MPTableController
- (id)initWithField:(NSString *)field;          // "genre" or "decade"
@end
