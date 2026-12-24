#!/usr/bin/env bash
# Tests scripts/release.sh: snapshot and release metadata, the JSON copy, input checks, the bump and its refusal.
set -euo pipefail
script="$(cd "$(dirname "$0")" && pwd)/release.sh"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
failures=0
sha="0123456789abcdef0123456789abcdef01234567"

check() {
	if [[ "$2" == "$3" ]]; then echo "ok   $1"; else echo "FAIL $1: expected '$3', got '$2'"; failures=$((failures + 1)); fi
}
value() { grep "^$1=" <<< "$2" | cut -d= -f2-; }

mkdir -p "$work/runtime"
echo "1.4.2" > "$work/runtime/VERSION"

out="$(RELEASE_DATE=2026-12-24T00:00:00Z bash "$script" --root "$work" metadata --snapshot --build-id 17 --revision "$sha" --json "$work/v.json")"
check "snapshot version" "$(value version "$out")" "1.4.2-snapshot"
check "snapshot build version" "$(value build_version "$out")" "1.4.2-snapshot+17"
check "snapshot channel" "$(value channel "$out")" "beta"
check "snapshot tag" "$(value tag "$out")" "snapshot"
check "commit" "$(value commit "$out")" "0123456"
check "next version" "$(value next_version "$out")" "1.5.0"
check "build date" "$(value build_date "$out")" "2026-12-24T00:00:00Z"
check "json is valid and matches" "$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["build_version"])' "$work/v.json")" "1.4.2-snapshot+17"

out="$(bash "$script" --root "$work" metadata --build-id 18 --revision "$sha")"
check "release version" "$(value version "$out")" "1.4.2"
check "release channel" "$(value channel "$out")" "stable"
check "release tag" "$(value tag "$out")" "v1.4.2"

check "a non-numeric build ID is refused" "$(bash "$script" --root "$work" metadata --build-id x --revision "$sha" >/dev/null 2>&1; echo $?)" "2"
check "a short revision is refused" "$(bash "$script" --root "$work" metadata --build-id 1 --revision abc >/dev/null 2>&1; echo $?)" "2"
echo "1.4" > "$work/runtime/VERSION"
check "a bad VERSION is refused" "$(bash "$script" --root "$work" metadata --build-id 1 --revision "$sha" >/dev/null 2>&1; echo $?)" "2"

echo "1.4.2" > "$work/runtime/VERSION"
check "bump prints the next minor" "$(bash "$script" --root "$work" bump --released-version 1.4.2)" "1.5.0"
check "bump writes runtime/VERSION" "$(cat "$work/runtime/VERSION")" "1.5.0"
check "bump refuses when development moved on" "$(bash "$script" --root "$work" bump --released-version 1.4.2 >/dev/null 2>&1; echo $?)" "2"
check "the refused bump leaves VERSION alone" "$(cat "$work/runtime/VERSION")" "1.5.0"

if ((failures)); then echo "$failures failed"; exit 1; fi
echo "release.sh passed"
