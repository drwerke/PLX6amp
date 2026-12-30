// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
// Only in the demonstration variant ("make demo"): it connects to tools/demo_server.py, walks through the screens and
// saves each one as a PNG in Documents, then writes tour.done. Nothing here is part of the normal package.
// It drives the app from outside (selectors and ivars by name), so the app's sources stay as they are.
#import <UIKit/UIKit.h>
#import <Security/Security.h>
#import <objc/message.h>
#include <dlfcn.h>
#import "MPBrowse.h"
#import "MPConnection.h"
#import "MPDownloads.h"
#import "MPEqualizer.h"
#import "MPImages.h"
#import "MPPlayback.h"
#include "mp_player.h"

#define DEMO_BUNDLE @"org.example.plx6amp.demo"
#define DEMO_MACHINE @"plx6amp-demo-server"
#define ALBUM_KEY @"92000004"           // "Atlas of Small Rooms"
#define OTHER_ALBUM_KEY @"92000005"     // "Contour Lines"

#pragma mark - the Keychain, in memory

static NSMutableDictionary *MPDemoKeys(void)
{
    static NSMutableDictionary *keys;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSArray *link = [NSArray arrayWithObject:[NSArray arrayWithObjects:MPD_URL, @"manuale", nil]];
        NSDictionary *record = [NSDictionary dictionaryWithObjectsAndKeys:DEMO_MACHINE, @"machine", @"Demo server", @"name",
                                @"demo", @"token", link, @"connections", nil];
        keys = [NSMutableDictionary dictionaryWithObjectsAndKeys:
            [NSPropertyListSerialization dataWithPropertyList:record format:NSPropertyListBinaryFormat_v1_0 options:0 error:NULL],
            @"server", [@"demo" dataUsingEncoding:NSUTF8StringEncoding], @"token", nil];
    });
    return keys;
}

static NSString *MPDemoAccount(CFDictionaryRef q)
{
    return [(__bridge NSDictionary *)q objectForKey:(__bridge id)kSecAttrAccount] ?: @"";
}

OSStatus MPDemoItemCopyMatching(CFDictionaryRef query, CFTypeRef *result)
{
    @synchronized (MPDemoKeys()) {
        NSData *d = [MPDemoKeys() objectForKey:MPDemoAccount(query)];
        if (!d) return errSecItemNotFound;
        if (result) *result = CFBridgingRetain(d);
        return errSecSuccess;
    }
}

OSStatus MPDemoItemAdd(CFDictionaryRef attributes, CFTypeRef *result)
{
    @synchronized (MPDemoKeys()) {
        NSData *d = [(__bridge NSDictionary *)attributes objectForKey:(__bridge id)kSecValueData];
        if (d) [MPDemoKeys() setObject:d forKey:MPDemoAccount(attributes)];
        return errSecSuccess;
    }
}

OSStatus MPDemoItemDelete(CFDictionaryRef query)
{
    @synchronized (MPDemoKeys()) {
        [MPDemoKeys() removeObjectForKey:MPDemoAccount(query)];
        return errSecSuccess;
    }
}

#pragma mark - no network but the demonstration server

static id MPDemoAnswer(NSString *url, int *status, BOOL *mine)
{
    *mine = [url hasPrefix:[MPD_URL stringByAppendingString:@"/"]];
    if (*mine) return nil;
    // the account service: the demo user owns the demo server
    if ([url rangeOfString:@"/api/v2/resources"].location != NSNotFound) {
        if (status) *status = 200;
        return [NSArray arrayWithObject:[NSDictionary dictionaryWithObjectsAndKeys:DEMO_MACHINE, @"clientIdentifier",
                                         [NSNumber numberWithBool:YES], @"owned", nil]];
    }
    if (status) *status = 0;
    return nil;
}

id MPDemoRequest(NSString *label, NSString *method, NSString *url, NSString *headers, int timeoutMs, int *status, NSString **error)
{
    BOOL mine;
    id fake = MPDemoAnswer(url, status, &mine);
    if (mine) return MPRequest(label, method, url, headers, timeoutMs, status, error);
    if (!fake && error) *error = @"demo";
    return fake;
}

id MPDemoRequestCancel(NSString *label, NSString *method, NSString *url, NSString *headers, int *cancel, int *status)
{
    BOOL mine;
    id fake = MPDemoAnswer(url, status, &mine);
    return mine ? MPRequestCancel(label, method, url, headers, cancel, status) : fake;
}

