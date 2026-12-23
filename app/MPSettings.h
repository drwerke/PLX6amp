// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
// Sign-in, server choice, settings and diagnostics.
#import <UIKit/UIKit.h>

@interface MPSetupController : UITableViewController <UIAlertViewDelegate>
// presents the sign-in / server screen over `from`
+ (void)presentFrom:(UIViewController *)from;
@end

@interface MPSettingsController : UITableViewController <UIAlertViewDelegate>
@end
