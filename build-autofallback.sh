#!/usr/bin/env bash
set -e

# Builds Instagram1440pAutoFallback.dylib — a SEPARATE, standalone dylib (not part of InstagramReverb.dylib).
# Load it alongside the main tweak to auto-drop Max→1080p when a Reel stalls (never-stuck); remove it to disable.
# It drives the main tweak via its exported C symbols (dlsym) — no main-dylib change required.

echo "Building Instagram1440pAutoFallback.dylib (standalone) for arm64 iOS..."

SDK_PATH=$(xcrun --sdk iphoneos --show-sdk-path 2>/dev/null || echo "")
FRAMEWORKS="-framework Foundation -framework UIKit -framework CoreTelephony"

if [ -n "$SDK_PATH" ]; then
    xcrun -sdk iphoneos clang -dynamiclib -arch arm64 -arch arm64e \
        -miphoneos-version-min=14.0 \
        -isysroot "$SDK_PATH" \
        $FRAMEWORKS \
        -O2 -fobjc-arc \
        Instagram1440pAutoFallback.m \
        -o Instagram1440pAutoFallback.dylib
else
    echo "Using direct clang..."
    clang -dynamiclib -target arm64-apple-ios14.0 \
        $FRAMEWORKS \
        -O2 -fobjc-arc \
        Instagram1440pAutoFallback.m \
        -o Instagram1440pAutoFallback.dylib
fi

echo "Successfully built Instagram1440pAutoFallback.dylib!"
