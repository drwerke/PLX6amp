// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
#import "MPConnection.h"
#import "MPHistory.h"
#include "mp_probe.h"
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

static MPServer *MPServerFor(NSString *base, NSString *token, NSString *kind)
{
    MPServer *s = [MPServer new];
    s.base = base; s.token = token; s.kind = kind;
    return s;
}

// the stored pairs [address, kind] as candidates; a cleartext one is the fallback of the encrypted one before it
static void MPAddCandidates(mp_race *race, NSArray *connections)
{
    int last = -1;
    NSString *lastKind = nil;
    for (NSArray *c in connections) {
        NSString *base = [c objectAtIndex:0], *kind = [c objectAtIndex:1];
        // an unencrypted address published by the server ranks below the encrypted local ones too
        BOOL clear = [kind isEqualToString:@"locale in chiaro"] || ([kind isEqualToString:@"locale"] && [base hasPrefix:@"http://"]);
        int route = [kind isEqualToString:@"relay"] ? MP_ROUTE_RELAY : [kind isEqualToString:@"remota"] ? MP_ROUTE_REMOTE
                    : MP_ROUTE_LOCAL;
        last = mp_race_add(race, [base UTF8String] ?: "", route, clear, clear && [lastKind isEqualToString:@"locale"] ? last : -1);
        lastKind = kind;
    }
}

// one search: what its threads need, kept as long as any of them runs
@interface MPSearch : NSObject {
@public
    mp_race *_race;                      // not a reference of its own: the threads that use it hold the race
    char *_machine, *_headers;           // NULL machine = address typed by hand: any server
}
@property (nonatomic, strong) NSDictionary *record;
@property (nonatomic, copy) NSString *account;
@property (atomic, strong) NSDictionary *updated;    // record with the addresses read again from the service
@end

@implementation MPSearch
- (void)dealloc { free(_machine); free(_headers); }
@end

@interface MPConnection ()
+ (NSArray *)musicSections:(MPServer *)s;
- (void)search:(MPSearch *)q found:(MPServer *)s sections:(NSArray *)music info:(mp_race_info)info better:(BOOL)better;
- (void)searchFailed:(MPSearch *)q info:(mp_race_info)info;
@end

static mp_probe_result MPSearchProbe(void *ctx, const char *url, int timeout, int *cancel)
{
    MPSearch *q = (__bridge MPSearch *)ctx;
    return mp_probe_identity(MPNetCfg(), url, q->_headers, q->_machine, timeout, cancel);    // no token
}

static void MPSearchChosen(void *ctx, int i, const mp_race_info *info, int better)
{
    @autoreleasepool {
        MPSearch *q = (__bridge MPSearch *)ctx;
        int route = mp_race_route(q->_race, i);
        NSDictionary *record = q.updated ?: q.record;
        NSString *kind = !q->_machine ? @"manuale" : route == MP_ROUTE_RELAY ? @"relay" : route == MP_ROUTE_REMOTE ? @"remota"
                         : mp_race_cleartext(q->_race, i) ? @"locale in chiaro" : @"locale";
        MPServer *s = MPServerFor([NSString stringWithUTF8String:mp_race_url(q->_race, i)], [record objectForKey:@"token"], kind);
        NSArray *music = better ? nil : [MPConnection musicSections:s];
        mp_race_info copy = *info;
        MPMain(^{ [[MPConnection shared] search:q found:s sections:music info:copy better:better]; });
    }
}

// nothing answers: public address changed or server moved, the connections are read again from the service
static void MPSearchMore(void *ctx, mp_race *race, int *cancel)
{
    @autoreleasepool {
        MPSearch *q = (__bridge MPSearch *)ctx;
        NSString *machine = [q.record objectForKey:@"machine"];
        if (!q.account || ![machine length]) return;
        id json = MPRequestCancel(@"clients.plex.tv", @"GET", kResources, MPHeaders(q.account), cancel, NULL);
        for (id r in MPArray(json))
            if ([MPStr(MPGet(r, @"clientIdentifier")) isEqualToString:machine]) {
                NSMutableDictionary *m = [q.record mutableCopy];
                [m setObject:MPCandidates(r) forKey:@"connections"];
                if ([MPStr(MPGet(r, @"accessToken")) length]) [m setObject:MPStr(MPGet(r, @"accessToken")) forKey:@"token"];
                q.updated = m;                       // before the attempts that may choose it
                MPAddCandidates(race, [m objectForKey:@"connections"]);
            }
    }
}

static void MPSearchRelease(void *ctx)
{
    @autoreleasepool { CFRelease(ctx); }
}

