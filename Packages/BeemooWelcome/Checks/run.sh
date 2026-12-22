#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
build="$(mktemp -d)"
trap 'rm -rf "$build"' EXIT
swiftc -swift-version 6 -module-cache-path "${CLANG_MODULE_CACHE_PATH:-$build/modules}" iOS/{WelcomeMotion,WelcomeFrameBuffer,ArmControls,SpeechTimeline,ExpressionTimeline,ExpressionRig,BodyGesture}.swift Checks/Check.swift -o "$build/validate"
"$build/validate" "$@"
