// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
#import "MPCore.h"
#import <Security/Security.h>
#include <mach/mach.h>

@implementation MPServer
- (BOOL)atHome { return [_kind hasPrefix:@"locale"] || [_kind isEqualToString:@"manuale"]; }
+ (void)runBlock:(dispatch_block_t)block { @autoreleasepool { block(); } }
@end

static NSString *MPDocPath(void)
{
    return [[NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) objectAtIndex:0]
            stringByAppendingPathComponent:@"diagnostics.txt"];
}

void MPDiag(NSString *format, ...)
{
    static NSObject *lock;
    static NSDateFormatter *f;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        lock = [NSObject new];
        f = [NSDateFormatter new];
        [f setDateFormat:@"MM-dd HH:mm:ss"];
    });
    va_list ap;
    va_start(ap, format);
    NSString *msg = [[NSString alloc] initWithFormat:format arguments:ap];
    va_end(ap);
    @synchronized (lock) {
        NSData *d = [[NSString stringWithFormat:@"%@ %@\n", [f stringFromDate:[NSDate date]], msg]
                     dataUsingEncoding:NSUTF8StringEncoding];
        NSString *path = MPDocPath();
        NSFileManager *fm = [NSFileManager defaultManager];
        NSDictionary *a = [fm attributesOfItemAtPath:path error:NULL];
        if (a && [a fileSize] > 150000) {                       // keep the previous file
            NSString *old = [path stringByAppendingString:@".1"];
            [fm removeItemAtPath:old error:NULL];
            [fm moveItemAtPath:path toPath:old error:NULL];
            a = nil;
        }
        if (!a) [fm createFileAtPath:path contents:nil attributes:nil];
        NSFileHandle *h = [NSFileHandle fileHandleForWritingAtPath:path];
        [h seekToEndOfFile];
        [h writeData:d];
        [h closeFile];
    }
}

NSString *MPDiagText(void)
{
    return [NSString stringWithContentsOfFile:MPDocPath() encoding:NSUTF8StringEncoding error:NULL] ?: @"";
}

double MPResidentMB(void)
{
    struct task_basic_info i;
    mach_msg_type_number_t n = TASK_BASIC_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_BASIC_INFO, (task_info_t)&i, &n) != KERN_SUCCESS) return 0;
    return i.resident_size / 1048576.0;
}

void MPRunNet(dispatch_block_t block)
{
    NSThread *t = [[NSThread alloc] initWithTarget:[MPServer class] selector:@selector(runBlock:) object:[block copy]];
    [t setStackSize:1 << 20];
    [t start];
}

void MPMain(dispatch_block_t block) { dispatch_async(dispatch_get_main_queue(), block); }

static NSMutableDictionary *MPKeyQuery(NSString *account)
{
    return [NSMutableDictionary dictionaryWithObjectsAndKeys:(__bridge id)kSecClassGenericPassword, (__bridge id)kSecClass,
            @"org.example.plx6amp", (__bridge id)kSecAttrService, account, (__bridge id)kSecAttrAccount, nil];
}

NSData *MPKeyLoad(NSString *account)
{
    NSMutableDictionary *q = MPKeyQuery(account);
    [q setObject:(__bridge id)kCFBooleanTrue forKey:(__bridge id)kSecReturnData];
    CFTypeRef r = NULL;
    if (SecItemCopyMatching((__bridge CFDictionaryRef)q, &r) != errSecSuccess || !r) return nil;
    return CFBridgingRelease(r);
}

void MPKeySave(NSString *account, NSData *data)
{
    SecItemDelete((__bridge CFDictionaryRef)MPKeyQuery(account));
    if (![data length]) return;
    NSMutableDictionary *q = MPKeyQuery(account);
    [q setObject:data forKey:(__bridge id)kSecValueData];
    [q setObject:(__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly forKey:(__bridge id)kSecAttrAccessible];
    OSStatus st = SecItemAdd((__bridge CFDictionaryRef)q, NULL);
    if (st != errSecSuccess) MPDiag(@"Keychain: save failed (%d)", (int)st);
}

const mp_net_cfg *MPNetCfg(void)
{
    static mp_net_cfg cfg;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cfg.ca_file = strdup([[[NSBundle mainBundle] pathForResource:@"cacert" ofType:@"pem"] fileSystemRepresentation] ?: "");
        cfg.timeout_ms = 20000;
    });
    return &cfg;
}

