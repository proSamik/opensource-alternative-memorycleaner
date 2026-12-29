#!/bin/zsh
# Builds the app into build/. Needs only the Xcode command line tools.
# Set SIGN_ID to choose a certificate; otherwise your first one is used, or an ad-hoc signature.
# Set ARCHS="arm64 x86_64" for an app that runs on Apple silicon and Intel; otherwise it is built for this Mac only.
set -e
cd "${0:A:h}"
NAME=$(/usr/libexec/PlistBuddy -c "Print CFBundleExecutable" Info.plist)
APP="build/$NAME.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" build/icon.iconset
BINS=()
for a in ${=ARCHS:-$(uname -m)}; do
  swiftc -O -wmo -swift-version 5 -target "$a-apple-macos14.4" -parse-as-library Sources/*.swift -o "build/$a.bin"
  BINS+=("build/$a.bin")
done
lipo -create $BINS -output "$APP/Contents/MacOS/$NAME"
rm $BINS
strip -x "$APP/Contents/MacOS/$NAME"
cp Info.plist "$APP/Contents/"
cp Resources/*.jpg "$APP/Contents/Resources/"
if [[ ! -f build/AppIcon.icns || build/AppIcon.icns -ot "$(command ls -t Resources/*.jpg | head -1)" ]]; then      # only when the artwork changed
"$APP/Contents/MacOS/$NAME" --icon build/icon.png
for s in 16 32 128 256 512; do
  sips -z $s $s build/icon.png --out build/icon.iconset/icon_${s}x${s}.png >/dev/null
  sips -z $((s*2)) $((s*2)) build/icon.png --out build/icon.iconset/icon_${s}x${s}@2x.png >/dev/null
done
iconutil -c icns build/icon.iconset -o build/AppIcon.icns
fi
cp build/AppIcon.icns "$APP/Contents/Resources/"
# A real certificate keeps macOS permissions between rebuilds; an ad-hoc signature asks again each time.
ID=${SIGN_ID:-$(security find-identity -v -p codesigning | awk '/Apple Development|Developer ID Application/ {print $2; exit}')}
ENT=(); [[ -f App.entitlements ]] && ENT=(--entitlements App.entitlements)
[[ $SIGN_ID == "Developer ID"* ]] && ENT+=(--timestamp)        # notarization needs a timestamp
codesign --force --options runtime $ENT --sign "${ID:--}" "$APP"
echo "Built $PWD/$APP"
