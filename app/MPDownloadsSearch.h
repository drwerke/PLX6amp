// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
// Search in the downloads, without a network. The index is built off the main thread and rebuilt when the archive changes;
// a query is answered at once from the index (mp_find). Main thread only.
#import <Foundation/Foundation.h>

enum { MPFoundArtists, MPFoundAlbums, MPFoundPlaylists, MPFoundTracks, MPFoundSections };

@interface MPDownloadsSearch : NSObject
@property (nonatomic, copy) dispatch_block_t changed;     // the results were replaced
- (void)search:(NSString *)text;                          // calls `changed`, at once if the index is there
- (void)refresh;                                          // the archive may have changed
- (BOOL)ready;                                            // NO while the first index is being built
- (NSArray *)itemsInSection:(NSInteger)section;           // MPFound...
- (NSUInteger)count;
- (NSString *)titleForSection:(NSInteger)section;         // nil when empty
- (void)drop:(NSDictionary *)item;                        // being removed: not shown any more
@end
