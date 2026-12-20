THEOS ?= /home/fatima/theos
TARGET := iphone:clang:16.5:14.0
ARCHS := arm64

INSTALL_TARGET_PROCESSES = GCamJB

include $(THEOS)/makefiles/common.mk

APPLICATION_NAME = GCamJB

GCamJB_FILES = \
	Sources/JetsamHelper.c \
	Sources/AppDelegate.swift \
	Sources/DeviceCapabilities.swift \
	Sources/SettingsStore.swift \
	Sources/CaptureModels.swift \
	Sources/AudioMonitor.swift \
	Sources/VideoRecorder.swift \
	Sources/MetalShadersSource.swift \
	Sources/HDRPlusProcessor.swift \
	Sources/HDRNetProcessor.swift \
	Sources/MetalPreviewRenderer.swift \
	Sources/CaptureEngine.swift \
	Sources/OverlayViews.swift \
	Sources/ControlDialsView.swift \
	Sources/SettingsView.swift \
	Sources/CameraViewController.swift

GCamJB_FRAMEWORKS = \
	UIKit \
	SwiftUI \
	Foundation \
	AVFoundation \
	CoreMedia \
	CoreVideo \
	CoreImage \
	CoreMotion \
	Metal \
	MetalKit \
	Photos \
	Accelerate \
	ImageIO

GCamJB_CFLAGS = -fobjc-arc -ISources
GCamJB_SWIFTFLAGS = -import-objc-header Sources/GCamJB-Bridging-Header.h -target arm64-apple-ios14.0
GCamJB_CODESIGN_FLAGS = -Sentitlements.plist
GCamJB_INSTALL_PATH = /Applications

include $(THEOS_MAKE_PATH)/application.mk

after-package::
	@echo "==> Packaging complete. For TrollStore IPA, zip Payload/GCamJB.app"
