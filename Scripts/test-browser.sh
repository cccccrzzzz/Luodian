#!/bin/bash
# Isolated native bridge and Chrome API contract tests. No browser registration in the user's profile.
set -euo pipefail
cd "$(dirname "$0")/.."
source Scripts/toolchain.sh
mkdir -p .build
cargo build --manifest-path Engine/Cargo.toml --release --offline --locked
for source in Browser/Chrome/*.js; do node --input-type=module --check < "$source"; done
node Tests/browser.mjs
swiftc "${swift_flags[@]}" Sources/Core/*.swift Sources/App/{Panel,Views,Queue,MainMenu,Sheets,BrowserLink}.swift \
  Tests/Browser/main.swift Engine/target/release/liblanding_engine.a -o .build/bridge-test
stage="$(mktemp -d "$PWD/.build/browser.XXXXXXXX")"
trap 'rm -rf -- "$stage"' EXIT
export HOME="$stage"
bash Scripts/browser.sh install chrome
bridge="$HOME/Library/Application Support/Luodian/Browser/NibbleBridge"
python3 Tests/browser.py "$bridge" .build/bridge-test
bash Scripts/browser.sh remove chrome
test ! -e "$bridge"
test ! -e "$HOME/Library/Application Support/Google/Chrome/NativeMessagingHosts/local.nibble.bridge.json"
