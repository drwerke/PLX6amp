// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
// A paginated list that can be entered anywhere: the rows exist from the start, pages are requested when they come on
// screen, and lists sorted by title get the alphabet index, with positions taken from the server.
#import "MPBrowse.h"
#import "MPConnection.h"
#import "MPCore.h"
#import "MPLanguage.h"
#import "MPRow.h"
#import "MPTheme.h"
#include "mp_index.h"

#define PAGE 100
#define INDEX_MIN 30        // shorter lists do not need an index

@implementation MPIndexedController {
    NSMutableArray *_all;           // items, NSNull where the page has not arrived
    NSMutableIndexSet *_asked;      // pages requested or loaded
    mp_index _ix;
    NSArray *_letters;              // nil = no index: one plain section
    int _round;
    BOOL _scheduled, _indexAsked, _loaded;
    NSString *_failure;
    UIButton *_bottom;
}

- (void)forget
{
    _round++;
    _all = [NSMutableArray array];
    _asked = [NSMutableIndexSet indexSet];
    _letters = nil;
    _ix.n = 0;
    _indexAsked = _loaded = NO;
    _failure = nil;
}

- (id)initWithPath:(NSString *)path title:(NSString *)title
{
    if ((self = [super initWithPath:path title:title])) [self forget];
    return self;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    _bottom = [UIButton buttonWithType:UIButtonTypeCustom];
    _bottom.frame = CGRectMake(0, 0, self.view.bounds.size.width, 60);
    _bottom.titleLabel.font = [UIFont systemFontOfSize:14];
    _bottom.titleLabel.numberOfLines = 2;
    _bottom.titleLabel.textAlignment = NSTextAlignmentCenter;
    [_bottom setTitleColor:MPSubColor() forState:UIControlStateNormal];
    [_bottom addTarget:self action:@selector(retry) forControlEvents:UIControlEventTouchUpInside];
    self.tableView.tableFooterView = _bottom;
    self.tableView.sectionIndexColor = MPSubColor();
    self.tableView.sectionIndexTrackingBackgroundColor = [UIColor colorWithWhite:0.3 alpha:0.5];
    [self updateBottom];
}

- (void)updateBottom
{
    NSString *t = _failure ? [NSString stringWithFormat:@"%@\n%@", _failure, L(@"tapRetry")]
                : ![_all count] ? (_loaded ? L(@"empty") : L(@"loading")) : @"";
    [_bottom setTitle:t forState:UIControlStateNormal];
}

- (void)retry
{
    if (!_failure) return;
    _failure = nil;
    [self updateBottom];
    if (![_all count]) [self load];
    else [self loadVisible];
}

- (void)load { [self loadPage:0]; }

- (void)connectionReady
{
    if (![_all count]) [self load];
    else if (_failure) [self retry];
}

- (void)resetPath:(NSString *)path
{
    [self forget];
    [super resetPath:path];             // reloads the empty table and calls load
    [self updateBottom];
}

- (long)total { return (long)[_all count]; }

- (void)loadPage:(NSUInteger)page
{
    if ([_asked containsIndex:page]) return;
    NSString *path = [self resolvedPath];
    if ([path rangeOfString:@"{s}"].location != NSNotFound) {
        _failure = [MPConnection shared].status;
        [self updateBottom];
        return;
    }
    [_asked addIndex:page];
    int round = _round;
    __weak MPIndexedController *weak = self;
    MPFetchPage(path, page * PAGE, PAGE, ^(NSArray *items, NSArray *raw, long total, NSString *error) {
        MPIndexedController *me = weak;
        if (me && round == me->_round) [me page:page items:items total:total error:error];
    });
}

- (void)page:(NSUInteger)page items:(NSArray *)items total:(long)total error:(NSString *)error
{
    if (!items) {
        [_asked removeIndex:page];
        _failure = error ?: L(@"err.generic");
        [self updateBottom];
        return;
    }
    _failure = nil;
    _loaded = YES;
    NSUInteger start = page * PAGE;
    if (total <= 0) total = (long)(start + [items count]);
    if (total != (long)[_all count]) {                 // first answer, or the library changed: positions are new
        while ((long)[_all count] > total) [_all removeLastObject];
        while ((long)[_all count] < total) [_all addObject:[NSNull null]];
        _letters = nil;
        _ix.n = 0;
        _indexAsked = NO;
    }
    for (NSUInteger i = 0; i < [items count] && start + i < [_all count]; i++)
        [_all replaceObjectAtIndex:start + i withObject:[items objectAtIndex:i]];
    [self updateBottom];
    [self.tableView reloadData];
    if (!_indexAsked) [self askIndex];
}

#pragma mark - index

