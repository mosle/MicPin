APP    := MicPin
BUNDLE := build/$(APP).app
PREFIX ?= $(HOME)/Applications

.PHONY: build bundle install uninstall run dump clean

build:
	swift build -c release

bundle: build
	rm -rf $(BUNDLE) build/icon
	mkdir -p $(BUNDLE)/Contents/MacOS
	cp .build/release/$(APP) $(BUNDLE)/Contents/MacOS/$(APP)
	cp Resources/Info.plist $(BUNDLE)/Contents/Info.plist
	mkdir -p $(BUNDLE)/Contents/Resources build/icon
	swiftc -O Scripts/AppIcon/main.swift Sources/MicPin/StatusBadge.swift -o build/icon/make-icon
	build/icon/make-icon build/icon/AppIcon.iconset
	iconutil -c icns build/icon/AppIcon.iconset -o $(BUNDLE)/Contents/Resources/AppIcon.icns
	codesign --force --sign - $(BUNDLE)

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
	.build/release/$(APP) --dump

clean:
	rm -rf .build build