@implementation MPConnection {
    SCNetworkReachabilityRef _reach;
    SCNetworkReachabilityFlags _flags;
    MPSearch *_search;                   // the latest; nil = its results are no longer wanted
    mp_race *_race;
    BOOL _running;                       // no choice yet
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
    [self cancelSearch];                 // what was being tried belongs to the old network
    mp_net_flush();
    if (_record) {
        _probing = YES;
        [self setStatusText:L(@"conn.trying")];
    }
    [self reconnectAfter:0.5];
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
    [self reconnectAfter:0];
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

- (void)reconnect { [self reconnectAfter:1.0]; }

- (void)reconnectAfter:(NSTimeInterval)delay
{
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(probe) object:nil];
    [self performSelector:@selector(probe) withObject:nil afterDelay:delay];
}

// the attempts stop at once; nothing they still report is accepted
- (void)cancelSearch
{
    if (_race) {
        mp_race_cancel(_race);
        mp_race_unref(_race);
        _race = NULL;
    }
    _search = nil;
    _running = NO;
}

- (void)probe
{
    if (!_record || _running) return;        // a search not yet decided serves this request too
    [self cancelSearch];
    MPSearch *q = [MPSearch new];
    q.record = _record;
    q.account = _accountToken;
    NSArray *connections = [_record objectForKey:@"connections"];
    BOOL manual = [connections count] && [[[connections objectAtIndex:0] objectAtIndex:1] isEqualToString:@"manuale"];
    q->_machine = manual ? NULL : strdup([[_record objectForKey:@"machine"] UTF8String] ?: "");
    q->_headers = strdup([MPHeaders(nil) UTF8String] ?: "");
    static const mp_race_ops ops = { MPSearchProbe, MPSearchChosen, MPSearchMore, MPSearchRelease };
    mp_race *race = mp_race_new(&ops, (void *)CFBridgingRetain(q), NULL);
    if (!race) return;
    q->_race = race;
    MPAddCandidates(race, connections);
    for (NSString *key in [NSArray arrayWithObjects:@"last", @"lastLocal", nil])    // what worked last goes first
        mp_race_prefer(race, [[_record objectForKey:key] UTF8String] ?: "");
    _search = q;
    _race = race;
    _probing = _running = YES;
    [self setStatusText:L(@"conn.trying")];
    mp_race_ref(race);                       // for the thread that runs it
    MPRunNet(^{
        mp_race_run(race);                   // the choices arrive through MPSearchChosen
        mp_race_info info;
        mp_race_info_get(race, &info);
        MPMain(^{ [[MPConnection shared] searchFailed:q info:info]; });
        mp_race_unref(race);
    });
}

static NSString *MPSearchSummary(mp_race_info i)
{
    return [NSString stringWithFormat:@"after %d ms (%d local, %d remote, %d relay tried; %d failed, %d other server)",
            i.ms, i.tried[MP_ROUTE_LOCAL], i.tried[MP_ROUTE_REMOTE], i.tried[MP_ROUTE_RELAY], i.refused, i.wrong];
}

// keeps the addresses read again and the route that worked
- (void)remember:(MPSearch *)q server:(MPServer *)s
{
    NSDictionary *from = q.updated ?: _record;
    NSMutableDictionary *m = [from mutableCopy];
    for (NSString *key in [NSArray arrayWithObjects:@"section", @"last", @"lastLocal", nil])
        if ([_record objectForKey:key]) [m setObject:[_record objectForKey:key] forKey:key];
    if (s) {
        [m setObject:s.base forKey:@"last"];
        if ([s.kind hasPrefix:@"locale"]) [m setObject:s.base forKey:@"lastLocal"];
    }
    if ([m isEqualToDictionary:_record]) return;
    _record = m;
    [self saveRecord];
}

- (void)search:(MPSearch *)q found:(MPServer *)s sections:(NSArray *)music info:(mp_race_info)info better:(BOOL)better
{
    if (q != _search) return;                // network or server changed meanwhile
    _running = NO;
    _probing = NO;
    _probedOnce = YES;
    [self remember:q server:s];
    _server = s;
    if (music) [self adoptSections:music];
    MPDiag(@"connection: %@%@ %@", better ? @"better route, " : @"", MPKindLog(s.kind), MPSearchSummary(info));
    _betterRoute = better;
    [self setStatusText:[NSString stringWithFormat:L(@"conn.connected"), L([@"kind." stringByAppendingString:s.kind])]];
    _betterRoute = NO;
}

// the race is over; if nothing was chosen, this search failed
- (void)searchFailed:(MPSearch *)q info:(mp_race_info)info
{
    if (q != _search || !_running) return;
    _running = NO;
    _probing = NO;
    _probedOnce = YES;
    [self remember:q server:nil];
    _server = nil;
    MPDiag(@"connection: none %@", MPSearchSummary(info));
    [self setStatusText:L(@"conn.offline")];
    [self reconnectAfter:30];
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
    [self cancelSearch];
    _probing = NO;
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
    [self cancelSearch];
    _probing = NO;
    _server = nil;
    _sections = [NSArray array];
    _section = nil;
    mp_net_flush();
    [self setStatusText:@""];
}
@end
