// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
#import "MPGenres.h"
#import "MPConnection.h"
#import "MPCore.h"
#import "MPLanguage.h"
#import "MPRadio.h"
#import "MPTheme.h"

// the albums of one genre or decade, with a button that plays their tracks in random order
@interface MPTagController : MPIndexedController
@property (nonatomic, copy) NSString *shufflePath;
@property (nonatomic, strong) NSDictionary *radio;      // genres only: what the radio starts from
@end

@implementation MPTagController
- (void)viewDidLoad
{
    [super viewDidLoad];
    CGFloat w = self.view.bounds.size.width;
    UIView *h = [[UIView alloc] initWithFrame:CGRectMake(0, 0, w, 56)];
    h.backgroundColor = MPBackColor();
    UIButton *b = MPBigButton(L(@"shuffle"), YES);
    b.frame = CGRectMake(10, 9, w - 20, 38);
    b.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    [b addTarget:self action:@selector(random:) forControlEvents:UIControlEventTouchUpInside];
    [h addSubview:b];
    self.tableView.tableHeaderView = h;
    if (_radio)
        self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:L(@"radio.name")
            style:UIBarButtonItemStyleBordered target:self action:@selector(startRadio)];
}

- (void)startRadio { MPRadioStart(_radio); }
- (void)random:(UIButton *)b { MPStartRandom(_shufflePath, NO, b); }
@end

@implementation MPTagsController {
    NSString *_field, *_note;
    NSArray *_values;               // pairs: value for the filter, title
    UIButton *_bottom;
    BOOL _loading;
}

- (id)initWithField:(NSString *)field
{
    if ((self = [super initWithStyle:UITableViewStylePlain])) {
        _field = [field copy];
        _values = [NSArray array];
        self.title = L([field isEqualToString:@"genre"] ? @"menu.genres" : @"menu.decades");
    }
    return self;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.tableView.rowHeight = 46;
    _bottom = [UIButton buttonWithType:UIButtonTypeCustom];
    _bottom.frame = CGRectMake(0, 0, self.view.bounds.size.width, 60);
    _bottom.titleLabel.font = [UIFont systemFontOfSize:14];
    _bottom.titleLabel.numberOfLines = 2;
    _bottom.titleLabel.textAlignment = NSTextAlignmentCenter;
    [_bottom setTitleColor:MPSubColor() forState:UIControlStateNormal];
    [_bottom addTarget:self action:@selector(load) forControlEvents:UIControlEventTouchUpInside];
    self.tableView.tableFooterView = _bottom;
    [self load];
}

- (void)connectionReady { if (![_values count]) [self load]; }

- (void)show:(NSString *)note
{
    _note = [note copy];
    [_bottom setTitle:_note forState:UIControlStateNormal];
    [self.tableView reloadData];
}

- (void)load
{
    if (_loading || [_values count]) return;
    MPServer *srv = [MPConnection shared].server;
    NSString *section = [MPConnection shared].section;
    if (!srv || !section) { [self show:[NSString stringWithFormat:@"%@\n%@", [MPConnection shared].status, L(@"tapRetry")]]; return; }
    _loading = YES;
    [self show:L(@"loading")];
    NSString *url = [srv.base stringByAppendingFormat:@"/library/sections/%@/%@?type=9", section, _field];
    NSString *headers = MPHeaders(srv.token), *field = _field;
    __weak MPTagsController *weak = self;
    MPRunNet(^{
        NSString *error = nil;
        int status = 0;
        id json = MPRequest(@"server (filters)", @"GET", url, headers, 0, &status, &error);
        NSMutableArray *values = [NSMutableArray array];
        NSString *mark = [field stringByAppendingString:@"="];
        for (id e in MPArray(MPGet(MPGet(json, @"MediaContainer"), @"Directory"))) {
            NSString *key = MPStr(MPGet(e, @"key")), *title = MPStr(MPGet(e, @"title"));
            NSRange r = [key rangeOfString:mark];               // some servers answer with a whole path
            if (r.location != NSNotFound) key = [key substringFromIndex:NSMaxRange(r)];
            if (MPSafeKey(key) && [title length]) [values addObject:[NSArray arrayWithObjects:key, title, nil]];
        }
        MPMain(^{
            MPTagsController *me = weak;
            if (!me) return;
            me->_loading = NO;
            if (json) me->_values = values;
            else if (!status) [[MPConnection shared] reconnect];
            [me show:!json ? [NSString stringWithFormat:@"%@\n%@", error ?: L(@"err.generic"), L(@"tapRetry")]
                           : [values count] ? @"" : L(@"empty")];
        });
    });
}

- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return [_values count]; }

- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip
{
    UITableViewCell *c = [tv dequeueReusableCellWithIdentifier:@"v"];
    if (!c) {
        c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"v"];
        c.selectionStyle = UITableViewCellSelectionStyleGray;
        c.textLabel.font = [UIFont boldSystemFontOfSize:15];
        c.textLabel.textColor = MPTextColor();
        c.textLabel.backgroundColor = [UIColor clearColor];
    }
    c.textLabel.text = [[_values objectAtIndex:ip.row] objectAtIndex:1];
    return c;
}

- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip
{
    [tv deselectRowAtIndexPath:ip animated:YES];
    NSArray *v = [_values objectAtIndex:ip.row];
    NSString *value = [v objectAtIndex:0];
    MPTagController *c = [[MPTagController alloc] initWithPath:[NSString stringWithFormat:
        @"/library/sections/{s}/all?type=9&%@=%@&sort=titleSort", _field, value] title:[v objectAtIndex:1]];
    // tracks carry neither: the filter is on the album they belong to
    c.shufflePath = [NSString stringWithFormat:@"/library/sections/{s}/all?type=10&album.%@=%@&sort=addedAt", _field, value];
    if ([_field isEqualToString:@"genre"])
        c.radio = [NSDictionary dictionaryWithObjectsAndKeys:@"genre", @"type", value, @"k", [v objectAtIndex:1], @"t", nil];
    [self.navigationController pushViewController:c animated:YES];
}
@end