#pragma mark - silence

void mp_demo_render(mp_player *p, int16_t *out, int frames)
{
    mp_player_render(p, out, frames);           // playback advances as usual
    memset(out, 0, (size_t)frames * 4);
}

#pragma mark - tour

typedef BOOL (^MPDemoReady)(void);
typedef void (^MPDemoStep)(dispatch_block_t next);

static NSMutableArray *gSteps;
static NSString *gPrefix;
static int gShots, gFailures;

static NSString *MPDemoFile(NSString *name)
{
    return [[NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) objectAtIndex:0]
            stringByAppendingPathComponent:name];
}

static void MPDemoLog(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
static void MPDemoLog(NSString *format, ...)
{
    va_list ap;
    va_start(ap, format);
    NSString *line = [[[NSString alloc] initWithFormat:format arguments:ap] stringByAppendingString:@"\n"];
    va_end(ap);
    NSString *path = MPDemoFile(@"tour.log");
    if (![[NSFileManager defaultManager] fileExistsAtPath:path])
        [[NSFileManager defaultManager] createFileAtPath:path contents:nil attributes:nil];
    NSFileHandle *h = [NSFileHandle fileHandleForWritingAtPath:path];
    [h seekToEndOfFile];
    [h writeData:[line dataUsingEncoding:NSUTF8StringEncoding]];
    [h closeFile];
}

static UIViewController *MPDemoRoot(void) { return [UIApplication sharedApplication].keyWindow.rootViewController; }
static UINavigationController *MPDemoContent(void) { return [MPDemoRoot() valueForKey:@"_content"]; }
static UIViewController *MPDemoTop(void) { return MPDemoContent().topViewController; }
static BOOL MPDemoPad(void) { return UI_USER_INTERFACE_IDIOM() == UIUserInterfaceIdiomPad; }
// iPad in landscape: "Now Playing" and the queue are a column beside the pages
static BOOL MPDemoColumn(void)
{
    return MPDemoPad() && UIInterfaceOrientationIsLandscape([UIApplication sharedApplication].statusBarOrientation);
}

static void MPDemoSend(id target, NSString *name)
{
    ((void (*)(id, SEL))objc_msgSend)(target, NSSelectorFromString(name));
}

static void MPDemoSelect(int entry)
{
    ((void (*)(id, SEL, int))objc_msgSend)(MPDemoRoot(), NSSelectorFromString(@"selectEntry:"), entry);
}

static NSInteger MPDemoRows(UIViewController *v)
{
    if (![v isViewLoaded] || ![v respondsToSelector:@selector(tableView)]) return 0;
    UITableView *t = [(UITableViewController *)v tableView];
    NSInteger n = 0;
    for (NSInteger s = 0; s < [t numberOfSections]; s++) n += [t numberOfRowsInSection:s];
    return n;
}

static void MPDemoAfter(double seconds, dispatch_block_t block)
{
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)), dispatch_get_main_queue(), block);
}

// calls `then` once `ready` and the artwork queue have been quiet for 1.5 s, and at least `least` seconds have passed
static void MPDemoPoll(NSString *what, CFAbsoluteTime start, int quiet, double least, double most, MPDemoReady ready,
                       dispatch_block_t then)
{
    double elapsed = CFAbsoluteTimeGetCurrent() - start;
    BOOL idle = [(NSOperationQueue *)[[MPImages shared] valueForKey:@"_queue"] operationCount] == 0;
    quiet = idle && (!ready || ready()) ? quiet + 1 : 0;
    if (quiet >= 6 && elapsed >= least) { then(); return; }
    if (elapsed > most) {
        MPDemoLog(@"TIMEOUT waiting for %@", what);
        gFailures++;
        then();
        return;
    }
    MPDemoAfter(0.25, ^{ MPDemoPoll(what, start, quiet, least, most, ready, then); });
}

static void MPDemoWait(NSString *what, double least, double most, MPDemoReady ready, dispatch_block_t then)
{
    MPDemoPoll(what, CFAbsoluteTimeGetCurrent(), 0, least, most, ready, then);
}

#pragma mark capture

