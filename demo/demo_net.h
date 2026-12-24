// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 PLX6amp contributors
// Demonstration build only (forced into the app sources, except MPCore.m): requests made by the interface go to the
// demonstration server or nowhere. The account service is answered here and never contacted.
#import "../app/MPCore.h"

id MPDemoRequest(NSString *label, NSString *method, NSString *url, NSString *headers, int timeoutMs, int *status, NSString **error);
id MPDemoRequestCancel(NSString *label, NSString *method, NSString *url, NSString *headers, int *cancel, int *status);

#define MPRequest MPDemoRequest
#define MPRequestCancel MPDemoRequestCancel
