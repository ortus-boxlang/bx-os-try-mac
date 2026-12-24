#!/usr/bin/env bash
# Builds the macOS runtime for the Try BxOS app: upstream QEMU with our patches (patches/series), for Apple Silicon, with the
# HVF and TCG accelerators, the Cocoa display (no OpenGL), user networking (libslirp) and virtio-9p, linked against
# checksum-pinned Homebrew bottles of glib, libintl, pcre2, pixman and libslirp (sources.lock.json).
#
#   runtime/build.sh [--output DIRECTORY] [--work DIRECTORY] [--downloads DIRECTORY] [--prepare-only] [--no-source] [--version VERSION] [--build FILE]
#
# Writes to --output (default dist):
#   qemu/                                                     the folder the app bundles as Contents/Resources/qemu
#     bin/qemu-system-aarch64                                 ad-hoc signed, hypervisor entitlement, rpath @executable_path/../lib
#     lib/*.dylib                                             install names @rpath/NAME, rpath @loader_path
#     share/qemu/edk2-aarch64-code.fd, edk2-arm-vars.fd       UEFI firmware and its variables template, from the QEMU tarball
#     share/qemu/efi-virtio.rom, edk2-licenses.txt
#     share/licenses/                                         the license files of every component
#     qemu.entitlements                                       for the app's signing step
#     runtime.json                                            versions, patches, source commit, SHA-256 of every file
#   bxos-try-runtime-macos-arm64-VERSION.tar.gz (+ .sha-256)  the qemu/ folder
#   bxos-try-runtime-macos-arm64-VERSION.json                 a copy of runtime.json
#   bxos-try-runtime-macos-arm64-VERSION-source.tar (+ .sha-256)
#       the corresponding source: the QEMU tarball, the dtc tree QEMU's configure fetched, the five library source tarballs,
#       and this repository's runtime/ folder, README, notices and licenses
#
# --prepare-only downloads and checks every input, unpacks QEMU and applies the patches, then stops. It runs on Linux too (CI
# uses it to prove that the pins and the patches still hold). --downloads keeps the downloads between runs (default
# WORK/downloads); a file there is used only when its SHA-256 matches the lock. --no-source skips the source archive.
# --version is X.Y.Z or X.Y.Z-snapshot (default: runtime/VERSION); --build FILE (scripts/release.sh metadata --json) stamps runtime.json.
#
# Needs MatchBox for the lock, safe unpacking, the link check and runtime.json (runtime/Builder.bx): MATCHBOX, else matchbox on the
# PATH (scripts/get-matchbox.sh downloads the build CI uses), and jq. The full build also needs an Apple Silicon Mac with macOS 15
# or newer, the Xcode command line tools, python3 (QEMU's configure and meson), ninja and pkg-config (Homebrew: brew install ninja pkgconf).
set -euo pipefail

