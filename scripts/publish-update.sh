#!/bin/sh
# Publishes one Visor zip as a Sparkle update: writes the appcast naming it and
# pushes the appcast and the zip as the gh-pages branch, which GitHub Pages
# serves. The site is public though the repository is private. The branch is
# one commit, replaced each time, so it holds only the newest zip, under its
# own name for the appcast and as Visor.zip, the download link that always
# gives the latest build.
#
#   publish-update.sh ZIP BUILD VERSION SIGNATURE
#
# release.sh --publish calls this. UPDATES_REMOTE names another remote than
# origin, for trying it against a scratch repository.
set -eu

[ $# -eq 4 ] || { echo "usage: publish-update.sh ZIP BUILD VERSION SIGNATURE" >&2; exit 2; }
zip=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
build=$2 version=$3 signature=$4

scripts=$(cd "$(dirname "$0")" && pwd)
cd "$scripts/../App"
feed=$(sed -nE 's/^ *SUFeedURL: (.*)$/\1/p' project.yml)
minimum_system=$(sed -nE 's/^ *macOS: "(.*)"$/\1/p' project.yml | head -1)
remote=${UPDATES_REMOTE:-origin}
git_dir=$(git rev-parse --absolute-git-dir)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
site=$work/site
mkdir "$site"
# An index of its own, so the checkout's is untouched.
export GIT_INDEX_FILE="$work/index"

python3 "$scripts/appcast.py" write "$site/appcast.xml" --build "$build" --version "$version" \
  --url "${feed%/*}/${zip##*/}" --length "$(stat -f %z "$zip")" --signature "$signature" --minimum-system "$minimum_system"
cp "$zip" "$site/"
cp "$zip" "$site/Visor.zip"
# Pages would otherwise run the files through Jekyll.
touch "$site/.nojekyll"

(cd "$site" && git --git-dir="$git_dir" --work-tree=. add -A)
commit=$(git commit-tree "$(git write-tree)" -m "Visor $version ($build)")
git push -q -f "$remote" "$commit:refs/heads/gh-pages"
echo "published ${feed%/*}/${zip##*/}"
echo "latest ${feed%/*}/Visor.zip"
