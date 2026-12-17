.PHONY: build test test-packaging run app configure-dev-signing setup-dev-signing verify-dev-signing dev-app open-dev open-installed verify-app verify-production-app verify-public-app archive notarize-dmg notarize release logo-assets verify-logo-assets clean

APP_NAME ?= zDraft
EXECUTABLE_NAME := zdraft
MENUBAR_TEMPLATE_ICON := zdraftMenuBarTemplate.png
BUILD_CONFIG ?= release
APP_VERSION ?= $(shell tr -d '[:space:]' < VERSION)
BUILD_NUMBER ?= $(shell bash Scripts/mac-build-number.sh "$(APP_VERSION)")
BUNDLE_IDENTIFIER ?= com.bearwang.zdraft.app
DISPLAY_NAME ?= $(APP_NAME)
BUILD_CHANNEL ?= production
APPLICATION_SUPPORT_DIRECTORY ?= zdraft
APP_ICON_RESOURCE ?= zdraft.icns
APP_ICON_PLIST_VALUE ?= zdraft
DEV_APP_NAME := zDraft Dev
DEV_APPLICATION_SUPPORT_DIRECTORY := zdraft Dev
GIT_COMMIT ?= $(shell git rev-parse HEAD 2>/dev/null || printf 'unknown')
GIT_COMMIT_DATE ?= $(shell git show -s --format=%cI HEAD 2>/dev/null || true)
GIT_DIRTY ?= $(shell test -z "$$(git status --porcelain 2>/dev/null)" && printf false || printf true)
ARCHS ?=
ARCH_FLAGS := $(foreach arch,$(ARCHS),--arch $(arch))
BIN_PATH = $(shell swift build -c $(BUILD_CONFIG) $(ARCH_FLAGS) --show-bin-path)
SPARKLE_DIR := .build/artifacts/sparkle/Sparkle
SIGNING_IDENTITY ?= -
# Explicit overrides win over the certificate pinned in this repository's local Git config.
ifneq ($(origin DEV_SIGNING_IDENTITY), undefined)
export DEV_SIGNING_IDENTITY
endif
NOTARY_PROFILE ?=
NOTARY_KEYCHAIN ?=
APP_DIR := $(APP_NAME).app
CONTENTS_DIR := $(APP_DIR)/Contents
MACOS_DIR := $(CONTENTS_DIR)/MacOS
RESOURCES_DIR := $(CONTENTS_DIR)/Resources
DIST_DIR := dist
ARCHIVE_NAME := zdraft-$(APP_VERSION).dmg
ARCHIVE_PATH := $(DIST_DIR)/$(ARCHIVE_NAME)

build:
	swift build -c $(BUILD_CONFIG) $(ARCH_FLAGS)

test: test-packaging
	swift run ZDraftSmokeTests
	swift test

test-packaging:
	swift package resolve
	bash Tests/Packaging/development-signing-tests.sh
	bash Tests/Packaging/codesign-interface-tests.sh
	bash Tests/Packaging/dmg-tests.sh
	bash Tests/Packaging/sparkle-tests.sh "$(SPARKLE_DIR)"

run:
	swift run $(EXECUTABLE_NAME)

