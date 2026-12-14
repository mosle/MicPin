APP    := MicPin
BUNDLE := build/$(APP).app
PREFIX ?= $(HOME)/Applications

# Signing identity: "-" is ad-hoc for local builds; Scripts/release.sh uses the Developer ID.
SIGN  ?= -
# Universal for release, so the zip runs on Intel Macs too.
ARCHS ?=

ARCH_FLAGS := $(foreach a,$(ARCHS),--arch $(a))
BIN_DIR     = $(shell swift build -c release $(ARCH_FLAGS) --show-bin-path)
# Hardened runtime is required for notarization; a secure timestamp only with a real identity.
SIGN_FLAGS  = --force --options runtime $(if $(filter -,$(SIGN)),,--timestamp)

.PHONY: build bundle install uninstall run dump clean release publish

build:
	swift build -c release $(ARCH_FLAGS)

bundle: build
	rm -rf $(BUNDLE) build/icon
	mkdir -p $(BUNDLE)/Contents/MacOS
	cp $(BIN_DIR)/$(APP) $(BUNDLE)/Contents/MacOS/$(APP)
	cp Resources/Info.plist $(BUNDLE)/Contents/Info.plist
	mkdir -p $(BUNDLE)/Contents/Resources build/icon
	swiftc -O Scripts/AppIcon/main.swift Sources/MicPin/StatusBadge.swift -o build/icon/make-icon
	build/icon/make-icon build/icon/AppIcon.iconset
	iconutil -c icns build/icon/AppIcon.iconset -o $(BUNDLE)/Contents/Resources/AppIcon.icns
	codesign $(SIGN_FLAGS) --sign "$(SIGN)" $(BUNDLE)

install: bundle
	-osascript -e 'quit app "$(APP)"'
	mkdir -p $(PREFIX)
	rm -rf $(PREFIX)/$(APP).app
	cp -R $(BUNDLE) $(PREFIX)/$(APP).app
	open $(PREFIX)/$(APP).app

uninstall:
	-osascript -e 'quit app "$(APP)"'
	rm -rf $(PREFIX)/$(APP).app

run: bundle
	-osascript -e 'quit app "$(APP)"'
	open $(BUNDLE)

dump: build
	$(BIN_DIR)/$(APP) --dump

release:
	Scripts/release.sh build

publish:
	Scripts/release.sh publish

clean:
	rm -rf .build build