// The app's own windows only: no status bar, no notification banner, nothing from other apps.
static UIImage *MPDemoRender(void)
{
#ifdef MPD_CAPTURE_SCREEN
    // the screen as it is shown (private call): exact, but it includes whatever the system draws over the app
    CGImageRef (*grab)(void) = (CGImageRef (*)(void))dlsym(RTLD_DEFAULT, "UIGetScreenImage");
    if (grab) {
        CGImageRef shot = grab();
        UIImage *screen = [UIImage imageWithCGImage:shot scale:[UIScreen mainScreen].scale orientation:UIImageOrientationUp];
        CGImageRelease(shot);
        return screen;
    }
#endif
    CGSize size = [UIScreen mainScreen].bounds.size;
    UIGraphicsBeginImageContextWithOptions(size, YES, 0);
    CGContextRef c = UIGraphicsGetCurrentContext();
    for (UIWindow *w in [UIApplication sharedApplication].windows) {
        if (w.hidden) continue;
        CGContextSaveGState(c);
        CGContextTranslateCTM(c, w.center.x, w.center.y);
        CGContextConcatCTM(c, w.transform);
        CGContextTranslateCTM(c, -w.bounds.size.width * w.layer.anchorPoint.x, -w.bounds.size.height * w.layer.anchorPoint.y);
        [w.layer renderInContext:c];
        CGContextRestoreGState(c);
    }
    UIImage *img = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return img;
}

// the buffer is always portrait: turn it as the interface is turned
static UIImage *MPDemoUpright(UIImage *img)
{
    // under a full screen page the root view is out of the window
    UIViewController *over = MPDemoRoot().presentedViewController;
    CGAffineTransform t = over && over.modalPresentationStyle == UIModalPresentationFullScreen ? over.view.transform
        : MPDemoRoot().view.transform;
    CGFloat angle = atan2(t.b, t.a);
    if (fabs(angle) < 0.01) return img;
    CGSize s = img.size, out = fabs(sin(angle)) > 0.5 ? CGSizeMake(s.height, s.width) : s;
    UIGraphicsBeginImageContextWithOptions(out, YES, img.scale);
    CGContextRef c = UIGraphicsGetCurrentContext();
    CGContextTranslateCTM(c, out.width / 2, out.height / 2);
    CGContextRotateCTM(c, -angle);
    [img drawInRect:CGRectMake(-s.width / 2, -s.height / 2, s.width, s.height)];
    UIImage *turned = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    return turned;
}

static void MPDemoShoot(NSString *name)
{
    if ([UIApplication sharedApplication].applicationState != UIApplicationStateActive) {
        MPDemoLog(@"FAILED %@: the app is not in front", name);
        gFailures++;
        return;
    }
    UIImage *img = MPDemoUpright(MPDemoRender());
    NSString *file = [NSString stringWithFormat:@"%@-%@.png", gPrefix, name];
    if ([UIImagePNGRepresentation(img) writeToFile:MPDemoFile(file) atomically:YES]) {
        gShots++;
        MPDemoLog(@"saved %@ %.0fx%.0f", file, img.size.width * img.scale, img.size.height * img.scale);
    } else {
        MPDemoLog(@"FAILED to write %@", file);
        gFailures++;
    }
}

// wait, take the picture, go on
static void MPDemoPicture(NSString *name, double least, double most, MPDemoReady ready, dispatch_block_t next)
{
    MPDemoWait(name, least, most, ready, ^{
        MPDemoShoot(name);
        next();
    });
}

#pragma mark steps

