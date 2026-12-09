#!/bin/sh
# Package a release of Spillover for GitHub Releases and Homebrew.
#
#   scripts/release.sh
#   scripts/release.sh --bump <x.y.z>
#
# --bump only sets the version, in every file that carries it, and stops so the change can be
# committed: Sources/spillover/main.swift, and in apps/desktop package.json, src-tauri/tauri.conf.json
# and src-tauri/Cargo.toml (plus their lock files, so locked builds keep working).
#
# Builds a universal Spillover.app (Apple silicon and Intel) and writes to dist/release/:
#   Spillover-<version>.dmg   open it and drag Spillover to Applications
#   Spillover-<version>.zip   the same app, zipped
#   SHA256SUMS                checksums of both
#   spillover.rb              the Homebrew cask for this version (copy it into the tap)
#
# The version comes from Sources/spillover/main.swift. The working tree must be clean, so the
# release matches a commit (ALLOW_DIRTY=1 skips that check for a trial run).
#
# Signing and notarization (optional, needs an Apple Developer ID):
#   SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)"
#   NOTARY_PROFILE=<profile saved with: xcrun notarytool store-credentials>
# With both set, the app and the disk image are signed, notarized and stapled, so they open
# without a Gatekeeper prompt. Without them the build is ad-hoc signed.
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"
DESKTOP=apps/desktop

# Rewrites `file` through an awk program, keeping the file's permissions (macOS and GNU tools).
rewrite() { # file, awk program, version
    awk -v v="$3" "$2" "$1" > "$1.new" && cat "$1.new" > "$1" && rm -f "$1.new"
}

# The version each file carries (empty when it is not found).
versions() {
    sed -n 's/^let version = "\(.*\)"$/\1/p' Sources/spillover/main.swift
    sed -n 's/^  "version": "\(.*\)",$/\1/p' "$DESKTOP/package.json"
    sed -n 's/^  "version": "\(.*\)",$/\1/p' "$DESKTOP/src-tauri/tauri.conf.json"
    awk '/^\[/ { s = $0 } s == "[package]" && /^version = "/ { gsub(/^version = "|"$/, ""); print; exit }' \
        "$DESKTOP/src-tauri/Cargo.toml"
}

if [ "${1:-}" = "--bump" ]; then
    NEW=${2:-}
    echo "$NEW" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$' || { echo "usage: scripts/release.sh --bump <x.y.z>" >&2; exit 2; }
    rewrite Sources/spillover/main.swift '/^let version = "/ { $0 = "let version = \"" v "\"" } { print }' "$NEW"
    # The top-level "version" of the two JSON files (two-space indent; nested ones are deeper).
    for f in "$DESKTOP/package.json" "$DESKTOP/src-tauri/tauri.conf.json"; do
        rewrite "$f" '!done && /^  "version": "/ { sub(/"version": "[^"]*"/, "\"version\": \"" v "\""); done = 1 } { print }' "$NEW"
    done
    # package-lock.json: the top-level version and the root package's ("" under "packages").
    rewrite "$DESKTOP/package-lock.json" '
        /^  "version": "/ && !top { sub(/"version": "[^"]*"/, "\"version\": \"" v "\""); top = 1 }
        /^    "": \{/ { root = 1 }
        root && /^      "version": "/ { sub(/"version": "[^"]*"/, "\"version\": \"" v "\""); root = 0 }
        { print }' "$NEW"
    # Cargo.toml: the version line of [package]. Cargo.lock: the one after the package name.
    rewrite "$DESKTOP/src-tauri/Cargo.toml" '
        /^\[/ { section = $0 }
        section == "[package]" && /^version = "/ && !done { $0 = "version = \"" v "\""; done = 1 }
        { print }' "$NEW"
    rewrite "$DESKTOP/src-tauri/Cargo.lock" '
        next_is_ours && /^version = "/ { $0 = "version = \"" v "\""; next_is_ours = 0 }
        { next_is_ours = ($0 == "name = \"spillover-desktop\"") ? 1 : next_is_ours }
        { print }' "$NEW"
    [ "$(versions | sort -u)" = "$NEW" ] || { echo "release: the version was not set everywhere" >&2; versions >&2; exit 1; }
    echo "Version set to $NEW in:"
    git status --short -- Sources/spillover/main.swift "$DESKTOP"
    exit 0
