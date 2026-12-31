#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source Scripts/toolchain.sh
mkdir -p .build
cargo test --manifest-path Engine/Cargo.toml --locked --offline
cargo build --manifest-path Engine/Cargo.toml --release --locked --offline
swiftc -swift-version 5 Sources/Core/RangePolicy.swift Tests/Policy/main.swift -o .build/policy-test
.build/policy-test
swiftc "${swift_flags[@]}" Sources/Core/*.swift Tests/main.swift Engine/target/release/liblanding_engine.a -o .build/transfer-test
python3 Tests/integration.py .build/transfer-test
swiftc "${swift_flags[@]}" Sources/Core/*.swift Sources/App/Queue.swift Tests/Queue/main.swift Engine/target/release/liblanding_engine.a -o .build/queue-test
python3 Tests/queue.py .build/queue-test
python3 Tests/segments.py .build/transfer-test .build/queue-test
swiftc "${swift_flags[@]}" Sources/Core/*.swift Sources/App/Queue.swift Tests/Features/main.swift Engine/target/release/liblanding_engine.a -o .build/feature-test
python3 Tests/features.py .build/feature-test