static void MPDemoFinish(void)
{
    NSString *result = [NSString stringWithFormat:@"%@ shots=%d failures=%d\n", gFailures ? @"FAILED" : @"OK", gShots, gFailures];
    MPDemoLog(@"end: %@", result);
    [result writeToFile:MPDemoFile(@"tour.done") atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    [UIApplication sharedApplication].idleTimerDisabled = NO;
    [[MPPlayback shared] pause];
    [[[UIAlertView alloc] initWithTitle:@"Demo tour finished" message:result delegate:nil
                      cancelButtonTitle:@"OK" otherButtonTitles:nil] show];
}

static void MPDemoRun(NSUInteger at)
{
    if (at >= [gSteps count]) { MPDemoFinish(); return; }
    MPDemoStep step = [gSteps objectAtIndex:at];
    @try {
        step(^{ MPDemoAfter(0.3, ^{ MPDemoRun(at + 1); }); });
    } @catch (NSException *e) {
        MPDemoLog(@"FAILED step %lu: %@ %@", (unsigned long)at, e.name, e.reason);
        gFailures++;
        MPDemoRun(at + 1);
    }
}

static void MPDemoFetch(NSString *path, void (^done)(NSArray *items))
{
    MPFetchPage(path, 0, 100, ^(NSArray *items, NSArray *raw, long total, NSString *error) {
        if (![items count]) {
            MPDemoLog(@"FAILED request: %@", path);
            gFailures++;
        }
        done(items ?: [NSArray array]);
    });
}

static NSString *MPDemoAlbum(NSString *key, BOOL tracks)
{
    return [NSString stringWithFormat:@"/library/metadata/%@%@", key, tracks ? @"/children" : @""];
}

// albums and two single tracks, so that "Downloads" has every section
static void MPDemoDownload(dispatch_block_t next)
{
    MPDemoFetch(MPDemoAlbum(ALBUM_KEY, NO), ^(NSArray *a) {
        for (NSDictionary *d in a) [[MPDownloads shared] download:d];
        MPDemoFetch(MPDemoAlbum(OTHER_ALBUM_KEY, NO), ^(NSArray *b) {
            for (NSDictionary *d in b) [[MPDownloads shared] download:d];
            MPDemoFetch(MPDemoAlbum(@"92000013", YES), ^(NSArray *t) {
                for (NSUInteger i = 0; i < MIN(2u, [t count]); i++) [[MPDownloads shared] download:[t objectAtIndex:i]];
                MPDemoWait(@"downloads", 5, 420, ^BOOL {
                    NSArray *all = [[MPDownloads shared] allTracks];
                    return [all count] >= 14 && [[[MPDownloads shared] playable:all] count] == [all count];
                }, next);
            });
        });
    });
}

static void MPDemoBuild(void)
{
    MPPlayback *p = [MPPlayback shared];
    void (^add)(MPDemoStep) = ^(MPDemoStep s) { [gSteps addObject:[s copy]]; };
    add(^(dispatch_block_t next) {
        MPDemoWait(@"the demonstration server", 2, 60,
                   ^BOOL { return [MPConnection shared].server && [MPConnection shared].section; }, next);
    });
    // something is playing, so that the pages have their mini player
    add(^(dispatch_block_t next) {
        MPDemoFetch(MPDemoAlbum(ALBUM_KEY, YES), ^(NSArray *tracks) {
            if ([tracks count] < 4) { next(); return; }
            [p playTracks:tracks index:3];                 // track 4 has timed lyrics
            MPDemoFetch(MPDemoAlbum(@"92000010", YES), ^(NSArray *more) {
                [p addToQueue:more];
                next();
            });
        });
    });
    add(^(dispatch_block_t next) {
        MPDemoSelect(0);
        MPDemoPicture(@"01-home", 8, 60, ^BOOL { return MPDemoRows(MPDemoTop()) >= 3; }, next);
    });
    add(^(dispatch_block_t next) {
        MPDemoSelect(4);
        MPDemoPicture(@"02-albums", 4, 40, ^BOOL { return MPDemoRows(MPDemoTop()) > 0; }, next);
    });
    add(^(dispatch_block_t next) {
        MPDemoFetch(MPDemoAlbum(ALBUM_KEY, NO), ^(NSArray *a) {
            if ([a count]) [MPDemoContent() pushViewController:MPControllerFor([a objectAtIndex:0]) animated:NO];
            MPDemoPicture(@"03-album", 4, 40, ^BOOL { return MPDemoRows(MPDemoTop()) > 0; }, next);
        });
    });
    add(^(dispatch_block_t next) {
        MPDemoFetch(MPDemoAlbum(ALBUM_KEY, YES), ^(NSArray *tracks) {
            NSString *artist = [tracks count] ? [[tracks objectAtIndex:0] objectForKey:@"gk"] : nil;
            MPDemoFetch(MPDemoAlbum(artist, NO), ^(NSArray *a) {
                if ([a count]) [MPDemoContent() pushViewController:MPControllerFor([a objectAtIndex:0]) animated:NO];
                MPDemoPicture(@"14-artist", 5, 40, ^BOOL { return MPDemoRows(MPDemoTop()) > 0; }, next);
            });
        });
    });
    add(^(dispatch_block_t next) {
        MPDemoSelect(2);
        MPDemoPicture(@"15-songs", 4, 40, ^BOOL { return MPDemoRows(MPDemoTop()) > 0; }, next);
    });
    add(^(dispatch_block_t next) {
        [[NSNotificationCenter defaultCenter] postNotificationName:MPShowNowPlayingNotification object:nil];
        MPDemoWait(@"playback", 3, 40, ^BOOL { return p.playing && ![p buffering] && [p positionMs] > 0; }, ^{
            [p seekTo:[[[p currentTrack] objectForKey:@"dur"] longLongValue] * 38 / 100];
            MPDemoPicture(@"04-now-playing", 4, 40, ^BOOL { return p.playing && ![p buffering]; }, next);
        });
    });
    add(^(dispatch_block_t next) {
        BOOL column = MPDemoColumn();
        UIViewController *np = column ? [MPDemoRoot() valueForKey:@"_panel"]
            : [(UINavigationController *)MPDemoRoot().presentedViewController topViewController];
        MPDemoSend(np, @"toggleLyrics");
        MPDemoPicture(@"05-lyrics", 4, 30, ^BOOL { return [np valueForKey:@"_lyrics"] != nil; }, ^{
            MPDemoSend(np, @"toggleLyrics");
            if (column) {                               // the queue is already in the picture of "Now Playing"
                MPDemoSend(np, @"expand");
                MPDemoWait(@"full screen", 3, 30, ^BOOL { return MPDemoRoot().presentedViewController != nil; }, ^{
                    UIViewController *full = MPDemoRoot().presentedViewController;
                    MPDemoPicture(@"16-full-screen", 4, 30, ^BOOL { return [full valueForKey:@"_lyrics"] != nil; }, ^{
                        [MPDemoRoot() dismissViewControllerAnimated:NO completion:nil];
                        next();
                    });
                });
                return;
            }
            MPDemoSend(np, @"queue");
            MPDemoPicture(@"06-queue", 3, 30, nil, ^{
                [MPDemoRoot() dismissViewControllerAnimated:NO completion:nil];
                next();
            });
        });
    });
    add(^(dispatch_block_t next) {
        MPDemoSelect(8);
        [MPDemoContent() pushViewController:[MPEqualizerController new] animated:NO];
        MPDemoPicture(@"07-equalizer", 3, 20, nil, next);
    });
    add(^(dispatch_block_t next) {
        MPDemoSelect(11);
        MPDemoPicture(@"08-history", 4, 40, ^BOOL { return MPDemoRows(MPDemoTop()) > 3; }, next);
    });
    add(^(dispatch_block_t next) {
        MPDemoSend(MPDemoTop(), @"stats");
        MPDemoPicture(@"09-statistics", 5, 60, ^BOOL { return [MPDemoTop() valueForKey:@"_data"] != nil; }, next);
    });
    add(^(dispatch_block_t next) {
        MPDemoSelect(9);
        MPDemoPicture(@"10-genres", 3, 30, ^BOOL { return MPDemoRows(MPDemoTop()) > 0; }, next);
    });
    if (!MPDemoPad())                                  // on the iPad the menu is in every picture
        add(^(dispatch_block_t next) {
            MPDemoSelect(0);
            MPDemoWait(@"home", 4, 40, ^BOOL { return MPDemoRows(MPDemoTop()) >= 3; }, ^{
                MPDemoSend(MPDemoRoot(), @"toggleMenu");
                MPDemoPicture(@"11-menu", 2, 20, nil, ^{
                    MPDemoSend(MPDemoRoot(), @"closeMenu");
                    next();
                });
            });
        });
    add(^(dispatch_block_t next) { MPDemoDownload(next); });
    add(^(dispatch_block_t next) {
        MPDemoSelect(7);
        MPDemoPicture(@"12-downloads", 4, 30, ^BOOL { return MPDemoRows(MPDemoTop()) > 0; }, ^{
            UIViewController *v = MPDemoTop();
            UISearchBar *bar = [v valueForKey:@"_bar"];
            bar.text = @"paper";
            ((void (*)(id, SEL, id, id))objc_msgSend)(v, @selector(searchBar:textDidChange:), bar, bar.text);
            MPDemoPicture(@"13-downloads-search", 3, 30, ^BOOL { return MPDemoRows(v) > 0; }, next);
        });
    });
}

// private call, fine here: this variant is never published. An iPad lying flat on a table keeps what it is given.
static void MPDemoTurn(UIInterfaceOrientation o)
{
    UIDevice *d = [UIDevice currentDevice];
    SEL set = NSSelectorFromString(@"setOrientation:");
    if ([d respondsToSelector:set]) ((void (*)(id, SEL, NSInteger))objc_msgSend)(d, set, o);
    [UIViewController attemptRotationToDeviceOrientation];
}

// the menu says "PLX6amp Demo", the pictures are of PLX6amp
static void MPDemoName(void)
{
    UITableViewController *menu = [MPDemoRoot() valueForKey:@"_menu"];
    for (UIView *v in menu.tableView.tableHeaderView.subviews)
        if ([v isKindOfClass:[UILabel class]]) ((UILabel *)v).text = @"PLX6amp";
}

// iPhone and iPod: one pass. iPad: the whole tour in landscape, then in portrait.
static void MPDemoStart(void)
{
    [[UIApplication sharedApplication] setStatusBarHidden:YES withAnimation:UIStatusBarAnimationNone];
    [UIApplication sharedApplication].idleTimerDisabled = YES;
    MPDemoName();
    gSteps = [NSMutableArray array];
    MPDemoLog(@"tour: %@ %@, screen %@ at %.0fx", [UIDevice currentDevice].model, [UIDevice currentDevice].systemVersion,
              NSStringFromCGSize([UIScreen mainScreen].bounds.size), [UIScreen mainScreen].scale);
    if (!MPDemoPad()) {
        gPrefix = @"iphone";
        MPDemoBuild();
    } else {
        for (int pass = 0; pass < 2; pass++) {
            UIInterfaceOrientation want = pass ? UIInterfaceOrientationPortrait : UIInterfaceOrientationLandscapeRight;
            [gSteps addObject:[^(dispatch_block_t next) {
                MPDemoTurn(want);
                MPDemoAfter(2, ^{
                    BOOL wide = UIInterfaceOrientationIsLandscape([UIApplication sharedApplication].statusBarOrientation);
                    gPrefix = wide ? @"ipad-landscape" : @"ipad-portrait";
                    if (wide != UIInterfaceOrientationIsLandscape(want)) {
                        MPDemoLog(@"FAILED to turn: lay the iPad flat, or hold it the other way, and launch again");
                        gFailures++;
                    }
                    next();
                });
            } copy]];
            MPDemoBuild();
        }
    }
    MPDemoRun(0);
}

#pragma mark - before main

// Every launch starts from the same state. Only this variant's own container is touched: anything unexpected stops here.
__attribute__((constructor)) static void MPDemoPrepare(void)
{
    @autoreleasepool {
        NSString *home = NSHomeDirectory();
        if (![[[NSBundle mainBundle] bundleIdentifier] isEqualToString:DEMO_BUNDLE] ||
            [home rangeOfString:@"/Applications/"].location == NSNotFound) abort();
        NSFileManager *fm = [NSFileManager defaultManager];
        for (NSString *sub in [NSArray arrayWithObjects:@"Documents", @"Library/Caches", @"Library/Application Support", nil]) {
            NSString *dir = [home stringByAppendingPathComponent:sub];
            for (NSString *n in [fm contentsOfDirectoryAtPath:dir error:NULL])
                [fm removeItemAtPath:[dir stringByAppendingPathComponent:n] error:NULL];
        }
        NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
        [d removePersistentDomainForName:DEMO_BUNDLE];
        [d setObject:[NSArray arrayWithObject:MPD_LANG] forKey:@"AppleLanguages"];
        [d setObject:[MPD_LANG isEqualToString:@"en"] ? @"en_GB" : MPD_LANG forKey:@"AppleLocale"];
        [d setObject:MPD_LANG forKey:@"org.example.plx6amp.language"];
        [d setBool:YES forKey:@"eqOn"];
        [d setInteger:5 forKey:@"eqPreset"];            // bass and treble
        [d setInteger:1 forKey:@"statsPeriod"];         // month
        [d setInteger:0 forKey:@"dlQuality"];           // original: the demo server cannot convert
        [d synchronize];
        __block id observer = [[NSNotificationCenter defaultCenter]
            addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:[NSOperationQueue mainQueue]
                    usingBlock:^(NSNotification *n) {
            [[NSNotificationCenter defaultCenter] removeObserver:observer];
            observer = nil;
            MPDemoAfter(1, ^{ MPDemoStart(); });
        }];
    }
}
