// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
// Search, paginated lists, album and playlist pages (the Home is in MPHome.m).
#import <UIKit/UIKit.h>

extern NSString *const MPShowNowPlayingNotification;

// items: {type: artist|album|track|playlist, k, t, ...}; tracks also carry the MPPlayback fields
NSDictionary *MPItemFromMetadata(id metadata);

// one page of a server list; the block runs on the main thread (items nil = error)
void MPFetchPage(NSString *path, NSUInteger start, NSUInteger size,
                 void (^done)(NSArray *items, NSArray *raw, long total, NSString *error));
// shuffle over all the tracks of `path` ("{s}" = library in use), then shows "Now Playing"
void MPStartRandom(NSString *path, BOOL endless, UIButton *button);
extern NSString *const MPAllTracksPath;

@interface MPTableController : UITableViewController <UIActionSheetDelegate>
- (NSArray *)itemsInSection:(NSInteger)section;
- (void)connectionReady;               // called when a server is (again) available
- (void)open:(NSDictionary *)item in:(NSArray *)items;
- (void)showActions:(NSDictionary *)item;
@end

@interface MPListController : MPTableController
// path relative to the server, without pagination
- (id)initWithPath:(NSString *)path title:(NSString *)title;
@property (nonatomic) BOOL loadAll;    // loads all the pages one after another (albums and playlists)
@property (nonatomic) BOOL numbered;   // tracks show their number instead of the artwork
- (void)resetPath:(NSString *)path;   // same list in another order
@end

// all the tracks of the library
@interface MPSongsController : MPListController
@end

@interface MPHomeController : MPTableController
@end

@interface MPSearchController : MPTableController <UISearchBarDelegate>
@end
