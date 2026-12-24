#!/usr/bin/env bash
# Downloads the MatchBox that runs runtime/*.bx: the official snapshot build of MatchBox's develop branch for this system.
#   scripts/get-matchbox.sh DEST_FILE [--min-build N]
# Checks the download against the SHA-256 in the channel's version.json and refuses a build older than --min-build (default:
# MATCHBOX_MIN_BUILD below, the first build with reproducible compress() and extract( entryPaths )). Prints one summary line.
# Needs bash, curl, jq and sha256sum (or shasum). The same on Linux, macOS and Windows (Git Bash).
set -euo pipefail
MATCHBOX_BASE="https://downloads.ortussolutions.com/ortussolutions/matchbox"
MATCHBOX_CHANNEL="snapshot"
MATCHBOX_MIN_BUILD=382
dest="${1:-}"; shift || true
min_build="$MATCHBOX_MIN_BUILD"
while (($#)); do
	case "$1" in
		--min-build) min_build="$2"; shift 2 ;;
		*) echo "usage: scripts/get-matchbox.sh DEST_FILE [--min-build N]" >&2; exit 2 ;;
	esac
done
[[ -n "$dest" ]] || { echo "usage: scripts/get-matchbox.sh DEST_FILE [--min-build N]" >&2; exit 2; }
command -v jq >/dev/null || { echo "get-matchbox.sh: jq is required" >&2; exit 4; }

case "$(uname -s)" in
	Linux) system="linux"; suffix="" ;;
	Darwin) system="macos"; suffix="" ;;
	MINGW* | MSYS* | CYGWIN*) system="windows"; suffix=".exe" ;;
	*) echo "get-matchbox.sh: no MatchBox build for $(uname -s)" >&2; exit 4 ;;
esac
case "$(uname -m)" in
	x86_64 | amd64) arch="x64" ;;
	aarch64 | arm64) arch="arm64" ;;
	*) echo "get-matchbox.sh: no MatchBox build for $(uname -m)" >&2; exit 4 ;;
esac
file="matchbox-$system-$arch$suffix"

sha256() {
	if command -v sha256sum >/dev/null; then sha256sum "$1" | cut -d' ' -f1; else shasum -a 256 "$1" | cut -d' ' -f1; fi
}

work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
curl -fsSL --retry 3 -m 30 -o "$work/version.json" "$MATCHBOX_BASE/$MATCHBOX_CHANNEL/version.json"
build_id="$(jq -r '.build_id // empty' "$work/version.json")"
build="$(jq -r '.build_version // empty' "$work/version.json")"
revision="$(jq -r '.revision // empty' "$work/version.json")"
expected="$(jq -r --arg f "$file" '.artifacts[]? | select(.file == $f) | .sha256' "$work/version.json" | head -n 1)"
[[ "$build_id" =~ ^[0-9]+$ ]] || { echo "get-matchbox.sh: version.json has no build_id" >&2; exit 1; }
(( build_id >= min_build )) || { echo "get-matchbox.sh: the $MATCHBOX_CHANNEL build is $build, older than build $min_build" >&2; exit 1; }
[[ -n "$expected" ]] || { echo "get-matchbox.sh: version.json lists no $file" >&2; exit 1; }

curl -fsSL --retry 3 -m 300 -o "$work/matchbox$suffix" "$MATCHBOX_BASE/$MATCHBOX_CHANNEL/$file"
actual="$(sha256 "$work/matchbox$suffix")"
[[ "$actual" == "$expected" ]] || { echo "get-matchbox.sh: $file has SHA-256 $actual, version.json says $expected" >&2; exit 1; }
chmod 755 "$work/matchbox$suffix"
mkdir -p "$(dirname "$dest")"
mv -f "$work/matchbox$suffix" "$dest"
echo "MatchBox $build (${revision:0:7}) -> $dest"
