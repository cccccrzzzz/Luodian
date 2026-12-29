#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source Scripts/toolchain.sh
mkdir -p .build
cargo build --manifest-path Engine/Cargo.toml --release --locked --offline
stage="$(mktemp -d .build/build.XXXXXXXX)"
trap 'rm -rf -- "$stage"' EXIT
contents="$stage/Nibble.app/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources"
plutil -lint Resources/Info.plist
cp Resources/Info.plist "$contents/Info.plist"
if xcrun --find actool >/dev/null 2>&1; then
  # The asset compiler can reuse a process started from another checkout.
  root="$(pwd -P)"
  xcrun actool "$root/Resources/Nibble.icon" --compile "$root/$contents/Resources" --app-icon Nibble \
    --platform macosx --target-device mac --minimum-deployment-target "$MACOSX_DEPLOYMENT_TARGET" \
    --output-partial-info-plist "$root/$stage/icon.plist" --output-format human-readable-text --errors --warnings
  /usr/libexec/PlistBuddy -c "Merge $stage/icon.plist" "$contents/Info.plist"
else
  # Command Line Tools installations may lack the asset catalog compiler.
  mkdir "$stage/Nibble.iconset"
  swift -swift-version 5 Scripts/Icon/main.swift Resources/Nibble.icon "$stage/Nibble.iconset"
  iconutil -c icns "$stage/Nibble.iconset" -o "$contents/Resources/Nibble.icns"
  plutil -insert CFBundleIconFile -string Nibble "$contents/Info.plist"
fi
swiftc -O "${swift_flags[@]}" Sources/Core/*.swift Sources/App/*.swift Engine/target/release/liblanding_engine.a -o "$contents/MacOS/Nibble"
codesign --force --sign - "$stage/Nibble.app"
codesign --verify --deep --strict "$stage/Nibble.app"
if [[ -e Nibble.app || -L Nibble.app ]]; then
  test ! -L Nibble.app
  [[ "$(plutil -extract CFBundleIdentifier raw 'Nibble.app/Contents/Info.plist')" == "local.chenruizi.Luodian" ]] || exit 2
  mv Nibble.app "$stage/old.app"
fi
mv "$stage/Nibble.app" .
printf '%s\n' "$PWD/Nibble.app"