NSString *MPAppName(void)
{
    return [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleDisplayName"] ?: @"";
}

NSString *MPClientId(void)
{
    static NSString *cached;
    @synchronized ([MPServer class]) {
        if (!cached) {
            NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
            cached = [d stringForKey:@"clientId"];
            if (!cached) {
                unsigned char b[16];
                if (SecRandomCopyBytes(kSecRandomDefault, sizeof b, b) != 0) arc4random_buf(b, sizeof b);
                NSMutableString *s = [NSMutableString string];
                for (int i = 0; i < 16; i++) [s appendFormat:@"%02x", b[i]];
                cached = [s copy];
                [d setObject:cached forKey:@"clientId"];
                [d synchronize];
            }
        }
    }
    return cached;
}

NSString *MPEscape(NSString *s)
{
    return CFBridgingRelease(CFURLCreateStringByAddingPercentEscapes(NULL, (__bridge CFStringRef)s, NULL,
                             CFSTR(":/?#[]@!$&'()*+,;="), kCFStringEncodingUTF8));
}

NSString *MPHeaders(NSString *token)
{
    static NSString *fixed;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *v = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
        fixed = [NSString stringWithFormat:@"Accept: application/json\r\nX-Plex-Product: %@\r\nX-Plex-Version: %@\r\n"
            "X-Plex-Platform: iOS\r\nX-Plex-Platform-Version: %@\r\nX-Plex-Device: %@\r\nX-Plex-Client-Identifier: %@\r\n",
            MPAppName(), v, [[UIDevice currentDevice] systemVersion], [[UIDevice currentDevice] model], MPClientId()];
    });
    // a token containing line breaks would break the headers
    if ([token length] && [token rangeOfCharacterFromSet:[NSCharacterSet newlineCharacterSet]].location == NSNotFound)
        return [fixed stringByAppendingFormat:@"X-Plex-Token: %@\r\n", token];
    return fixed;
}

NSString *MPErrorText(int err)
{
    static NSString *const keys[] = { @"err.ok", @"err.url", @"err.dns", @"err.cleartext", @"err.connect", @"err.tls",
        @"err.verify", @"err.timeout", @"err.cancel", @"err.proto", @"err.truncated", @"err.io" };
    return err >= 0 && err <= MP_E_IO ? L(keys[err]) : L(@"err.generic");
}

// reads the whole body (8 MB at most). Returns -mp_err or 0.
static int MPExchange(const mp_net_cfg *cfg, const char *method, NSString *url, NSString *headers, int *cancel,
                      mp_netinfo *info, NSMutableData *body)
{
    mp_http *h = mp_http_open(cfg, method, [url UTF8String] ?: "", [headers UTF8String], NULL, 0, cancel, info);
    if (!h) return info->err;
    char buf[8192];
    long n;
    while ((n = mp_http_read(h, buf, sizeof buf)) > 0) {
        [body appendBytes:buf length:n];
        if ([body length] > 8 * 1024 * 1024) { n = -MP_E_PROTO; break; }
    }
    mp_http_close(h);
    return n < 0 ? (int)-n : MP_OK;
}

static id MPSend(NSString *label, NSString *method, NSString *url, NSString *headers, int timeoutMs, int *cancel,
                 int *status, NSString **error)
{
    mp_netinfo info;
    memset(&info, 0, sizeof info);
    NSMutableData *body = [NSMutableData data];
    mp_net_cfg cfg = *MPNetCfg();
    if (timeoutMs) cfg.timeout_ms = timeoutMs;
    int err = MPExchange(&cfg, [method UTF8String], url, headers, cancel, &info, body);
    if (status) *status = info.status;
    // real handshakes only: requests on already open connections are not of interest
    if (info.tls && !info.reused && info.version[0])
        MPDiag(@"handshake %@: %d ms %s%s", label, info.handshake_ms, info.version, info.resumed ? " (session resumed)" : "");
    if (err != MP_OK) {
        if (err != MP_E_CANCEL) MPDiag(@"%@: error: %s %s", label, mp_err_text(err), info.detail);
        if (error) *error = MPErrorText(err);
        return nil;
    }
    if (info.status < 200 || info.status > 299) {
        MPDiag(@"%@: HTTP %d", label, info.status);
        if (error) *error = info.status == 401 ? L(@"err.auth") : [NSString stringWithFormat:@"HTTP %d", info.status];
        return nil;
    }
    if (![body length]) return [NSDictionary dictionary];
    id json = [NSJSONSerialization JSONObjectWithData:body options:0 error:NULL];
    if (!json) {
        MPDiag(@"%@: response is not JSON", label);
        if (error) *error = L(@"err.proto");
    }
    return json;
}

id MPRequest(NSString *label, NSString *method, NSString *url, NSString *headers, int timeoutMs, int *status, NSString **error)
{
    return MPSend(label, method, url, headers, timeoutMs, NULL, status, error);
}

id MPRequestCancel(NSString *label, NSString *method, NSString *url, NSString *headers, int *cancel, int *status)
{
    return MPSend(label, method, url, headers, 0, cancel, status, NULL);
}

NSData *MPFetch(NSString *url, NSString *headers, int *cancel, int *status)
{
    mp_netinfo info;
    memset(&info, 0, sizeof info);
    NSMutableData *body = [NSMutableData data];
    int err = MPExchange(MPNetCfg(), "GET", url, headers, cancel, &info, body);
    if (status) *status = info.status;
    return err == MP_OK && info.status == 200 ? body : nil;
}

NSArray *MPArray(id o) { return [o isKindOfClass:[NSArray class]] ? o : [NSArray array]; }
id MPGet(id o, NSString *k) { return [o isKindOfClass:[NSDictionary class]] ? [o objectForKey:k] : nil; }
NSString *MPStr(id o) { return [o isKindOfClass:[NSString class]] ? o : [o isKindOfClass:[NSNumber class]] ? [o stringValue] : @""; }
BOOL MPSafeKey(NSString *k)
{
    return [k length] && [k rangeOfCharacterFromSet:[[NSCharacterSet alphanumericCharacterSet] invertedSet]].location == NSNotFound;
}
