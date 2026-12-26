# make        build build/localTex.dmg
# make install  build the app and copy it to Applications
# make run    build the app and open it
# make test   run the tests
# make clean  delete everything that was built
#
# make linux    on Ubuntu: test and build the .deb package
# make windows  on Windows: test and build the .zip (without make: py Qt\build.py)
# make test-qt  test the Ubuntu and Windows version on this computer

# The app is put together outside the project: iCloud tags apps on a synced Desktop, which breaks signing.
STAGE    := $(HOME)/Library/Caches/localTex-build
APP      := $(STAGE)/localTex.app
DMG      := build/localTex.dmg
TARGET   := $(shell uname -m)-apple-macos13.0
SOURCES  := $(wildcard Sources/*.swift)
SWIFTC   := swiftc -swift-version 5 -target $(TARGET)
# Copied into the app, so the app works on a Mac without Tectonic.
TECTONIC ?= $(shell PATH="$$HOME/.local/bin:/opt/homebrew/bin:$$PATH"; command -v tectonic)

APPDIR   ?= /Applications

# The terminal pane. This exact version is downloaded and checked once, then kept in STAGE.
TERM_VERSION := 1.21.0
TERM_SHA256  := c419a6dec7f5ad24510c647ae8386a49a2c5a4f8cb17005a240b4d46217f8028
TERM_DIR     := $(STAGE)/SwiftTerm-$(TERM_VERSION)
TERM_LIB     := $(TERM_DIR)/libSwiftTerm.a

.PHONY: all app install run test clean linux windows test-qt

all: $(DMG)
app: $(APP)

$(TERM_LIB):
	rm -rf "$(TERM_DIR)"
	mkdir -p "$(TERM_DIR)/source"
	curl -fsSL "https://github.com/migueldeicaza/SwiftTerm/archive/refs/tags/v$(TERM_VERSION).tar.gz" -o "$(TERM_DIR)/source.tar.gz"
	echo "$(TERM_SHA256)  $(TERM_DIR)/source.tar.gz" | shasum -a 256 -c -
	tar xzf "$(TERM_DIR)/source.tar.gz" -C "$(TERM_DIR)/source" --strip-components 1
	@# SwiftTerm's own build writes this file.
	echo 'enum SwiftTermBuildInfo { static let tag: String? = "v$(TERM_VERSION)", branch: String? = nil, version = "$(TERM_VERSION)" }' \
	  > "$(TERM_DIR)/source/Sources/SwiftTerm/BuildInfo.swift"
	cd "$(TERM_DIR)" && find source/Sources/SwiftTerm -name '*.swift' -not -path '*/iOS/*' > files.txt && \
	  $(SWIFTC) -O -wmo -parse-as-library -suppress-warnings -module-name SwiftTerm -emit-module -emit-module-path SwiftTerm.swiftmodule \
	    -emit-library -static -o libSwiftTerm.a @files.txt

$(APP): $(TERM_LIB) $(SOURCES) $(wildcard Licenses/*) Resources/Info.plist build/AppIcon.icns Makefile
	@test -x "$(TECTONIC)" || { echo "Tectonic not found. Try: brew install tectonic" >&2; exit 1; }
	rm -rf $@
	mkdir -p $@/Contents/MacOS $@/Contents/Resources $@/Contents/Helpers
	$(SWIFTC) -O -o $@/Contents/MacOS/localTex $(SOURCES) -I "$(TERM_DIR)" -L "$(TERM_DIR)" -lSwiftTerm
	cp Resources/Info.plist $@/Contents/
	cp build/AppIcon.icns $@/Contents/Resources/
	mkdir $@/Contents/Resources/Licenses
	cp LICENSE Licenses/README.md Licenses/Tectonic.txt $@/Contents/Resources/Licenses/
	cp "$(TERM_DIR)/source/LICENSE" $@/Contents/Resources/Licenses/SwiftTerm.txt
	cp -L "$(TECTONIC)" $@/Contents/Helpers/tectonic
	codesign --force --sign - $@/Contents/Helpers/tectonic
	codesign --force --sign - $@
	codesign --verify --strict $@

$(DMG): $(APP)
	rm -rf "$(STAGE)/dmg" $@
	mkdir -p build "$(STAGE)/dmg"
	cp -R "$(APP)" "$(STAGE)/dmg/"
	ln -s /Applications "$(STAGE)/dmg/Applications"
	hdiutil create -quiet -volname localTex -srcfolder "$(STAGE)/dmg" -format UDZO $@
	rm -rf "$(STAGE)/dmg"
	@echo "Built $@"

build/AppIcon.icns: Resources/icon.swift Resources/logo.svg
	mkdir -p build/AppIcon.iconset
	swift Resources/icon.swift Resources/logo.svg build/icon.png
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

# Checks first, because building replaces the copy that "make run" opens.
install:
	@! pgrep -xq localTex || { echo "Quit localTex first, then try again." >&2; exit 1; }
	$(MAKE) app
	rm -rf "$(APPDIR)/localTex.app"
	ditto "$(APP)" "$(APPDIR)/localTex.app"
	@echo "Installed $(APPDIR)/localTex.app"

linux:
	python3 Qt/build.py

windows:
	python Qt/build.py

test-qt:
	python3 Qt/build.py test

clean:
	rm -rf build "$(STAGE)"
