#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source Scripts/toolchain.sh
mkdir -p .build/previews/Luodian.iconset
cargo build --manifest-path Engine/Cargo.toml --release --locked --offline
swift -swift-version 5 Scripts/Icon/main.swift Resources/Luodian.icon .build/previews/Luodian.iconset
swiftc "${swift_flags[@]}" Sources/Core/*.swift Sources/App/{Panel,Views,Queue,MainMenu}.swift Tests/Window/main.swift Engine/target/release/liblanding_engine.a -o .build/window-test
python3 Tests/window.py
