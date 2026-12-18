TARGET := iphone:clang:latest:15.0
ARCHS = arm64 arm64e

include $(THEOS)/makefiles/common.mk

TOOL_NAME = bthtpnpw
bthtpnpw_FILES = main.m
bthtpnpw_CFLAGS = -fobjc-arc -fno-modules
bthtpnpw_FRAMEWORKS = Foundation Security
bthtpnpw_CODESIGN_FLAGS = -Sentitlements.plist
bthtpnpw_INSTALL_PATH = /usr/libexec

include $(THEOS_MAKE_PATH)/tool.mk
