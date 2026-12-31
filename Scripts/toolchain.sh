#!/bin/bash
# Sourced by the build and test scripts. The standalone Swift driver on
# recent macOS versions otherwise defaults to the host OS, even with this env.
export MACOSX_DEPLOYMENT_TARGET=14.0
swift_flags=(-swift-version 5 -target "$(uname -m)-apple-macosx${MACOSX_DEPLOYMENT_TARGET}"
             -import-objc-header Engine/LandingEngine.h)
# Optimize across the Swift module. Keep unused archive members and local
# linker symbols out of the signed application and exercise the same build in tests.
swift_flags+=(-O -whole-module-optimization -Xlinker -dead_strip -Xlinker -x)
sdk_version="$(xcrun --sdk macosx --show-sdk-version)"
if (( ${sdk_version%%.*} >= 27 )); then
  swift_flags+=(-D APPKIT_27)
fi
