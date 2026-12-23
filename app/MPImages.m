// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
#import "MPImages.h"
#import "MPConnection.h"
#import <CommonCrypto/CommonDigest.h>
#import <ImageIO/ImageIO.h>

static NSString *MPCoverDir(void)
{
    NSString *d = [[NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES) objectAtIndex:0]
                   stringByAppendingPathComponent:@"covers"];
    [[NSFileManager defaultManager] createDirectoryAtPath:d withIntermediateDirectories:YES attributes:nil error:NULL];
    return d;
}

// centred square crop drawn into an opaque bitmap: the pixels are ready when the cell shows them
static UIImage *MPDecode(NSData *data, size_t px, CGFloat scale)
{
    CGImageSourceRef src = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
    if (!src) return nil;
    NSDictionary *opts = [NSDictionary dictionaryWithObjectsAndKeys:
        [NSNumber numberWithBool:YES], (__bridge id)kCGImageSourceCreateThumbnailFromImageAlways,
        [NSNumber numberWithUnsignedInteger:px * 3 / 2], (__bridge id)kCGImageSourceThumbnailMaxPixelSize, nil];
    CGImageRef in = CGImageSourceCreateThumbnailAtIndex(src, 0, (__bridge CFDictionaryRef)opts);
    CFRelease(src);
    if (!in) return nil;
    CGFloat w = CGImageGetWidth(in), h = CGImageGetHeight(in), k = MAX(px / w, px / h);
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef c = CGBitmapContextCreate(NULL, px, px, 8, px * 4, cs,
                                           (CGBitmapInfo)kCGImageAlphaNoneSkipFirst | kCGBitmapByteOrder32Little);
    CGColorSpaceRelease(cs);
    UIImage *img = nil;
    if (c) {
        CGContextSetInterpolationQuality(c, kCGInterpolationMedium);
        CGContextDrawImage(c, CGRectMake((px - w * k) / 2, (px - h * k) / 2, w * k, h * k), in);
        CGImageRef out = CGBitmapContextCreateImage(c);
        if (out) { img = [UIImage imageWithCGImage:out scale:scale orientation:UIImageOrientationUp]; CGImageRelease(out); }
        CGContextRelease(c);
    }
    CGImageRelease(in);
    return img;
}

static void MPTrim(unsigned long long limit)
{
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *dir = MPCoverDir();
    NSMutableArray *files = [NSMutableArray array];
    unsigned long long total = 0;
    for (NSString *n in [fm contentsOfDirectoryAtPath:dir error:NULL]) {
        NSString *p = [dir stringByAppendingPathComponent:n];
        NSDictionary *a = [fm attributesOfItemAtPath:p error:NULL];
        if (!a) continue;
        total += [a fileSize];
        [files addObject:[NSArray arrayWithObjects:[a fileModificationDate], p, [NSNumber numberWithUnsignedLongLong:[a fileSize]], nil]];
    }
    if (total <= limit) return;
    [files sortUsingComparator:^(NSArray *a, NSArray *b) { return [[a objectAtIndex:0] compare:[b objectAtIndex:0]]; }];
    for (NSArray *f in files) {
        if (total <= limit * 9 / 10) break;
        [fm removeItemAtPath:[f objectAtIndex:1] error:NULL];
        total -= [[f objectAtIndex:2] unsignedLongLongValue];
    }
}

@implementation MPImages {
    NSCache *_mem;
    NSOperationQueue *_queue;
    int _writes;
}

+ (MPImages *)shared
{
    static MPImages *s;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [MPImages new]; });
    return s;
}

- (id)init
{
    if ((self = [super init])) {
        _mem = [NSCache new];
        // 8 MB on the 3GS (256 MB of RAM), 24 MB on devices with more memory
        _mem.totalCostLimit = ([NSProcessInfo processInfo].physicalMemory <= 300u * 1024 * 1024 ? 8 : 24) * 1024 * 1024;
        _queue = [NSOperationQueue new];
        _queue.maxConcurrentOperationCount = 2;
    }
    return self;
}

