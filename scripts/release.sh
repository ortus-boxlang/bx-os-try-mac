#!/usr/bin/env bash
# Runtime release versions, the same flow as BxOS (scripts/release.py there): runtime/VERSION holds the base version (0.1.0);
# development builds 0.1.0-snapshot+BUILD for the snapshot channel; a merge to main releases 0.1.0 on the stable channel with tag v0.1.0,
# then development moves to the next minor (0.2.0). A patch release is a manual edit of runtime/VERSION on development before merging.
#   scripts/release.sh metadata [--snapshot] --build-id N --revision SHA [--json FILE]   key=value lines for $GITHUB_OUTPUT
#   scripts/release.sh bump --released-version X.Y.Z                                     runtime/VERSION moves to the next minor; prints it
# --root DIRECTORY (default: the repository) is where runtime/VERSION is.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"

die() { echo "release.sh: $*" >&2; exit 2; }

# The base version from runtime/VERSION.
read_version() {
	local version
	version="$(tr -d '[:space:]' < "$root/runtime/VERSION")"
	[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "runtime/VERSION must hold a base MAJOR.MINOR.PATCH version, not '$version'"
	printf '%s' "$version"
}

# The version after a release: the next minor.
next_minor() {
	local major minor
	IFS=. read -r major minor _ <<< "$1"
	printf '%s.%s.0' "$major" "$((minor + 1))"
}

metadata() {
	local snapshot="no" build_id="" revision="" json=""
	while (($#)); do
		case "$1" in
			--snapshot) snapshot="yes"; shift ;;
			--build-id) build_id="${2:-}"; shift 2 ;;
			--revision) revision="${2:-}"; shift 2 ;;
			--json) json="${2:-}"; shift 2 ;;
			*) die "metadata: unknown option $1" ;;
		esac
	done
	[[ "$build_id" =~ ^[0-9]+$ ]] || die "the build ID must be numeric"
	[[ "$revision" =~ ^[a-f0-9]{40}$ ]] || die "the revision must be a full Git commit SHA"
	local base version channel tag
	base="$(read_version)"
	if [[ "$snapshot" == "yes" ]]; then version="$base-snapshot"; channel="snapshot"; tag="snapshot"; else version="$base"; channel="stable"; tag="v$base"; fi
	local lines=(
		"base_version=$base"
		"version=$version"
		"build_version=$version+$build_id"
		"build_id=$build_id"
		"build_date=${RELEASE_DATE:-$(date -u +%Y-%m-%dT%H:%M:%SZ)}"
		"revision=$revision"
		"commit=${revision:0:7}"
		"channel=$channel"
		"tag=$tag"
		"next_version=$(next_minor "$base")"
	)
	if [[ -n "$json" ]]; then
		local line key value first="yes"
		{
			printf '{\n'
			for line in "${lines[@]}"; do
				key="${line%%=*}"; value="${line#*=}"
				[[ "$first" == "yes" ]] || printf ',\n'
				first="no"
				printf '  "%s": "%s"' "$key" "$value"
			done
			printf '\n}\n'
		} > "$json"
	fi
	printf '%s\n' "${lines[@]}"
}

# Moves runtime/VERSION to the next minor after a release; refuses when development already moved on.
bump() {
	local released=""
	while (($#)); do
		case "$1" in
			--released-version) released="${2:-}"; shift 2 ;;
			*) die "bump: unknown option $1" ;;
		esac
	done
	[[ -n "$released" ]] || die "bump needs --released-version"
	local current next
	current="$(read_version)"
	[[ "$current" == "$released" ]] || die "development is at $current, not the released version $released; refusing to overwrite its version"
	next="$(next_minor "$current")"
	printf '%s\n' "$next" > "$root/runtime/VERSION"
	printf '%s\n' "$next"
}

args=()
while (($#)); do
	case "$1" in
		--root) root="${2:-}"; shift 2 ;;
		*) args+=("$1"); shift ;;
	esac
done
set -- "${args[@]+"${args[@]}"}"
command="${1:-}"
shift || true
case "$command" in
	metadata) metadata "$@" ;;
	bump) bump "$@" ;;
	*) die "usage: scripts/release.sh metadata|bump [options] (see the header)" ;;
esac
