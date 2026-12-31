# Try BxOS: macOS runtime

Status: **version 0.1.0, a lean source build, not yet run on a Mac.** The build script, the patches, the pins and the CI workflow are here; the parts that can run on Linux (downloads and checksums, patch application, the boot test) were run on Linux. The build itself, signing, HVF and the Cocoa window are **unverified** until the first Mac or `macos-latest` run. The design is in the BxOS docs: [Try BxOS](https://github.com/ortus-boxlang/bx-os/tree/development/docs/try), and this repository's part in [runtimes](https://github.com/ortus-boxlang/bx-os/blob/development/docs/try/runtimes.md).

This repository builds the virtual machine runtime that the [Try BxOS app](https://github.com/ortus-boxlang/bx-os-try) uses on macOS: QEMU for Apple's Hypervisor framework, the UEFI firmware and the libraries QEMU needs. The app itself is in [`bx-os-try`](https://github.com/ortus-boxlang/bx-os-try).

## What is in the runtime

| Part | What |
| --- | --- |
| QEMU | Upstream 11.1.4 for macOS on Apple Silicon, `qemu-system-aarch64` only, with the Hypervisor framework (HVF) accelerator and TCG (for CI), the Cocoa display without OpenGL, user networking and virtio-9p, and six patches from Try Omarchy (below) |
| Network | libslirp 4.9.9 (user networking) |
| Firmware | edk2 for aarch64 from the same QEMU tarball (`roms/edk2-version` says `edk2-stable202408`), and the iPXE `efi-virtio.rom` |
| Libraries | GLib 2.90.3, libintl (gettext 1.0), PCRE2 10.50, pixman 0.46.4, libslirp 4.9.9: Homebrew bottles for macOS 15 on arm64, pinned by SHA-256, relocated to `@rpath` |

The patches, in `runtime/patches/` (each says what it does, why and where it comes from):

| Patch | Why |
| --- | --- |
| `qemu-9p-guest-owner` | The shared folder: the Mac user's files show as the guest user (uid 1000), so the guest can write where the Mac allows it |
| `qemu-darwin-strchrnul-compat` | QEMU built with a new SDK still starts on macOS 15.0 to 15.3 |
| `qemu-hvf-free-page-reclaim` | The base of the next patch; idle without a balloon device |
| `qemu-hvf-mapped-sections` | Fixes a crash (`EXC_GUARD` in `hv_vm_unmap`) when UEFI writes a variable |
| `qemu-cocoa-no-app-nap` | A hidden or covered window does not slow the guest down (App Nap) |
| `qemu-cocoa-product-identity` | The Dock and the menu bar say Try BxOS, not QEMU |

Not in version 1: 3D (VirGL, ANGLE, Cocoa OpenGL), audio, and Try Omarchy's Cocoa input patches (notch, full screen, Command as Super, trackpad, Mac keyboards). They come with the 3D step (see the plan below).

Versions, patches, the source commit and the SHA-256 of every file are in `runtime.json` inside the archive. Licenses: `THIRD_PARTY_NOTICES.md`.

The guest it runs is Arch Linux ARM (aarch64) with BxOS, built by the [image factory](https://github.com/ortus-boxlang/bx-os/blob/development/docs/try/factory.md) in `bx-os`. Because the Mac and the guest are both ARM64, the guest runs at native CPU speed.

## Requirements

- macOS 15 or newer.
- An Apple Silicon Mac.

## The archive

`bxos-try-runtime-macos-arm64-VERSION.tar.gz` holds the folder the app bundles as `Contents/Resources/qemu` (paths from `util/Qemu.bx` in the app):

```text
qemu/
├── bin/qemu-system-aarch64           ad-hoc signed, hypervisor entitlement, rpath @executable_path/../lib
├── lib/libglib-2.0.0.dylib           install names @rpath/NAME, rpath @loader_path
├── lib/libintl.8.dylib
├── lib/libpcre2-8.0.dylib
├── lib/libpixman-1.0.dylib
├── lib/libslirp.0.dylib
├── share/qemu/edk2-aarch64-code.fd   UEFI firmware (64 MiB)
├── share/qemu/edk2-arm-vars.fd       UEFI variables template (64 MiB; QEMU 11.2 renames it edk2-aarch64-vars.fd)
├── share/qemu/efi-virtio.rom         iPXE, only used when a PCI device has no romfile=
├── share/qemu/edk2-licenses.txt
├── share/licenses/                   the license files of every component
├── qemu.entitlements                 for the app's signing step
└── runtime.json                      versions, patches, source commit, SHA-256 of every file
```

QEMU finds `share/qemu` from its own path (`bin/../share/qemu`), so the app needs no `-L`. The app starts it with `-machine virt,gic-version=3 -accel hvf -cpu host -display cocoa`, `romfile=` on its PCI devices, the shared folder as `-fsdev local,...,security_model=none,multidevs=remap,guest_owner_uid=1000,guest_owner_gid=1000` with `-device virtio-9p-pci,fsdev=hs0,mount_tag=bxostry.share`, and QMP and the status port on Unix sockets.

Next to the archive: `.tar.gz.sha-256`, a copy of `runtime.json` as `bxos-try-runtime-macos-arm64-VERSION.json`, and the corresponding source as `bxos-try-runtime-macos-arm64-VERSION-source.tar` (with its `.sha-256`): the QEMU tarball, the dtc tree, the five library source tarballs and this repository's scripts. gzip, not zstd: macOS opens it without extra tools, and the firmware files, mostly zeros, compress well.

## Layout

```text
runtime/
├── VERSION              the runtime version (0.1.0)
├── sources.lock.json    every input: URL, version, SHA-256 (QEMU, dtc, the five bottles and their sources)
├── patches/             one patch per change, each with its reason and origin; series gives the order
├── build.sh             the build: downloads, checks, patches, configures, builds, relocates, signs ad-hoc, archives
├── Builder.bx           the MatchBox half of build.sh: the lock, safe unpacking, the link check, runtime.json
├── QmpSmoke.bx          boots a blank disk to UEFI with the app's arguments and checks QMP, the status port, 9p, the screen
├── Tests.bx             the unit tests of the scripts (no download, no QEMU, no Mac)
├── lib/                 what the scripts share: Options, Files, Bytes, Qmp, Detached (a program run in the background), Checks
├── tests/               the unit test cases
├── qemu.entitlements    the hypervisor entitlement
└── UPSTREAM.md          the Try Omarchy commit the patches come from, and its MIT license
scripts/get-matchbox.sh  downloads the MatchBox snapshot build for this system and checks its SHA-256
THIRD_PARTY_NOTICES.md   every component, its version and license, and how to get the sources
```

## Build

On an Apple Silicon Mac with macOS 15 or newer and the Xcode command line tools. The scripts run on [MatchBox](https://github.com/ortus-boxlang/matchbox) (`MATCHBOX`, else `matchbox` on the PATH); `scripts/get-matchbox.sh` downloads the build CI uses. QEMU's own build still needs the python3 of the command line tools.

```bash
brew install ninja pkgconf    # build tools only, nothing from Homebrew ends up in the runtime
scripts/get-matchbox.sh build/matchbox/matchbox
export MATCHBOX=build/matchbox/matchbox
runtime/build.sh              # writes dist/qemu/ and the archives; downloads are kept in build/downloads
```

Options: `--output DIRECTORY` (default `dist`), `--work DIRECTORY` (default `build`), `--downloads DIRECTORY`, `--no-source` (skip the source archive). Every download is checked against `runtime/sources.lock.json`; Homebrew bottles come from GitHub's container registry with the anonymous token Homebrew itself uses.

On any system (Linux too), `runtime/build.sh --prepare-only` downloads and checks every input, unpacks QEMU and applies the patches without fuzz, then stops. Use it after changing a pin or a patch.

## Test

The unit tests of the scripts, on any system:

```bash
"$MATCHBOX" runtime/Tests.bx
```

The smoke test:

```bash
runtime=dist/qemu
"$MATCHBOX" runtime/QmpSmoke.bx --qemu $runtime/bin/qemu-system-aarch64 \
	--code $runtime/share/qemu/edk2-aarch64-code.fd --vars $runtime/share/qemu/edk2-arm-vars.fd \
	--accelerator hvf --display cocoa
```

It starts QEMU with the app's macOS arguments on a blank 1 GiB disk and checks that QMP answers and the machine runs, the status port socket accepts a connection, the `virtio-9p-pci` device is there with the `bxostry.share` tag, UEFI writes its boot manager text on the serial log, a screendump is not one flat color, and `quit` ends QEMU with exit status 0. `--accelerator tcg --display none` is what CI uses. `--plain-share` leaves out the `guest_owner_*` options for a QEMU without our 9p patch (a Linux distribution's QEMU).

Checked on Linux so far: the test passes in about 11 seconds under TCG with QEMU 11.1.4 built here on Linux with the patches applied (the 9p patch included, so the `guest_owner_*` options were exercised) and the firmware from the 11.1.4 tarball; Ubuntu's QEMU 8.2 passes with `--plain-share` and refuses `guest_owner_uid` without it.

## CI

`.github/workflows/runtime.yml` runs on pull requests, on pushes to `development` and `main`, and by hand. Downloads are cached by the hash of `sources.lock.json`.

| Job | What it proves |
| --- | --- |
| Linux | The scripts parse (`bash -n`, shellcheck), no em dash crept in, the unit tests pass, every pinned input downloads with the right SHA-256, every patch applies to QEMU 11.1.4 without fuzz, and a blank disk boots to UEFI with the app's arguments (Ubuntu's QEMU, our firmware, TCG) |
| macOS (`macos-latest`, Apple Silicon) | `build.sh` builds; `-accel help` lists `hvf` and `tcg`, `-display help` lists `cocoa`, `virtio-9p-pci` and user networking are there; `otool -L` shows no library outside the runtime and the system; the ad-hoc signature with the hypervisor entitlement verifies; the archive matches its `.sha-256` and runs on its own; a blank disk boots to UEFI under TCG with no window. A second boot with the Cocoa window may fail (hosted runners are not known to allow it) and does not fail the job. The archive, its `.sha-256` and `runtime.json` are uploaded as an artifact, the source archive as another (kept 7 days) |

What CI does not prove: **HVF.** GitHub's Apple Silicon runners have no nested virtualization, so `-accel hvf` cannot start there. HVF, the Cocoa window, the shared folder as the guest user, App Nap and host sleep are checked by hand on a real Mac before each release (below), or later on a self-hosted Apple Silicon runner.

## Signing

This repository signs ad-hoc: `build.sh` signs each library, then QEMU with `qemu.entitlements` (`com.apple.security.hypervisor`), because rewriting the libraries' paths breaks the linker's signature and an Apple Silicon Mac runs no unsigned code. That is enough for development on a Mac.

Developer ID signing and notarization happen in the app's CI, not here: it unpacks the runtime into the app's resources, signs each library and then QEMU with `--options runtime --timestamp --entitlements qemu.entitlements` and the Ortus Developer ID, inside out, and Tauri then signs and notarizes the whole app. The release build has no `com.apple.security.cs.allow-jit`, so TCG does not work under the hardened runtime; the app always uses HVF on macOS.

## Releases

The same flow as BxOS. `runtime/VERSION` holds the base version, and `scripts/release.sh` (tested by `scripts/release-test.sh`) does the rest.

| Push to | Version | Publishes |
|---|---|---|
| `development` | `X.Y.Z-snapshot+BUILD` | S3 channel `snapshot` and the rolling GitHub release `snapshot`, both replaced by the next snapshot |
| `main` | `X.Y.Z` | S3 `stable`, tag `vX.Y.Z` and its GitHub release. Then development moves to the next minor |

Pull requests only build and test. A patch release is a manual edit of `runtime/VERSION` on development before merging to main. `runtime/build.sh --version X.Y.Z[-snapshot] --build FILE` is what CI runs; `FILE` (from `scripts/release.sh metadata --json`) stamps `runtime.json` with the build version, number, date, commit and channel.

Each release is the archive, its `.sha-256`, the `runtime.json` copy and the source archive. On S3:

```text
https://downloads.ortussolutions.com/ortussolutions/bxos/try/runtime/macos-arm64/VERSION/   the files (X.Y.Z-snapshot or X.Y.Z)
https://downloads.ortussolutions.com/ortussolutions/bxos/try/runtime/macos-arm64/latest.json  {snapshot, stable}: version, build, url, sha256, size, source, manifest
```

The app follows `snapshot` on its development branch and pins an exact `stable` version for its releases (its `runtime.lock.json`).

Before each release, on an Apple Silicon Mac (by hand, until a self-hosted runner does it):

1. `runtime/build.sh`, then the smoke test with `--accelerator hvf --display cocoa`.
2. The BxOS aarch64 image with the app's exact launch plan: it boots under HVF in the Cocoa window, with the Try BxOS name and icon.
3. A file written in the shared folder by the guest user, and read back on the Mac.
4. With the window hidden or covered, the guest keeps its speed (App Nap); QMP `stop` and `cont` around host sleep.

Plan: version 0.1.0 is checked on a Mac before its release from main; then `--disable-download` with the Python wheels and dtc vendored, as Try Omarchy does; then the 3D runtime from Try Omarchy's full build (VirGL, ANGLE, libepoxy, the Cocoa OpenGL and input patches, SDL audio, the libslirp patches), keeping TCG for CI.

## Starting point

The runtime starts from [Try Omarchy](https://github.com/omacom/try-omarchy) (MIT): the six patches come from its `macos/patches/`, and the way the bottles are pinned, unpacked and relocated follows its `macos/` build scripts. `runtime/UPSTREAM.md` names the commit and keeps its license. We follow their updates and send fixes upstream.

The library pins differ from Try Omarchy's on purpose: its libslirp 4.9.7 bottle was linked against GLib with compatibility version 9001 while its pinned GLib 2.88.3 has 8801, and Try Omarchy builds its own libslirp instead. Here all five bottles are Homebrew's current `arm64_sequoia` set (2026-12-24), linked against each other, and `Builder.bx check-links` fails the build when a library needs a newer compatibility version than the one staged.

## Licenses

QEMU is GPL-2.0. This repository holds the exact sources, patches and build for every binary we ship, and each release carries its corresponding source archive, which is how we offer their source. Every component and its license is listed in `THIRD_PARTY_NOTICES.md`.

Copyright Ortus Solutions for the build scripts and docs in this repository, under the Apache License 2.0 (`LICENSE`). The patches from Try Omarchy keep their MIT license.
