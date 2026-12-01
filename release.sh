#!/bin/bash
# Publishes a versioned FlowSwitch release on GitHub.
#   ./release.sh 0.2.0
# Needs: a "## [0.2.0] - YYYY-MM-DD" section in CHANGELOG.md, a clean working tree,
# and this repo pinned to a GitHub account (git config github.account <name>).
set -euo pipefail
cd "$(dirname "$0")"

die() { echo "release: $*" >&2; exit 1; }

V="${1:-}"
[[ "$V" =~ ^([0-9]+)\.([0-9]+)\.([0-9]+)$ ]] || die "usage: ./release.sh x.y.z"
MAJOR=${BASH_REMATCH[1]}; MINOR=${BASH_REMATCH[2]}; PATCH=${BASH_REMATCH[3]}
TAG="v$V"

# --- account checks (pushes must go to the pinned account only) ---
ACCOUNT=$(git config --get github.account) || die "repo is not pinned: git config github.account <name>"
OWNER=$(git remote get-url origin | sed -nE 's#.*github\.com[:/]([^/]+)/.*#\1#p')
[[ "$OWNER" == "$ACCOUNT" ]] || die "remote owner '$OWNER' is not the pinned account '$ACCOUNT'"
GH_TOKEN=$(gh auth token --user "$ACCOUNT") || die "gh has no login for '$ACCOUNT'"
export GH_TOKEN
LOGIN=$(gh api user --jq .login)
[[ "$LOGIN" == "$ACCOUNT" ]] || die "token belongs to '$LOGIN', expected '$ACCOUNT'"
echo "Releasing $TAG as $ACCOUNT → $(git remote get-url origin)"

# --- repo state ---
[[ -z "$(git status --porcelain)" ]] || die "commit or stash your changes first"
git rev-parse -q --verify "refs/tags/$TAG" >/dev/null && die "tag $TAG already exists"
NOTES=$(awk -v v="$V" '
    index($0, "## [" v "]") == 1 { found = 1; next }
    found && /^## \[/ { exit }
    found { print }' CHANGELOG.md)
[[ -n "${NOTES//[[:space:]]/}" ]] || die "CHANGELOG.md has no '## [$V]' section"

# --- stamp the version into both apps ---
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $V" mac/Info.plist
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $((MAJOR * 10000 + MINOR * 100 + PATCH))" mac/Info.plist
sed -i '' -E \
    -e "s/^(FILEVERSION|PRODUCTVERSION) .*/\1 $MAJOR,$MINOR,$PATCH,0/" \
    -e "s/(VALUE \"(FileVersion|ProductVersion)\", )\"[^\"]*\"/\1\"$V\"/" \
    windows/src/flowswitch.rc
sed -i '' -E \
    -e "s/^#define FS_VERSION \".*\"/#define FS_VERSION \"$V\"/" \
    -e "s/^#define FS_VERSION_W L\".*\"/#define FS_VERSION_W L\"$V\"/" \
    windows/src/version.h

# --- build (also installs the new version on this Mac) ---
mac/build.sh install
windows/build.sh

rm -rf dist && mkdir dist

# Mac: drag-to-Applications disk image, signed with the same local certificate as the app
STAGE=$(mktemp -d)
cp -R mac/build/FlowSwitch.app "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -quiet -volname "FlowSwitch $V" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "dist/FlowSwitch-$V-mac.dmg"
rm -rf "$STAGE"
SIGN_HASH=$(security find-identity -p codesigning | awk '/"FlowSwitch Local Signing"/ {print $2; exit}')
[[ -n "$SIGN_HASH" ]] && codesign --force --sign "$SIGN_HASH" "dist/FlowSwitch-$V-mac.dmg"

cp windows/build/FlowSwitch.exe "dist/FlowSwitch-$V-windows-x64.exe"
(cd dist && shasum -a 256 FlowSwitch-* > SHA256SUMS.txt)
cat dist/SHA256SUMS.txt

# --- commit, tag, push, publish ---
git add mac/Info.plist windows/src/flowswitch.rc windows/src/version.h
git diff --cached --quiet || git commit -q -m "Release $TAG"
git tag -a "$TAG" -m "FlowSwitch $V"
git push -q origin HEAD
git push -q origin "$TAG"
gh release create "$TAG" dist/* --verify-tag --title "FlowSwitch $V" --notes "$NOTES"
gh release view "$TAG" --json url --jq .url
