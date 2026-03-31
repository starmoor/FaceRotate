ARCHS = arm64 arm64e
TARGET = iphone:clang:16.5:15.0
THEOS_PACKAGE_SCHEME ?= roothide

COMMON_CFLAGS = -fobjc-arc -Os -Isrc/Shared -Isrc/SpringBoard -Isrc/Prefs

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = FaceRotate
FaceRotate_FILES = src/SpringBoard/Tweak.xm src/SpringBoard/FROrientationArbiter.m src/SpringBoard/FRSBContext.m src/SpringBoard/FRFaceSensor.m src/SpringBoard/FRUpdateCheck.m
FaceRotate_CFLAGS = $(COMMON_CFLAGS)

BUNDLE_NAME = FaceRotatePrefs
FaceRotatePrefs_FILES = src/Prefs/FaceRotatePrefs.m src/Prefs/FRPrefsSupport.m src/Prefs/FRLoc.m src/Prefs/FRAppListController.m
FaceRotatePrefs_CFLAGS = $(COMMON_CFLAGS)
FaceRotatePrefs_INSTALL_PATH = /Library/PreferenceBundles
FaceRotatePrefs_PRIVATE_FRAMEWORKS = Preferences

include $(THEOS_MAKE_PATH)/tweak.mk
include $(THEOS_MAKE_PATH)/bundle.mk

before-package::
	find "$(THEOS_STAGING_DIR)" -type f \( -name "*.dylib" -o -name "FaceRotatePrefs" \) -exec ldid -S {} +
	sed -e 's/^Package: com\.starmoor\.facerotate$$/Package: com.starmoor.facerotate.$(THEOS_PACKAGE_SCHEME)/' \
	    -e 's/^Name: FaceRotate$$/Name: FaceRotate ($(THEOS_PACKAGE_SCHEME))/' \
	    "$(THEOS_STAGING_DIR)/DEBIAN/control" > "$(THEOS_STAGING_DIR)/DEBIAN/control.tmp" \
	  && mv "$(THEOS_STAGING_DIR)/DEBIAN/control.tmp" "$(THEOS_STAGING_DIR)/DEBIAN/control"

after-install::
	install.exec "killall -9 SpringBoard || true"
