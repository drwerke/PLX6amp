// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
// Diagnostics, Keychain, requests to the service and to the server.
#import <UIKit/UIKit.h>
#include "mp_net.h"

#define L(k) NSLocalizedString((k), nil)

void MPDiag(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);   // never tokens, PINs, addresses, names or titles
NSString *MPDiagText(void);
double MPResidentMB(void);
void MPRunNet(dispatch_block_t block);                          // network thread with a 1 MB stack
void MPMain(dispatch_block_t block);

// Keychain: one item per `account`; nil data = delete
NSData *MPKeyLoad(NSString *account);
void MPKeySave(NSString *account, NSData *data);

const mp_net_cfg *MPNetCfg(void);
NSString *MPAppName(void);
NSString *MPClientId(void);
NSString *MPEscape(NSString *s);
NSString *MPHeaders(NSString *token);                           // "Name: value\r\n" lines
NSString *MPErrorText(int err);                                 // localized message for an mp_err
// synchronous, from a network thread. `label` is the only thing that ends up in the log.
id MPRequest(NSString *label, NSString *method, NSString *url, NSString *headers, int timeoutMs, int *status, NSString **error);
// as above, can be interrupted by another thread (*cancel = 1)
id MPRequestCancel(NSString *label, NSString *method, NSString *url, NSString *headers, int *cancel, int *status);
NSData *MPFetch(NSString *url, NSString *headers, int *cancel, int *status);

// defensive access to JSON
NSArray *MPArray(id o);
id MPGet(id o, NSString *k);
NSString *MPStr(id o);
BOOL MPSafeKey(NSString *k);     // digits and letters only: ratingKeys end up in paths and queries

@interface MPServer : NSObject
@property (nonatomic, copy) NSString *base;      // scheme://host:port
@property (nonatomic, copy) NSString *token;
@property (nonatomic, copy) NSString *kind;      // locale, locale in chiaro, remota, relay, manuale (stored identifiers: do not rename)
@property (nonatomic, readonly) BOOL atHome;
@end
