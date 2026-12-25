# make        build build/locaTex.dmg
# make run    build the app and open it
# make test   run the tests
# make clean  delete everything that was built

# The app is put together outside the project: iCloud tags apps on a synced Desktop, which breaks signing.
STAGE    := $(HOME)/Library/Caches/locaTex-build
APP      := $(STAGE)/locaTex.app
DMG      := build/locaTex.dmg
TARGET   := $(shell uname -m)-apple-macos13.0
SOURCES  := $(wildcard Sources/*.swift)
SWIFTC   := swiftc -swift-version 5 -target $(TARGET)
# Copied into the app, so the app works on a Mac without Tectonic.
TECTONIC ?= $(shell PATH="$$HOME/.local/bin:/opt/homebrew/bin:$$PATH"; command -v tectonic)

.PHONY: all app run test clean

all: $(DMG)
app: $(APP)

$(APP): $(SOURCES) Resources/Info.plist build/AppIcon.icns Makefile
	@test -x "$(TECTONIC)" || { echo "Tectonic not found. Try: brew install tectonic" >&2; exit 1; }
	rm -rf $@
	mkdir -p $@/Contents/MacOS $@/Contents/Resources $@/Contents/Helpers
	$(SWIFTC) -O -o $@/Contents/MacOS/locaTex $(SOURCES)
	cp Resources/Info.plist $@/Contents/
	cp build/AppIcon.icns $@/Contents/Resources/
	cp -L "$(TECTONIC)" $@/Contents/Helpers/tectonic
	codesign --force --sign - $@/Contents/Helpers/tectonic
	codesign --force --sign - $@
	codesign --verify --strict $@

$(DMG): $(APP)
	rm -rf "$(STAGE)/dmg" $@
	mkdir -p build "$(STAGE)/dmg"
	cp -R "$(APP)" "$(STAGE)/dmg/"
	ln -s /Applications "$(STAGE)/dmg/Applications"
	hdiutil create -quiet -volname locaTex -srcfolder "$(STAGE)/dmg" -format UDZO $@
	rm -rf "$(STAGE)/dmg"
	@echo "Built $@"

build/AppIcon.icns: Resources/icon.swift
	mkdir -p build/AppIcon.iconset
	swift Resources/icon.swift build/icon.png
	for s in 16 32 128 256 512; do \
	  sips -z $$s $$s build/icon.png --out build/AppIcon.iconset/icon_$${s}x$${s}.png >/dev/null; \
	  sips -z $$((s*2)) $$((s*2)) build/icon.png --out build/AppIcon.iconset/icon_$${s}x$${s}@2x.png >/dev/null; \
	done
	iconutil -c icns -o $@ build/AppIcon.iconset

build/tests: Sources/Core.swift Tests/main.swift
	mkdir -p build
	$(SWIFTC) -o $@ $^

test: build/tests
	build/tests

run: $(APP)
	open $(APP)

clean:
	rm -rf build "$(STAGE)"
