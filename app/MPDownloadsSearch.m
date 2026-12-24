// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
#import "MPDownloadsSearch.h"
#import "MPDownloads.h"
#import "MPLanguage.h"
#include "mp_find.h"

// a snapshot of the archive: the entries of the index in the order of `items`, section after section
@interface MPDownloadsIndex : NSObject {
@public
    mp_find *find;
    NSMutableArray *items;
    NSUInteger end[MPFoundSections];
    unsigned version;
}
@end

@implementation MPDownloadsIndex
- (void)dealloc { mp_find_free(find); }

- (void)add:(NSDictionary *)d title:(NSString *)title artist:(NSString *)artist album:(NSString *)album
  albumArtist:(NSString *)albumArtist
{
    if (find && mp_find_add(find, [title UTF8String], [artist UTF8String], [album UTF8String], [albumArtist UTF8String]) >= 0)
        [items addObject:d];
}

// off the main thread
- (void)fill
{
    MPDownloads *d = [MPDownloads shared];
    find = mp_find_new();
    items = [NSMutableArray array];
    NSArray *tracks = [d allTracks];
    // one entry per artist name, whatever its capitals and accents
    NSMutableDictionary *artists = [NSMutableDictionary dictionary];
    for (NSDictionary *t in tracks) {
        NSString *name = [t objectForKey:@"a"], *key = [MPDownloads foldedName:name];
        if ([key length] && ![artists objectForKey:key])
            [artists setObject:[NSDictionary dictionaryWithObjectsAndKeys:@"artist", @"type", name, @"t", key, @"fold",
                                @"", @"thumb", nil] forKey:key];
    }
    for (NSString *key in [[artists allKeys] sortedArrayUsingSelector:@selector(compare:)]) {
        NSDictionary *a = [artists objectForKey:key];
        [self add:a title:[a objectForKey:@"t"] artist:nil album:nil albumArtist:nil];
    }
    end[MPFoundArtists] = [items count];
    // a track keeps its own artist only: the album artist is that of the downloaded album, "server/album key"
    NSMutableDictionary *albumArtists = [NSMutableDictionary dictionary];
    for (NSDictionary *c in [d collectionsOfType:@"album"]) {
        [self add:c title:[c objectForKey:@"t"] artist:[c objectForKey:@"a"] album:nil albumArtist:nil];
        if ([c objectForKey:@"a"])
            [albumArtists setObject:[c objectForKey:@"a"]
                             forKey:[NSString stringWithFormat:@"%@/%@", [c objectForKey:@"sid"], [c objectForKey:@"k"]]];
    }
    end[MPFoundAlbums] = [items count];
    for (NSDictionary *c in [d collectionsOfType:@"playlist"]) [self add:c title:[c objectForKey:@"t"] artist:nil album:nil albumArtist:nil];
    end[MPFoundPlaylists] = [items count];
    for (NSDictionary *t in tracks)
        [self add:t title:[t objectForKey:@"t"] artist:[t objectForKey:@"a"] album:[t objectForKey:@"al"]
         albumArtist:[albumArtists objectForKey:[NSString stringWithFormat:@"%@/%@", [t objectForKey:@"sid"], [t objectForKey:@"pk"]]]];
    end[MPFoundTracks] = [items count];
}
@end

@implementation MPDownloadsSearch {
    MPDownloadsIndex *_index;
    NSString *_text;
    NSArray *_found[MPFoundSections];
    BOOL _building;
}

- (id)init
{
    if ((self = [super init])) for (int s = 0; s < MPFoundSections; s++) _found[s] = [NSArray array];
    return self;
}

- (BOOL)ready { return _index != nil; }
- (NSArray *)itemsInSection:(NSInteger)s { return s >= 0 && s < MPFoundSections ? _found[s] : [NSArray array]; }

- (NSUInteger)count
{
    NSUInteger n = 0;
    for (int s = 0; s < MPFoundSections; s++) n += [_found[s] count];
    return n;
}

- (NSString *)titleForSection:(NSInteger)s
{
    if (![[self itemsInSection:s] count]) return nil;
    return L(s == MPFoundArtists ? @"menu.artists" : s == MPFoundAlbums ? @"menu.albums" :
             s == MPFoundPlaylists ? @"menu.playlists" : @"tracks");
}

- (void)search:(NSString *)text
{
    _text = [text copy];
    [self filter];
    [self refresh];
}

- (void)refresh
{
    MPDownloads *d = [MPDownloads shared];          // created here, on the main thread
    unsigned version = [d version];
    if (_building || (_index && _index->version == version)) return;
    _building = YES;
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ queue = dispatch_queue_create("downloads.search", NULL); });
    dispatch_async(queue, ^{
        @autoreleasepool {
            MPDownloadsIndex *index = [MPDownloadsIndex new];
            index->version = version;
            [index fill];
            dispatch_async(dispatch_get_main_queue(), ^{
                _building = NO;
                _index = index;
                [self filter];
                [self refresh];                     // it may have changed meanwhile
            });
        }
    });
}

- (void)filter
{
    mp_find_query q;
    mp_find_prepare(&q, [_text UTF8String]);
    NSUInteger i = 0;
    for (int s = 0; s < MPFoundSections; s++) {
        NSMutableArray *a = [NSMutableArray array];
        for (; _index && i < _index->end[s]; i++)
            if (mp_find_matches(_index->find, (int)i, &q)) [a addObject:[_index->items objectAtIndex:i]];
        _found[s] = a;
    }
    if (_changed) _changed();
}

- (void)drop:(NSDictionary *)item
{
    for (int s = 0; s < MPFoundSections; s++) {
        NSMutableArray *a = [_found[s] mutableCopy];
        [a removeObjectIdenticalTo:item];
        _found[s] = a;
    }
}
@end
