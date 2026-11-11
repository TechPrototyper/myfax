#!/bin/bash
# Baut installer/out/MeinFax-<Version>.pkg aus den beiden Apps (Release, ad hoc signiert).
# Mit Developer-ID-Zertifikaten: APP_SIGN="Developer ID Application: ..." PKG_SIGN="Developer ID Installer: ..." ./build-pkg.sh
# Das Bauen braucht kein sudo; installieren muss der Benutzer selbst.
set -euo pipefail
cd "$(dirname "$0")"
ROOT="$(pwd)/.."
VERSION="${VERSION:-0.1.0}"
BUILD="$ROOT/clients/Apple/build-release"
OUT="$(pwd)/out"
rm -rf "$OUT" "$BUILD"; mkdir -p "$OUT/payload-app" "$OUT/payload-menu"

(cd "$ROOT/clients/Apple" && xcodegen generate >/dev/null)
for scheme in MeinFax MeinFaxMenu; do
  xcodebuild -project "$ROOT/clients/Apple/MeinFax.xcodeproj" -scheme "$scheme" -configuration Release \
    -derivedDataPath "$BUILD" -destination 'platform=macOS' build ${APP_SIGN:+CODE_SIGN_IDENTITY="$APP_SIGN"} >/dev/null
done
cp -R "$BUILD/Build/Products/Release/Mein Fax.app" "$OUT/payload-app/"
cp -R "$BUILD/Build/Products/Release/Mein Fax Status.app" "$OUT/payload-menu/"

pkgbuild --root "$OUT/payload-app" --identifier dev.meinfax.local.app.pkg --version "$VERSION" \
  --install-location /Applications "$OUT/app.pkg" >/dev/null
pkgbuild --root "$OUT/payload-menu" --identifier dev.meinfax.local.menu.pkg --version "$VERSION" \
  --install-location /Applications "$OUT/menu.pkg" >/dev/null
productbuild --distribution distribution.xml --resources resources --package-path "$OUT" \
  ${PKG_SIGN:+--sign "$PKG_SIGN"} "$OUT/MeinFax-$VERSION.pkg" >/dev/null
rm -rf "$OUT/payload-app" "$OUT/payload-menu"
echo "$OUT/MeinFax-$VERSION.pkg"
codesign -dv --verbose=2 "$BUILD/Build/Products/Release/Mein Fax.app" 2>&1 | grep -E "Signature|flags" || true
