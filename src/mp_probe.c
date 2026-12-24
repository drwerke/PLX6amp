/* SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright (C) 2026 PLX6amp contributors */
#include "mp_probe.h"
#include <stdio.h>
#include <string.h>

/* value of the string member "machineIdentifier"; 0 = none */
static int identifier(const char *json, char *out, size_t cap)
{
    static const char key[] = "\"machineIdentifier\"";
    const char *p = strstr(json, key), *e;
    if (!p) return 0;
    p += sizeof key - 1;
    p += strspn(p, " \t\r\n");
    if (*p++ != ':') return 0;
    p += strspn(p, " \t\r\n");
    if (*p++ != '"') return 0;
    e = strchr(p, '"');
    if (!e || e == p || (size_t)(e - p) >= cap) return 0;
    memcpy(out, p, (size_t)(e - p));
    out[e - p] = 0;
    return 1;
}

mp_probe_result mp_probe_identity(const mp_net_cfg *cfg, const char *base, const char *headers, const char *machine,
                                  int timeout_ms, int *cancel)
{
    char url[640], body[4096], got[128];
    mp_net_cfg c = *cfg;
    mp_netinfo info;
    mp_http *h;
    size_t n = 0;
    long r = 1;
    c.timeout_ms = timeout_ms;
    if ((size_t)snprintf(url, sizeof url, "%s/identity", base) >= sizeof url) return MP_PROBE_FAILED;
    h = mp_http_open(&c, "GET", url, headers, NULL, 0, cancel, &info);
    if (!h)
        return !info.connected && (info.err == MP_E_CONNECT || info.err == MP_E_TIMEOUT) ? MP_PROBE_UNREACHABLE
                                                                                        : MP_PROBE_FAILED;
    while (n < sizeof body - 1 && (r = mp_http_read(h, body + n, sizeof body - 1 - n)) > 0) n += (size_t)r;
    mp_http_close(h);
    body[n] = 0;
    if (r < 0 || info.status != 200 || !identifier(body, got, sizeof got)) return MP_PROBE_FAILED;
    return !machine || !strcmp(got, machine) ? MP_PROBE_OK : MP_PROBE_WRONG;
}
