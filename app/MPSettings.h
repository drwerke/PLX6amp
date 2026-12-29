// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
// Sign-in, server choice, settings and diagnostics.
#import <UIKit/UIKit.h>

@interface MPSetupController : UITableViewController <UIAlertViewDelegate>
// presents the sign-in / server screen over `from`
+ (void)presentFrom:(UIViewController *)from;
@end

// a list with a checkmark on the chosen value; goes back after a choice
@interface MPChoiceController : UITableViewController <UIAlertViewDelegate>
@property (nonatomic, copy) NSArray *labels, *values;
@property (nonatomic, strong) id selected;
@property (nonatomic, copy) void (^pick)(id value);
@property (nonatomic, copy) NSString *note;      // footer
@property (nonatomic, strong) id warnValue;      // value that asks for confirmation
@end

@interface MPSettingsController : UITableViewController <UIAlertViewDelegate>
@end
