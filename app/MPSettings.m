// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
#import "MPSettings.h"
#import "MPConnection.h"
#import "MPDownloadsUI.h"
#import "MPImages.h"
#import "MPLanguage.h"
#import "MPLevelling.h"
#import "MPRadio.h"
#import "MPEqualizer.h"
#import "MPPlayback.h"
#import "MPTheme.h"
#include "mp_fmt.h"

static UITableViewCell *MPCell(UITableView *tv, NSString *text, NSString *detail)
{
    UITableViewCell *c = [tv dequeueReusableCellWithIdentifier:@"s"];
    if (!c) {
        c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"s"];
        c.selectionStyle = UITableViewCellSelectionStyleGray;
        c.textLabel.font = [UIFont boldSystemFontOfSize:15];
        c.detailTextLabel.font = [UIFont systemFontOfSize:14];
        c.textLabel.adjustsFontSizeToFitWidth = c.detailTextLabel.adjustsFontSizeToFitWidth = YES;     // long translations
    }
    c.backgroundColor = MPRowColor();
    c.textLabel.backgroundColor = c.detailTextLabel.backgroundColor = [UIColor clearColor];
    c.textLabel.textColor = MPTextColor();
    c.detailTextLabel.textColor = MPSubColor();
    c.textLabel.text = text;
    c.detailTextLabel.text = detail;
    c.accessoryType = UITableViewCellAccessoryNone;
    return c;
}

// section headers and notes readable on the dark background
static UIView *MPNote(UITableView *tv, NSString *text, BOOL header)
{
    if (![text length]) return nil;
    CGFloat w = tv.bounds.size.width;
    UILabel *l = MPLabel(CGRectMake(18, header ? 8 : 4, w - 36, 20), header ? 14 : 12, header, MPSubColor());
    l.numberOfLines = 0;
    l.text = text;
    l.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    CGSize s = [text sizeWithFont:l.font constrainedToSize:CGSizeMake(w - 36, 400)];
    l.frame = CGRectMake(18, header ? 8 : 4, w - 36, s.height + 2);
    UIView *v = [[UIView alloc] initWithFrame:CGRectMake(0, 0, w, s.height + (header ? 14 : 12))];
    [v addSubview:l];
    return v;
}

static CGFloat MPNoteHeight(UITableView *tv, NSString *text)
{
    if (![text length]) return 8;
    return [text sizeWithFont:[UIFont systemFontOfSize:12] constrainedToSize:CGSizeMake(tv.bounds.size.width - 36, 600)].height + 14;
}

static BOOL MPPad(void) { return UI_USER_INTERFACE_IDIOM() == UIUserInterfaceIdiomPad; }

#pragma mark - diagnostics

@interface MPDiagController : UIViewController
@end
@implementation MPDiagController
- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = L(@"settings.diag");
    UITextView *t = [[UITextView alloc] initWithFrame:self.view.bounds];
    t.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    t.editable = NO;
    t.backgroundColor = MPBackColor();
    t.textColor = MPTextColor();
    t.indicatorStyle = UIScrollViewIndicatorStyleWhite;
    t.font = [UIFont fontWithName:@"Courier" size:11];
    t.text = [NSString stringWithFormat:@"%@\n\n%@", [[MPPlayback shared] statsText], MPDiagText()];
    [self.view addSubview:t];
}
- (BOOL)shouldAutorotateToInterfaceOrientation:(UIInterfaceOrientation)o { return MPPad() || o == UIInterfaceOrientationPortrait; }
@end

#pragma mark - licences

// A long text as one table row per paragraph: only the visible ones are drawn, so the GPL scrolls smoothly on a 3GS.
@interface MPTextController : UITableViewController
@property (nonatomic, copy) NSString *file;      // name of a file in the bundle
@end

