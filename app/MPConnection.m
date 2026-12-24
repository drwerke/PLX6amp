// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
#import "MPConnection.h"
#import "MPHistory.h"
#import <SystemConfiguration/SystemConfiguration.h>
#include <netinet/in.h>

NSString *const MPConnectionChanged = @"MPConnectionChanged";

static NSString *const kResources = @"https://clients.plex.tv/api/v2/resources?includeHttps=1&includeRelay=1";

// connection kinds are stored in the Keychain record with these identifiers; the log uses English
static NSString *MPKindLog(NSString *kind)
{
    NSDictionary *en = [NSDictionary dictionaryWithObjectsAndKeys:@"local", @"locale", @"local, cleartext", @"locale in chiaro",
                        @"remote", @"remota", @"relay", @"relay", @"manual", @"manuale", nil];
    return [en objectForKey:kind] ?: kind;
}

// local, then remote, then relay; cleartext only towards private addresses
static NSArray *MPCandidates(NSDictionary *res)
{
    NSMutableArray *out = [NSMutableArray array];
    for (int rank = 0; rank < 3; rank++)
        for (id c in MPArray(MPGet(res, @"connections"))) {
            BOOL relay = [MPGet(c, @"relay") boolValue], local = [MPGet(c, @"local") boolValue];
            if ((relay ? 2 : local ? 0 : 1) != rank) continue;
            NSString *kind = relay ? @"relay" : local ? @"locale" : @"remota";
            NSString *uri = MPStr(MPGet(c, @"uri"));
            if ([uri length]) [out addObject:[NSArray arrayWithObjects:uri, kind, nil]];
            NSString *address = MPStr(MPGet(c, @"address"));
            if (rank == 0 && mp_ip_is_private([address UTF8String] ?: "")) {
                if ([address rangeOfString:@":"].location != NSNotFound) address = [NSString stringWithFormat:@"[%@]", address];
                [out addObject:[NSArray arrayWithObjects:[NSString stringWithFormat:@"http://%@:%d", address,
                                [MPStr(MPGet(c, @"port")) intValue]], @"locale in chiaro", nil]];
            }
        }
    return out;
}

// the token is sent only after /identity has answered with the expected identifier
static MPServer *MPProbe(NSDictionary *record)
{
    NSString *machine = [record objectForKey:@"machine"];
    for (NSArray *c in [record objectForKey:@"connections"]) {
        NSString *base = [c objectAtIndex:0], *kind = [c objectAtIndex:1];
        int timeout = [kind hasPrefix:@"locale"] ? 3000 : [kind isEqualToString:@"relay"] ? 10000 : 6000;
        id json = MPRequest([NSString stringWithFormat:@"server (%@)", MPKindLog(kind)], @"GET",
                            [base stringByAppendingString:@"/identity"], MPHeaders(nil), timeout, NULL, NULL);
        NSString *got = MPStr(MPGet(MPGet(json, @"MediaContainer"), @"machineIdentifier"));
        if ([got length] && ([got isEqualToString:machine] || [kind isEqualToString:@"manuale"])) {
            MPServer *s = [MPServer new];
            s.base = base; s.token = [record objectForKey:@"token"]; s.kind = kind;
            return s;
        }
    }
    return nil;
}

@implementation MPConnection {
    SCNetworkReachabilityRef _reach;
    SCNetworkReachabilityFlags _flags;
    int _generation;
    BOOL _again;
    BOOL _probedOnce;
}

+ (MPConnection *)shared
{
    static MPConnection *s;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [MPConnection new]; });
    return s;
}

- (id)init
{
    if ((self = [super init])) {
        NSData *d = MPKeyLoad(@"token");
        _accountToken = d ? [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] : nil;
        NSData *r = MPKeyLoad(@"server");
        id plist = r ? [NSPropertyListSerialization propertyListWithData:r options:0 format:NULL error:NULL] : nil;
        _record = [plist isKindOfClass:[NSDictionary class]] ? plist : nil;
        _sections = [NSArray array];
        _status = @"";
    }
    return self;
}

static void MPReachChanged(SCNetworkReachabilityRef t, SCNetworkReachabilityFlags flags, void *info)
{
    [(__bridge MPConnection *)info networkChanged:flags];
}

- (void)networkChanged:(SCNetworkReachabilityFlags)flags
{
    if (flags == _flags) return;
    _flags = flags;
    MPDiag(@"network change: %@", !(flags & kSCNetworkReachabilityFlagsReachable) ? @"none" :
           (flags & kSCNetworkReachabilityFlagsIsWWAN) ? @"cellular" : @"Wi-Fi");
    mp_net_flush();
    [self reconnect];
}

- (void)start
{
    struct sockaddr_in zero;
    memset(&zero, 0, sizeof zero);
    zero.sin_len = sizeof zero;
    zero.sin_family = AF_INET;
    _reach = SCNetworkReachabilityCreateWithAddress(NULL, (const struct sockaddr *)&zero);
    if (_reach) {
        SCNetworkReachabilityContext ctx = { 0, (__bridge void *)self, NULL, NULL, NULL };
        SCNetworkReachabilityGetFlags(_reach, &_flags);
        SCNetworkReachabilitySetCallback(_reach, MPReachChanged, &ctx);
        SCNetworkReachabilityScheduleWithRunLoop(_reach, CFRunLoopGetMain(), kCFRunLoopCommonModes);
    }
    [self reconnect];
}

- (void)changed { [[NSNotificationCenter defaultCenter] postNotificationName:MPConnectionChanged object:self]; }
- (void)setStatusText:(NSString *)s { _status = s; [self changed]; }

