// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
#import "MPLevelling.h"
#import "MPCore.h"
#import "MPTheme.h"

NSString *const MPLevellingChanged = @"MPLevellingChanged";

static int MPSetting(NSString *key, int fallback)
{
    id v = [[NSUserDefaults standardUserDefaults] objectForKey:key];
    return [v respondsToSelector:@selector(intValue)] ? [v intValue] : fallback;
}

static int MPMode(void) { int m = MPSetting(@"gainMode", MP_GAIN_AUTO); return m >= MP_GAIN_OFF && m <= MP_GAIN_AUTO ? m : MP_GAIN_AUTO; }

mp_gain_cfg MPLevellingConfig(void)
{
    mp_gain_cfg c;
    c.mode = MPMode();
    c.preamp_mdb = MPSetting(@"gainPreamp", 0) * 1000;
    // tagged modern recordings are usually turned down by 6 dB or more: the others follow, not to jump out
    c.untagged_mdb = MPSetting(@"gainUntagged", -6) * 1000;
    // a library without any data must not get quieter: nothing is turned down until some has been met
    c.neutral = ![[NSUserDefaults standardUserDefaults] boolForKey:@"gainSeen"];
    return c;
}

void MPLevellingFound(void)
{
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    if ([d boolForKey:@"gainSeen"]) return;
    [d setBool:YES forKey:@"gainSeen"];
    [d synchronize];
}

static NSString *MPModeName(int m)
{
    NSString *const keys[] = { @"gain.off", @"gain.track", @"gain.album", @"gain.auto" };
    return L(keys[m]);
}

NSString *MPLevellingSummary(void) { return MPModeName(MPMode()); }

static const int MPPreamps[] = { 6, 3, 0, -3, -6 };
static const int MPUntagged[] = { 0, -3, -6, -9, -12 };

@implementation MPLevellingController

- (id)init
{
    if ((self = [super initWithStyle:UITableViewStyleGrouped])) self.title = L(@"gain.title");
    return self;
}

- (void)viewDidLoad { [super viewDidLoad]; MPStyleTable(self.tableView); }
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv { return 3; }
- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return s == 0 ? 4 : 5; }

- (NSString *)headerFor:(NSInteger)s
{
    return L(s == 0 ? @"gain.mode" : s == 1 ? @"gain.preamp" : @"gain.untagged");
}

- (UIView *)note:(UITableView *)tv text:(NSString *)text font:(UIFont *)font
{
    CGFloat w = tv.bounds.size.width;
    CGSize size = [text sizeWithFont:font constrainedToSize:CGSizeMake(w - 36, 600)];
    UIView *v = [[UIView alloc] initWithFrame:CGRectMake(0, 0, w, size.height + 14)];
    UILabel *l = MPLabel(CGRectMake(18, 8, w - 36, size.height + 2), font.pointSize, NO, MPSubColor());
    l.font = font;
    l.numberOfLines = 0;
    l.text = text;
    l.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    [v addSubview:l];
    return v;
}

- (UIView *)tableView:(UITableView *)tv viewForHeaderInSection:(NSInteger)s
{
    return [self note:tv text:[self headerFor:s] font:[UIFont boldSystemFontOfSize:14]];
}
- (CGFloat)tableView:(UITableView *)tv heightForHeaderInSection:(NSInteger)s { return 34; }
- (UIView *)tableView:(UITableView *)tv viewForFooterInSection:(NSInteger)s
{
    return s == 2 ? [self note:tv text:L(@"gain.note") font:[UIFont systemFontOfSize:12]] : nil;
}
- (CGFloat)tableView:(UITableView *)tv heightForFooterInSection:(NSInteger)s
{
    if (s != 2) return 8;
    return [L(@"gain.note") sizeWithFont:[UIFont systemFontOfSize:12]
                       constrainedToSize:CGSizeMake(tv.bounds.size.width - 36, 600)].height + 24;
}

- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip
{
    UITableViewCell *c = [tv dequeueReusableCellWithIdentifier:@"g"];
    if (!c) {
        c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"g"];
        c.selectionStyle = UITableViewCellSelectionStyleGray;
        c.textLabel.font = [UIFont boldSystemFontOfSize:15];
    }
    c.backgroundColor = MPRowColor();
    c.textLabel.backgroundColor = [UIColor clearColor];
    c.textLabel.textColor = MPTextColor();
    BOOL on;
    if (ip.section == 0) {
        c.textLabel.text = MPModeName((int)ip.row);
        on = ip.row == MPMode();
    } else {
        int db = ip.section == 1 ? MPPreamps[ip.row] : MPUntagged[ip.row];
        c.textLabel.text = [NSString stringWithFormat:@"%+d dB", db];
        on = db == MPSetting(ip.section == 1 ? @"gainPreamp" : @"gainUntagged", ip.section == 1 ? 0 : -6);
    }
    c.accessoryType = on ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    return c;
}

- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip
{
    [tv deselectRowAtIndexPath:ip animated:YES];
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    if (ip.section == 0) [d setInteger:ip.row forKey:@"gainMode"];
    else if (ip.section == 1) [d setInteger:MPPreamps[ip.row] forKey:@"gainPreamp"];
    else [d setInteger:MPUntagged[ip.row] forKey:@"gainUntagged"];
    [d synchronize];
    [[NSNotificationCenter defaultCenter] postNotificationName:MPLevellingChanged object:nil];
    [tv reloadData];
}

- (BOOL)shouldAutorotateToInterfaceOrientation:(UIInterfaceOrientation)o
{
    return UI_USER_INTERFACE_IDIOM() == UIUserInterfaceIdiomPad || o == UIInterfaceOrientationPortrait;
}
@end
