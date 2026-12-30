// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
#import "MPLyrics.h"
#import "MPConnection.h"
#import "MPDownloads.h"
#import "MPTheme.h"
#import <CommonCrypto/CommonDigest.h>

#define CACHED_FILES 300                // lyrics of tracks which are not downloaded
#define HOLD_SECONDS 4                  // automatic scrolling waits this long after the finger

static NSString *MPLyricsIn(NSSearchPathDirectory where, NSString *sub)
{
    return [[NSSearchPathForDirectoriesInDomains(where, NSUserDomainMask, YES) objectAtIndex:0]
            stringByAppendingPathComponent:sub];
}

// only paths of the server's streams, with nothing that could change the request
static BOOL MPStreamPath(NSString *path)
{
    static NSCharacterSet *bad;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        bad = [[NSCharacterSet characterSetWithCharactersInString:
                @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789/._-"] invertedSet];
    });
    return [path hasPrefix:@"/library/streams/"] && [path rangeOfCharacterFromSet:bad].location == NSNotFound
        && [path rangeOfString:@".."].location == NSNotFound;
}

@implementation MPLyrics

- (id)initWithData:(NSData *)data
{
    if ((self = [super init])) _lines = mp_lrc_parse([data bytes], [data length]);
    return _lines ? self : nil;
}

- (void)dealloc { mp_lrc_free(_lines); }

+ (NSString *)downloadDir { return MPLyricsIn(NSApplicationSupportDirectory, @"Downloads/lyrics"); }

+ (NSString *)keyFor:(NSDictionary *)t server:(NSString *)sid
{
    NSString *k = [t objectForKey:@"k"];
    if (!sid || !MPSafeKey(k)) return nil;
    const char *u = [[NSString stringWithFormat:@"%@|%@", sid, k] UTF8String];
    unsigned char d[CC_SHA1_DIGEST_LENGTH];
    CC_SHA1(u, (CC_LONG)strlen(u), d);
    NSMutableString *h = [NSMutableString string];
    for (int i = 0; i < CC_SHA1_DIGEST_LENGTH; i++) [h appendFormat:@"%02x", d[i]];
    return h;
}

+ (int)ask:(MPServer *)srv key:(NSString *)key data:(NSData **)out
{
    if (!MPSafeKey(key)) return 0;
    NSString *headers = MPHeaders(srv.token);
    int status = 0;
    id json = MPRequest(@"server (lyrics)", @"GET", [NSString stringWithFormat:@"%@/library/metadata/%@", srv.base, key],
                        headers, 0, &status, NULL);
    if (!json) return status == 404 ? 0 : -1;
    // streamType 4 = lyrics; those with times come first
    NSMutableArray *paths = [NSMutableArray array];
    NSUInteger timed = 0;
    for (id m in MPArray(MPGet(MPGet(json, @"MediaContainer"), @"Metadata")))
        for (id media in MPArray(MPGet(m, @"Media")))
            for (id part in MPArray(MPGet(media, @"Part")))
                for (id st in MPArray(MPGet(part, @"Stream"))) {
                    NSString *path = MPStr(MPGet(st, @"key"));
                    if ([MPStr(MPGet(st, @"streamType")) intValue] != 4 || !MPStreamPath(path)) continue;
                    if ([MPStr(MPGet(st, @"timed")) boolValue] || [MPStr(MPGet(st, @"format")) isEqualToString:@"lrc"]
                        || [MPStr(MPGet(st, @"codec")) isEqualToString:@"lrc"]) [paths insertObject:path atIndex:timed++];
                    else [paths addObject:path];
                }
    for (NSUInteger i = 0; i < [paths count] && i < 3; i++) {
        status = 0;
        NSData *data = MPFetch([srv.base stringByAppendingString:[paths objectAtIndex:i]], headers, NULL, &status);
        if (!data) {
            if (status != 404) return -1;
            continue;
        }
        if ([[MPLyrics alloc] initWithData:data]) { *out = data; return 1; }
    }
    return 0;
}

+ (void)load:(NSDictionary *)t done:(void (^)(MPLyrics *))done
{
    NSString *current = [MPDownloads serverId], *sid = [t objectForKey:@"sid"] ?: current;
    NSString *name = [self keyFor:t server:sid], *k = [t objectForKey:@"k"];
    if (!name) { done(nil); return; }
    MPServer *srv = [sid isEqualToString:current] ? [MPConnection shared].server : nil;
    BOOL downloaded = [[MPDownloads shared] contains:t];
    MPRunNet(^{
        NSString *dir = downloaded ? [MPLyrics downloadDir] : MPLyricsIn(NSCachesDirectory, @"lyrics");
        NSString *path = [dir stringByAppendingPathComponent:name];
        NSFileManager *fm = [NSFileManager defaultManager];
        NSData *data = nil;
        int r = srv ? [MPLyrics ask:srv key:k data:&data] : -1;
        if (r < 0) data = [NSData dataWithContentsOfFile:path];        // the last ones received
        else if (r > 0 || downloaded) {
            // the server's answer is kept; an empty file of a downloaded track says "asked: none"
            [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL];
            if (!downloaded && [[fm contentsOfDirectoryAtPath:dir error:NULL] count] >= CACHED_FILES) {
                [fm removeItemAtPath:dir error:NULL];                   // a small cache: simply started over
                [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL];
            }
            [data ?: [NSData data] writeToFile:path atomically:YES];
        } else [fm removeItemAtPath:path error:NULL];
        MPLyrics *l = [data length] ? [[MPLyrics alloc] initWithData:data] : nil;
        MPMain(^{ done(l); });
    });
}
@end

#pragma mark - view

@interface MPLyricsView () <UITableViewDataSource, UITableViewDelegate>
@end