- (void)saveRecord
{
    NSData *d = _record ? [NSPropertyListSerialization dataWithPropertyList:_record format:NSPropertyListBinaryFormat_v1_0
                                                                    options:0 error:NULL] : nil;
    MPKeySave(@"server", d);
}

- (void)setAccountToken:(NSString *)token
{
    MPHistoryForget();                       // another account or none: its statistics are not kept
    _accountToken = [token copy];
    MPKeySave(@"token", [token dataUsingEncoding:NSUTF8StringEncoding]);
}

- (BOOL)searching { return _probing || !_probedOnce; }

- (void)reconnect
{
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(probe) object:nil];
    [self performSelector:@selector(probe) withObject:nil afterDelay:1.0];
}

- (void)probe
{
    if (!_record) return;
    if (_probing) { _again = YES; return; }
    _probing = YES;
    int gen = _generation;
    NSDictionary *record = _record;
    NSString *account = _accountToken;
    [self setStatusText:L(@"conn.trying")];
    MPRunNet(^{
        MPServer *found = MPProbe(record);
        NSDictionary *updated = nil;
        // public address changed or server moved: the connections are read again from the service
        if (!found && account && [[record objectForKey:@"machine"] length]) {
            id json = MPRequest(@"clients.plex.tv", @"GET", kResources, MPHeaders(account), 0, NULL, NULL);
            for (id r in MPArray(json))
                if ([MPStr(MPGet(r, @"clientIdentifier")) isEqualToString:[record objectForKey:@"machine"]]) {
                    NSMutableDictionary *m = [record mutableCopy];
                    [m setObject:MPCandidates(r) forKey:@"connections"];
                    if ([MPStr(MPGet(r, @"accessToken")) length]) [m setObject:MPStr(MPGet(r, @"accessToken")) forKey:@"token"];
                    updated = m;
                    found = MPProbe(m);
                }
        }
        NSArray *music = found ? [MPConnection musicSections:found] : nil;
        MPMain(^{
            _probing = NO;
            _probedOnce = YES;
            if (gen != _generation) { [self probe]; return; }        // the choice changed meanwhile
            if (updated) {
                NSMutableDictionary *m = [updated mutableCopy];
                if ([_record objectForKey:@"section"]) [m setObject:[_record objectForKey:@"section"] forKey:@"section"];
                _record = m;
                [self saveRecord];
            }
            _server = found;
            if (music) [self adoptSections:music];
            MPDiag(@"connection: %@", found ? MPKindLog(found.kind) : @"none");
            [self setStatusText:found ? [NSString stringWithFormat:L(@"conn.connected"), L([@"kind." stringByAppendingString:found.kind])]
                                      : L(@"conn.offline")];
            if (_again) { _again = NO; [self reconnect]; }
            else if (!found) [self performSelector:@selector(probe) withObject:nil afterDelay:30];
        });
    });
}

+ (NSArray *)musicSections:(MPServer *)s
{
    id json = MPRequest(@"server (sections)", @"GET", [s.base stringByAppendingString:@"/library/sections"],
                        MPHeaders(s.token), 0, NULL, NULL);
    if (!json) return nil;
    NSMutableArray *out = [NSMutableArray array];
    for (id d in MPArray(MPGet(MPGet(json, @"MediaContainer"), @"Directory")))
        if ([MPStr(MPGet(d, @"type")) isEqualToString:@"artist"] && MPSafeKey(MPStr(MPGet(d, @"key"))))
            [out addObject:[NSDictionary dictionaryWithObjectsAndKeys:MPStr(MPGet(d, @"key")), @"key",
                            MPStr(MPGet(d, @"title")), @"title", nil]];
    return out;
}

- (void)adoptSections:(NSArray *)music
{
    _sections = music;
    NSString *want = [_record objectForKey:@"section"];
    _section = nil;
    for (NSDictionary *d in music) if ([[d objectForKey:@"key"] isEqualToString:want]) _section = want;
    if (!_section && [music count]) _section = [[music objectAtIndex:0] objectForKey:@"key"];
}

- (void)choose:(NSDictionary *)record
{
    _record = record;
    [self saveRecord];
    _generation++;
    _server = nil;
    _sections = [NSArray array];
    _section = nil;
    mp_net_flush();
    [self changed];
    [self probe];
}

- (void)useResource:(NSDictionary *)res
{
    NSString *access = MPStr(MPGet(res, @"accessToken"));
    if (![access length]) access = _accountToken ?: @"";
    [self choose:[NSDictionary dictionaryWithObjectsAndKeys:MPStr(MPGet(res, @"clientIdentifier")), @"machine",
                  MPStr(MPGet(res, @"name")), @"name", access, @"token", MPCandidates(res), @"connections", nil]];
}

- (void)useManualAddress:(NSString *)ip port:(int)port
{
    if ([ip rangeOfString:@":"].location != NSNotFound) ip = [NSString stringWithFormat:@"[%@]", ip];
    NSArray *c = [NSArray arrayWithObject:[NSArray arrayWithObjects:[NSString stringWithFormat:@"http://%@:%d", ip, port],
                                           @"manuale", nil]];
    [self choose:[NSDictionary dictionaryWithObjectsAndKeys:@"", @"machine", L(@"setup.manualName"), @"name",
                  _accountToken ?: @"", @"token", c, @"connections", nil]];
}

- (void)useSection:(NSString *)key
{
    NSMutableDictionary *m = [_record mutableCopy];
    [m setObject:key forKey:@"section"];
    _record = m;
    [self saveRecord];
    [self adoptSections:_sections];
    [self changed];
}

- (void)logout
{
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(probe) object:nil];
    [self setAccountToken:nil];
    _record = nil;
    [self saveRecord];
    _generation++;
    _server = nil;
    _sections = [NSArray array];
    _section = nil;
    mp_net_flush();
    [self setStatusText:@""];
}
@end
