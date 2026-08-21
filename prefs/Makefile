include $(THEOS)/makefiles/common.mk

BUNDLE_NAME = MyWallpaperPrefs

MyWallpaperPrefs_FILES = MWRootListController.m
MyWallpaperPrefs_CFLAGS = -fobjc-arc -Wno-deprecated-declarations
MyWallpaperPrefs_FRAMEWORKS = UIKit UniformTypeIdentifiers
MyWallpaperPrefs_PRIVATE_FRAMEWORKS = Preferences
MyWallpaperPrefs_INSTALL_PATH = /Library/PreferenceBundles

include $(THEOS_MAKE_PATH)/bundle.mk