@implementation MPTextController {
    NSArray *_paragraphs;
    CGFloat _width;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    MPStyleTable(self.tableView);
    self.tableView.separatorStyle = UITableViewCellSeparatorStyleNone;
    self.tableView.allowsSelection = NO;
    NSString *path = [[[NSBundle mainBundle] bundlePath] stringByAppendingPathComponent:_file];
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL] ?: @"";
        NSMutableArray *out = [NSMutableArray array];
        for (NSString *block in [text componentsSeparatedByString:@"\n\n"]) {
            // hard-wrapped lines are joined, so that the text reflows on a narrow screen
            NSMutableString *p = [NSMutableString string];
            for (NSString *line in [block componentsSeparatedByString:@"\n"]) {
                NSString *l = [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
                if (![l length] || [l hasPrefix:@"```"]) continue;
                BOOL item = [l hasPrefix:@"- "] || [l hasPrefix:@"|"] || [l hasPrefix:@"#"];
                if ([p length]) [p appendString:item ? @"\n" : @" "];
                [p appendString:l];
            }
            if ([p length]) [out addObject:p];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            _paragraphs = out;
            [self.tableView reloadData];
        });
    });
}

- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return [_paragraphs count]; }
- (CGFloat)tableView:(UITableView *)tv heightForRowAtIndexPath:(NSIndexPath *)ip
{
    return [[_paragraphs objectAtIndex:ip.row] sizeWithFont:[UIFont systemFontOfSize:12]
        constrainedToSize:CGSizeMake(tv.bounds.size.width - 20, 2000)].height + 10;
}
- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip
{
    UITableViewCell *c = [tv dequeueReusableCellWithIdentifier:@"t"];
    if (!c) {
        c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"t"];
        c.textLabel.font = [UIFont systemFontOfSize:12];
        c.textLabel.numberOfLines = 0;
        c.textLabel.textColor = MPTextColor();
        c.textLabel.backgroundColor = MPBackColor();
    }
    c.textLabel.text = [_paragraphs objectAtIndex:ip.row];
    return c;
}
- (void)tableView:(UITableView *)tv willDisplayCell:(UITableViewCell *)c forRowAtIndexPath:(NSIndexPath *)ip { c.backgroundColor = MPBackColor(); }
- (void)viewDidLayoutSubviews
{
    [super viewDidLayoutSubviews];
    if (_width != self.tableView.bounds.size.width) { _width = self.tableView.bounds.size.width; [self.tableView reloadData]; }
}
- (BOOL)shouldAutorotateToInterfaceOrientation:(UIInterfaceOrientation)o { return MPPad() || o == UIInterfaceOrientationPortrait; }
@end

@interface MPLicensesController : UITableViewController
@end

@implementation MPLicensesController
- (id)init
{
    if ((self = [super initWithStyle:UITableViewStyleGrouped])) self.title = L(@"settings.licenses");
    return self;
}
- (void)viewDidLoad { [super viewDidLoad]; MPStyleTable(self.tableView); }
- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return 3; }
- (NSString *)titleAt:(NSInteger)row
{
    NSString *const keys[] = { @"licenses.gpl", @"licenses.exception", @"licenses.thirdParty" };
    return L(keys[row]);
}
- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip
{
    UITableViewCell *c = MPCell(tv, [self titleAt:ip.row], nil);
    c.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    return c;
}
- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip
{
    [tv deselectRowAtIndexPath:ip animated:YES];
    NSString *const files[] = { @"LICENSE", @"LICENSE-EXCEPTION", @"THIRD_PARTY.md" };
    MPTextController *t = [MPTextController new];
    t.file = files[ip.row];
    t.title = [self titleAt:ip.row];
    [self.navigationController pushViewController:t animated:YES];
}
- (NSString *)aboutText
{
    return [NSString stringWithFormat:@"%@\n%@\n%@", L(@"about.description"), L(@"about.notAffiliated"), L(@"about.license")];
}
- (UIView *)tableView:(UITableView *)tv viewForFooterInSection:(NSInteger)s { return MPNote(tv, [self aboutText], NO); }
- (CGFloat)tableView:(UITableView *)tv heightForFooterInSection:(NSInteger)s { return MPNoteHeight(tv, [self aboutText]); }
- (BOOL)shouldAutorotateToInterfaceOrientation:(UIInterfaceOrientation)o { return MPPad() || o == UIInterfaceOrientationPortrait; }
@end

