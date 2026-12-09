#!/bin/sh
# Build dist/spillover_<version>_amd64.deb: the desktop app, the spillover CLI and the
# spillover-launch launcher, for Debian, Ubuntu and their derivatives.
#
#   scripts/build-deb.sh              build everything in release mode, then package
#   SKIP_BUILD=1 scripts/build-deb.sh package binaries that are already built
#
# Needs: Swift (static standard library support), Node.js with npm, Rust with cargo, the
# WebKitGTK and AppIndicator development packages Tauri lists for Linux, ImageMagick, and
# dpkg-dev (dpkg-deb, dpkg-shlibdeps).
#
# The package installs files only. It has no maintainer scripts: nothing in any home folder,
# shell file, editor setting or Claude configuration is touched when it is installed or removed.
# Users connect editors and terminals from the app (or `spillover install`) and undo it there.
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
VERSION=$(sed -n 's/^let version = "\(.*\)"$/\1/p' "$ROOT/Sources/spillover/main.swift")
ARCH=$(dpkg --print-architecture)
DESKTOP="$ROOT/apps/desktop"
OUT="$ROOT/dist"
PKG="$OUT/deb/spillover_${VERSION}_${ARCH}"
DEB="$OUT/spillover_${VERSION}_${ARCH}.deb"

[ -n "$VERSION" ] || { echo "Could not read the version from Sources/spillover/main.swift" >&2; exit 1; }
for f in "$DESKTOP/package.json" "$DESKTOP/src-tauri/tauri.conf.json" "$DESKTOP/src-tauri/Cargo.toml"; do
    grep -q "\"version\": \"$VERSION\"\|^version = \"$VERSION\"" "$f" \
        || { echo "$f does not carry version $VERSION (scripts/release.sh --bump $VERSION sets it)" >&2; exit 1; }
done

cd "$ROOT"
if [ "${SKIP_BUILD:-0}" != 1 ]; then
    # Both Swift programs link the Swift runtime dynamically and share one copy of it, installed
    # privately in /usr/lib/spillover (see below), so no Swift toolchain is needed.
    for product in spillover spillover-launch; do
        swift build -c release --product "$product"
    done
    (cd "$DESKTOP" && npm ci && npm run build)
    (cd "$DESKTOP/src-tauri" && cargo build --release --locked --features custom-protocol)
fi
BIN=$(swift build -c release --show-bin-path)
APP="$DESKTOP/src-tauri/target/release/spillover-desktop"

rm -rf "$PKG" "$DEB"
mkdir -p "$PKG/DEBIAN" "$PKG/usr/bin" "$PKG/usr/lib/spillover" "$PKG/usr/share/applications" \
    "$PKG/usr/share/doc/spillover" "$PKG/usr/share/metainfo"

install -m 0755 "$BIN/spillover" "$PKG/usr/bin/spillover"
install -m 0755 "$BIN/spillover-launch" "$PKG/usr/bin/spillover-launch"
install -m 0755 "$APP" "$PKG/usr/bin/spillover-desktop"
# Release binaries are already stripped by their build profiles; strip again in case a
# toolchain left symbols behind.
# Keep the .note sections: they carry the build id and the control-flow protection markings.
strip --strip-unneeded --remove-section=.comment \
    "$PKG/usr/bin/spillover" "$PKG/usr/bin/spillover-launch" "$PKG/usr/bin/spillover-desktop"

# The Swift runtime both Swift programs share: every library they load from the toolchain, found
# through the dynamic linker (so indirect ones such as the ICU data come along). The libraries
# find each other through their own $ORIGIN; the programs look only in /usr/lib/spillover.
SWIFT_LIBS=$(swift -print-target-info | tr -d '\n' | sed -n 's/.*"runtimeLibraryPaths": *\[ *"\([^"]*\)".*/\1/p')
[ -n "$SWIFT_LIBS" ] || SWIFT_LIBS=$(dirname "$(command -v swift)")/../lib/swift/linux
SWIFT_LIBS=$(cd "$SWIFT_LIBS" && pwd -P)
ldd "$BIN/spillover" "$BIN/spillover-launch" | awk '$3 ~ /^\// {print $3}' | sort -u | while read -r lib; do
    [ "$(cd "$(dirname "$lib")" && pwd -P)" = "$SWIFT_LIBS" ] || continue
    install -m 0644 "$lib" "$PKG/usr/lib/spillover/"
