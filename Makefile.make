TARGET := iphone:clang:latest:14.0
ARCHS := arm64 arm64e

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = InstagramReverb

# [PARKED: high-res image "Img Max" mode] InstagramHighResImages.m held for future — removed from build.
InstagramReverb_FILES = InstagramReverb.m InstagramReverbUI.m InstagramWifiSpoofer.m fishhook.c
InstagramReverb_CFLAGS = -fobjc-arc -O3
InstagramReverb_FRAMEWORKS = AudioToolbox MediaToolbox CoreMedia Foundation UIKit CoreGraphics QuartzCore MediaPlayer AVFoundation SystemConfiguration Network

include $(THEOS_MAKE_PATH)/tweak.mk