#pragma mark - list of choices

@interface MPChoiceController : UITableViewController <UIAlertViewDelegate>
@property (nonatomic, copy) NSArray *labels, *values;
@property (nonatomic, strong) id selected;
@property (nonatomic, copy) void (^pick)(id value);
@property (nonatomic, copy) NSString *note;      // footer
@property (nonatomic, strong) id warnValue;      // value that asks for confirmation
@end

@implementation MPChoiceController {
    NSInteger _pending;
}
- (id)init { return [super initWithStyle:UITableViewStyleGrouped]; }
- (void)viewDidLoad { [super viewDidLoad]; MPStyleTable(self.tableView); }
- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return [_labels count]; }
- (UIView *)tableView:(UITableView *)tv viewForFooterInSection:(NSInteger)s { return MPNote(tv, _note, NO); }
- (CGFloat)tableView:(UITableView *)tv heightForFooterInSection:(NSInteger)s { return MPNoteHeight(tv, _note); }
- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip
{
    UITableViewCell *c = MPCell(tv, [_labels objectAtIndex:ip.row], nil);
    if ([[_values objectAtIndex:ip.row] isEqual:_selected]) c.accessoryType = UITableViewCellAccessoryCheckmark;
    return c;
}
- (void)choose:(NSInteger)i
{
    _selected = [_values objectAtIndex:i];
    _pick(_selected);
    [self.tableView reloadData];
    [self.navigationController popViewControllerAnimated:YES];
}
- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip
{
    [tv deselectRowAtIndexPath:ip animated:YES];
    if (_warnValue && [[_values objectAtIndex:ip.row] isEqual:_warnValue]) {
        _pending = ip.row;
        [[[UIAlertView alloc] initWithTitle:L(@"data.title") message:L(@"data.message") delegate:self
                          cancelButtonTitle:L(@"cancel") otherButtonTitles:L(@"data.use"), nil] show];
    } else [self choose:ip.row];
}
- (void)alertView:(UIAlertView *)a clickedButtonAtIndex:(NSInteger)i { if (i != a.cancelButtonIndex) [self choose:_pending]; }
- (BOOL)shouldAutorotateToInterfaceOrientation:(UIInterfaceOrientation)o { return MPPad() || o == UIInterfaceOrientationPortrait; }
@end

#pragma mark - sign-in and server

@implementation MPSetupController {
    NSString *_status, *_pin;
    NSArray *_servers;
    long long _pinId;
    NSTimer *_poll;
    CFAbsoluteTime _pinExpires;
    BOOL _busy, _polling;
}

+ (void)presentFrom:(UIViewController *)from
{
    if (from.presentedViewController) return;
    MPSetupController *c = [[MPSetupController alloc] initWithStyle:UITableViewStyleGrouped];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:c];
    nav.modalPresentationStyle = UIModalPresentationFormSheet;
    [from presentViewController:nav animated:YES completion:nil];
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.title = L(@"setup.title");
    MPStyleTable(self.tableView);
    _servers = [NSArray array];
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:L(@"close") style:UIBarButtonItemStyleBordered
                                                                            target:self action:@selector(close)];
    if ([MPConnection shared].accountToken) [self findServers];
}

- (void)close
{
    [_poll invalidate];
    _poll = nil;
    [self.navigationController dismissViewControllerAnimated:YES completion:nil];
}

- (void)setStatus:(NSString *)s { _status = s; [self.tableView reloadData]; }

- (void)login
{
    if (_busy) return;
    _busy = YES;
    [self setStatus:L(@"setup.askingPin")];
    MPRunNet(^{
        NSString *error = nil;
        id json = MPRequest(@"plex.tv", @"POST", @"https://plex.tv/api/v2/pins", MPHeaders(nil), 0, NULL, &error);
        MPMain(^{
            _busy = NO;
            _pin = MPStr(MPGet(json, @"code"));
            _pinId = [MPStr(MPGet(json, @"id")) longLongValue];
            if (![_pin length] || !_pinId) { _pin = nil; [self setStatus:error ?: L(@"err.proto")]; return; }
            int life = [MPStr(MPGet(json, @"expiresIn")) intValue];
            _pinExpires = CFAbsoluteTimeGetCurrent() + (life > 0 ? life : 600);
            [_poll invalidate];
            _poll = [NSTimer scheduledTimerWithTimeInterval:3 target:self selector:@selector(pollPin) userInfo:nil repeats:YES];
            [self setStatus:L(@"setup.enterPin")];
        });
    });
}

