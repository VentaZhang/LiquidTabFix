export THEOS_PACKAGE_SCHEME ?= rootless
TARGET := iphone:clang:latest:15.0
ARCHS = arm64
FINALPACKAGE = 1

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = LiquidTabFix

LiquidTabFix_FILES = Tweak.xm
LiquidTabFix_CFLAGS = -fobjc-arc -Wall -Wno-unused-function -Wno-deprecated-declarations
LiquidTabFix_FRAMEWORKS = UIKit Foundation CoreGraphics

include $(THEOS_MAKE_PATH)/tweak.mk