done
ls "$PKG/usr/lib/spillover"/libswiftCore.so >/dev/null || { echo "The Swift runtime was not found" >&2; exit 1; }
strip --strip-unneeded --remove-section=.comment "$PKG/usr/lib/spillover"/*.so
patchelf --set-rpath /usr/lib/spillover "$PKG/usr/bin/spillover" "$PKG/usr/bin/spillover-launch"

# Icons in the sizes desktop environments ask for, from the one master image.
for size in 16 24 32 48 64 128 256; do
    dir="$PKG/usr/share/icons/hicolor/${size}x${size}/apps"
    mkdir -p "$dir"
    convert "$ROOT/docs/icon.png" -resize "${size}x${size}" -strip "PNG32:$dir/spillover.png"
done

cat > "$PKG/usr/share/applications/spillover.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=Spillover
GenericName=Claude account switcher
Comment=One Claude subscription per folder, window and terminal
Exec=spillover-desktop
Icon=spillover
Terminal=false
Categories=Development;Utility;
Keywords=Claude;account;usage;limits;
StartupWMClass=spillover-desktop
EOF

RELEASE_DAY=$(date -u -d "@$(git -C "$ROOT" log -1 --format=%ct 2>/dev/null || date +%s)" +%F)
cat > "$PKG/usr/share/metainfo/io.github.spillover.metainfo.xml" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<component type="desktop-application">
  <id>io.github.spillover</id>
  <name>Spillover</name>
  <summary>One Claude subscription per folder, window and terminal</summary>
  <metadata_license>MIT</metadata_license>
  <project_license>MIT</project_license>
  <launchable type="desktop-id">spillover.desktop</launchable>
  <description>
    <p>Spillover assigns a Claude account to each project folder, editor window and terminal,
    and shows each account's session and weekly limits with a forecast of when they run out.</p>
  </description>
  <url type="homepage">https://github.com/Saad-ISAA/spillover</url>
  <releases>
    <release version="$VERSION" date="$RELEASE_DAY"/>
  </releases>
</component>
EOF

# Short manual pages pointing at the built-in help.
mkdir -p "$PKG/usr/share/man/man1"
man_page() { # name, summary, body
    {
        printf '.TH %s 1 "" "Spillover %s" "User Commands"\n' "$(echo "$1" | tr a-z A-Z)" "$VERSION"
        printf '.SH NAME\n%s \\- %s\n.SH DESCRIPTION\n%s\n' "$1" "$2" "$3"
        printf '.SH SEE ALSO\n.BR spillover (1),\n.BR spillover-desktop (1),\n.BR spillover-launch (1)\n'
    } | gzip -9n > "$PKG/usr/share/man/man1/$1.1.gz"
}
man_page spillover "assign Claude accounts to folders, windows and terminals" \
    "Manages Claude accounts, folder assignments, editor and terminal connections, and usage limits. Run
.B spillover help
for every command. Nothing outside ~/.spillover changes until you run an install command, and
.B spillover uninstall
undoes every change."
man_page spillover-launch "start Claude on the account assigned to the current folder" \
    "Runs in place of the claude command once an editor or terminal is connected. It looks up the account assigned to the working folder, sets CLAUDE_CONFIG_DIR for it and starts the real claude. A folder with an assignment that cannot be honoured is refused rather than run on the wrong account. Set SPILLOVER_BYPASS=1 to run Claude without routing."
man_page spillover-desktop "tray icon and window for Spillover" \
    "Shows each account's limits, folders and running sessions, and changes them through the spillover command. Options:
.B --hidden
starts in the tray only;
.B --panel
opens the tray panel."

# Debian documentation: copyright in the machine-readable format, and the changelogs gzipped.
{
    cat <<EOF
Format: https://www.debian.org/doc/packaging-manuals/copyright-format/1.0/
Upstream-Name: Spillover
Source: https://github.com/Saad-ISAA/spillover

Files: *
Copyright: 2026 Spillover contributors
License: MIT

Files: usr/bin/spillover-desktop
Copyright: 2026 Spillover contributors
 Tauri Programme within The Commons Conservancy and its contributors (Tauri runtime)
 The Inter Project Authors (Inter typeface, embedded)
 The Nunito Project Authors (Nunito typeface, embedded)
 Lucide Contributors (icons, embedded)
License: MIT and OFL-1.1 and ISC and Apache-2.0
Comment: The Rust crates and npm packages compiled into this program are listed in
 apps/desktop/src-tauri/Cargo.lock and apps/desktop/package-lock.json in the source.
 They are under MIT, Apache-2.0 or compatible permissive licences.

Files: usr/lib/spillover/*
Copyright: Apple Inc. and the Swift project authors
License: Apache-2.0 with Swift Runtime Library Exception
Comment: The Swift runtime, Foundation and libdispatch, from the Swift toolchain the
 programs were built with. lib_FoundationICU.so contains ICU, Copyright Unicode, Inc.
 and others, under the Unicode License v3 (https://www.unicode.org/license.txt).

License: Apache-2.0 with Swift Runtime Library Exception
 Licensed under the Apache License, Version 2.0, with the Runtime Library
 Exception: as an exception, if you use this Software to compile your source
 code and portions of this Software are embedded into the binary product as a
 result, you may redistribute such product without providing attribution as
 would otherwise be required by Sections 4(a), 4(b) and 4(d) of the License.
 On Debian systems the full text of the Apache License is in
 /usr/share/common-licenses/Apache-2.0.

License: MIT
EOF
    sed -n '/^Permission/,$p' "$ROOT/LICENSE" | sed 's/^$/./; s/^/ /'
    cat <<'EOF'

License: OFL-1.1
 This Font Software is licensed under the SIL Open Font License, Version 1.1.
 The full licence is at https://openfontlicense.org and, on Debian systems, in
 the fonts-inter and fonts-nunito packages' copyright files.

License: Apache-2.0
 Some Rust crates compiled into spillover-desktop are under the Apache License,
 Version 2.0. On Debian systems the full text is in
 /usr/share/common-licenses/Apache-2.0.

License: ISC
 Permission to use, copy, modify, and/or distribute this software for any
 purpose with or without fee is hereby granted, provided that the above
 copyright notice and this permission notice appear in all copies.
 .
 THE SOFTWARE IS PROVIDED "AS IS" AND THE AUTHOR DISCLAIMS ALL WARRANTIES
 WITH REGARD TO THIS SOFTWARE INCLUDING ALL IMPLIED WARRANTIES OF
 MERCHANTABILITY AND FITNESS. IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR
 ANY SPECIAL, DIRECT, INDIRECT, OR CONSEQUENTIAL DAMAGES OR ANY DAMAGES
 WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS, WHETHER IN AN
 ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION, ARISING OUT OF
 OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THIS SOFTWARE.
EOF
} > "$PKG/usr/share/doc/spillover/copyright"

gzip -9n < "$ROOT/CHANGELOG.md" > "$PKG/usr/share/doc/spillover/changelog.gz"
DATE=$(date -R -d "@$(git -C "$ROOT" log -1 --format=%ct 2>/dev/null || date +%s)")
gzip -9n > "$PKG/usr/share/doc/spillover/changelog.Debian.gz" <<EOF
spillover ($VERSION) unstable; urgency=medium

  * Release $VERSION. See changelog.gz for the changes.

 -- Spillover contributors <spillover@users.noreply.github.com>  $DATE
EOF
install -m 0644 "$ROOT/README.md" "$PKG/usr/share/doc/spillover/README.md"

# The packages providing the shared libraries the binaries link against.
SHLIBS=$(mktemp -d)
mkdir -p "$SHLIBS/debian"
printf 'Source: spillover\n\nPackage: spillover\nArchitecture: any\n' > "$SHLIBS/debian/control"
DEPENDS=$(cd "$SHLIBS" && dpkg-shlibdeps -O -l"$PKG/usr/lib/spillover" "$PKG/usr/bin/spillover" \
    "$PKG/usr/bin/spillover-launch" "$PKG/usr/bin/spillover-desktop" "$PKG/usr/lib/spillover"/*.so \
    2>"$SHLIBS/errors" | sed -n 's/^shlibs:Depends=//p')
[ -n "$DEPENDS" ] || cat "$SHLIBS/errors" >&2
rm -rf "$SHLIBS"
[ -n "$DEPENDS" ] || { echo "dpkg-shlibdeps found no dependencies" >&2; exit 1; }
# The tray icon library is loaded at run time, so it does not show up as a link dependency.
DEPENDS="$DEPENDS, libayatana-appindicator3-1"
SIZE=$(du -sk "$PKG/usr" | cut -f1)
cat > "$PKG/DEBIAN/control" <<EOF
Package: spillover
Version: $VERSION
Architecture: $ARCH
Maintainer: Spillover contributors <spillover@users.noreply.github.com>
Installed-Size: $SIZE
Depends: $DEPENDS
Recommends: xdg-utils
Section: devel
Priority: optional
Homepage: https://github.com/Saad-ISAA/spillover
Description: one Claude subscription per folder, window and terminal
 Spillover assigns a Claude account to each project folder, editor window and
 terminal, so several subscriptions can be used side by side. It shows each
 account's session and weekly limits with a forecast of when they run out.
 .
 This package contains the desktop app (tray icon and main window), the
 spillover command-line tool and the spillover-launch launcher. Installing it
 changes nothing in any home folder; connect editors and terminals from the app.
EOF

# Files root-owned, directories 0755, files 0644 unless executable.
find "$PKG" -type d -exec chmod 0755 {} +
find "$PKG" -type f ! -path "*/usr/bin/*" -exec chmod 0644 {} +

(cd "$PKG" && find usr -type f | LC_ALL=C sort | xargs md5sum > DEBIAN/md5sums)
chmod 0644 "$PKG/DEBIAN/md5sums"

dpkg-deb --root-owner-group -Zxz --build "$PKG" "$DEB" >/dev/null
echo "$DEB"
