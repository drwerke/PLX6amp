// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Legacygram contributors
// Copyright (C) 2026 PLX6amp contributors
// Modified on 2026-12-23 for PLX6amp: adapted from Legacygram's TGLLanguage.m and TGLPlural.m (classes renamed,
// plural lookup turned into a function, different defaults key).
//
#import "MPLanguage.h"
#import <objc/runtime.h>
#include "tgl_plural.h"

static NSString *const kOverrideKey = @"org.example.plx6amp.language";
static NSString *const kMiss = @"\x01MP-MISSING\x01";
static NSBundle *gOverride;       /* the lproj bundle of the chosen language, or nil: follow the system */
static NSBundle *gEnglish;        /* fallback for keys missing from the active language */
static NSString *gActive;

/* A subclass without instance variables: object_setClass() turns the main bundle into one of these. */
@interface MPLanguageBundle : NSBundle
@end

@implementation MPLanguageBundle
- (NSString *)localizedStringForKey:(NSString *)key value:(NSString *)value table:(NSString *)table
{
    NSString *s = gOverride ? [gOverride localizedStringForKey:key value:kMiss table:table]
                            : [super localizedStringForKey:key value:kMiss table:table];
    if ([s isEqualToString:kMiss] || ![s length]) {          /* missing or still empty in the template: English */
        s = gEnglish ? [gEnglish localizedStringForKey:key value:value table:table] : value;
        if (!s || [s isEqualToString:kMiss]) s = value ? value : key;
    }
    return s;
}
@end

@implementation MPLanguage

+ (NSArray *)availableCodes
{
    NSMutableArray *codes = [NSMutableArray array];
    NSArray *files = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:[[NSBundle mainBundle] bundlePath] error:NULL];
    for (NSString *f in files)
        if ([[f pathExtension] isEqualToString:@"lproj"] && ![[f stringByDeletingPathExtension] isEqualToString:@"Base"])
            [codes addObject:[f stringByDeletingPathExtension]];
    [codes sortUsingSelector:@selector(compare:)];
    return codes;
}

+ (NSString *)overrideCode
{
    NSString *c = [[NSUserDefaults standardUserDefaults] stringForKey:kOverrideKey];
    return [c length] && [[self availableCodes] containsObject:c] ? c : nil;
}

+ (void)setOverrideCode:(NSString *)code
{
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    if ([code length]) [d setObject:code forKey:kOverrideKey]; else [d removeObjectForKey:kOverrideKey];
    [d synchronize];
}

+ (void)install
{
    NSBundle *main = [NSBundle mainBundle];
    NSString *code = [self overrideCode], *path;
    if (!gEnglish) {
        path = [[main bundlePath] stringByAppendingPathComponent:@"en.lproj"];
        gEnglish = [NSBundle bundleWithPath:path];
    }
    path = code ? [[main bundlePath] stringByAppendingPathComponent:[code stringByAppendingPathExtension:@"lproj"]] : nil;
    gOverride = path ? [NSBundle bundleWithPath:path] : nil;
    if (![main isKindOfClass:[MPLanguageBundle class]]) object_setClass(main, [MPLanguageBundle class]);
    gActive = nil;
}

+ (NSString *)activeCode
{
    if (!gActive) {
        NSString *c = [self overrideCode];
        NSArray *pref = [[NSBundle mainBundle] preferredLocalizations];        /* firstObject is iOS 7 */
        if (!c && [pref count]) c = [pref objectAtIndex:0];
        gActive = [c length] ? c : @"en";
    }
    return gActive;
}

+ (NSString *)nativeNameForCode:(NSString *)code
{
    NSLocale *loc = [[NSLocale alloc] initWithLocaleIdentifier:[code stringByReplacingOccurrencesOfString:@"-" withString:@"_"]];
    NSString *n = [loc displayNameForKey:NSLocaleIdentifier value:[loc localeIdentifier]];
    if (![n length]) return code;
    return [[[n substringToIndex:1] uppercaseStringWithLocale:loc] stringByAppendingString:[n substringFromIndex:1]];
}

@end

NSString *MPPlural(NSString *base, long count)
{
    static NSString *const miss = @"\x01MP-MISSING\x01";
    NSBundle *b = [NSBundle mainBundle];
    NSString *cat = [NSString stringWithUTF8String:tgl_plural_name(tgl_plural_category([[MPLanguage activeCode] UTF8String], count))];
    NSString *s = [b localizedStringForKey:[NSString stringWithFormat:@"%@.%@", base, cat] value:miss table:nil];
    if ([s isEqualToString:miss] || ![s length]) s = [b localizedStringForKey:[base stringByAppendingString:@".other"] value:miss table:nil];
    return [s isEqualToString:miss] ? base : [NSString stringWithFormat:s, count];
}
