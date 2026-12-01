#!/usr/bin/env bash
set -e

# Builds InstagramImageProbe.dylib — a SEPARATE, standalone diagnostic dylib (not part of
# InstagramReverb.dylib). Inject it alongside (or instead of) the main tweak in LiveContainer.
# Writes its findings to Documents/imglog/probe.log. See InstagramImageProbe.m header.

echo "Building InstagramImageProbe.dylib for arm64 iOS..."

SDK_PATH=$(xcrun --sdk iphoneos --show-sdk-path 2>/dev/null || echo "")
FRAMEWORKS="-framework Foundation -framework UIKit"

if [ -n "$SDK_PATH" ]; then
    xcrun -sdk iphoneos clang -dynamiclib -arch arm64 -arch arm64e \
        -miphoneos-version-min=14.0 \
        -isysroot "$SDK_PATH" \
        $FRAMEWORKS \
        -O2 -fobjc-arc \
        InstagramImageProbe.m \
        -o InstagramImageProbe.dylib
else
    echo "Using direct clang..."
    clang -dynamiclib -target arm64-apple-ios14.0 \
        $FRAMEWORKS \
        -O2 -fobjc-arc \
        InstagramImageProbe.m \
        -o InstagramImageProbe.dylib
fi

echo "Successfully built InstagramImageProbe.dylib!"
