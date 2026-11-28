#!/bin/zsh
# Builds Framecap.app with only the Command Line Tools (no Xcode needed).
#   ./build.sh                      -> build/Framecap.app (ad-hoc signed)
#   ./build.sh install              -> also copies it to /Applications and launches it
#   SIGN_ID="Apple Development: …"  -> sign with a specific identity ("-" = ad-hoc)
#   ARCHS="arm64 x86_64"            -> universal binary (default: this Mac's architecture)
set -euo pipefail
cd "$(dirname "$0")"

NAME=Framecap
BUNDLE_ID=io.github.nabwinsaud.framecap
VERSION=0.2.1
BUILD_NUMBER=3
MIN_MACOS=15.0
APP=build/$NAME.app

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"

ARCHS=${ARCHS:-$(uname -m)}
SOURCES=($(find Framecap -name '*.swift'))
SLICES=()
for arch in ${=ARCHS}; do
  swiftc -O -swift-version 6 -warnings-as-errors -parse-as-library \
    -target "$arch-apple-macos$MIN_MACOS" "${SOURCES[@]}" -o "build/$NAME-$arch"
  SLICES+=("build/$NAME-$arch")
done
lipo -create "${SLICES[@]}" -output "$APP/Contents/MacOS/$NAME"
rm -f "${SLICES[@]}"

sed -e "s/\$(EXECUTABLE_NAME)/$NAME/; s/\$(PRODUCT_NAME)/$NAME/; s/\$(PRODUCT_BUNDLE_IDENTIFIER)/$BUNDLE_ID/" \
    -e "s/\$(MARKETING_VERSION)/$VERSION/; s/\$(CURRENT_PROJECT_VERSION)/$BUILD_NUMBER/; s/\$(MACOSX_DEPLOYMENT_TARGET)/$MIN_MACOS/" \
    Config/Info.plist > "$APP/Contents/Info.plist"

mkdir -p "$APP/Contents/Resources"
cp Config/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
/usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" "$APP/Contents/Info.plist"

# Stable signature = macOS remembers permissions across rebuilds. Prefer the local
# "Framecap Local Signing" certificate when present, else ad-hoc.
if [[ -z "${SIGN_ID:-}" ]] && security find-certificate -c "Framecap Local Signing" >/dev/null 2>&1; then
  SIGN_ID="Framecap Local Signing"
fi
codesign --force --options runtime --entitlements Config/Framecap.entitlements \
  --sign "${SIGN_ID:--}" "$APP"
echo "Built $APP"

if [[ "${1:-}" == "install" ]]; then
  pkill -x "$NAME" 2>/dev/null && sleep 1 || true
  rm -rf "/Applications/$NAME.app"
  cp -R "$APP" /Applications/
  open "/Applications/$NAME.app"
  echo "Installed and launched /Applications/$NAME.app"
fi
