# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 PLX6amp contributors
# The demonstration variant that photographs itself (docs/SCREENSHOTS.md). Included by the Makefile only with DEMO=1,
# which "make demo" sets: nothing here takes part in the normal package.
#   make demo DEMO_URL=http://ADDRESS:PORT [DEMO_LANG=it] [DEMO_CAPTURE=screen]   -> build/demo/PLX6ampDemo.ipa
ifeq ($(shell printf '%s' '$(DEMO_URL)' | grep -cE '^http://(10\.|127\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.)[0-9.]+:[0-9]+$$'),0)
  $(error DEMO_URL must be http://PRIVATE-ADDRESS:PORT, the address of tools/demo_server.py)
endif
DEMO_LANG ?= en
NAME := PLX6ampDemo
BUNDLE := org.example.plx6amp.demo
BUILD := build/demo/obj
OUT := build/demo
PLIST := build/demo/Info.plist
ENTITLEMENTS := demo/entitlements.plist
DEMO_DEFS := -Idemo -Iapp -DMPD_URL='@"$(DEMO_URL)"' -DMPD_LANG='@"$(DEMO_LANG)"'
ifeq ($(DEMO_CAPTURE),screen)
  DEMO_DEFS += -DMPD_CAPTURE_SCREEN
endif

$(PLIST): app/Info.plist demo/plist.py
	@mkdir -p $(@D)
	python3 -I demo/plist.py app/Info.plist $@
ipa: | $(PLIST)

define DEMO_RULES
$(BUILD)/$(1)/MPDemo.o: demo/MPDemo.m $(HDR) $(wildcard demo/*.h) | $(SSLLIBS)
	@mkdir -p $$(@D)
	$(B)clang $(call FLAGS,$(1)) -x objective-c -std=gnu99 -O2 -fobjc-arc $(SAFE) $(WARN) $(INC) $$(DEMO_DEFS) -c $$< -o $$@
$(BUILD)/$(1)/$(NAME): $(BUILD)/$(1)/MPDemo.o
$(patsubst app/%.m,$(BUILD)/$(1)/%.o,$(filter-out app/MPCore.m,$(wildcard app/*.m))): EXTRA := -include demo/demo_net.h
$(BUILD)/$(1)/MPCore.o: EXTRA := -include demo/demo_keychain.h
$(BUILD)/$(1)/mp_audio.o: EXTRA := -include demo/demo_mute.h
endef
$(foreach a,$(ARCHS),$(eval $(call DEMO_RULES,$(a))))
