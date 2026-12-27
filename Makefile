ARCHS = arm64
TARGET := iphone:clang:latest:15.0
THEOS_PACKAGE_SCHEME = rootless
FINALPACKAGE = 1

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = LiquidTabFix

LiquidTabFix_FILES = Tweak.xm
LiquidTabFix_CFLAGS = -fobjc-arc -Wno-deprecated-declarations -Wno-unused-function
LiquidTabFix_FRAMEWORKS = UIKit WebKit
LiquidTabFix_LIBRARIES =

include $(THEOS_MAKE_PATH)/tweak.mk
