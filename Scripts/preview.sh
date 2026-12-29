#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source Scripts/toolchain.sh
mkdir -p .build/previews
cargo build --manifest-path Engine/Cargo.toml --release --locked --offline
swiftc "${swift_flags[@]}" Sources/Core/*.swift Sources/App/{Mark,Panel,Views,Queue}.swift Tests/Window/main.swift Engine/target/release/liblanding_engine.a -o .build/window-test
python3 Tests/window.py