- (void)askIndex
{
    NSString *path = [self resolvedPath];
    NSRange all = [path rangeOfString:@"/all?type="];
    if ([_all count] < INDEX_MIN || all.location == NSNotFound) return;
    int type = [[path substringFromIndex:NSMaxRange(all)] intValue];
    // only for whole lists: a filtered one has positions of its own
    if (![[path substringFromIndex:NSMaxRange(all)] isEqualToString:[NSString stringWithFormat:@"%d&sort=titleSort", type]]) return;
    MPServer *srv = [MPConnection shared].server;
    if (!srv) return;
    _indexAsked = YES;
    int round = _round;
    NSString *section = [srv.base stringByAppendingString:[path substringToIndex:all.location]];
    NSString *headers = MPHeaders(srv.token);
    __weak MPIndexedController *weak = self;
    MPRunNet(^{
        NSArray *entries = nil;
        // the specification names the endpoint "firstCharacters", but a real server answers 404 to that and serves
        // "firstCharacter": that one first
        for (NSString *name in [NSArray arrayWithObjects:@"firstCharacter", @"firstCharacters", nil]) {
            id json = MPRequest(@"server (index)", @"GET", [NSString stringWithFormat:@"%@/%@?type=%d", section, name, type],
                                headers, 0, NULL, NULL);
            entries = MPArray(MPGet(MPGet(json, @"MediaContainer"), @"Directory"));
            if ([entries count]) break;
        }
        MPMain(^{
            MPIndexedController *me = weak;
            if (me && round == me->_round) [me index:entries];
        });
    });
}

- (void)index:(NSArray *)entries
{
    int n = (int)[entries count];
    if (n < 2 || n > MP_INDEX_MAX) return;
    long sizes[MP_INDEX_MAX];
    NSMutableArray *letters = [NSMutableArray arrayWithCapacity:n];
    for (int i = 0; i < n; i++) {
        id e = [entries objectAtIndex:i];
        sizes[i] = [MPStr(MPGet(e, @"size")) intValue];
        NSString *t = MPStr(MPGet(e, @"title"));
        [letters addObject:[t length] ? t : @"#"];
    }
    if (!mp_index_build(&_ix, sizes, n, (long)[_all count])) return;       // does not match the list: no index
    _letters = letters;
    [self.tableView reloadData];
}

#pragma mark - table

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv { return _letters ? _ix.n : 1; }

- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s
{
    return _letters ? _ix.first[s + 1] - _ix.first[s] : (NSInteger)[_all count];
}

- (NSUInteger)positionOf:(NSIndexPath *)ip { return (_letters ? _ix.first[ip.section] : 0) + ip.row; }

- (NSDictionary *)itemAt:(NSIndexPath *)ip
{
    NSUInteger i = [self positionOf:ip];
    id d = i < [_all count] ? [_all objectAtIndex:i] : nil;
    return d == [NSNull null] ? nil : d;
}

// the loaded items of one section, in order
- (NSArray *)itemsInSection:(NSInteger)s
{
    NSMutableArray *a = [NSMutableArray array];
    NSUInteger from = _letters ? _ix.first[s] : 0, to = _letters ? (NSUInteger)_ix.first[s + 1] : [_all count];
    for (NSUInteger i = from; i < to && i < [_all count]; i++)
        if ([_all objectAtIndex:i] != [NSNull null]) [a addObject:[_all objectAtIndex:i]];
    return a;
}

- (NSArray *)runFrom:(NSDictionary *)item max:(NSUInteger)max at:(long *)at
{
    NSUInteger i = [_all indexOfObjectIdenticalTo:item];
    if (i == NSNotFound) return nil;
    NSMutableArray *a = [NSMutableArray array];
    *at = (long)i;
    for (; i < [_all count] && [a count] < max && [_all objectAtIndex:i] != [NSNull null]; i++)
        [a addObject:[_all objectAtIndex:i]];
    return a;
}

- (NSArray *)sectionIndexTitlesForTableView:(UITableView *)tv { return _letters; }
- (NSInteger)tableView:(UITableView *)tv sectionForSectionIndexTitle:(NSString *)title atIndex:(NSInteger)index { return index; }

- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip
{
    UITableViewCell *c = [super tableView:tv cellForRowAtIndexPath:ip];
    if (![self itemAt:ip])
        [(MPRow *)c setTitle:@"…" subtitle:nil detail:nil thumb:nil number:nil placeholder:@"disc" current:NO];
    return c;
}

- (void)tableView:(UITableView *)tv willDisplayCell:(UITableViewCell *)cell forRowAtIndexPath:(NSIndexPath *)ip
{
    cell.backgroundColor = MPRowColor();
    // a short delay: dragging along the index must not request every page it passes
    if (!_scheduled) {
        _scheduled = YES;
        [self performSelector:@selector(loadVisible) withObject:nil afterDelay:0.15
                      inModes:[NSArray arrayWithObject:NSRunLoopCommonModes]];
    }
}

- (void)loadVisible
{
    _scheduled = NO;
    if (_failure) return;                       // after a failure only the button asks again
    for (NSIndexPath *ip in [self.tableView indexPathsForVisibleRows]) {
        NSUInteger i = [self positionOf:ip];
        [self loadPage:i / PAGE];
        if (i % PAGE >= PAGE - 20 && i + 20 < [_all count]) [self loadPage:i / PAGE + 1];
    }
}
@end
