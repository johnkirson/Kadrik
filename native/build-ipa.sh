#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
src=native/Kadrik.swiftpm
out="$PWD/output/ipa"
mkdir -p "$out"
work=$(mktemp -d "${TMPDIR:-/tmp}/kadrik.XXXXXXXX")
app="$work/Payload/Kadrik.app"
mkdir -p "$app"
xcodebuild -version
xcrun swiftc --version
cat "$src/Library.swift" "$src/Retouch.swift" native/Tests/Core.swift > "$work/main.swift"
xcrun --sdk macosx swift "$work/main.swift"

# Compile the same @main and editor sources as Swift Playground, for an actual iPad.
sources=()
for file in "$src"/*.swift; do
  if [[ "$(basename "$file")" != Package.swift ]]; then sources+=("$file"); fi
done
sdk=$(xcrun --sdk iphoneos --show-sdk-path)
xcrun --sdk iphoneos swiftc -sdk "$sdk" -target arm64-apple-ios17.0 \
  -module-name Kadrik -swift-version 5 -parse-as-library -O -whole-module-optimization \
  -Xlinker -no_adhoc_codesign \
  "${sources[@]}" -o "$app/Kadrik"
cp native/ios/Info.plist "$app/"
plutil -replace CFBundleVersion -string "${GITHUB_RUN_NUMBER:-1}" "$app/Info.plist"
plutil -lint "$app/Info.plist"
cp "$src"/Examples/* "$app/"
for spec in 76:Icon76 152:Icon76@2x 167:Icon83@2x; do
  size=${spec%:*}
  sips -z "$size" "$size" native/AppIcon.png --out "$app/${spec#*:}.png" >/dev/null
done
test -x "$app/Kadrik"
xcrun lipo "$app/Kadrik" -verify_arch arm64
xcrun vtool -show-build "$app/Kadrik" | tee "$work/target.txt"
grep -Eq 'platform[[:space:]]+IOS[[:space:]]*$' "$work/target.txt"
for n in {0..11}; do test -s "$app/$n.jpg"; done
(cd "$work" && /usr/bin/zip -qr Kadrik.ipa Payload)
cp "$work/Kadrik.ipa" "$out/"
cd "$out"
/usr/bin/unzip -tq Kadrik.ipa
shasum -a 256 Kadrik.ipa | tee Kadrik.ipa.sha256
