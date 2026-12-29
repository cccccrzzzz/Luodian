#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export MACOSX_DEPLOYMENT_TARGET=14.0
mkdir -p .build
cargo test --manifest-path Engine/Cargo.toml --locked --offline
cargo build --manifest-path Engine/Cargo.toml --release --locked --offline
swiftc -swift-version 5 -O -import-objc-header Engine/LandingEngine.h Sources/Core/*.swift Tests/main.swift Engine/target/release/liblanding_engine.a -o .build/transfer-test
python3 Tests/integration.py .build/transfer-test
swiftc -swift-version 5 -O -import-objc-header Engine/LandingEngine.h Sources/Core/*.swift Sources/App/Queue.swift Tests/Queue/main.swift Engine/target/release/liblanding_engine.a -o .build/queue-test
python3 Tests/queue.py .build/queue-test