- (void)pollPin
{
    if (CFAbsoluteTimeGetCurrent() > _pinExpires) {
        [_poll invalidate];
        _pin = nil;
        [self setStatus:L(@"setup.expired")];
        return;
    }
    if (_polling) return;
    _polling = YES;
    long long pinId = _pinId;
    MPRunNet(^{
        id json = MPRequest(@"plex.tv", @"GET", [NSString stringWithFormat:@"https://plex.tv/api/v2/pins/%lld", pinId],
                            MPHeaders(nil), 0, NULL, NULL);
        MPMain(^{
            _polling = NO;
            NSString *token = MPStr(MPGet(json, @"authToken"));
            if (![token length] || pinId != _pinId || !_pin) return;
            [_poll invalidate];
            _pin = nil;
            [[MPConnection shared] setAccountToken:token];
            MPDiag(@"sign-in succeeded");
            [self findServers];
        });
    });
}

- (void)findServers
{
    NSString *token = [MPConnection shared].accountToken;
    if (_busy || !token) return;
    _busy = YES;
    [self setStatus:L(@"setup.searching")];
    MPRunNet(^{
        NSString *error = nil;
        id json = MPRequest(@"clients.plex.tv", @"GET", @"https://clients.plex.tv/api/v2/resources?includeHttps=1&includeRelay=1",
                            MPHeaders(token), 0, NULL, &error);
        NSMutableArray *servers = [NSMutableArray array];
        for (id r in MPArray(json))
            if ([MPStr(MPGet(r, @"provides")) rangeOfString:@"server"].location != NSNotFound) [servers addObject:r];
        MPMain(^{
            _busy = NO;
            _servers = servers;
            MPDiag(@"servers found: %lu", (unsigned long)[servers count]);
            [self setStatus:error ?: [servers count] ? L(@"setup.tapServer") : L(@"setup.noServers")];
        });
    });
}

- (void)manual
{
    UIAlertView *a = [[UIAlertView alloc] initWithTitle:L(@"setup.manual") message:L(@"setup.manualNote") delegate:self
                                      cancelButtonTitle:L(@"cancel") otherButtonTitles:L(@"connect"), nil];
    a.alertViewStyle = UIAlertViewStyleLoginAndPasswordInput;
    [a textFieldAtIndex:0].placeholder = @"IP";
    [a textFieldAtIndex:0].keyboardType = UIKeyboardTypeNumbersAndPunctuation;
    [a textFieldAtIndex:1].placeholder = @"32400";
    [a textFieldAtIndex:1].secureTextEntry = NO;
    [a textFieldAtIndex:1].keyboardType = UIKeyboardTypeNumberPad;
    [a show];
}

