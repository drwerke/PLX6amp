// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
// "History": what was listened to, from the server's playback history, and statistics over it. Everything stays between
// this device and the user's server.
#import "MPBrowse.h"

@interface MPHistoryController : MPTableController
@end

// the statistics kept on the device are deleted (sign out, other account)
void MPHistoryForget(void);
