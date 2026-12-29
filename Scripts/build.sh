#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export MACOSX_DEPLOYMENT_TARGET=14.0
mkdir -p .build/Luodian.iconset
cargo build --manifest-path Engine/Cargo.toml --release --locked --offline
stage="$(mktemp -d .build/build.XXXXXXXX)"
trap 'rm -rf -- "$stage"' EXIT
contents="$stage/落点.app/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources"
plutil -lint Resources/Info.plist
cp Resources/Info.plist "$contents/Info.plist"
if [[ ! -e .build/Luodian.icns || Sources/App/Mark.swift -nt .build/Luodian.icns || Scripts/Icon/main.swift -nt .build/Luodian.icns ]]; then
  swiftc -swift-version 5 Sources/App/Mark.swift Scripts/Icon/main.swift -o .build/icon
  .build/icon .build/Luodian.iconset
  iconutil -c icns .build/Luodian.iconset -o .build/Luodian.icns
fi
cp .build/Luodian.icns "$contents/Resources/"
swiftc -O -swift-version 5 -import-objc-header Engine/LandingEngine.h Sources/Core/*.swift Sources/App/*.swift Engine/target/release/liblanding_engine.a -o "$contents/MacOS/Luodian"
codesign --force --sign - "$stage/落点.app"
codesign --verify --deep --strict "$stage/落点.app"
if [[ -e 落点.app ]]; then
  test ! -L 落点.app
  [[ "$(plutil -extract CFBundleIdentifier raw '落点.app/Contents/Info.plist')" == "local.chenruizi.Luodian" ]] || exit 2
  mv 落点.app "$stage/old.app"
fi
mv "$stage/落点.app" .
printf '%s\n' "$PWD/落点.app"