@implementation MPLyricsView {
    UITableView *_table;
    UIButton *_message;
    MPLyrics *_lyrics;
    int _current;
    BOOL _follow;                       // the current line is still to be brought into view
    CFAbsoluteTime _holdUntil;
    CGFloat _width;
}

- (id)initWithFrame:(CGRect)frame
{
    if ((self = [super initWithFrame:frame])) {
        _current = -1;
        _table = [[UITableView alloc] initWithFrame:self.bounds style:UITableViewStylePlain];
        _table.backgroundColor = [UIColor clearColor];
        _table.separatorStyle = UITableViewCellSeparatorStyleNone;
        _table.indicatorStyle = UIScrollViewIndicatorStyleWhite;
        _table.dataSource = self;
        _table.delegate = self;
        [self addSubview:_table];
        _message = [UIButton buttonWithType:UIButtonTypeCustom];
        _message.titleLabel.font = [UIFont systemFontOfSize:15];
        _message.titleLabel.numberOfLines = 0;
        _message.titleLabel.textAlignment = NSTextAlignmentCenter;
        [_message setTitleColor:MPSubColor() forState:UIControlStateNormal];
        [_message addTarget:self action:@selector(leave) forControlEvents:UIControlEventTouchUpInside];
        [self addSubview:_message];
    }
    return self;
}

- (void)layoutSubviews
{
    [super layoutSubviews];
    _table.frame = _message.frame = self.bounds;
    if (self.bounds.size.width != _width) {          // the height of the lines depends on the width
        _width = self.bounds.size.width;
        [_table reloadData];
        _follow = YES;
    }
}

- (void)leave { if (_close) _close(); }
- (UIFont *)font { return [UIFont boldSystemFontOfSize:_large ? 28 : 16]; }

- (void)show:(MPLyrics *)lyrics message:(NSString *)message
{
    _message.hidden = lyrics != nil;
    _table.hidden = !lyrics;
    [_message setTitle:message forState:UIControlStateNormal];
    if (lyrics == _lyrics) return;
    _lyrics = lyrics;
    _current = -1;
    _follow = NO;
    _holdUntil = 0;
    [_table reloadData];
    _table.contentOffset = CGPointZero;
}

- (NSString *)textAt:(NSInteger)i
{
    mp_lrc *l = _lyrics.lines;
    NSString *s = [NSString stringWithUTF8String:l->line[i].text] ?: @"";
    return [s length] || !l->timed ? s : @"♪";
}

- (void)color:(UITableViewCell *)c at:(NSInteger)i
{
    BOOL timed = _lyrics.lines->timed, on = timed && i == _current;
    c.textLabel.textColor = on ? MPAccentColor() : timed ? MPSubColor() : MPTextColor();
    c.accessibilityTraits = on ? UIAccessibilityTraitSelected : UIAccessibilityTraitNone;
}

- (void)position:(long long)ms
{
    if (!_lyrics || !_lyrics.lines->timed) return;
    int i = mp_lrc_at(_lyrics.lines, ms + 50);
    if (i != _current) {
        int was = _current;
        _current = i;
        for (int k = 0; k < 2; k++) {
            int row = k ? i : was;
            UITableViewCell *c = row < 0 ? nil : [_table cellForRowAtIndexPath:[NSIndexPath indexPathForRow:row inSection:0]];
            if (c) [self color:c at:row];
        }
        _follow = YES;
    }
    if (!_follow || _table.tracking || _table.decelerating || CFAbsoluteTimeGetCurrent() < _holdUntil) return;
    _follow = NO;
    if (_current >= 0 && _current < [_table numberOfRowsInSection:0])
        [_table scrollToRowAtIndexPath:[NSIndexPath indexPathForRow:_current inSection:0]
                      atScrollPosition:UITableViewScrollPositionMiddle animated:YES];
}

- (void)held
{
    _holdUntil = CFAbsoluteTimeGetCurrent() + HOLD_SECONDS;
    _follow = YES;
}
- (void)scrollViewWillBeginDragging:(UIScrollView *)s { [self held]; }
- (void)scrollViewDidEndDragging:(UIScrollView *)s willDecelerate:(BOOL)d { [self held]; }
- (void)scrollViewDidEndDecelerating:(UIScrollView *)s { [self held]; }

- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return _lyrics ? _lyrics.lines->n : 0; }

- (CGFloat)tableView:(UITableView *)tv heightForRowAtIndexPath:(NSIndexPath *)ip
{
    NSString *s = [self textAt:ip.row];
    if (![s length]) return 16;
    CGSize size = [s sizeWithFont:[self font] constrainedToSize:CGSizeMake(MAX(40, tv.bounds.size.width - 20), 2000)
                    lineBreakMode:NSLineBreakByWordWrapping];
    return ceil(size.height) + (_large ? 22 : 12);
}

- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip
{
    UITableViewCell *c = [tv dequeueReusableCellWithIdentifier:@"l"];
    if (!c) {
        c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"l"];
        c.selectionStyle = UITableViewCellSelectionStyleNone;
        c.textLabel.font = [self font];
        c.textLabel.numberOfLines = 0;
        c.textLabel.textAlignment = NSTextAlignmentCenter;
        c.textLabel.backgroundColor = [UIColor clearColor];
    }
    c.textLabel.text = [self textAt:ip.row];
    [self color:c at:ip.row];
    return c;
}

- (void)tableView:(UITableView *)tv willDisplayCell:(UITableViewCell *)c forRowAtIndexPath:(NSIndexPath *)ip
{
    c.backgroundColor = [UIColor clearColor];
}

- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip
{
    if (!_lyrics) return;
    if (!_lyrics.lines->timed) { [self leave]; return; }
    _holdUntil = 0;
    if (_seek) _seek(_lyrics.lines->line[ip.row].ms);
}
@end
