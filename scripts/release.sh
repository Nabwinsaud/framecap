#!/bin/zsh
# Builds a universal, ad-hoc signed release zip and prints its SHA-256 for the Homebrew cask.
# Usage: ./scripts/release.sh            -> dist/Framecap-<version>.zip
#        ./scripts/release.sh --publish  -> also creates the GitHub release v<version>
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION=$(grep '^VERSION=' build.sh | cut -d= -f2)
SIGN_ID=- ARCHS="arm64 x86_64" ./build.sh

mkdir -p dist
ZIP="dist/Framecap-$VERSION.zip"
rm -f "$ZIP"
ditto -c -k --sequesterRsrc --keepParent build/Framecap.app "$ZIP"
SHA=$(shasum -a 256 "$ZIP" | cut -d' ' -f1)
echo "Version: $VERSION"
echo "Zip:     $ZIP"
echo "SHA-256: $SHA"

if [[ "${1:-}" == "--publish" ]]; then
  NOTES=$(awk "/^## \\[?$VERSION/{flag=1; next} /^## /{flag=0} flag" CHANGELOG.md)
  gh release create "v$VERSION" "$ZIP" --title "Framecap $VERSION" --notes "$NOTES"
fi
