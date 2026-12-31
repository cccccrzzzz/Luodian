#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source Scripts/toolchain.sh
mkdir -p .build/previews/Nibble.iconset
cargo build --manifest-path Engine/Cargo.toml --release --locked --offline
swift -swift-version 5 Scripts/Icon/main.swift Resources/Nibble.icon .build/previews/Nibble.iconset
swiftc "${swift_flags[@]}" Sources/Core/*.swift Sources/App/{Panel,Views,Queue,MainMenu,Sheets}.swift Tests/Window/main.swift Engine/target/release/liblanding_engine.a -o .build/window-test
python3 Tests/window.py