runtime_folder="$(cd "$(dirname "$0")" && pwd -P)"
repository="$(cd "$runtime_folder/.." && pwd -P)"
output="$repository/dist"
work="$repository/build"
downloads=""
prepare_only="no"
source_archive="yes"
version=""
build_stamp=""
usage() { echo "usage: runtime/build.sh [--output DIRECTORY] [--work DIRECTORY] [--downloads DIRECTORY] [--prepare-only] [--no-source] [--version VERSION] [--build FILE]" >&2; exit 2; }
while (($#)); do
	case "$1" in
		--output) [[ $# -ge 2 ]] || usage; output="$2"; shift 2 ;;
		--work) [[ $# -ge 2 ]] || usage; work="$2"; shift 2 ;;
		--downloads) [[ $# -ge 2 ]] || usage; downloads="$2"; shift 2 ;;
		--prepare-only) prepare_only="yes"; shift ;;
		--no-source) source_archive="no"; shift ;;
		--version) [[ $# -ge 2 ]] || usage; version="$2"; shift 2 ;;
		--build) [[ $# -ge 2 ]] || usage; build_stamp="$2"; shift 2 ;;
		*) usage ;;
	esac
done
mkdir -p "$output" "$work"
output="$(cd "$output" && pwd -P)"
work="$(cd "$work" && pwd -P)"
downloads="${downloads:-$work/downloads}"
mkdir -p "$downloads"
downloads="$(cd "$downloads" && pwd -P)"

log() { echo "[build] $*"; }
die() { echo "[build] error: $*" >&2; exit 1; }
sha256() {
	if command -v sha256sum >/dev/null; then sha256sum "$1" | cut -d' ' -f1; else shasum -a 256 "$1" | cut -d' ' -f1; fi
}
matchbox="${MATCHBOX:-matchbox}"
helper() { "$matchbox" "$runtime_folder/Builder.bx" "$@"; }

lock="$runtime_folder/sources.lock.json"
patches="$runtime_folder/patches"
[[ -n "$version" ]] || version="$(tr -d '[:space:]' < "$runtime_folder/VERSION")"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-snapshot)?$ ]] || die "the version is not MAJOR.MINOR.PATCH[-snapshot]: $version"
if [[ -n "$build_stamp" ]]; then
	[[ -f "$build_stamp" ]] || die "no build stamp at $build_stamp"
	build_stamp="$(cd "$(dirname "$build_stamp")" && pwd)/$(basename "$build_stamp")"
fi
name="bxos-try-runtime-macos-arm64-$version"

for tool in curl tar patch bunzip2 jq "$matchbox"; do
	command -v "$tool" >/dev/null || die "missing tool: $tool (MatchBox: set MATCHBOX, or run scripts/get-matchbox.sh)"
done
# a relative MATCHBOX keeps working after a cd
[[ "$matchbox" != */* ]] || matchbox="$(cd "$(dirname "$matchbox")" && pwd -P)/$(basename "$matchbox")"

qemu_version="$(helper value "$lock" qemu.version)"
qemu_file="$(helper value "$lock" qemu.file)"
dtc_commit="$(helper value "$lock" dtc.commit)"
minimum_macos="$(helper value "$lock" minimumMacOS)"

# Downloads: each one is untrusted until its SHA-256 matches the lock. Homebrew bottles come from GitHub's container registry,
# which wants an anonymous bearer token per repository (the same request Homebrew makes).
download() { # file url sha256 formula
	local file="$1" url="$2" expected="$3" formula="$4" target="$downloads/$1" token
	if [[ -f "$target" && ! -L "$target" && "$(sha256 "$target")" == "$expected" ]]; then
		log "have $file"
		return
	fi
	rm -f "$target" "$target.partial"
	log "download $file"
	if [[ -n "$formula" ]]; then
		token="$(curl --fail --silent --show-error --location --proto '=https' --tlsv1.2 --retry 3 --get \
			--data-urlencode 'service=ghcr.io' --data-urlencode "scope=repository:homebrew/core/$formula:pull" \
			'https://ghcr.io/token' | jq -er .token)" ||
			die "no registry token for $formula"
		curl --fail --silent --show-error --location --proto '=https' --proto-redir '=https' --tlsv1.2 --retry 3 \
			--header "Authorization: Bearer $token" --output "$target.partial" "$url" || die "could not download $file"
	else
		curl --fail --silent --show-error --location --proto '=https' --proto-redir '=https' --tlsv1.2 --retry 3 \
			--output "$target.partial" "$url" || die "could not download $file"
	fi
	local actual
	actual="$(sha256 "$target.partial")"
	[[ "$actual" == "$expected" ]] || { rm -f "$target.partial"; die "$file: SHA-256 is $actual, the lock says $expected"; }
	mv "$target.partial" "$target"
}
while IFS=$'\x1f' read -r file url expected formula; do
	download "$file" "$url" "$expected" "$formula"
done < <(helper downloads "$lock")

# QEMU, patched. The tarball is the official signed release, checked above; system tar keeps its few symlinks as they are.
source_parent="$work/source"
rm -rf "$source_parent"
mkdir -p "$source_parent"
log "unpack $qemu_file"
tar -xJf "$downloads/$qemu_file" -C "$source_parent"
source="$source_parent/qemu-$qemu_version"
[[ -f "$source/configure" && -f "$source/ui/cocoa.m" ]] || die "the QEMU tarball does not hold qemu-$qemu_version/"
[[ "$(tr -d '[:space:]' < "$source/VERSION")" == "$qemu_version" ]] || die "the QEMU tarball is not version $qemu_version"
grep -q "^revision = $dtc_commit\$" "$source/subprojects/dtc.wrap" || die "subprojects/dtc.wrap does not pin dtc $dtc_commit"
applied=()
while IFS= read -r patch_file; do
	[[ -z "$patch_file" || "$patch_file" == \#* ]] && continue
	[[ -f "$patches/$patch_file" ]] || die "patches/series names a missing patch: $patch_file"
	log "patch $patch_file"
	# no fuzz: a patch that no longer fits is refreshed by hand
	patch -d "$source" -p1 -F0 -f -s -i "$patches/$patch_file" || die "$patch_file does not apply to QEMU $qemu_version"
	applied+=("$patch_file")
done < "$patches/series"
[[ ${#applied[@]} -gt 0 ]] || die "patches/series lists no patches"
if find "$source" -name '*.rej' -print -quit | grep -q .; then die "rejected hunks left in the source"; fi

if [[ "$prepare_only" == "yes" ]]; then
	log "prepared QEMU $qemu_version with ${#applied[@]} patches in $source (--prepare-only: stopping here)"
	exit 0
fi

[[ "$(uname -s)" == "Darwin" && "$(uname -m)" == "arm64" ]] || die "the build needs an Apple Silicon Mac (use --prepare-only elsewhere)"
for tool in install_name_tool otool codesign file pkg-config ninja shasum git python3; do
	command -v "$tool" >/dev/null || die "missing tool: $tool"
done

# The bottles: unpacked into a private prefix, their pkg-config files pointed at it, so the build never sees /opt/homebrew.
dependencies="$work/dependencies"
rm -rf "$dependencies"
mkdir -p "$dependencies"
pkg_config_folders=""
library_path=""
bottle_rows="$(helper bottles "$lock")"
while IFS=$'\x1f' read -r _ _ root file _; do
	log "unpack $file"
	helper extract "$downloads/$file" "$dependencies" "$root"
	[[ -d "$dependencies/$root/lib" ]] || die "$file has no $root/lib"
	library_path="$library_path${library_path:+:}$dependencies/$root/lib"
	if [[ -d "$dependencies/$root/lib/pkgconfig" ]]; then
		pkg_config_folders="$pkg_config_folders${pkg_config_folders:+:}$dependencies/$root/lib/pkgconfig"
	fi
done <<< "$bottle_rows"
while IFS=$'\x1f' read -r _ _ root _; do
	for pkg_config_file in "$dependencies/$root"/lib/pkgconfig/*.pc; do
		[[ -f "$pkg_config_file" ]] || continue
		chmod u+w "$pkg_config_file"
		while IFS=$'\x1f' read -r other_formula _ other_root _; do
			sed -i '' -e "s|@@HOMEBREW_CELLAR@@/$other_root|$dependencies/$other_root|g" \
				-e "s|@@HOMEBREW_PREFIX@@/opt/$other_formula|$dependencies/$other_root|g" "$pkg_config_file"
		done <<< "$bottle_rows"
		if grep -q '@@HOMEBREW' "$pkg_config_file"; then die "${pkg_config_file#"$dependencies"/} still names a Homebrew path"; fi
	done
done <<< "$bottle_rows"
while IFS=$'\x1f' read -r _ _ _ _ _ _ pkg_config_pairs _; do
	for pair in $pkg_config_pairs; do
		actual="$(env PKG_CONFIG_PATH= PKG_CONFIG_LIBDIR="$pkg_config_folders" pkg-config --modversion "${pair%%=*}")" ||
			die "pkg-config does not find ${pair%%=*} in the bottles"
		[[ "$actual" == "${pair#*=}" ]] || die "${pair%%=*} is $actual, the lock says ${pair#*=}"
	done
done <<< "$bottle_rows"

build="$source/build"
mkdir -p "$build"
log "configure QEMU $qemu_version for macOS $minimum_macos and newer"
(
	cd "$build"
	env MACOSX_DEPLOYMENT_TARGET="$minimum_macos" PKG_CONFIG_PATH= PKG_CONFIG_LIBDIR="$pkg_config_folders" \
		DYLD_FALLBACK_LIBRARY_PATH="$library_path" \
		../configure \
		--prefix="$work/install" \
		--target-list=aarch64-softmmu \
		--without-default-features \
		--enable-system \
		--enable-hvf \
		--enable-tcg \
		--enable-cocoa \
		--disable-opengl \
		--enable-pixman \
		--enable-slirp \
		--enable-fdt=internal \
		--enable-virtfs \
		--audio-drv-list= \
		--disable-debug-info \
		--disable-werror \
		--disable-docs \
		--extra-cflags="-mmacosx-version-min=$minimum_macos -Werror=unguarded-availability-new" \
		--extra-ldflags="-mmacosx-version-min=$minimum_macos -Wl,-headerpad_max_install_names"
)
# strchrnul exists only on macOS 15.4 and newer; see patches/qemu-darwin-strchrnul-compat.patch
if grep -Eq '^[[:space:]]*#define[[:space:]]+HAVE_STRCHRNUL' "$build/config-host.h"; then
	die "configure enabled strchrnul, which macOS $minimum_macos lacks"
fi
[[ "$(git -C "$source/subprojects/dtc" rev-parse HEAD)" == "$dtc_commit" ]] || die "configure fetched a different dtc commit"

log "build qemu-system-aarch64"
env MACOSX_DEPLOYMENT_TARGET="$minimum_macos" DYLD_FALLBACK_LIBRARY_PATH="$library_path" ninja -C "$build" qemu-system-aarch64
file -b "$build/qemu-system-aarch64" | grep -q 'Mach-O 64-bit executable arm64' || die "the build did not make an arm64 Mach-O program"

log "stage"
staged="$output/qemu"
rm -rf "$staged"
mkdir -p "$staged/bin" "$staged/lib" "$staged/share/qemu" "$staged/share/licenses/qemu" "$staged/share/licenses/dtc"
install -m 0755 "$build/qemu-system-aarch64" "$staged/bin/"
while IFS=$'\x1f' read -r formula _ root _ libraries license_files _ source_file source_license_files; do
	for library in $libraries; do install -m 0755 "$dependencies/$root/$library" "$staged/lib/"; done
	mkdir -p "$staged/share/licenses/$formula"
	for license_file in $license_files; do install -m 0644 "$dependencies/$root/$license_file" "$staged/share/licenses/$formula/"; done
	for license_file in $source_license_files; do
		tar -xOf "$downloads/$source_file" "$license_file" > "$staged/share/licenses/$formula/${license_file##*/}"
	done
done <<< "$bottle_rows"
for firmware in edk2-aarch64-code.fd edk2-arm-vars.fd; do
	bunzip2 -c "$source/pc-bios/$firmware.bz2" > "$staged/share/qemu/$firmware"
done
install -m 0644 "$source/pc-bios/efi-virtio.rom" "$source/pc-bios/edk2-licenses.txt" "$staged/share/qemu/"
install -m 0644 "$source/COPYING" "$source/COPYING.LIB" "$source/LICENSE" "$staged/share/licenses/qemu/"
install -m 0644 "$source/roms/ipxe/COPYING" "$staged/share/licenses/qemu/ipxe-COPYING"
install -m 0644 "$source/roms/ipxe/COPYING.GPLv2" "$staged/share/licenses/qemu/ipxe-COPYING.GPLv2"
install -m 0644 "$source/roms/ipxe/COPYING.UBDL" "$staged/share/licenses/qemu/ipxe-COPYING.UBDL"
install -m 0644 "$source/subprojects/dtc/README.license" "$source/subprojects/dtc/BSD-2-Clause" "$source/subprojects/dtc/GPL" \
	"$staged/share/licenses/dtc/"
install -m 0644 "$repository/THIRD_PARTY_NOTICES.md" "$staged/share/licenses/"
install -m 0644 "$runtime_folder/UPSTREAM.md" "$staged/share/licenses/try-omarchy.md"
install -m 0644 "$runtime_folder/qemu.entitlements" "$staged/"

# Relocation: every non-system library becomes @rpath/NAME, found through @executable_path/../lib (QEMU) or @loader_path
# (the libraries). The hardened runtime of the app's release signature ignores DYLD_* variables, so this must be complete.
log "relocate"
rpaths() { otool -l "$1" | awk '$1 == "cmd" { rpath = ($2 == "LC_RPATH") } rpath && $1 == "path" { print $2 }'; }
for image in "$staged"/bin/qemu-system-aarch64 "$staged"/lib/*.dylib; do
	chmod u+w "$image"
	if [[ "$image" == */lib/* ]]; then install_name_tool -id "@rpath/${image##*/}" "$image"; fi
	while read -r dependency; do
		case "$dependency" in /usr/lib/* | /System/Library/* | @rpath/*) continue ;; esac
		[[ -f "$staged/lib/${dependency##*/}" ]] || die "${image##*/} loads $dependency, which is not staged"
		install_name_tool -change "$dependency" "@rpath/${dependency##*/}" "$image"
	done < <(otool -L "$image" | tail -n +2 | sed -E 's/^[[:space:]]+//; s/ \(compatibility version.*$//')
	while read -r old_rpath; do
		[[ -n "$old_rpath" ]] && install_name_tool -delete_rpath "$old_rpath" "$image"
	done < <(rpaths "$image")
	if [[ "$image" == */bin/* ]]; then
		install_name_tool -add_rpath @executable_path/../lib "$image"
	else
		install_name_tool -add_rpath @loader_path "$image"
	fi
done
helper check-links "$staged"

# install_name_tool breaks the linker's ad-hoc signature, and an arm64 Mac runs no unsigned code. Sign ad-hoc again: the
# libraries first, then QEMU with the hypervisor entitlement. The app's CI signs everything again with the Developer ID.
log "sign (ad-hoc)"
for library in "$staged"/lib/*.dylib; do codesign --force --sign - "$library"; done
codesign --force --sign - --entitlements "$runtime_folder/qemu.entitlements" "$staged/bin/qemu-system-aarch64"
codesign --verify --strict --verbose=2 "$staged/bin/qemu-system-aarch64"

log "check"
program="$staged/bin/qemu-system-aarch64"
env -u DYLD_LIBRARY_PATH -u DYLD_FALLBACK_LIBRARY_PATH "$program" --version | grep -q "QEMU emulator version $qemu_version" ||
	die "the staged QEMU does not start or is not $qemu_version"
otool -l "$program" | awk '$1 == "minos" { print $2 }' | grep -qx "$minimum_macos" || die "QEMU's minimum macOS is not $minimum_macos"

commit="$(git -C "$repository" rev-parse HEAD 2>/dev/null || echo unknown)"
if [[ "$commit" != unknown && -n "$(git -C "$repository" status --porcelain 2>/dev/null)" ]]; then commit="$commit-dirty"; fi
helper runtime-json --lock "$lock" --runtime "$staged" --version "$version" --patches "$patches" --commit "$commit" ${build_stamp:+--build "$build_stamp"}

log "archive"
rm -f "$output/$name.tar.gz" "$output/$name.tar.gz.sha-256" "$output/$name.json"
# gzip, not zstd: macOS and Windows can open it without extra tools; the 64 MiB firmware files are mostly zeros and gzip well
COPYFILE_DISABLE=1 tar -C "$output" -czf "$output/$name.tar.gz" qemu
(cd "$output" && shasum -a 256 "$name.tar.gz" > "$name.tar.gz.sha-256")
cp "$staged/runtime.json" "$output/$name.json"

if [[ "$source_archive" == "yes" ]]; then
	log "source archive"
	corresponding="$work/corresponding/$name-source"
	rm -rf "$work/corresponding"
	mkdir -p "$corresponding/downloads" "$corresponding/repository"
	while IFS=$'\x1f' read -r file _ _ formula; do
		[[ -z "$formula" ]] && cp "$downloads/$file" "$corresponding/downloads/"
	done < <(helper downloads "$lock")
	tar -C "$source/subprojects" -czf "$corresponding/downloads/dtc-$dtc_commit.tar.gz" --exclude .git dtc
	cp -R "$runtime_folder" "$corresponding/repository/runtime"
	cp -R "$repository/scripts" "$corresponding/repository/scripts"
	cp "$repository/README.md" "$repository/THIRD_PARTY_NOTICES.md" "$repository/LICENSE" "$corresponding/repository/"
	rm -f "$output/$name-source.tar" "$output/$name-source.tar.sha-256"
	COPYFILE_DISABLE=1 tar -C "$work/corresponding" -cf "$output/$name-source.tar" "$name-source"
	(cd "$output" && shasum -a 256 "$name-source.tar" > "$name-source.tar.sha-256")
fi

log "done: $output/$name.tar.gz ($(du -sh "$staged" | cut -f1) unpacked)"
