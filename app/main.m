// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
#import "MPApp.h"
#import "MPLanguage.h"
#include <signal.h>
int main(int argc, char **argv)
{
    signal(SIGPIPE, SIG_IGN);
    @autoreleasepool { [MPLanguage install];
        return UIApplicationMain(argc, argv, nil, NSStringFromClass([MPAppDelegate class])); }
}