fi

VERSION=$(sed -n 's/^let version = "\(.*\)"$/\1/p' Sources/spillover/main.swift)
[ -n "$VERSION" ] || { echo "release: no version in Sources/spillover/main.swift" >&2; exit 1; }
if [ "$(versions | sort -u)" != "$VERSION" ] || [ "$(versions | wc -l | tr -d ' ')" != 4 ]; then
    echo "release: the four files do not carry the same version (scripts/release.sh --bump $VERSION fixes that)" >&2
    exit 1
fi
if [ "${ALLOW_DIRTY:-0}" != 1 ] && [ -n "$(git status --porcelain)" ]; then
    echo "release: commit or stash your changes first (or ALLOW_DIRTY=1 for a trial run)" >&2
    exit 1
fi
if [ -n "${NOTARY_PROFILE:-}" ] && [ -z "${SIGN_IDENTITY:-}" ]; then
    echo "release: NOTARY_PROFILE needs SIGN_IDENTITY (a Developer ID Application identity)" >&2
    exit 1
fi

APP="$ROOT/dist/Spillover.app"
OUT="$ROOT/dist/release"
NAME="Spillover-$VERSION"

UNIVERSAL=1 scripts/build-app.sh
lipo -info "$APP/Contents/MacOS/Spillover"

rm -rf "${OUT:?}"
mkdir -p "$OUT"
WORK=$(mktemp -d)
trap 'rm -rf "${WORK:?}"' EXIT

notarize() {
    xcrun notarytool submit "$1" --keychain-profile "$NOTARY_PROFILE" --wait
}

# Notarize the app itself first, so the ticket is stapled into the bundle that goes into both
# the zip and the disk image.
if [ -n "${NOTARY_PROFILE:-}" ]; then
    ditto -c -k --keepParent "$APP" "$WORK/notarize.zip"
    notarize "$WORK/notarize.zip"
    xcrun stapler staple "$APP"
fi

ditto -c -k --sequesterRsrc --keepParent "$APP" "$OUT/$NAME.zip"

# Disk image: the app next to a link to /Applications.
mkdir -p "$WORK/dmg"
cp -R "$APP" "$WORK/dmg/"
ln -s /Applications "$WORK/dmg/Applications"
hdiutil create -quiet -volname "Spillover $VERSION" -srcfolder "$WORK/dmg" -fs HFS+ -format UDZO \
    -ov "$OUT/$NAME.dmg"
if [ -n "${SIGN_IDENTITY:-}" ]; then
    codesign --force --sign "$SIGN_IDENTITY" --timestamp "$OUT/$NAME.dmg"
fi
if [ -n "${NOTARY_PROFILE:-}" ]; then
    notarize "$OUT/$NAME.dmg"
    xcrun stapler staple "$OUT/$NAME.dmg"
fi

(cd "$OUT" && shasum -a 256 "$NAME.dmg" "$NAME.zip" > SHA256SUMS)
DMG_SHA=$(shasum -a 256 "$OUT/$NAME.dmg" | cut -d' ' -f1)
sed -e "s/@VERSION@/$VERSION/g" -e "s/@SHA256@/$DMG_SHA/g" packaging/homebrew/spillover.rb.in \
    > "$OUT/spillover.rb"

echo
echo "Release $VERSION in $OUT:"
ls -lh "$OUT"
if [ -z "${NOTARY_PROFILE:-}" ]; then
    echo "Not notarized: first launch on other Macs needs approval in System Settings > Privacy & Security."
fi
