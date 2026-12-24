// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
// Account, remembered server and choice of the connection (local, then remote, then relay, tried in
// parallel), redone at every network change.
#import "MPCore.h"

extern NSString *const MPConnectionChanged;      // state or server changed

@interface MPConnection : NSObject
+ (MPConnection *)shared;
@property (nonatomic, readonly) NSString *accountToken;   // nil = not signed in
@property (nonatomic, readonly) NSDictionary *record;     // remembered server: machine, name, token, connections, section
@property (nonatomic, readonly) MPServer *server;         // nil until a connection answers
@property (nonatomic, readonly) BOOL probing;              // search in progress: server may be the old one
// YES while MPConnectionChanged announces a better route found after the choice: what is running on the old one goes on
@property (nonatomic, readonly) BOOL betterRoute;
- (BOOL)searching;          // probing, or about to for the first time since launch
@property (nonatomic, readonly) NSString *status;         // text for the interface
@property (nonatomic, readonly) NSArray *sections;        // music libraries: {key, title}
@property (nonatomic, readonly) NSString *section;        // key of the library in use
- (void)start;                                            // once, at launch
- (void)setAccountToken:(NSString *)token;
- (void)reconnect;                                        // requests close together are merged
- (void)useResource:(NSDictionary *)resource;             // an entry of /api/v2/resources
- (void)useManualAddress:(NSString *)ip port:(int)port;   // local network only, unencrypted
- (void)useSection:(NSString *)key;
- (void)logout;
@end
