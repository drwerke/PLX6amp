// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
#import <UIKit/UIKit.h>
#import "MPGoTo.h"
#import "MPBrowse.h"
#import "MPConnection.h"
#import "MPCore.h"
#import "MPDownloads.h"

NSString *const MPGoToNotification = @"MPGoTo";

static void MPGoFail(NSString *why)
{
    [[[UIAlertView alloc] initWithTitle:why ?: L(@"err.generic") message:nil delegate:nil cancelButtonTitle:L(@"ok")
                      otherButtonTitles:nil] show];
}

static void MPFetchOneItem(NSString *key, void (^done)(NSDictionary *item, NSArray *raw, NSString *error))
{
    MPFetchPage([@"/library/metadata/" stringByAppendingString:key], 0, 1,
                ^(NSArray *items, NSArray *raw, long total, NSString *error) {
        done([items count] ? [items objectAtIndex:0] : nil, raw, error);
    });
}

// without the server: the downloaded album if there is one, otherwise say why nothing opens
static void MPGoOffline(NSDictionary *track, BOOL artist, NSString *why)
{
    NSDictionary *album = artist ? nil : [[MPDownloads shared] albumOf:track];
    if (album) [[NSNotificationCenter defaultCenter] postNotificationName:MPGoToNotification object:album];
    else MPGoFail(why);
}

static void MPOpenKey(NSString *key, NSDictionary *track, BOOL artist, NSString *error)
{
    if (!MPSafeKey(key)) { MPGoOffline(track, artist, error); return; }
    MPFetchOneItem(key, ^(NSDictionary *item, NSArray *raw, NSString *e) {
        if (!item) { MPGoOffline(track, artist, e); return; }
        [[NSNotificationCenter defaultCenter] postNotificationName:MPGoToNotification object:item];
    });
}

void MPGoTo(NSDictionary *track, BOOL artist)
{
    NSString *field = artist ? @"gk" : @"pk", *key = [track objectForKey:field];
    NSString *sid = [track objectForKey:@"sid"];
    if ((sid && ![sid isEqualToString:[MPDownloads serverId]]) || ![MPConnection shared].server
        || ![[MPDownloads shared] networkReachable]) {
        MPGoOffline(track, artist, L(@"goto.offline"));
        return;
    }
    if (MPSafeKey(key)) { MPOpenKey(key, track, artist, nil); return; }
    // a track saved in the queue by an earlier version does not carry the keys: ask for it again
    NSString *own = [track objectForKey:@"k"];
    if (!MPSafeKey(own)) return;
    MPFetchOneItem(own, ^(NSDictionary *item, NSArray *raw, NSString *error) {
        MPOpenKey([item objectForKey:field], track, artist, error);
    });
}
