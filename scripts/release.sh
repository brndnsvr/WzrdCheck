#!/usr/bin/env bash
set -euo pipefail

# WzrdCheck Release Script
# Builds, signs, notarizes, staples, creates the DMG, and optionally publishes
# the GitHub release. Modeled on WakeyWakey's release.sh.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"
cd "$PROJECT_DIR"

APP_NAME="WzrdCheck"
APP_PATH="dist/${APP_NAME}.app"
DIST_DIR="dist"
ICON_PATH="Support/AppIcon-1024.png"
NOTARY_PROFILE="${APP_NAME}-Notarize"

VERSION="${1:-}"
SKIP_BUILD="${SKIP_BUILD:-false}"
PUBLISH="false"

usage() {
    echo "Usage: $0 <version> [--publish]"
    echo ""
    echo "Arguments:"
    echo "  version     Version number (e.g., 1.0.0); must match"
    echo "              CFBundleShortVersionString in Support/Info.plist"
    echo "  --publish   Also push the tag and create the GitHub release"
    echo ""
    echo "Environment variables:"
    echo "  SKIP_BUILD=true   Skip the build step (use existing dist/${APP_NAME}.app)"
    exit 1
}

if [[ -z "$VERSION" ]]; then
    usage
fi

if [[ "${2:-}" == "--publish" ]]; then
    PUBLISH="true"
fi

# The cask's `version` must equal CFBundleShortVersionString exactly, or
# `brew upgrade` loops re-installing. Enforce the match up front.
PLIST_VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Support/Info.plist)"
if [[ "$PLIST_VERSION" != "$VERSION" ]]; then
    echo "ERROR: Version mismatch: requested ${VERSION}, but Support/Info.plist"
    echo "       has CFBundleShortVersionString = ${PLIST_VERSION}."
    echo "       Bump the plist (and CFBundleVersion + CHANGELOG.md), commit, retry."
    exit 1
fi

if ! xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1; then
    echo "ERROR: Keychain profile '${NOTARY_PROFILE}' not found."
    echo "       Create it (once) with:"
    echo "       xcrun notarytool store-credentials \"${NOTARY_PROFILE}\" --apple-id <apple-id> --team-id CMFBMNG959"
    exit 1
fi

DMG_NAME="${APP_NAME}-${VERSION}.dmg"
DMG_PATH="${DIST_DIR}/${DMG_NAME}"

echo "==> Release: ${APP_NAME} v${VERSION}"
echo ""

# Step 1: Build (SPM release build + bundle assembly + Developer ID signing
# with hardened runtime, secure timestamp, and sandbox entitlements).
if [[ "$SKIP_BUILD" != "true" ]]; then
    echo "==> Running tests..."
    make test
    echo "==> Building release..."
    make app
else
    echo "==> Skipping build (SKIP_BUILD=true)"
fi

if [[ ! -d "$APP_PATH" ]]; then
    echo "ERROR: App not found at $APP_PATH"
    exit 1
fi

mkdir -p "$DIST_DIR"

# Step 2: Notarize the .app directly (so the stapled ticket lives on the .app,
# not just the DMG — installed copies validate offline after a reboot).
APP_ZIP="${DIST_DIR}/${APP_NAME}-${VERSION}-app.zip"
echo ""
echo "==> Notarizing .app bundle (this may take a few minutes)..."
ditto -c -k --keepParent "$APP_PATH" "$APP_ZIP"
xcrun notarytool submit "$APP_ZIP" \
    --keychain-profile "$NOTARY_PROFILE" \
    --wait
rm -f "$APP_ZIP"

echo "==> Stapling notarization ticket to .app..."
xcrun stapler staple "$APP_PATH"
xcrun stapler validate "$APP_PATH"

if [[ -f "$DMG_PATH" ]]; then
    echo "==> Removing existing DMG..."
    rm -f "$DMG_PATH"
fi

# Step 3: Create the DMG (containing the stapled .app). The pretty-layout
# pass drives Finder via AppleScript, which fails when the calling terminal
# lacks Automation permission for Finder; fall back to --skip-jenkins, which
# skips only the window styling — the Applications drop-link is unaffected.
echo "==> Creating DMG..."
DMG_ARGS=(
    --volname "$APP_NAME"
    --volicon "$ICON_PATH"
    --window-pos 200 120
    --window-size 600 400
    --icon-size 100
    --icon "${APP_NAME}.app" 150 190
    --app-drop-link 450 190
    --hide-extension "${APP_NAME}.app"
)
if ! create-dmg "${DMG_ARGS[@]}" "$DMG_PATH" "$APP_PATH"; then
    echo "==> Finder scripting failed (Automation permission?); retrying with --skip-jenkins..."
    rm -f "$DMG_PATH"
    create-dmg "${DMG_ARGS[@]}" --skip-jenkins "$DMG_PATH" "$APP_PATH"
fi

echo ""
echo "==> DMG created: $DMG_PATH"
ls -lh "$DMG_PATH"

# Step 4: Notarize and staple the DMG as well.
echo ""
echo "==> Notarizing DMG (this may take a few minutes)..."
xcrun notarytool submit "$DMG_PATH" \
    --keychain-profile "$NOTARY_PROFILE" \
    --wait

echo "==> Stapling notarization ticket..."
xcrun stapler staple "$DMG_PATH"

echo "==> Notarization complete!"

SHA256="$(shasum -a 256 "$DMG_PATH" | awk '{print $1}')"

# Step 5: Publish to GitHub (optional).
if [[ "$PUBLISH" == "true" ]]; then
    echo ""
    echo "==> Publishing to GitHub..."

    if ! git diff-index --quiet HEAD --; then
        echo "ERROR: You have uncommitted changes. Commit or stash them first."
        exit 1
    fi

    TAG="v${VERSION}"

    if git rev-parse "$TAG" >/dev/null 2>&1; then
        echo "ERROR: Tag $TAG already exists"
        exit 1
    fi

    echo "==> Creating tag $TAG..."
    git tag -a "$TAG" -m "Release ${VERSION}"
    git push origin "$TAG"

    echo "==> Creating GitHub release..."
    gh release create "$TAG" \
        --title "${APP_NAME} ${VERSION}" \
        --generate-notes \
        "$DMG_PATH"

    echo ""
    echo "==> GitHub release created!"
else
    echo ""
    echo "==> To publish to GitHub, run:"
    echo "    $0 $VERSION --publish"
fi

echo ""
echo "==> DMG sha256: ${SHA256}"
echo ""
echo "==> Cask edit (~/code/bss/homebrew-tap/Casks/wzrdcheck.rb):"
echo "    version \"${VERSION}\""
echo "    sha256 \"${SHA256}\""
echo ""
echo "==> Done!"