- (void)alertView:(UIAlertView *)a clickedButtonAtIndex:(NSInteger)i
{
    if (a.alertViewStyle != UIAlertViewStyleLoginAndPasswordInput || i == a.cancelButtonIndex) return;
    NSString *ip = [[a textFieldAtIndex:0].text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    int port = [[a textFieldAtIndex:1].text intValue];
    if (port <= 0 || port > 65535) port = 32400;
    if (!mp_ip_is_private([ip UTF8String] ?: "")) {
        [[[UIAlertView alloc] initWithTitle:L(@"setup.badAddress") message:L(@"setup.manualNote") delegate:nil
                          cancelButtonTitle:L(@"ok") otherButtonTitles:nil] show];
        return;
    }
    [[MPPlayback shared] clear];
    [[MPConnection shared] useManualAddress:ip port:port];
    [self close];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv { return [MPConnection shared].accountToken ? 2 : 2; }
- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s
{
    BOOL logged = [MPConnection shared].accountToken != nil;
    if (s == 1) return 1;
    return logged ? [_servers count] + 1 : (_pin ? 2 : 1);
}
- (UIView *)tableView:(UITableView *)tv viewForHeaderInSection:(NSInteger)s
{
    return MPNote(tv, s ? L(@"setup.manualHeader") : [MPConnection shared].accountToken ? L(@"setup.servers") : L(@"setup.account"), YES);
}
- (CGFloat)tableView:(UITableView *)tv heightForHeaderInSection:(NSInteger)s { return 34; }
- (UIView *)tableView:(UITableView *)tv viewForFooterInSection:(NSInteger)s { return s ? nil : MPNote(tv, _status, NO); }
- (CGFloat)tableView:(UITableView *)tv heightForFooterInSection:(NSInteger)s { return s ? 10 : 50; }

- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip
{
    BOOL logged = [MPConnection shared].accountToken != nil;
    if (ip.section == 1) return MPCell(tv, L(@"setup.manual"), nil);
    if (!logged) {
        if (ip.row == 1) {
            UITableViewCell *c = MPCell(tv, _pin, @"plex.tv/link");
            c.textLabel.textColor = MPAccentColor();
            return c;
        }
        return MPCell(tv, L(@"setup.login"), nil);
    }
    if (ip.row >= (NSInteger)[_servers count]) return MPCell(tv, L(@"setup.search"), nil);
    return MPCell(tv, MPStr(MPGet([_servers objectAtIndex:ip.row], @"name")), nil);
}

- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip
{
    [tv deselectRowAtIndexPath:ip animated:YES];
    if (ip.section == 1) [self manual];
    else if (![MPConnection shared].accountToken) { if (ip.row == 0) [self login]; }
    else if (ip.row >= (NSInteger)[_servers count]) [self findServers];
    else {
        NSDictionary *res = [_servers objectAtIndex:ip.row];
        if (![MPStr(MPGet(res, @"clientIdentifier")) isEqualToString:[[MPConnection shared].record objectForKey:@"machine"]])
            [[MPPlayback shared] clear];                   // the queue belongs to the previous server
        [[MPConnection shared] useResource:res];
        [self close];
    }
}
- (BOOL)shouldAutorotateToInterfaceOrientation:(UIInterfaceOrientation)o { return MPPad() || o == UIInterfaceOrientationPortrait; }
@end

#pragma mark - settings

static NSArray *MPQualityValues(void)
{
    return [NSArray arrayWithObjects:[NSNumber numberWithInt:0], [NSNumber numberWithInt:320], [NSNumber numberWithInt:256],
            [NSNumber numberWithInt:192], [NSNumber numberWithInt:128], nil];
}

static NSString *MPCompressedName(void)
{
    return [[NSUserDefaults standardUserDefaults] boolForKey:MPCompressedAACKey] ? @"AAC" : @"MP3";
}

static NSString *MPQualityName(NSInteger v)
{
    return v ? [NSString stringWithFormat:@"%@ %ld", MPCompressedName(), (long)v] : L(@"quality.original");
}

@implementation MPSettingsController {
    NSString *_cacheSize;
}

- (id)init
{
    if ((self = [super initWithStyle:UITableViewStyleGrouped])) self.title = L(@"menu.settings");
    return self;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    MPStyleTable(self.tableView);
    [[NSNotificationCenter defaultCenter] addObserver:self.tableView selector:@selector(reloadData) name:MPConnectionChanged object:nil];
}

- (void)dealloc { if ([self isViewLoaded]) [[NSNotificationCenter defaultCenter] removeObserver:self.tableView]; }

- (void)viewWillAppear:(BOOL)animated
{
    [super viewWillAppear:animated];
    [self.tableView reloadData];
    [self measure];
}

- (void)measure
{
    [[MPImages shared] diskBytes:^(unsigned long long b) {
        _cacheSize = [NSString stringWithFormat:@"%.1f MB", b / 1048576.0];
        [self.tableView reloadData];
    }];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv { return 5; }
- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return s == 0 || s == 3 ? 3 : s == 1 ? 9 : s == 2 ? 2 : 1; }
- (UIView *)tableView:(UITableView *)tv viewForHeaderInSection:(NSInteger)s
{
    NSString *const keys[] = { @"settings.server", @"settings.quality", @"settings.covers", @"settings.about", @"settings.account" };
    return MPNote(tv, L(keys[s]), YES);
}
- (CGFloat)tableView:(UITableView *)tv heightForHeaderInSection:(NSInteger)s { return 34; }
- (UIView *)tableView:(UITableView *)tv viewForFooterInSection:(NSInteger)s
{
    if (s == 0) return MPNote(tv, [MPConnection shared].status, NO);
    if (s == 1) return MPNote(tv, [self playbackNote], NO);
    if (s == 3) return MPNote(tv, [self aboutText], NO);
    return nil;
}
- (NSString *)playbackNote
{
    return [NSString stringWithFormat:@"%@\n%@", L(@"settings.qualityNote"), L(@"settings.prepareNote")];
}
- (NSString *)aboutText
{
    return [NSString stringWithFormat:@"%@\n%@\n%@",
        [NSString stringWithFormat:L(@"about.version"), MPAppName(),
         [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"]],
        L(@"about.description"), L(@"about.notAffiliated")];
}
- (CGFloat)tableView:(UITableView *)tv heightForFooterInSection:(NSInteger)s
{
    return s == 3 ? MPNoteHeight(tv, [self aboutText]) : s == 1 ? MPNoteHeight(tv, [self playbackNote]) : s == 0 ? 40 : 8;
}

- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip
{
    MPConnection *c = [MPConnection shared];
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    UITableViewCell *cell;
    // in the second section the compressed format sits under the two qualities: the rows below it keep their number
    NSInteger row = ip.row > 2 ? ip.row - 1 : ip.row;
    if (ip.section == 0) {
        if (ip.row == 0) return MPCell(tv, L(@"settings.serverName"), [c.record objectForKey:@"name"] ?: @"—");
        if (ip.row == 1) {
            NSString *title = @"—";
            for (NSDictionary *s in c.sections) if ([[s objectForKey:@"key"] isEqualToString:c.section]) title = [s objectForKey:@"title"];
            cell = MPCell(tv, L(@"settings.library"), title);
        } else cell = MPCell(tv, L(@"settings.change"), nil);
    } else if (ip.section == 1 && ip.row == 2) {
        cell = MPCell(tv, L(@"settings.compressed"), MPCompressedName());
    } else if (ip.section == 1 && row == 2) {
        cell = MPCell(tv, L(@"gain.title"), MPLevellingSummary());
    } else if (ip.section == 1 && row == 3) {
        cell = MPCell(tv, L(@"menu.downloads"), nil);
    } else if (ip.section == 1 && row == 4) {
        cell = MPCell(tv, L(@"eq.title"), MPEqualizerSummary());
    } else if (ip.section == 1 && row == 5) {
        cell = MPCell(tv, L(@"xfade.title"), MPCrossfadeName(MPCrossfadeSeconds()));
    } else if (ip.section == 1 && row == 6) {                        // a switch: checkmark when on
        cell = MPCell(tv, L(@"radio.continue"), nil);
        if (MPRadioContinues()) cell.accessoryType = UITableViewCellAccessoryCheckmark;
        cell.accessibilityTraits = MPRadioContinues() ? UIAccessibilityTraitSelected : UIAccessibilityTraitNone;
        return cell;
    } else if (ip.section == 1 && row == 7) {
        cell = MPCell(tv, L(@"settings.prepare"), nil);
        BOOL on = [d boolForKey:MPPrepareNextKey];
        if (on) cell.accessoryType = UITableViewCellAccessoryCheckmark;
        cell.accessibilityTraits = on ? UIAccessibilityTraitSelected : UIAccessibilityTraitNone;
        return cell;
    } else if (ip.section == 1) {
        cell = MPCell(tv, L(ip.row ? @"settings.away" : @"settings.home"),
                      MPQualityName([d integerForKey:ip.row ? @"qualityAway" : @"qualityHome"]));
    } else if (ip.section == 2) {
        if (ip.row == 0) cell = MPCell(tv, L(@"settings.limit"), [NSString stringWithFormat:@"%lu MB", (unsigned long)[MPImages shared].limitMB]);
        else cell = MPCell(tv, L(@"settings.clear"), _cacheSize);
    } else if (ip.section == 3) {
        NSString *code = [MPLanguage overrideCode];
        if (ip.row == 0) cell = MPCell(tv, L(@"settings.language"),
                                       code ? [MPLanguage nativeNameForCode:code] : L(@"language.system"));
        else cell = MPCell(tv, L(ip.row == 1 ? @"settings.licenses" : @"settings.diag"), nil);
    }
    else return MPCell(tv, L(c.accountToken ? @"settings.logout" : @"settings.forget"), nil);
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    return cell;
}

- (void)chooseLanguage
{
    NSMutableArray *labels = [NSMutableArray arrayWithObject:L(@"language.system")], *values = [NSMutableArray arrayWithObject:@""];
    for (NSString *code in [MPLanguage availableCodes]) {
        [labels addObject:[MPLanguage nativeNameForCode:code]];
        [values addObject:code];
    }
    NSString *saved = [MPLanguage overrideCode] ?: @"";
    MPChoiceController *c = [MPChoiceController new];
    c.title = L(@"language.title");
    c.labels = labels;
    c.values = values;
    c.selected = saved;
    c.note = L(@"language.explain");
    c.pick = ^(id v) {
        if ([v isEqualToString:saved]) return;
        [MPLanguage setOverrideCode:[v length] ? v : nil];
        [[[UIAlertView alloc] initWithTitle:L(@"language.restart.title") message:L(@"language.restart.message") delegate:nil
                          cancelButtonTitle:L(@"ok") otherButtonTitles:nil] show];
    };
    [self.navigationController pushViewController:c animated:YES];
}

- (void)choice:(NSString *)title labels:(NSArray *)labels values:(NSArray *)values selected:(id)sel warn:(id)warn pick:(void (^)(id))pick
{
    MPChoiceController *c = [MPChoiceController new];
    c.title = title; c.labels = labels; c.values = values; c.selected = sel; c.warnValue = warn; c.pick = pick;
    [self.navigationController pushViewController:c animated:YES];
}

- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip
{
    [tv deselectRowAtIndexPath:ip animated:YES];
    MPConnection *c = [MPConnection shared];
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    NSInteger row = ip.row > 2 ? ip.row - 1 : ip.row;
    if (ip.section == 0) {
        if (ip.row == 1 && [c.sections count]) {
            [self choice:L(@"settings.library") labels:[c.sections valueForKey:@"title"] values:[c.sections valueForKey:@"key"]
                selected:c.section warn:nil pick:^(id v) { [c useSection:v]; }];
        } else if (ip.row == 2) [MPSetupController presentFrom:self.view.window.rootViewController];
    } else if (ip.section == 1 && ip.row == 2) {
        MPChoiceController *format = [MPChoiceController new];
        format.title = L(@"settings.compressed");
        format.labels = [NSArray arrayWithObjects:@"MP3", @"AAC", nil];
        format.values = [NSArray arrayWithObjects:[NSNumber numberWithBool:NO], [NSNumber numberWithBool:YES], nil];
        format.selected = [NSNumber numberWithBool:[d boolForKey:MPCompressedAACKey]];
        format.note = L(@"settings.compressedNote");
        format.pick = ^(id v) {
            [d setBool:[v boolValue] forKey:MPCompressedAACKey];
            [d synchronize];
            mp_fmt_forget();            // a server that refused AAC is asked again
            MPDiag(@"compressed format: %@", [v boolValue] ? @"AAC" : @"MP3");
        };
        [self.navigationController pushViewController:format animated:YES];
    } else if (ip.section == 1 && row == 2) {
        [self.navigationController pushViewController:[MPLevellingController new] animated:YES];
    } else if (ip.section == 1 && row == 3) {
        [self.navigationController pushViewController:[MPDownloadSettingsController new] animated:YES];
    } else if (ip.section == 1 && row == 4) {
        [self.navigationController pushViewController:[MPEqualizerController new] animated:YES];
    } else if (ip.section == 1 && row == 5) {
        NSMutableArray *names = [NSMutableArray array], *values = [NSMutableArray array];
        static const int seconds[] = { 0, 2, 3, 4, 5, 6, 8, 10, 12 };
        for (int i = 0; i < 9; i++) {
            [names addObject:MPCrossfadeName(seconds[i])];
            [values addObject:[NSNumber numberWithInt:seconds[i]]];
        }
        MPChoiceController *fade = [MPChoiceController new];
        fade.title = L(@"xfade.title");
        fade.labels = names;
        fade.values = values;
        fade.selected = [NSNumber numberWithInt:MPCrossfadeSeconds()];
        fade.note = L(@"xfade.note");
        fade.pick = ^(id v) { MPSetCrossfadeSeconds([v intValue]); };
        [self.navigationController pushViewController:fade animated:YES];
    } else if (ip.section == 1 && row == 6) {
        MPSetRadioContinues(!MPRadioContinues());
        [tv reloadData];
    } else if (ip.section == 1 && row == 7) {
        [d setBool:![d boolForKey:MPPrepareNextKey] forKey:MPPrepareNextKey];
        [d synchronize];
        if (![d boolForKey:MPPrepareNextKey]) [[MPPlayback shared] dropPrepared];
        [tv reloadData];
    } else if (ip.section == 1) {
        NSString *key = ip.row ? @"qualityAway" : @"qualityHome";
        NSMutableArray *names = [NSMutableArray array];
        for (NSNumber *v in MPQualityValues()) [names addObject:MPQualityName([v integerValue])];
        [self choice:L(ip.row ? @"settings.away" : @"settings.home") labels:names values:MPQualityValues()
            selected:[NSNumber numberWithInteger:[d integerForKey:key]] warn:ip.row ? [NSNumber numberWithInt:0] : nil
                pick:^(id v) { [d setInteger:[v integerValue] forKey:key]; [d synchronize]; MPDiag(@"quality %@: %@", key, v); }];
    } else if (ip.section == 2) {
        if (ip.row == 0) {
            NSArray *v = [NSArray arrayWithObjects:[NSNumber numberWithInt:50], [NSNumber numberWithInt:100],
                          [NSNumber numberWithInt:250], nil];
            [self choice:L(@"settings.limit") labels:[NSArray arrayWithObjects:@"50 MB", @"100 MB", @"250 MB", nil] values:v
                selected:[NSNumber numberWithUnsignedInteger:[MPImages shared].limitMB] warn:nil
                    pick:^(id x) { [MPImages shared].limitMB = [x unsignedIntegerValue]; }];
        } else [[MPImages shared] purgeDisk:^{ [self measure]; }];
    } else if (ip.section == 3) {
        if (ip.row == 0) [self chooseLanguage];
        else [self.navigationController pushViewController:ip.row == 1 ? [MPLicensesController new] : [MPDiagController new]
                                                  animated:YES];
    }
    else {
        [[[UIAlertView alloc] initWithTitle:L(@"logout.title") message:L(@"logout.message") delegate:self
                          cancelButtonTitle:L(@"cancel") otherButtonTitles:L(@"logout.ok"), nil] show];
    }
}

- (void)alertView:(UIAlertView *)a clickedButtonAtIndex:(NSInteger)i
{
    if (i == a.cancelButtonIndex) return;
    [[MPPlayback shared] clear];
    [[MPConnection shared] logout];
    [[MPImages shared] purgeDisk:^{}];
    MPDiag(@"signed out");
    [MPSetupController presentFrom:self.view.window.rootViewController];
}
- (BOOL)shouldAutorotateToInterfaceOrientation:(UIInterfaceOrientation)o { return MPPad() || o == UIInterfaceOrientationPortrait; }
@end
