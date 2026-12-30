# Releasing

Releases are built on a Mac with `scripts/release.sh` and published as GitHub Releases. The
Homebrew cask lives in a separate tap repository.

## What a release contains

| File | For |
| --- | --- |
| `Spillover-<version>.dmg` | Most people: open it and drag Spillover to Applications. |
| `Spillover-<version>.zip` | Anyone who prefers a zip; also what Homebrew could use instead of the disk image. |
| `SHA256SUMS` | Checksums of both, to verify a download. |
| `spillover.rb` | The Homebrew cask for this version (goes into the tap, not the release). |

The app is universal (Apple silicon and Intel) and needs macOS 14 or later.

## Steps

1. Set the version with `scripts/release.sh --bump x.y.z`. It writes it into
   `Sources/spillover/main.swift` and into the desktop app's `package.json`, `tauri.conf.json` and
   `Cargo.toml` (and their lock files), then stops. Add the release to `CHANGELOG.md`. Commit.
2. Run the tests: `swift test`.
3. Build the release from a clean working tree:

   ```sh
   scripts/release.sh
   ```

   Output goes to `dist/release/`. For a trial run with uncommitted changes, use
   `ALLOW_DIRTY=1 scripts/release.sh`.
4. Check the disk image: open it, drag the app to Applications on a test account or second Mac,
   and launch it.
5. Tag and publish (needs the GitHub CLI, `gh`):

   ```sh
   git tag -a vX.Y.Z -m "Spillover X.Y.Z"
   git push origin main vX.Y.Z
   gh release create vX.Y.Z dist/release/Spillover-X.Y.Z.dmg dist/release/Spillover-X.Y.Z.zip \
       dist/release/SHA256SUMS --title "Spillover X.Y.Z" --notes-file <notes>
   ```

   The notes are the version's section of `CHANGELOG.md`.
6. Update the tap: copy `dist/release/spillover.rb` to `Casks/spillover.rb` in
   `github.com/Saad-ISAA/homebrew-spillover`, commit and push. Check with
   `brew install --cask saad-isaa/spillover/spillover` on a clean machine.

## Linux package

The Debian package is built on Linux (x86-64) with `scripts/build-deb.sh`:

```sh
scripts/build-deb.sh          # release builds of the CLI, launcher and desktop app, then the package
lintian dist/spillover_<version>_amd64.deb
dpkg-deb -c dist/spillover_<version>_amd64.deb   # the file list
dpkg-deb -I dist/spillover_<version>_amd64.deb   # the control data
```

The script checks that `package.json`, `tauri.conf.json` and `Cargo.toml` in `apps/desktop`
carry the same version as `Sources/spillover/main.swift`; `scripts/release.sh --bump x.y.z` sets all
four. `scripts/release.sh` makes the same check before it builds.

What it installs:

| Path | What |
| --- | --- |
| `/usr/bin/spillover`, `/usr/bin/spillover-launch` | The CLI and launcher. They load the Swift runtime only from `/usr/lib/spillover`. |
| `/usr/lib/spillover/` | One private copy of the Swift runtime and Foundation (with its ICU data) that both share, taken from the toolchain that built them; nothing else uses it. |
| `/usr/bin/spillover-desktop` | The desktop app (tray icon and main window). |
| `/usr/share/applications/spillover.desktop` | The menu entry. |
| `/usr/share/icons/hicolor/*/apps/spillover.png` | Icons from 16 to 256 pixels. |
| `/usr/share/metainfo/io.github.spillover.metainfo.xml` | Software-centre metadata. |
| `/usr/share/doc/spillover/` | Copyright (MIT, plus the licences of the fonts, icons and Swift runtime), changelogs, README. |

The package has no maintainer scripts. Installing or removing it never touches a home folder, a
shell file, an editor setting or a Claude configuration: people connect those from the app, and
`spillover uninstall` (or Setup → Undo all changes) reverses them before removing the package.

To check a package without installing it, unpack it and run it from there:

```sh
dpkg-deb -x dist/spillover_<version>_amd64.deb /tmp/spillover-deb
/tmp/spillover-deb/usr/bin/spillover --version
/tmp/spillover-deb/usr/bin/spillover-desktop      # finds the CLI next to itself
```

After installing one, the copies in `~/.spillover/bin` (what chats, editors, MCP servers and the
usage timer start) follow by themselves: the first `spillover` command run from `/usr/bin`, by a
person or the desktop app, updates any copy older than the installed package, and so does the usage
timer's next run. To confirm it, run any command and compare; each pair must have one checksum:

```sh
/usr/bin/spillover --version
sha256sum /usr/bin/spillover ~/.spillover/bin/spillover
sha256sum /usr/bin/spillover-launch ~/.spillover/bin/spillover-launch
```

A copy made after the package was installed (by `spillover install` from another build) is left
alone; `/usr/bin/spillover install` puts the package's back. Programs already running, such as a chat's MCP
server, stay on the old version until they are started again. The update does not restart the gateway
or change settings. Upgrading from 0.1.32 or earlier, the first command must be the one in `/usr/bin`:
the old copy cannot update itself.

Attach the `.deb` to the GitHub release with its checksum added to `SHA256SUMS`.

## Signing and notarization

Without an Apple Developer ID the app is ad-hoc signed. It works, but the first launch on another
Mac needs **System Settings → Privacy & Security → Open Anyway**.

With a Developer ID (Apple Developer Program), releases open without that prompt:

1. Install the "Developer ID Application" certificate in your login keychain.
2. Save notarization credentials once:

   ```sh
   xcrun notarytool store-credentials spillover-notary \
       --apple-id <apple id> --team-id <team id> --password <app-specific password>
   ```

3. Build with both set:

   ```sh
   SIGN_IDENTITY="Developer ID Application: <name> (<team id>)" NOTARY_PROFILE=spillover-notary \
       scripts/release.sh
   ```

   The script signs the app with a secure timestamp and the hardened runtime, notarizes and
   staples it, then signs, notarizes and staples the disk image.

## Homebrew tap

The tap repository is `Saad-ISAA/homebrew-spillover` with one file, `Casks/spillover.rb`. Users
install with `brew install --cask saad-isaa/spillover/spillover`; the cask also links the
`spillover` command. The cask template is `packaging/homebrew/spillover.rb.in`; check changes with
`brew style` from inside the tap.
