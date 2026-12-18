TARGET := iphone:clang:latest:15.0
ARCHS = arm64

include $(THEOS)/makefiles/common.mk

APPLICATION_NAME = BtHTPNApp
BtHTPNApp_FILES = main.m
BtHTPNApp_FRAMEWORKS = UIKit Foundation
BtHTPNApp_CFLAGS = -fobjc-arc -fno-modules

include $(THEOS_MAKE_PATH)/application.mk
