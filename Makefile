# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 PLX6amp contributors
# Unofficial music-only client compatible with Plex Media Server, for iOS 6 (armv7 + armv7s), built on Linux.
#   make ipa    -> build/$(NAME).ipa
#   make check  -> strings, architectures, minos, symbols, signature, Info.plist, personal data
#   make tools  -> build/lginstall (for tools/phone_install.sh)
#   make test HOSSL=/path/to/openssl-1.1.1w-built-for-this-computer
# TC: folder with the Theos toolchain (linux/iphone), iPhoneOS9.3.sdk and openssl/ (see tools/setup_toolchain.sh and README).
TC ?= ../legacygram/toolchain
B := $(TC)/linux/iphone/bin/
SDK ?= $(TC)/iPhoneOS9.3.sdk
SSL ?= $(TC)/openssl
ARCHS := armv7 armv7s
# app name
NAME := PLX6amp
VERSION := 0.2.0
BUNDLE := org.example.plx6amp
FLAGS = -target $(1)-apple-ios6.0 -arch $(1) -isysroot $(SDK) -miphoneos-version-min=6.0
WARN := -Wall -Wextra -Wno-unused-parameter -Werror=unguarded-availability -Werror=implicit-function-declaration
INC := -Isrc -isystem third_party/dr_flac -isystem $(SSL)/include
FRAMEWORKS := -framework UIKit -framework Foundation -framework Security -framework AudioToolbox -framework AVFoundation \
              -framework MediaPlayer -framework CoreFoundation \
              -framework CoreGraphics -framework ImageIO -framework SystemConfiguration
CSRC := $(wildcard src/*.c)
MSRC := $(wildcard app/*.m)
HDR := $(wildcard src/*.h app/*.h)

.PHONY: all ipa check tools test clean
all: ipa

define ARCH_RULES
build/$(1)/%.o: src/%.c $(HDR)
	@mkdir -p $$(@D)
	$(B)clang $(call FLAGS,$(1)) -std=gnu99 -O2 $(WARN) $(INC) -c $$< -o $$@
build/$(1)/%.o: app/%.m $(HDR)
	@mkdir -p $$(@D)
	$(B)clang $(call FLAGS,$(1)) -x objective-c -std=gnu99 -O2 -fobjc-arc $(WARN) $(INC) -c $$< -o $$@
# no -fobjc-arc when linking: it would look for libarclite
build/$(1)/$(NAME): $(patsubst src/%.c,build/$(1)/%.o,$(CSRC)) $(patsubst app/%.m,build/$(1)/%.o,$(MSRC))
	$(B)clang $(call FLAGS,$(1)) -Wl,-dead_strip -fuse-ld=$(abspath $(B)ld) -o $$@ $$^ $(SSL)/lib/libssl.a $(SSL)/lib/libcrypto.a -lz $(FRAMEWORKS) 2>$$@.log; \
	  rc=$$$$?; grep -vE 'built for iOS Simulator|iOS 6.0.0 is deprecated' $$@.log >&2; exit $$$$rc
endef
$(foreach a,$(ARCHS),$(eval $(call ARCH_RULES,$(a))))

ipa: $(foreach a,$(ARCHS),build/$(a)/$(NAME))
	rm -rf build/Payload build/$(NAME).ipa
	mkdir -p build/Payload/$(NAME).app
	$(B)lipo -create -output build/Payload/$(NAME).app/$(NAME) $^
	$(B)strip -S -x build/Payload/$(NAME).app/$(NAME)
	sed -e 's/@NAME@/$(NAME)/g' -e 's/@VERSION@/$(VERSION)/g' app/Info.plist > build/Payload/$(NAME).app/Info.plist
	cp res/cacert.pem res/img/*.png LICENSE LICENSE-EXCEPTION THIRD_PARTY.md build/Payload/$(NAME).app/
	cp -r res/*.lproj build/Payload/$(NAME).app/
	python3 -I tools/neutral_paths.py build/Payload/$(NAME).app/$(NAME)
	$(B)ldid -Sapp/entitlements.plist -I$(BUNDLE) build/Payload/$(NAME).app/$(NAME)
	cd build && zip -qryX $(NAME).ipa Payload
	@ls -l build/$(NAME).ipa

check: ipa
	python3 -B tools/lint_strings.py --strict
	sh tools/check.sh build/Payload/$(NAME).app $(B) $(NAME)
	python3 -B tools/check_private.py build/Payload/$(NAME).app

tools:
	@mkdir -p build
	$(B)clang $(call FLAGS,armv7) -O2 -Wall -Wextra -Wl,-dead_strip -fuse-ld=$(abspath $(B)ld) -framework CoreFoundation -o build/lginstall tools/lginstall/lginstall.c
	$(B)ldid -Stools/lginstall/entitlements.plist build/lginstall

test:
	tests/run.sh

clean:
	rm -rf build
