#!/bin/bash
#
# prepare-release.sh - check a release tag and build what goes into the GitHub Release.
#
# Usage: scripts/prepare-release.sh <tag> [output folder]
#
#   <tag>   <extension>-v<semver>, e.g. claude-guard-v1.0.0 or k8s-checks-v1.2.0
#   output  defaults to ./release. It gets assets/ (what is uploaded) and notes.md (the release notes).
#
# It refuses to continue unless everything agrees on the version: the tag, the extension's package.json,
# for Claude Guard also CLAUDE_GUARD_VERSION in claude-guard.sh, and a "## [x.y.z] - date" entry in the
# extension's CHANGELOG.md. The same script runs in the release workflow and on your machine, so you can
# try a release before tagging it (it packages HEAD).
#
# In GitHub Actions it also writes name, version, title and prerelease to $GITHUB_OUTPUT.

set -euo pipefail

die() { echo "release: $*" >&2; exit 1; }

tag="${1:-}"
out="${2:-release}"
[ -n "$tag" ] || die "usage: prepare-release.sh <tag> [output folder]   (tag like claude-guard-v1.0.0)"
case "$out" in /*) ;; *) out="$PWD/$out" ;; esac

repo="$(git rev-parse --show-toplevel)" || die "run this inside the repository"
cd "$repo"

re='^([a-z0-9][a-z0-9-]*)-v([0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?)$'
[[ "$tag" =~ $re ]] || die "tag '$tag' is not <extension>-v<major>.<minor>.<patch> (for example claude-guard-v1.0.0)"
name="${BASH_REMATCH[1]}"
version="${BASH_REMATCH[2]}"

dir="extensions/$name"
[ -f "$dir/package.json" ] || die "no extension '$name' ($dir/package.json is missing)"

# package.json: version and title
pkg_version="$(node -p "require('./$dir/package.json').version || ''")"
title="$(node -p "require('./$dir/package.json').title || require('./$dir/package.json').name")"
[ "$pkg_version" = "$version" ] || die "$dir/package.json says version '${pkg_version:-none}', the tag says '$version'. Bump package.json first."

# Claude Guard: the script and the extension travel together
script="claude-guard/claude-guard.sh"
if [ "$name" = "claude-guard" ]; then
  [ -f "$script" ] || die "$script is missing"
  script_version="$(sed -n 's/^CLAUDE_GUARD_VERSION=//p' "$script" | head -n 1)"
  [ "$script_version" = "$version" ] || die "$script says CLAUDE_GUARD_VERSION='${script_version:-none}', the tag says '$version'."
fi

# CHANGELOG.md: the entry for this version becomes the release notes
changelog="$dir/CHANGELOG.md"
[ -f "$changelog" ] || die "$changelog is missing"
notes="$(awk -v v="$version" '
  /^## \[/ { if (found) exit; if (index($0, "## [" v "]") == 1) { found = 1; next } }
  found { print }
' "$changelog")"
notes="$(printf '%s\n' "$notes" | sed -e '/./,$!d')"   # drop leading blank lines
[ -n "$notes" ] || die "$changelog has no '## [$version] - <date>' entry with text under it."

if [ -e "$out" ]; then
  [ -f "$out/notes.md" ] || die "$out exists and is not an earlier release folder; pick another output folder."
  rm -rf "$out"
fi
mkdir -p "$out/assets"
printf '%s\n' "$notes" > "$out/notes.md"

# The extension as a zip (tracked files only, plus the bundled script for Claude Guard so it builds on its own)
stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
git archive HEAD "$dir" | tar -x -C "$stage"
if [ "$name" = "claude-guard" ]; then
  git archive HEAD claude-guard | tar -x -C "$stage"
  (cd "$stage/$dir" && node scripts/sync-script.mjs >/dev/null)
fi
zipname="$name-$version.zip"
mkdir -p "$stage/zip"
mv "$stage/$dir" "$stage/zip/$name-$version"
(cd "$stage/zip" && zip -qr "$out/assets/$zipname" "$name-$version")

if [ "$name" = "claude-guard" ]; then
  git show "HEAD:$script" > "$out/assets/claude-guard.sh"
  chmod +x "$out/assets/claude-guard.sh"
fi

sums="$(cd "$out/assets" && for f in *; do
  if command -v sha256sum >/dev/null 2>&1; then sha256sum "$f"; else shasum -a 256 "$f"; fi
done)"
printf '%s\n' "$sums" > "$out/assets/SHA256SUMS"

prerelease=false
case "$version" in *-*) prerelease=true ;; esac

echo "release: $title $version ($tag)"
echo "release: assets in $out/assets:"
for f in "$out/assets"/*; do echo "  ${f##*/}"; done
echo "release: notes in $out/notes.md:"
sed 's/^/  | /' "$out/notes.md"

if [ -n "${GITHUB_OUTPUT:-}" ]; then
  {
    echo "name=$name"
    echo "version=$version"
    echo "title=$title $version"
    echo "prerelease=$prerelease"
  } >> "$GITHUB_OUTPUT"
fi
