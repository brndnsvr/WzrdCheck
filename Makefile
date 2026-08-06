APP_NAME     := WzrdCheck
BUNDLE_ID    := com.brndnsvr.WzrdCheck
DIST         := dist
APP          := $(DIST)/$(APP_NAME).app
BINARY       := .build/release/$(APP_NAME)

# Only the Developer ID identity is present in this keychain; override with
# IDENTITY="Apple Development: Brandon Seaver (RFS4K6HZ9X)" once installed.
IDENTITY     ?= Developer ID Application: Brandon Seaver (CMFBMNG959)

# Swap in Support/WzrdCheck-TimeSensitive.entitlements once a provisioning
# profile with the time-sensitive notifications entitlement is available.
ENTITLEMENTS ?= Support/$(APP_NAME).entitlements

.PHONY: all build test release app run open clean

all: app

build:
	swift build

test:
	swift test

release:
	swift build -c release

app: release
	rm -rf "$(APP)"
	mkdir -p "$(APP)/Contents/MacOS" "$(APP)/Contents/Resources"
	cp "$(BINARY)" "$(APP)/Contents/MacOS/$(APP_NAME)"
	cp Support/Info.plist "$(APP)/Contents/Info.plist"
	cp Support/AppIcon.icns "$(APP)/Contents/Resources/AppIcon.icns"
	printf 'APPL????' > "$(APP)/Contents/PkgInfo"
	codesign --force --options runtime --timestamp \
		--entitlements "$(ENTITLEMENTS)" \
		--sign "$(IDENTITY)" "$(APP)"
	codesign --verify --strict "$(APP)"
	@echo "Built and signed $(APP)"

run: app
	open "$(APP)"

clean:
	swift package clean
	rm -rf "$(DIST)"
