# Theos 本地构建（可选，需已安装 Theos 与 iPhoneOS SDK）
# 云端构建请看 .github/workflows/build.yml + scripts/build.sh

TARGET := iphone:clang:latest:14.0
ARCHS := arm64 arm64e
THEOS_PACKAGE_SCHEME := rootless

include $(THEOS)/makefiles/common.mk

TWEAK_NAME := ZiyaoLocation
ZiyaoLocation_FILES := src/ZiyaoLocation.m src/ZLConfig.m src/ZLLocation.m src/ZLAdvanced.m src/ZLOverlay.m
ZiyaoLocation_CFLAGS := -fobjc-arc -I$(THEOS_PROJECT_DIR)/src
ZiyaoLocation_FRAMEWORKS := Foundation UIKit CoreLocation CoreGraphics QuartzCore MapKit

include $(THEOS_MAKE_PATH)/tweak.mk
