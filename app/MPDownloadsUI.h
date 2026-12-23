// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
// The "Downloads" pages, their settings and the button on album and playlist pages.
#import "MPBrowse.h"

// albums, playlists and songs on the device; with a collection, its tracks. Works without a network.
@interface MPDownloadsController : MPTableController <UIAlertViewDelegate>
- (id)initWithCollection:(NSDictionary *)collection;
@end

@interface MPDownloadSettingsController : UITableViewController <UIAlertViewDelegate>
@end

// downloads (or removes) an album or playlist and shows how far it is
@interface MPDownloadButton : UIButton <UIAlertViewDelegate>
+ (MPDownloadButton *)buttonFor:(NSDictionary *)item;
@end
