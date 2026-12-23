// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Legacygram contributors
// Copyright (C) 2026 PLX6amp contributors
// Modified on 2026-12-23 for PLX6amp: adapted from Legacygram's TGLLanguage.h and TGLPlural.h (classes renamed and merged).
//
// The language of the interface. iOS 6 follows the system language list; the app adds a language override
// (Settings > Language, applied at the next launch) and a per-key fallback to English.
#import <Foundation/Foundation.h>

@interface MPLanguage : NSObject
+ (void)install;                        // call first in main(), before any string is looked up
+ (NSArray *)availableCodes;            // lproj names bundled in the app, sorted
+ (NSString *)overrideCode;             // nil = automatic
+ (void)setOverrideCode:(NSString *)code;
+ (NSString *)activeCode;               // the language really in use, never nil
+ (NSString *)nativeNameForCode:(NSString *)code;
@end

// plural-aware string: "<base>.one|other|..." with the count as first placeholder (%ld)
NSString *MPPlural(NSString *base, long count);
