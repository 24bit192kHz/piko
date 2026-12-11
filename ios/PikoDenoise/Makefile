# PikoDenoise.dylib: the voice-note noise removal (the shared core built with DeepFilterNet3 on tract), apart
# from Piko.dylib so that launches don't load it. build-ios.sh puts it in Frameworks/; PikoVoice.x dlopens it
# the first time a note is cleaned. Only piko_voice_denoise is exported.
ARCHS = arm64
TARGET := iphone:clang:16.5:15.0
include $(THEOS)/makefiles/common.mk

CORE_DIR = ../../core
DENOISE_LIB = $(CORE_DIR)/target-denoise/aarch64-apple-ios/release/libpiko_core.a

LIBRARY_NAME = PikoDenoise
PikoDenoise_FILES = PikoDenoise.c
PikoDenoise_INSTALL_PATH = @rpath
PikoDenoise_LDFLAGS = $(DENOISE_LIB) -lsqlite3 -Wl,-u,_piko_voice_denoise -Wl,-exported_symbol,_piko_voice_denoise -Wl,-dead_strip
PikoDenoise_LIBRARIES =

include $(THEOS_MAKE_PATH)/library.mk
