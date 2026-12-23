// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
#import "MPEqualizer.h"
#import "MPCore.h"
#import "MPTheme.h"
#include "mp_xfade.h"

NSString *const MPEffectsChanged = @"MPEffectsChanged";

#define PRESETS 6                   // then "custom"

static const signed char MPPresets[PRESETS][MP_EQ_BANDS] = {
    {  0,  0,  0,  0,  0,  0,  0,  0,  0,  0 },     // flat
    {  6,  5,  4,  2,  0,  0,  0,  0,  0,  0 },     // more bass
    { -6, -5, -4, -2,  0,  0,  0,  0,  0,  0 },     // less bass
    {  0,  0,  0,  0,  0,  1,  2,  4,  5,  6 },     // more treble
    { -4, -3, -2,  0,  2,  3,  3,  2,  0, -1 },     // voice
    {  5,  4,  2,  0, -1, -1,  0,  2,  4,  5 },     // bass and treble
};

static int MPPreset(void)
{
    NSInteger p = [[NSUserDefaults standardUserDefaults] integerForKey:@"eqPreset"];
    return p >= 0 && p <= PRESETS ? (int)p : 0;
}

static BOOL MPEqOn(void) { return [[NSUserDefaults standardUserDefaults] boolForKey:@"eqOn"]; }

static NSString *MPPresetName(int p)
{
    NSString *const keys[] = { @"eq.flat", @"eq.moreBass", @"eq.lessBass", @"eq.moreTreble", @"eq.voice",
                               @"eq.bassTreble", @"eq.custom" };
    return L(keys[p]);
}

// gains in force, in thousandths of dB
static void MPGains(int mdb[MP_EQ_BANDS])
{
    int preset = MPPreset();
    NSArray *custom = [[NSUserDefaults standardUserDefaults] arrayForKey:@"eqGains"];
    for (int i = 0; i < MP_EQ_BANDS; i++) {
        if (preset < PRESETS) mdb[i] = MPPresets[preset][i] * 1000;
        else mdb[i] = [custom count] == MP_EQ_BANDS ? (int)lroundf([[custom objectAtIndex:i] floatValue] * 1000) : 0;
    }
}

void MPEqualizerApply(mp_player *p)
{
    int mdb[MP_EQ_BANDS];
    if (!p) return;
    MPGains(mdb);
    mp_player_set_eq(p, MPEqOn(), mdb);
}

NSString *MPEqualizerSummary(void) { return MPEqOn() ? MPPresetName(MPPreset()) : L(@"eq.off"); }

int MPCrossfadeSeconds(void)
{
    NSInteger s = [[NSUserDefaults standardUserDefaults] integerForKey:@"crossfade"];
    return s >= MP_XF_MIN_MS / 1000 && s <= MP_XF_MAX_MS / 1000 ? (int)s : 0;
}

void MPSetCrossfadeSeconds(int s)
{
    [[NSUserDefaults standardUserDefaults] setInteger:s forKey:@"crossfade"];
    [[NSUserDefaults standardUserDefaults] synchronize];
    [[NSNotificationCenter defaultCenter] postNotificationName:MPEffectsChanged object:nil];
}

NSString *MPCrossfadeName(int seconds)
{
    return seconds ? [NSString stringWithFormat:L(@"xfade.seconds"), (long)seconds] : L(@"eq.off");
}

@implementation MPEqualizerController {
    UISwitch *_switch;
    UILabel *_title, *_preamp;
    UIButton *_preset;
    UISlider *_sliders[MP_EQ_BANDS];
    UILabel *_values[MP_EQ_BANDS], *_names[MP_EQ_BANDS];
}

