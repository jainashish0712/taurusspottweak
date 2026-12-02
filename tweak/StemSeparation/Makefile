# Future scope, parked: nothing builds or injects this package. Stems ship inside spotifyglass.dylib
# (tweak/Makefile compiles all of Sources/, Shared/Stems included). Injecting this dylib as well would start a
# second SGAudioPipeline whose order against Audio effects is undefined, so leave it off until stems really move here
# (and are then left out of tweak/Makefile).
#
# TARGET := iphone:clang:latest:16.0
# ARCHS := arm64
# FINALPACKAGE := 1
#
# include $(THEOS)/makefiles/common.mk
#
# TWEAK_NAME := StemSeparation
#
# StemSeparation_FILES := $(wildcard ../Sources/Shared/Stems/*.cpp) \
#                         $(wildcard ../Sources/Shared/Stems/*.mm) \
#                         $(wildcard ../Sources/Shared/Stems/*.m) \
#                         $(wildcard ../Sources/Shared/Stems/*.swift) \
#                         ../Sources/Redesigned/Player/SGStemsViewController.m \
#                         ../Sources/Redesigned/Kit/SGRTokens.m \
#                         ../Sources/Redesigned/Kit/SGRAccent.m \
#                         ../Sources/Core/SGLog.m \
#                         ../Sources/Core/SGPrefs.m \
#                         ../Sources/Shared/Player/PlayerState.m \
#                         ../Sources/Shared/Audio/SGAudioPipeline.x
#
# StemSeparation_CFLAGS := -fobjc-arc -I../Sources -I../Sources/Shared/Stems
# StemSeparation_FRAMEWORKS := UIKit QuartzCore UniformTypeIdentifiers AudioToolbox Accelerate CoreML Metal
# StemSeparation_LOGOS_DEFAULT_GENERATOR := internal
#
# include $(THEOS_MAKE_PATH)/tweak.mk
