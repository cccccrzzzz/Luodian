#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export MACOSX_DEPLOYMENT_TARGET=14.0
mkdir -p .build/previews
cargo build --manifest-path Engine/Cargo.toml --release --locked --offline
swiftc -swift-version 5 -import-objc-header Engine/LandingEngine.h Sources/Core/*.swift Sources/App/{Mark,Panel,Views,Queue}.swift Tests/Window/main.swift Engine/target/release/liblanding_engine.a -o .build/window-test
python3 Tests/window.py