app: build verify-logo-assets
	test -n "$(APP_VERSION)"
	test -n "$(BUILD_NUMBER)"
	rm -rf "$(APP_DIR)"
	mkdir -p "$(MACOS_DIR)" "$(RESOURCES_DIR)"
	cp "$(BIN_PATH)/$(EXECUTABLE_NAME)" "$(MACOS_DIR)/$(EXECUTABLE_NAME)"
	cp writing-prompts.json "$(RESOURCES_DIR)/writing-prompts.json"
	cp .build/checkouts/ZIPFoundation/LICENSE "$(RESOURCES_DIR)/ZIPFoundation-LICENSE"
	cp -R "$(BIN_PATH)/ZIPFoundation_ZIPFoundation.bundle" "$(RESOURCES_DIR)/"
	cp Packaging/Info.plist "$(CONTENTS_DIR)/Info.plist"
	bash Scripts/embed-sparkle.sh "$(SPARKLE_DIR)" "$(CONTENTS_DIR)" "$(SIGNING_IDENTITY)" "$(BUILD_CHANNEL)"
	@if [ "$(BUILD_CHANNEL)" = "development" ]; then \
		swift Scripts/render-development-icon.swift \
			Design/zdraft-icon.png \
			"$(RESOURCES_DIR)/$(APP_ICON_RESOURCE)"; \
	else \
		cp Design/zdraft.icns "$(RESOURCES_DIR)/$(APP_ICON_RESOURCE)"; \
	fi
	cp Design/zdraft-menubar-template.png "$(RESOURCES_DIR)/$(MENUBAR_TEMPLATE_ICON)"
	/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $(BUNDLE_IDENTIFIER)" "$(CONTENTS_DIR)/Info.plist"
	/usr/libexec/PlistBuddy -c "Set :CFBundleDisplayName $(DISPLAY_NAME)" "$(CONTENTS_DIR)/Info.plist"
	/usr/libexec/PlistBuddy -c "Set :CFBundleName $(DISPLAY_NAME)" "$(CONTENTS_DIR)/Info.plist"
	/usr/libexec/PlistBuddy -c "Set :CFBundleIconFile $(APP_ICON_PLIST_VALUE)" "$(CONTENTS_DIR)/Info.plist"
	/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $(APP_VERSION)" "$(CONTENTS_DIR)/Info.plist"
	/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $(BUILD_NUMBER)" "$(CONTENTS_DIR)/Info.plist"
	/usr/libexec/PlistBuddy -c "Set :ZDraftGitCommit $(GIT_COMMIT)" "$(CONTENTS_DIR)/Info.plist"
	/usr/libexec/PlistBuddy -c "Set :ZDraftGitCommitDate $(GIT_COMMIT_DATE)" "$(CONTENTS_DIR)/Info.plist"
	/usr/libexec/PlistBuddy -c "Set :ZDraftGitDirty $(GIT_DIRTY)" "$(CONTENTS_DIR)/Info.plist"
	/usr/libexec/PlistBuddy -c "Set :ZDraftBuildChannel $(BUILD_CHANNEL)" "$(CONTENTS_DIR)/Info.plist"
	/usr/libexec/PlistBuddy -c "Set :ZDraftApplicationSupportDirectory $(APPLICATION_SUPPORT_DIRECTORY)" "$(CONTENTS_DIR)/Info.plist"
	chmod +x "$(MACOS_DIR)/$(EXECUTABLE_NAME)"
	@if [ "$(SIGNING_IDENTITY)" = "-" ]; then \
		codesign --force --sign - "$(APP_DIR)"; \
	elif [ "$(BUILD_CHANNEL)" = "development" ]; then \
		codesign --force --sign "$(SIGNING_IDENTITY)" "$(APP_DIR)" && \
		./Scripts/resolve-development-signing.sh --verify-bundle "$(APP_DIR)" "$(SIGNING_IDENTITY)"; \
	else \
		codesign --force --options runtime --timestamp --sign "$(SIGNING_IDENTITY)" "$(APP_DIR)"; \
	fi

configure-dev-signing:
	./Scripts/configure-development-signing.sh

setup-dev-signing:
	./Scripts/setup-development-signing.sh "$${DEV_SIGNING_IDENTITY:-zdraft Local Development}"

verify-dev-signing:
	@./Scripts/resolve-development-signing.sh >/dev/null

dev-app: verify-dev-signing
	@dev_signing_identity="$$(./Scripts/resolve-development-signing.sh)" || exit $$?; \
	$(MAKE) app verify-app \
		"APP_NAME=$(DEV_APP_NAME)" \
		BUILD_CONFIG=debug \
		BUNDLE_IDENTIFIER=com.bearwang.zdraft.dev \
		"DISPLAY_NAME=$(DEV_APP_NAME)" \
		BUILD_CHANNEL=development \
		"APPLICATION_SUPPORT_DIRECTORY=$(DEV_APPLICATION_SUPPORT_DIRECTORY)" \
		APP_ICON_RESOURCE=zdraftDev.png \
		APP_ICON_PLIST_VALUE=zdraftDev.png \
		"SIGNING_IDENTITY=$$dev_signing_identity"

open-dev: dev-app
	open "$(DEV_APP_NAME).app"

open-installed:
	open -b com.bearwang.zdraft.app

