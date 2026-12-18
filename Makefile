TARGET := iphone:clang:latest:15.0
ARCHS = arm64 arm64e

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = BtHTPN
BtHTPN_FILES = Tweak.m
BtHTPN_FRAMEWORKS = UIKit Foundation CoreGraphics QuartzCore CoreImage Security
BtHTPN_CFLAGS = -fobjc-arc -fno-modules

include $(THEOS)/makefiles/tweak.mk

SUBPROJECTS += BtHTPNApp bthtpnpw
include $(THEOS_MAKE_PATH)/aggregate.mk

after-install::
	install.exec "killall -9 SpringBoard"
