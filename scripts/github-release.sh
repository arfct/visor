#!/bin/sh
# Puts one Visor zip on the repository's GitHub releases page as visor.zip,
# tagged v<version>-<build> at the commit built, and marks it the latest, so
# https://github.com/arfct/visor/releases/latest/download/visor.zip gives it.
# Run again for the same build, it replaces the zip and the notes.
#
#   github-release.sh ZIP BUILD VERSION COMMIT NOTES
#
# release.sh --publish calls this for a commit on main. NOTES is a Markdown file.
set -eu

[ $# -eq 5 ] || { echo "usage: github-release.sh ZIP BUILD VERSION COMMIT NOTES" >&2; exit 2; }
zip=$1 build=$2 version=$3 commit=$4 notes=$5
repo=arfct/visor
tag=v$version-$build
[ -s "$notes" ] || { echo "error: no release notes in $notes" >&2; exit 1; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cp "$zip" "$work/visor.zip"

if gh release view "$tag" --repo "$repo" >/dev/null 2>&1; then
  gh release upload "$tag" "$work/visor.zip" --repo "$repo" --clobber
  gh release edit "$tag" --repo "$repo" --notes-file "$notes" --latest
else
  gh release create "$tag" "$work/visor.zip" --repo "$repo" --target "$commit" \
    --title "Visor $version ($build)" --notes-file "$notes" --latest
fi