- (NSUInteger)limitMB { return [[NSUserDefaults standardUserDefaults] integerForKey:@"coverLimitMB"] ?: 100; }
- (void)setLimitMB:(NSUInteger)mb
{
    [[NSUserDefaults standardUserDefaults] setInteger:mb forKey:@"coverLimitMB"];
    [_queue addOperationWithBlock:^{ MPTrim((unsigned long long)mb << 20); }];
}

- (NSString *)keyFor:(NSString *)thumb pixels:(int)px
{
    NSString *s = [NSString stringWithFormat:@"%@|%@|%d", [[MPConnection shared].record objectForKey:@"machine"], thumb, px];
    const char *u = [s UTF8String];
    unsigned char d[CC_SHA1_DIGEST_LENGTH];
    CC_SHA1(u, (CC_LONG)strlen(u), d);
    NSMutableString *h = [NSMutableString string];
    for (int i = 0; i < CC_SHA1_DIGEST_LENGTH; i++) [h appendFormat:@"%02x", d[i]];
    return h;
}

- (UIImage *)cached:(NSString *)thumb points:(CGFloat)points
{
    if (![thumb length]) return nil;
    return [_mem objectForKey:[self keyFor:thumb pixels:(int)(points * [UIScreen mainScreen].scale)]];
}

- (NSOperation *)load:(NSString *)thumb points:(CGFloat)points done:(void (^)(UIImage *))done
{
    CGFloat scale = [UIScreen mainScreen].scale;
    int px = (int)(points * scale);
    if (![thumb hasPrefix:@"/library/"] && ![thumb hasPrefix:@"/playlists/"]) return nil;
    NSString *key = [self keyFor:thumb pixels:px];
    UIImage *img = [_mem objectForKey:key];
    if (img) { done(img); return nil; }
    MPServer *srv = [MPConnection shared].server;
    NSString *path = [MPCoverDir() stringByAppendingPathComponent:key];
    NSUInteger limit = self.limitMB;
    BOOL trim = ++_writes % 25 == 0;
    NSBlockOperation *op = [NSBlockOperation new];
    __weak NSBlockOperation *weak = op;
    [op addExecutionBlock:^{
        @autoreleasepool {
            if ([weak isCancelled]) return;
            NSData *data = [NSData dataWithContentsOfFile:path];
            if (data) [[NSFileManager defaultManager] setAttributes:[NSDictionary dictionaryWithObject:[NSDate date]
                          forKey:NSFileModificationDate] ofItemAtPath:path error:NULL];
            else if (srv) {
                NSString *url = [NSString stringWithFormat:@"%@/photo/:/transcode?width=%d&height=%d&minSize=1&upscale=1"
                                 "&format=jpeg&url=%@", srv.base, px, px, MPEscape(thumb)];
                int status = 0;
                data = MPFetch(url, MPHeaders(srv.token), NULL, &status);
                if (data) [data writeToFile:path atomically:YES];
                if (trim) MPTrim((unsigned long long)limit << 20);
            }
            UIImage *decoded = data ? MPDecode(data, px, scale) : nil;
            MPMain(^{
                if (decoded) [_mem setObject:decoded forKey:key cost:(NSUInteger)px * px * 4];
                if (![weak isCancelled]) done(decoded);
            });
        }
    }];
    [_queue addOperation:op];
    return op;
}

- (void)purgeMemory { [_mem removeAllObjects]; }

- (void)purgeDisk:(void (^)(void))done
{
    [_mem removeAllObjects];
    [_queue addOperationWithBlock:^{
        [[NSFileManager defaultManager] removeItemAtPath:MPCoverDir() error:NULL];
        MPMain(done);
    }];
}

- (void)diskBytes:(void (^)(unsigned long long))done
{
    [_queue addOperationWithBlock:^{
        unsigned long long total = 0;
        NSString *dir = MPCoverDir();
        for (NSString *n in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:dir error:NULL])
            total += [[[NSFileManager defaultManager] attributesOfItemAtPath:[dir stringByAppendingPathComponent:n] error:NULL] fileSize];
        MPMain(^{ done(total); });
    }];
}
@end
