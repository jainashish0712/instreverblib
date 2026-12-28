#!/usr/bin/env bash
set -e

# Name the output <repo>_<short-commit>.dylib so each test build is identifiable at a glance.
COMMIT=$(git rev-parse --short HEAD 2>/dev/null || echo "nogit")
REPO=$(basename "$(git rev-parse --show-toplevel 2>/dev/null || pwd)")
OUT="${REPO}_${COMMIT}.dylib"

echo "Building $OUT for arm64 iOS..."

SDK_PATH=$(xcrun --sdk iphoneos --show-sdk-path 2>/dev/null || echo "")

FRAMEWORKS="-framework Foundation -framework AVFoundation -framework AudioToolbox -framework MediaToolbox -framework CoreMedia -framework UIKit -framework CoreGraphics -framework QuartzCore -framework MediaPlayer -framework SystemConfiguration -framework Network -framework Accelerate -framework UniformTypeIdentifiers"

if [ -n "$SDK_PATH" ]; then
    xcrun -sdk iphoneos clang -dynamiclib -arch arm64 -arch arm64e \
        -miphoneos-version-min=14.0 \
        -isysroot "$SDK_PATH" \
        $FRAMEWORKS \
        -O3 -fobjc-arc \
        fishhook.c InstagramReverb.m InstagramReverbConvolver.m InstagramReverbGeode.mm InstagramReverbUI.m InstagramWifiSpoofer.m InstagramDash1440p.mm -lc++ \
        -o "$OUT"
else
    echo "Using direct clang..."
    clang -dynamiclib -target arm64-apple-ios14.0 \
        $FRAMEWORKS \
        -O3 -fobjc-arc \
        fishhook.c InstagramReverb.m InstagramReverbConvolver.m InstagramReverbGeode.mm InstagramReverbUI.m InstagramWifiSpoofer.m InstagramDash1440p.mm -lc++ \
        -o "$OUT"
fi

echo "Successfully built $OUT!"

# Hand the final name to the GitHub Actions step (so the release/artifact use it). No-op when run locally.
if [ -n "$GITHUB_OUTPUT" ]; then
    echo "dylib=$OUT" >> "$GITHUB_OUTPUT"
fi
