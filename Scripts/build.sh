#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source Scripts/toolchain.sh
mkdir -p .build
cargo build --manifest-path Engine/Cargo.toml --release --locked --offline
stage="$(mktemp -d .build/build.XXXXXXXX)"
trap 'rm -rf -- "$stage"' EXIT
contents="$stage/落点.app/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources"
plutil -lint Resources/Info.plist
cp Resources/Info.plist "$contents/Info.plist"
if xcrun --find actool >/dev/null 2>&1; then
  # The asset compiler can reuse a process started from another checkout.
  root="$(pwd -P)"
  xcrun actool "$root/Resources/Luodian.icon" --compile "$root/$contents/Resources" --app-icon Luodian \
    --platform macosx --target-device mac --minimum-deployment-target "$MACOSX_DEPLOYMENT_TARGET" \
    --output-partial-info-plist "$root/$stage/icon.plist" --output-format human-readable-text --errors --warnings
  /usr/libexec/PlistBuddy -c "Merge $stage/icon.plist" "$contents/Info.plist"
else
  # Command Line Tools installations may lack the asset catalog compiler.
  mkdir "$stage/Luodian.iconset"
  swiftc -swift-version 5 Sources/App/Mark.swift Scripts/Icon/main.swift -o "$stage/icon"
  "$stage/icon" "$stage/Luodian.iconset"
  iconutil -c icns "$stage/Luodian.iconset" -o "$contents/Resources/Luodian.icns"
  plutil -insert CFBundleIconFile -string Luodian "$contents/Info.plist"
fi
swiftc -O "${swift_flags[@]}" Sources/Core/*.swift Sources/App/*.swift Engine/target/release/liblanding_engine.a -o "$contents/MacOS/Luodian"
codesign --force --sign - "$stage/落点.app"
codesign --verify --deep --strict "$stage/落点.app"
if [[ -e 落点.app ]]; then
  test ! -L 落点.app
  [[ "$(plutil -extract CFBundleIdentifier raw '落点.app/Contents/Info.plist')" == "local.chenruizi.Luodian" ]] || exit 2
  mv 落点.app "$stage/old.app"
fi
mv "$stage/落点.app" .
printf '%s\n' "$PWD/落点.app"
