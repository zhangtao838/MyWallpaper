ARCHS = arm64 arm64e
TARGET = iphone:clang:26.5:16.0
INSTALL_TARGET_PROCESSES = SpringBoard
include $(THEOS)/makefiles/common.mk
TWEAK_NAME = MyWallpaper
MyWallpaper_FILES = Tweak.x
MyWallpaper_CFLAGS = -fobjc-arc -Wno-deprecated-declarations
MyWallpaper_FRAMEWORKS = UIKit QuartzCore CoreGraphics
SUBPROJECTS += prefs
include $(THEOS_MAKE_PATH)/tweak.mk
include $(THEOS_MAKE_PATH)/aggregate.mk
after-install::
	install.exec "killall -9 SpringBoard"