verify-app:
	test -x "$(MACOS_DIR)/$(EXECUTABLE_NAME)"
	test -x "$(CONTENTS_DIR)/Frameworks/Sparkle.framework/Versions/Current/Autoupdate"
	test -f "$(RESOURCES_DIR)/Sparkle-LICENSE"
	test -f "$(RESOURCES_DIR)/ZIPFoundation-LICENSE"
	test -f "$(RESOURCES_DIR)/ZIPFoundation_ZIPFoundation.bundle/Contents/Resources/PrivacyInfo.xcprivacy"
	otool -l "$(MACOS_DIR)/$(EXECUTABLE_NAME)" | grep -F '@executable_path/../Frameworks'
	test -f "$(RESOURCES_DIR)/$(APP_ICON_RESOURCE)"
	test -f "$(RESOURCES_DIR)/$(MENUBAR_TEMPLATE_ICON)"
	cmp writing-prompts.json "$(RESOURCES_DIR)/writing-prompts.json"
	/usr/libexec/PlistBuddy -c "Print :UTExportedTypeDeclarations:0:UTTypeTagSpecification:public.filename-extension:0" "$(CONTENTS_DIR)/Info.plist" | grep -Fx zdraft
	/usr/libexec/PlistBuddy -c "Print :CFBundleExecutable" "$(CONTENTS_DIR)/Info.plist" | grep -Fx "$(EXECUTABLE_NAME)"
	/usr/libexec/PlistBuddy -c "Print :CFBundleName" "$(CONTENTS_DIR)/Info.plist" | grep -Fx "$(DISPLAY_NAME)"
	/usr/libexec/PlistBuddy -c "Print :CFBundleIconFile" "$(CONTENTS_DIR)/Info.plist" | grep -Fx "$(APP_ICON_PLIST_VALUE)"
	codesign --verify --deep --strict --verbose=2 "$(APP_DIR)"
	test ! -e "$(RESOURCES_DIR)/Runtime"
	/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$(CONTENTS_DIR)/Info.plist" | grep -Fx "$(BUNDLE_IDENTIFIER)"
	/usr/libexec/PlistBuddy -c "Print :CFBundleDisplayName" "$(CONTENTS_DIR)/Info.plist" | grep -Fx "$(DISPLAY_NAME)"
	/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$(CONTENTS_DIR)/Info.plist" | grep -Fx "$(APP_VERSION)"
	/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$(CONTENTS_DIR)/Info.plist" | grep -Fx "$(BUILD_NUMBER)"
	/usr/libexec/PlistBuddy -c "Print :ZDraftGitCommit" "$(CONTENTS_DIR)/Info.plist" | grep -Fx "$(GIT_COMMIT)"
	/usr/libexec/PlistBuddy -c "Print :ZDraftBuildChannel" "$(CONTENTS_DIR)/Info.plist" | grep -Fx "$(BUILD_CHANNEL)"
	/usr/libexec/PlistBuddy -c "Print :ZDraftApplicationSupportDirectory" "$(CONTENTS_DIR)/Info.plist" | grep -Fx "$(APPLICATION_SUPPORT_DIRECTORY)"
	/usr/libexec/PlistBuddy -c "Print :LSUIElement" "$(CONTENTS_DIR)/Info.plist" | grep -Fx "false"

verify-production-app: verify-app
	test "$(BUILD_NUMBER)" = "$$(bash Scripts/mac-build-number.sh "$(APP_VERSION)")"
	/usr/libexec/PlistBuddy -c "Print :SUFeedURL" "$(CONTENTS_DIR)/Info.plist" | grep -Fx "https://zdraft.app/downloads/appcast.xml"
	/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$(CONTENTS_DIR)/Info.plist" | grep -Fx "com.bearwang.zdraft.app"
	/usr/libexec/PlistBuddy -c "Print :CFBundleDisplayName" "$(CONTENTS_DIR)/Info.plist" | grep -Fx "zDraft"
	/usr/libexec/PlistBuddy -c "Print :ZDraftBuildChannel" "$(CONTENTS_DIR)/Info.plist" | grep -Fx "production"
	/usr/libexec/PlistBuddy -c "Print :ZDraftApplicationSupportDirectory" "$(CONTENTS_DIR)/Info.plist" | grep -Fx "zdraft"

archive: app verify-production-app
	mkdir -p "$(DIST_DIR)"
	./Scripts/create-dmg.sh "$(APP_DIR)" "$(ARCHIVE_PATH)" "$(SIGNING_IDENTITY)"
	./Scripts/verify-dmg.sh "$(ARCHIVE_PATH)" "$(APP_VERSION)"
	shasum -a 256 "$(ARCHIVE_PATH)"

verify-public-app: archive
	./Scripts/verify-public-app.sh "$(APP_DIR)"

notarize-dmg: verify-public-app
	test -n "$(NOTARY_PROFILE)"
	xcrun notarytool submit "$(ARCHIVE_PATH)" --keychain-profile "$(NOTARY_PROFILE)" $(if $(NOTARY_KEYCHAIN),--keychain "$(NOTARY_KEYCHAIN)",) --wait
	xcrun stapler staple "$(ARCHIVE_PATH)"
	./Scripts/verify-dmg.sh "$(ARCHIVE_PATH)" "$(APP_VERSION)" --public

notarize: notarize-dmg
	bash Scripts/generate-appcast.sh "$(SPARKLE_DIR)/bin" "$(ARCHIVE_PATH)" "$(APP_VERSION)"
	shasum -a 256 "$(ARCHIVE_PATH)"

release: test notarize

logo-assets:
	swift Design/generate_logo_assets.swift

verify-logo-assets:
	swift Scripts/verify-logo-assets.swift

clean:
	rm -rf .build "zDraft.app" "$(DEV_APP_NAME).app" "$(DIST_DIR)"
