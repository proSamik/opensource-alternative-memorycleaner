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
EXT="$APP/Contents/PlugIns/Widget.appex"
mkdir -p "$EXT/Contents/MacOS"
BINS=() WIDGETS=() JOBS=()
for a in ${=ARCHS:-$(uname -m)}; do
  swiftc -O -wmo -swift-version 5 -target "$a-apple-macos14.4" -parse-as-library Sources/*.swift -o "build/$a.bin" & JOBS+=($!)
  # The widget is an app extension, which macOS starts through NSExtensionMain.
  swiftc -O -wmo -swift-version 5 -target "$a-apple-macos14.4" -parse-as-library -application-extension -module-name Widget \
    -Xlinker -e -Xlinker _NSExtensionMain Widget/Widget.swift Sources/Stats.swift -o "build/$a.widget" & JOBS+=($!)
  BINS+=("build/$a.bin") WIDGETS+=("build/$a.widget")
done
for j in $JOBS; do wait $j; done
lipo -create $BINS -output "$APP/Contents/MacOS/$NAME"
lipo -create $WIDGETS -output "$EXT/Contents/MacOS/Widget"
rm $BINS $WIDGETS
strip -x "$APP/Contents/MacOS/$NAME" "$EXT/Contents/MacOS/Widget"
cp Info.plist "$APP/Contents/"
cp Widget/Info.plist "$EXT/Contents/"
for k in CFBundleShortVersionString CFBundleVersion; do      # both parts always carry the same version
  /usr/libexec/PlistBuddy -c "Set $k $(/usr/libexec/PlistBuddy -c "Print $k" Info.plist)" "$EXT/Contents/Info.plist"
done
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
STAMP=(); [[ $SIGN_ID == "Developer ID"* ]] && STAMP=(--timestamp)
codesign --force --options runtime $STAMP --entitlements Widget/Widget.entitlements --sign "${ID:--}" "$EXT"
codesign --force --options runtime $ENT --sign "${ID:--}" "$APP"
echo "Built $PWD/$APP"
