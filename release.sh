#!/bin/zsh
# Makes a notarized disk image that opens on any Mac without a warning. See docs/RELEASING.md.
#   ./release.sh            build, sign, notarize and check build/<App>-<version>.dmg
#   ./release.sh --upload   also publish it as GitHub release v<version>
# Needs a "Developer ID Application" certificate and an App Store Connect API key:
# ASC_KEY_ID and ASC_ISSUER_ID, set in the environment or in ~/.appstoreconnect/release.env (RELEASE_ENV to change).
set -e -o pipefail
cd "${0:A:h}"
ENV_FILE=${RELEASE_ENV:-$HOME/.appstoreconnect/release.env}
[[ -f $ENV_FILE ]] && . "$ENV_FILE"
KEY=${ASC_KEY_PATH:-$HOME/.appstoreconnect/private_keys/AuthKey_${ASC_KEY_ID:?Set ASC_KEY_ID}.p8}
AUTH=(--key "$KEY" --key-id "$ASC_KEY_ID" --issuer "${ASC_ISSUER_ID:?Set ASC_ISSUER_ID}")
get() { /usr/libexec/PlistBuddy -c "Print $1" Info.plist }
NAME=$(get CFBundleExecutable) VERSION=$(get CFBundleShortVersionString)
APP="build/$NAME.app" DMG="build/${NAME// /-}-$VERSION.dmg" WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
if [[ $1 == --upload ]]; then
  [[ -z $(git status --porcelain) && $(git rev-parse HEAD) == $(git rev-parse @{u}) ]] || { echo "Commit and push first."; exit 1 }
fi

notarize() {
  xcrun notarytool submit "$1" $AUTH --wait --timeout 30m --output-format json > "$WORK/result.json"
  [[ $(plutil -extract status raw "$WORK/result.json") == Accepted ]] && return
  xcrun notarytool log "$(plutil -extract id raw "$WORK/result.json")" $AUTH      # says what Apple did not like
  exit 1
}

ARCHS="arm64 x86_64" SIGN_ID="Developer ID Application" ./build.sh
codesign --verify --strict "$APP"
echo "Notarizing the app..."
ditto -c -k --keepParent "$APP" "$WORK/app.zip"
notarize "$WORK/app.zip"
xcrun stapler staple -q "$APP"

echo "Notarizing the disk image..."
mkdir "$WORK/dmg"
ditto "$APP" "$WORK/dmg/$NAME.app"
ln -s /Applications "$WORK/dmg/Applications"
rm -f "$DMG"
hdiutil create -quiet -volname "$NAME" -srcfolder "$WORK/dmg" -format UDZO "$DMG"
codesign --sign "Developer ID Application" --timestamp "$DMG"
notarize "$DMG"
xcrun stapler staple -q "$DMG"

xcrun stapler validate -q "$DMG"
spctl -a -vv "$APP"
spctl -a -vv -t open --context context:primary-signature "$DMG"
shasum -a 256 "$DMG"
[[ $1 == --upload ]] || exit 0

REPO=$(gh repo view --json url --jq .url) TAG="v$VERSION" FILE=${DMG:t}
gh release view "$TAG" >/dev/null 2>&1 && { echo "$TAG is already released. Raise the version in Info.plist."; exit 1 }
PREV=$(gh release list --limit 1 --json tagName --jq '.[0].tagName // empty')
cat > "$WORK/notes.md" <<NOTES
**[Download $NAME $VERSION for Mac]($REPO/releases/download/$TAG/$FILE)**

Open the \`.dmg\` and drag $NAME to Applications. Needs macOS $(get LSMinimumSystemVersion) or later, on Apple silicon or Intel. Signed and notarized by Apple.

It is not on the Mac App Store, because apps there are not allowed to clean other apps' caches.

[Source code for this version]($REPO/tree/$TAG)${PREV:+ · [Changes since $PREV]($REPO/compare/$PREV...$TAG)}

SHA-256: \`$(shasum -a 256 "$DMG" | cut -d' ' -f1)\`
NOTES
gh release create "$TAG" "$DMG" --target "$(git rev-parse HEAD)" --title "$NAME $VERSION" --notes-file "$WORK/notes.md"
exit 0
