// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
// Demonstration build only (forced into MPCore.m with -include): the Keychain is replaced by a table in memory, so the
// demo variant never calls SecItem* and cannot read, change or delete any stored item.
#include <Security/Security.h>

OSStatus MPDemoItemCopyMatching(CFDictionaryRef query, CFTypeRef *result);
OSStatus MPDemoItemAdd(CFDictionaryRef attributes, CFTypeRef *result);
OSStatus MPDemoItemDelete(CFDictionaryRef query);

#define SecItemCopyMatching MPDemoItemCopyMatching
#define SecItemAdd MPDemoItemAdd
#define SecItemDelete MPDemoItemDelete
