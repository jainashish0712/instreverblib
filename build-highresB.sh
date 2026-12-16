#!/usr/bin/env bash
set -e

# Builds InstagramHighResImagesB.dylib — a SEPARATE, standalone dylib (not part of InstagramReverb.dylib).
# Inject it alongside the main tweak in LiveContainer; remove it to fully disable the high-res-image feature.
# Controlled at runtime via the shared NSUserDefaults key "InstagramHighResImagesB_mode"
#   (0=Off, 1=Max, 2=Orig, 3=Proc) — the main tweak's HUD "Img" button cycles it; this dylib reads it live.
# Self-check log: Documents/imglog/hires.log (per-photo orig/proc candidate dims).

echo "Building InstagramHighResImagesB.dylib (standalone) for arm64 iOS..."

SDK_PATH=$(xcrun --sdk iphoneos --show-sdk-path 2>/dev/null || echo "")
FRAMEWORKS="-framework Foundation -framework UIKit -framework CoreGraphics -weak_framework Photos"

if [ -n "$SDK_PATH" ]; then
    xcrun -sdk iphoneos clang -dynamiclib -arch arm64 -arch arm64e \
        -miphoneos-version-min=14.0 \
        -isysroot "$SDK_PATH" \
        $FRAMEWORKS \
        -O2 -fobjc-arc \
        InstagramHighResImagesB.m \
        -o InstagramHighResImagesB.dylib
else
    echo "Using direct clang..."
    clang -dynamiclib -target arm64-apple-ios14.0 \
        $FRAMEWORKS \
        -O2 -fobjc-arc \
        InstagramHighResImagesB.m \
        -o InstagramHighResImagesB.dylib
fi

echo "Successfully built InstagramHighResImagesB.dylib!"
