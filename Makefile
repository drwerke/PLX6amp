# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 PLX6amp contributors
# Unofficial music-only client compatible with Plex Media Server, for iOS 6 (armv7 + armv7s), built on Linux.
#   make ipa    -> build/$(NAME).ipa (OpenSSL 3.5 LTS); make OSSL=1.1.1 ipa -> build/ssl111/$(NAME).ipa
#   make check  -> strings, architectures, minos, symbols, signature, Info.plist, personal data
#   make tools  -> build/lginstall (for tools/phone_install.sh)
#   make test   -> host tests; run tools/openssl_ios6.sh host asan once (or set HOSSL=/path/to/OpenSSL built for this computer)
# TC: folder with the Theos toolchain (linux/iphone), iPhoneOS9.3.sdk and openssl/ (see tools/setup_toolchain.sh and README).
TC ?= ../legacygram/toolchain
B := $(TC)/linux/iphone/bin/
SDK ?= $(TC)/iPhoneOS9.3.sdk
# TLS library: OSSL=3 (default, OpenSSL 3.5 LTS, built by tools/setup_toolchain.sh) or OSSL=1.1.1 (end of life); SSL= overrides the
# folder. The two variants have separate object folders: their headers are not compatible. BUILD: objects, OUT: the ipa.
OSSL ?= 3
ifeq ($(OSSL),3)
  SSL ?= $(TC)/openssl3
  BUILD := build/ssl3
  OUT := build
else ifeq ($(OSSL),1.1.1)
  SSL ?= $(TC)/openssl
  BUILD := build/ssl111
  OUT := $(BUILD)
else
  $(error OSSL must be 3 or 1.1.1)
endif
SSLLIBS := $(SSL)/lib/libssl.a $(SSL)/lib/libcrypto.a
ARCHS := armv7 armv7s
# app name
NAME := PLX6amp
VERSION := 0.6.0
BUNDLE := org.example.plx6amp
FLAGS = -target $(1)-apple-ios6.0 -arch $(1) -isysroot $(SDK) -miphoneos-version-min=6.0
# Bug of clang 11 (the compiler of this toolchain) on armv7: its last instruction scheduler can swap a store and a load of
# the same address, so the program reads a stale value or crashes. These options turn off that pass and the alias analysis
# it relies on. Keep them for every file compiled with this clang; the OpenSSL recipe (openssl-ios6) uses the same two.
SAFE := -mllvm -enable-aa-sched-mi=false -mllvm -post-RA-scheduler=false
WARN := -Wall -Wextra -Wno-unused-parameter -Werror=unguarded-availability -Werror=implicit-function-declaration
INC := -Isrc -isystem third_party/dr_flac -isystem $(SSL)/include
FRAMEWORKS := -framework UIKit -framework Foundation -framework Security -framework AudioToolbox -framework AVFoundation \
              -framework MediaPlayer -framework CoreFoundation \
              -framework CoreGraphics -framework ImageIO -framework SystemConfiguration
