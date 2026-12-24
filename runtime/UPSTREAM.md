# Upstream: Try Omarchy

The six QEMU patches in `patches/` come from [Try Omarchy](https://github.com/omacom/try-omarchy) (MIT), from its `macos/patches/` folder at commit [`c265e57e3dbbbf1eabba798db5b593348de79fa5`](https://github.com/omacom/try-omarchy/tree/c265e57e3dbbbf1eabba798db5b593348de79fa5/macos/patches) (2026-12-21). The way `build.sh` downloads Homebrew bottles from GitHub's container registry, checks them by SHA-256, unpacks them safely and rewrites their libraries to `@rpath` follows Try Omarchy's `macos/pinned-runtime-bottles.sh`, `macos/build-qemu-gpu-runtime.sh` and `macos/bundle-macho-dependencies.sh` at the same commit.

| Patch here | Try Omarchy file | Changed here |
| --- | --- | --- |
| `qemu-9p-guest-owner.patch` | `macos/patches/qemu-9p-guest-owner.patch` | header only |
| `qemu-darwin-strchrnul-compat.patch` | `macos/patches/qemu-darwin-strchrnul-compat.patch` | header only |
| `qemu-hvf-free-page-reclaim.patch` | `macos/patches/qemu-hvf-free-page-reclaim.patch` | header only |
| `qemu-hvf-mapped-sections.patch` | `macos/patches/qemu-hvf-mapped-sections.patch` | header only |
| `qemu-cocoa-no-app-nap.patch` | `macos/patches/qemu-cocoa-no-app-nap.patch` | `TRYOMARCHY_APP_NAP` is `BXOSTRY_APP_NAP`; log and activity texts say Try BxOS |
| `qemu-cocoa-product-identity.patch` | `macos/patches/qemu-cocoa-product-identity.patch` | refreshed for QEMU 11.1.4 (no fuzz); default name Try BxOS; `TRYOMARCHY_PRODUCT_ICON` is `BXOSTRY_PRODUCT_ICON`; the fallback icon is `<name>.icns` |

`qemu-cocoa-no-app-nap.patch` follows the approach of OmacVM (MIT, Copyright (c) 2026 Gilles Goetsch), as Try Omarchy's `THIRD_PARTY_NOTICES.md` says.

To follow an upstream change: compare the file at the new commit with ours (below the header), carry the change over, refresh the patch against the pinned QEMU so that `build.sh --prepare-only` applies it without fuzz, and update the commit above and in the patch header.

## Try Omarchy's license

```text
MIT License

Copyright (c) 2026 Try Omarchy contributors

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```
