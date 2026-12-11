# Try BxOS: macOS runtime

Status: **design.** Nothing is built yet. The design is in the BxOS docs: [Try BxOS](https://github.com/ortus-boxlang/bx-os/tree/development/docs/try), and this repository's part in [runtimes](https://github.com/ortus-boxlang/bx-os/blob/development/docs/try/runtimes.md).

This repository builds the virtual machine runtime that the [Try BxOS app](https://github.com/ortus-boxlang/bx-os-try) uses on macOS: QEMU for Apple's Hypervisor framework, the patched VirGL renderer, the UEFI firmware and the libraries they need. The app itself is in [`bx-os-try`](https://github.com/ortus-boxlang/bx-os-try).

## What is in the runtime

| Part | What |
| --- | --- |
| QEMU | Built for macOS on Apple Silicon, with the Hypervisor framework (HVF) accelerator and our patches: the Cocoa display (resolution, notch, full screen, Command as Super, Mac keyboards, trackpad scrolling and pinch), audio, the 9p shared folder, memory reclaim |
| Graphics | VirGL, patched to run on Apple's OpenGL |
| Network | libslirp, patched |
| Firmware | edk2 for aarch64 |
| Libraries | Every dylib QEMU and the renderer load, bundled and signed |

The guest it runs is Arch Linux ARM (aarch64) with BxOS, built by the [image factory](https://github.com/ortus-boxlang/bx-os/blob/development/docs/try/factory.md) in `bx-os`. Because the Mac and the guest are both ARM64, the guest runs at native CPU speed.

## Requirements

- macOS 15 or newer.
- An Apple Silicon Mac.

## Layout (planned)

```text
runtime/
├── sources.lock.json    every source: URL, version, SHA-256
├── patches/             one patch per change, each with its reason and upstream link
├── build.sh             the build, the same on a Mac and in CI
├── qemu.entitlements    the hypervisor entitlement
└── tests/               smoke tests: start, display, input, audio, network, the bridge ports
THIRD_PARTY_NOTICES.md   every component and its license
```

## Build (planned)

On an Apple Silicon Mac with the Xcode command line tools:

```bash
runtime/build.sh --output dist/
runtime/tests/run.sh dist/
```

## Releases (planned)

Each release is a versioned archive with a manifest (QEMU, renderer and firmware versions, the patches applied, the source commit), a SHA-256 and a signature:

```text
https://downloads.ortussolutions.com/ortussolutions/bxos/try/runtime/macos-arm64/VERSION/
```

QEMU carries the hypervisor entitlement. Every binary and library is signed with the Ortus Developer ID, and the app that bundles them is notarized. The app pins one runtime version in its `runtime.lock.json`, so a runtime change reaches people with the next app release.

## Starting point

The runtime starts from [Try Omarchy](https://github.com/omacom/try-omarchy) (MIT): the QEMU, VirGL and libslirp patches and the runtime build in its `macos/` folder, and its tests. We follow their updates and send fixes upstream.

## Licenses

QEMU is GPL-2.0. This repository holds the exact sources, patches and build for every binary we ship, which is how we offer their source. Every component and its license is listed in `THIRD_PARTY_NOTICES.md`.

Copyright Ortus Solutions for the build scripts and docs in this repository.