CSRC := $(wildcard src/*.c)
MSRC := $(wildcard app/*.m)
HDR := $(wildcard src/*.h app/*.h)

.PHONY: all ipa check demo tools test clean ssltest eqbench
all: ipa

PLIST := app/Info.plist
ENTITLEMENTS := app/entitlements.plist
# demonstration variant for the screenshots, see demo/demo.mk; -B: everything is compiled again, so a new DEMO_URL is used
demo:
	$(MAKE) -B ipa DEMO=1

# defined only when a library is missing (so that make -B does not run it)
ifneq ($(words $(wildcard $(SSLLIBS))),2)
$(SSLLIBS):
	@echo "OpenSSL (OSSL=$(OSSL)) not found: $@ is missing." >&2
	@echo "Prepare it with tools/setup_toolchain.sh$(if $(filter 1.1.1,$(OSSL)), --with-1.1.1) and use TC=toolchain, or set SSL=/folder/with/include-and-lib." >&2
	@false
endif

ifeq ($(DEMO),1)
include demo/demo.mk
endif

define ARCH_RULES
$(BUILD)/$(1)/%.o: src/%.c $(HDR) | $(SSLLIBS)
	@mkdir -p $$(@D)
	$(B)clang $(call FLAGS,$(1)) -std=gnu99 -O2 $(SAFE) $(WARN) $(INC) $$(EXTRA) -c $$< -o $$@
$(BUILD)/$(1)/%.o: app/%.m $(HDR) | $(SSLLIBS)
	@mkdir -p $$(@D)
	$(B)clang $(call FLAGS,$(1)) -x objective-c -std=gnu99 -O2 -fobjc-arc $(SAFE) $(WARN) $(INC) $$(EXTRA) -c $$< -o $$@
# no -fobjc-arc when linking: it would look for libarclite
$(BUILD)/$(1)/$(NAME): $(patsubst src/%.c,$(BUILD)/$(1)/%.o,$(CSRC)) $(patsubst app/%.m,$(BUILD)/$(1)/%.o,$(MSRC)) $(SSLLIBS)
	$(B)clang $(call FLAGS,$(1)) -Wl,-dead_strip -fuse-ld=$(abspath $(B)ld) -o $$@ $$(filter %.o,$$^) $(SSLLIBS) -lz $(FRAMEWORKS) 2>$$@.log; \
	  rc=$$$$?; grep -vE 'built for iOS Simulator|iOS 6.0.0 is deprecated' $$@.log >&2; exit $$$$rc
endef
$(foreach a,$(ARCHS),$(eval $(call ARCH_RULES,$(a))))

ipa: $(foreach a,$(ARCHS),$(BUILD)/$(a)/$(NAME))
	rm -rf $(OUT)/Payload $(OUT)/$(NAME).ipa
	mkdir -p $(OUT)/Payload/$(NAME).app
	$(B)lipo -create -output $(OUT)/Payload/$(NAME).app/$(NAME) $^
	$(B)strip -S -x $(OUT)/Payload/$(NAME).app/$(NAME)
	sed -e 's/@NAME@/$(NAME)/g' -e 's/@VERSION@/$(VERSION)/g' $(PLIST) > $(OUT)/Payload/$(NAME).app/Info.plist
	cp res/cacert.pem res/img/*.png LICENSE LICENSE-EXCEPTION $(OUT)/Payload/$(NAME).app/
	python3 -I tools/third_party_notices.py $(OSSL) THIRD_PARTY.md $(OUT)/Payload/$(NAME).app/THIRD_PARTY.md
	cp -r res/*.lproj $(OUT)/Payload/$(NAME).app/
	python3 -I tools/neutral_paths.py $(OUT)/Payload/$(NAME).app/$(NAME)
	$(B)ldid -S$(ENTITLEMENTS) -I$(BUNDLE) $(OUT)/Payload/$(NAME).app/$(NAME)
	cd $(OUT) && zip -qryX $(NAME).ipa Payload
	@ls -l $(OUT)/$(NAME).ipa

check: ipa
	python3 -B tools/lint_strings.py --strict
	sh tools/check.sh $(OUT)/Payload/$(NAME).app $(B) $(NAME) $(OSSL)
	python3 -B tools/check_private.py $(OUT)/Payload/$(NAME).app

tools:
	@mkdir -p build
	$(B)clang $(call FLAGS,armv7) -O2 -Wall -Wextra -Wl,-dead_strip -fuse-ld=$(abspath $(B)ld) -framework CoreFoundation -o build/lginstall tools/lginstall/lginstall.c
	$(B)ldid -Stools/lginstall/entitlements.plist build/lginstall

test:
	tests/run.sh

clean:
	rm -rf build

# command line check of the TLS library, to run on the phone and on this computer: the "same" lines must be identical
# (its source comes with the OpenSSL recipe, see tools/openssl_ios6.sh)
ssltest: $(SSLLIBS)
	mkdir -p $(BUILD)
	d="$$(tools/openssl_ios6.sh dir)" && $(B)clang $(call FLAGS,armv7) -std=gnu99 -O2 $(SAFE) $(WARN) $(INC) -Wl,-dead_strip -fuse-ld=$(abspath $(B)ld) -o $(BUILD)/ssltest "$$d/tools/ssltest.c" $(SSLLIBS) -framework CoreFoundation

# command line comparison of the C and NEON equalisers on the phone (tests/eqbench.c): same output, time of each.
# Not part of the app. Same compiler options as the app's sources.
EQB := src/mp_eq.c tests/eqbench_ref.c tests/eqbench.c
eqbench:
	@mkdir -p $(BUILD)
	$(B)clang $(call FLAGS,armv7) -std=gnu99 -O2 $(SAFE) $(WARN) -Isrc -Wl,-dead_strip -fuse-ld=$(abspath $(B)ld) -o $(BUILD)/eqbench $(EQB) -framework CoreFoundation
	$(B)ldid -S $(BUILD)/eqbench
