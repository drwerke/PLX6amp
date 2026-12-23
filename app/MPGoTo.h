// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
// "Go to album" and "Go to artist" from a track.
#import <Foundation/Foundation.h>

extern NSString *const MPGoToNotification;       // object: the album or artist item to open

void MPGoTo(NSDictionary *track, BOOL artist);