- (id)init
{
    if ((self = [super init])) self.title = L(@"eq.title");
    return self;
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    self.view.backgroundColor = MPBackColor();
    _title = MPLabel(CGRectZero, 15, YES, MPTextColor());
    _title.text = L(@"eq.title");
    [self.view addSubview:_title];
    _switch = [[UISwitch alloc] initWithFrame:CGRectZero];
    _switch.on = MPEqOn();
    _switch.onTintColor = MPAccentColor();
    [_switch addTarget:self action:@selector(switched) forControlEvents:UIControlEventValueChanged];
    [self.view addSubview:_switch];
    _preset = MPBigButton(@"", NO);
    [_preset addTarget:self action:@selector(choose) forControlEvents:UIControlEventTouchUpInside];
    [self.view addSubview:_preset];
    for (int i = 0; i < MP_EQ_BANDS; i++) {
        UISlider *s = [[UISlider alloc] initWithFrame:CGRectMake(0, 0, 200, 30)];
        s.minimumValue = -MP_EQ_MAX_MDB / 1000;
        s.maximumValue = MP_EQ_MAX_MDB / 1000;
        s.minimumTrackTintColor = MPAccentColor();
        s.tag = i;
        s.transform = CGAffineTransformMakeRotation((CGFloat)-M_PI_2);
        s.accessibilityLabel = [NSString stringWithFormat:@"%d Hz", mp_eq_freq[i]];
        [s addTarget:self action:@selector(moved:) forControlEvents:UIControlEventValueChanged];
        [s addTarget:self action:@selector(released)
            forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
        [self.view addSubview:s];
        _sliders[i] = s;
        _values[i] = MPLabel(CGRectZero, 11, NO, MPSubColor());
        _names[i] = MPLabel(CGRectZero, 11, YES, MPSubColor());
        _values[i].textAlignment = _names[i].textAlignment = NSTextAlignmentCenter;
        _names[i].text = mp_eq_freq[i] < 1000 ? [NSString stringWithFormat:@"%d", mp_eq_freq[i]]
                                             : [NSString stringWithFormat:@"%dk", mp_eq_freq[i] / 1000];
        [self.view addSubview:_values[i]];
        [self.view addSubview:_names[i]];
    }
    _preamp = MPLabel(CGRectZero, 12, NO, MPSubColor());
    _preamp.textAlignment = NSTextAlignmentCenter;
    _preamp.adjustsFontSizeToFitWidth = YES;
    [self.view addSubview:_preamp];
    [self show];
}

- (void)viewWillLayoutSubviews
{
    [super viewWillLayoutSubviews];
    CGFloat w = self.view.bounds.size.width, h = self.view.bounds.size.height, col = floorf(w / MP_EQ_BANDS);
    CGFloat left = floorf((w - col * MP_EQ_BANDS) / 2), top = 96, bottom = h - 26, length = bottom - top - 36;
    _switch.frame = CGRectMake(w - 92, 10, 80, 27);
    _title.frame = CGRectMake(14, 12, w - 120, 22);
    _preset.frame = CGRectMake(14, 46, w - 28, 38);
    for (int i = 0; i < MP_EQ_BANDS; i++) {
        CGFloat x = left + i * col;
        _values[i].frame = CGRectMake(x, top, col, 16);
        _sliders[i].bounds = CGRectMake(0, 0, length, 30);
        _sliders[i].center = CGPointMake(x + col / 2, top + 18 + length / 2);
        _names[i].frame = CGRectMake(x, bottom - 16, col, 16);
    }
    _preamp.frame = CGRectMake(8, h - 22, w - 16, 16);
}

// labels, sliders and preamp follow the stored settings
- (void)show
{
    int mdb[MP_EQ_BANDS];
    mp_eq_set set;
    MPGains(mdb);
    [_preset setTitle:[NSString stringWithFormat:L(@"eq.preset"), MPPresetName(MPPreset())] forState:UIControlStateNormal];
    for (int i = 0; i < MP_EQ_BANDS; i++) {
        _sliders[i].value = mdb[i] / 1000.0f;
        _values[i].text = [NSString stringWithFormat:@"%+d", (int)lroundf(mdb[i] / 1000.0f)];
    }
    mp_eq_design(&set, MPEqOn(), mdb);
    _preamp.text = [NSString stringWithFormat:L(@"eq.preamp"), 20 * log10((double)set.pre / (1 << 28))];
}

- (void)changed
{
    [[NSNotificationCenter defaultCenter] postNotificationName:MPEffectsChanged object:nil];
    [self show];
}

- (void)switched
{
    [[NSUserDefaults standardUserDefaults] setBool:_switch.on forKey:@"eqOn"];
    [[NSUserDefaults standardUserDefaults] synchronize];
    [self changed];
}

// moving a slider makes the custom setting, starting from what was in force; it also switches the equaliser on
- (void)moved:(UISlider *)s
{
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    int mdb[MP_EQ_BANDS], v = (int)lroundf(s.value);
    MPGains(mdb);
    if (mdb[s.tag] == v * 1000 && MPPreset() == PRESETS && _switch.on) { s.value = v; return; }
    NSMutableArray *a = [NSMutableArray arrayWithCapacity:MP_EQ_BANDS];
    for (int i = 0; i < MP_EQ_BANDS; i++)
        [a addObject:[NSNumber numberWithFloat:i == s.tag ? v : mdb[i] / 1000.0f]];
    [d setObject:a forKey:@"eqGains"];
    [d setInteger:PRESETS forKey:@"eqPreset"];
    [d setBool:YES forKey:@"eqOn"];
    [_switch setOn:YES animated:YES];
    [self changed];
}

- (void)released { [[NSUserDefaults standardUserDefaults] synchronize]; }

- (void)choose
{
    UIActionSheet *a = [[UIActionSheet alloc] initWithTitle:nil delegate:self cancelButtonTitle:nil
                                     destructiveButtonTitle:nil otherButtonTitles:nil];
    for (int i = 0; i <= PRESETS; i++) [a addButtonWithTitle:MPPresetName(i)];
    a.cancelButtonIndex = [a addButtonWithTitle:L(@"cancel")];
    a.actionSheetStyle = UIActionSheetStyleBlackTranslucent;
    [a showInView:self.view.window];
}

- (void)actionSheet:(UIActionSheet *)a clickedButtonAtIndex:(NSInteger)i
{
    if (i < 0 || i > PRESETS) return;
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    [d setInteger:i forKey:@"eqPreset"];
    [d setBool:YES forKey:@"eqOn"];
    [d synchronize];
    [_switch setOn:YES animated:YES];
    [self changed];
}

- (BOOL)shouldAutorotateToInterfaceOrientation:(UIInterfaceOrientation)o
{
    return UI_USER_INTERFACE_IDIOM() == UIUserInterfaceIdiomPad || o == UIInterfaceOrientationPortrait;
}
@end
