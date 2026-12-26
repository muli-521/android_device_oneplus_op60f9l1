# SPDX-License-Identifier: Apache-2.0
# TWRP device configuration for OnePlus Ace 5 Racing (PLF110 / op60f9l1)
# Platform: MediaTek MT6989 (Dimensity 9400e), GKI 6.1, vendor_boot v4
#
# Baseline: existing Android 16 / ColorOS 16 dump (kernel 6.1.157, OTA 16.0.8.302).
# Vendor_boot values verified against /run/media/muli/Data/Administrator/Desktop/tool/images:
#   vendor_boot.img : VNDRBOOT v4, page=4096, size=67108864
#   kernel_addr=0x40000000 ramdisk_addr=0x66f00000 tags/dtb=0x47c80000
#   cmdline="bootopt=64S3,32N2,64N2", dtb_size=462472, bootconfig_size=0
#   fragments: #0 PLATFORM(1) 42170624, #1 RECOVERY(2) 13209100
#   logical size 55853056, AVB vbmeta at 0x3544000 (640 bytes), footer at end
#   no recovery partition, A/B + Virtual A/B + dynamic partitions
# Partition sizes cross-checked with ColorOS 15 scatter MT6989_24825_Android_scatter.txt
# (identical layout): boot_a 64MiB, init_boot_a 8MiB, vendor_boot_a 64MiB, dtbo_a 8MiB,
# metadata 0x49f8000, persist 0x3000000, super 0x369200000; no recovery partition.
# NOTE: platform ramdisk and DTB are OTA-specific. For the ColorOS 15 package use the
# COS15 vendor_boot instead; do not mix modules from different kernels.

DEVICE_PATH := device/oneplus/op60f9l1

# ---------------------------------------------------------------- Architecture
TARGET_ARCH := arm64
TARGET_ARCH_VARIANT := armv8-2a
TARGET_CPU_ABI := arm64-v8a
TARGET_CPU_ABI2 :=
TARGET_CPU_VARIANT := generic
TARGET_CPU_VARIANT_RUNTIME := generic

# ---------------------------------------------------------------------- Platform
TARGET_BOARD_PLATFORM := mt6989
TARGET_BOOTLOADER_BOARD_NAME := mt6989
BOARD_SHIPPING_API_LEVEL := 202404

# Trustonic KeyMint HAL (HAL_Configure) requires ro.vendor.build.security_patch
# (see device.mk).  This variable is what build/make/core/sysprop_config.mk
# expands into that property; TWRP leaves it empty, which produced
# "ro.vendor.build.security_patch=" in vendor/build.prop.  With it set here the
# property is emitted once with the stock vendor value (16.0.9's own
# ro.vendor.build.security_patch = 2026-07-01; 16.0.8.302 was 2026-06-01)
# instead of duplicating.
VENDOR_SECURITY_PATCH := 2026-07-01
TARGET_NO_BOOTLOADER := true
TARGET_COPY_OUT_VENDOR := vendor
TARGET_COPY_OUT_ODM := odm

# ------------------------------------------------------------- Kernel / vendor_boot
# GKI: the real kernel lives in boot.img and the first-stage init lives in
# init_boot.img.  We do NOT rebuild the kernel; we only generate the vendor_boot
# recovery fragment and re-use the stock platform fragment + DTB.
TARGET_NO_KERNEL := true
BOARD_USES_GENERIC_KERNEL_IMAGE := true
TARGET_NO_RECOVERY := true

BOARD_BOOT_HEADER_VERSION := 4
BOARD_KERNEL_PAGESIZE := 4096
BOARD_KERNEL_BASE := 0x00000000
BOARD_KERNEL_CMDLINE := bootopt=64S3,32N2,64N2

BOARD_MKBOOTIMG_ARGS += --header_version 4
BOARD_MKBOOTIMG_ARGS += --pagesize 4096
BOARD_MKBOOTIMG_ARGS += --kernel_offset 0x40000000
BOARD_MKBOOTIMG_ARGS += --ramdisk_offset 0x66f00000
BOARD_MKBOOTIMG_ARGS += --tags_offset 0x47c80000
BOARD_MKBOOTIMG_ARGS += --dtb_offset 0x47c80000
BOARD_MKBOOTIMG_ARGS += --board ""

# Stock dtb section of vendor_boot (462472 bytes, dt_table wrapper starting with
# 0xd7b7ab1e, containing one MT6989 FDT).  Do not replace it with a raw .dtb.
BOARD_PREBUILT_DTBIMAGE_DIR := $(DEVICE_PATH)/prebuilt/dtb
BOARD_INCLUDE_DTB_IN_BOOTIMG := true

# 64 MiB.  Verified from partitions.json: vendor_boot_a = vendor_boot_b = 67108864.
BOARD_VENDOR_BOOTIMAGE_PARTITION_SIZE := 67108864
BOARD_FLASH_BLOCK_SIZE := 262144

# Stock fragments are raw cpio compressed with LZ4 legacy (0x184c2102).
# Using LZ4 keeps platform+recovery inside the 64 MiB partition.
BOARD_RAMDISK_USE_LZ4 := true

# Recovery-as-a-standalone-ramdisk in vendor_boot v4.
# These two flags MUST be used together and require header version 4.
# DO NOT set BOARD_USES_RECOVERY_AS_BOOT on this device: boot.img has no ramdisk.
BOARD_MOVE_RECOVERY_RESOURCES_TO_VENDOR_BOOT := true
BOARD_INCLUDE_RECOVERY_RAMDISK_IN_VENDOR_BOOT := true
# BOARD_VENDOR_RAMDISK_FRAGMENTS must NOT contain "recovery" when the flag above is set.

# The AOSP-generated vendor_boot.img has no AVB footer; the final flashable image
# is assembled by tools/pack_vendor_boot.py, which regenerates the stock unsigned
# AVB hash footer (algorithm NONE, salt preserved).
BOARD_AVB_ENABLE := false

# ------------------------------------------------------------------- Filesystems
TARGET_USERIMAGES_USE_EXT4 := true
TARGET_USERIMAGES_USE_F2FS := true
TARGET_USES_MKE2FS := true
BOARD_VENDORIMAGE_FILE_SYSTEM_TYPE := ext4
BOARD_ODMIMAGE_FILE_SYSTEM_TYPE := ext4
BOARD_USES_METADATA_PARTITION := true
BOARD_ROOT_EXTRA_FOLDERS += metadata

# A/B + Virtual A/B + dynamic partitions
# NOTE: PRODUCT_USE_DYNAMIC_PARTITIONS / PRODUCT_VIRTUAL_AB_* are read-only in
# BoardConfig on Android 16; they are set in device.mk.
AB_OTA_UPDATER := true

# ------------------------------------------------------------------------ Crypto
# Android 16 MTK uses metadata (dm-default-key) encryption + FBE v2 and
# Trustonic KeyMint 3 AIDL / Gatekeeper 1 AIDL.  TWRP 16.0 is required for AIDL
# KeyMint; TWRP 12.1 can still be used for display/adb bring-up only.
TW_INCLUDE_CRYPTO := true
TW_INCLUDE_CRYPTO_FBE := true
TW_INCLUDE_FBE_METADATA_DECRYPT := true
TW_USE_FSCRYPT_POLICY := 2
TW_USE_DMCTL := true
# The KeyMint HAL on this device is AIDL only (android.hardware.security.keymint
# v3).  TWRP's auto-detection (Keymaster_Ver) looks for the *HIDL* HAL name
# "android.hardware.keymaster" in the VINTF manifest and finds nothing, so
# keymaster_ver ends up empty and metadata decryption never starts:
#   I:Keymaster_Ver::Using keymaster version '' for decryption
# Force the version instead of relying on manifest auto-detection.  "4.0" is
# normalised by TWRP to "4.x" and selects the AIDL KeyMint 3 service.
TW_FORCE_KEYMASTER_VER := true

# ------------------------------------------------------------------------ Display
# Panel: 1080x2392, command line selects aa600_p_3_a0025_vdo_panel-synaptics-s3910
# Backlight: /sys/class/leds/lcd-backlight/brightness (max 4095 from stock)
TARGET_RECOVERY_PIXEL_FORMAT := BGRA_8888
TARGET_SCREEN_HEIGHT := 2392
TARGET_SCREEN_WIDTH := 1080
TW_THEME := portrait_hdpi
TW_FRAMERATE := 120
TW_BRIGHTNESS_PATH := "/sys/class/leds/lcd-backlight/brightness"
TW_MAX_BRIGHTNESS := 4095
TW_DEFAULT_BRIGHTNESS := 2048
# Debug-friendly defaults for the first boot (remove after display is confirmed)
TW_SCREEN_BLANK_ON_BOOT := false
TW_NO_SCREEN_TIMEOUT := true

# ------------------------------------------------------------------------- TWRP
TW_DEVICE_VERSION := op60f9l1
TW_EXTRA_LANGUAGES := true
TW_DEFAULT_LANGUAGE := zh_CN
TW_EXCLUDE_TWRPAPP := true
TW_EXCLUDE_APEX := true
TW_INCLUDE_RESETPROP := true
TW_INCLUDE_FASTBOOTD := true
TW_SKIP_ADDITIONAL_FSTAB := true
TW_SKIP_COMPATIBILITY_CHECK := true
TW_NO_SCREEN_BLANK := true
BOARD_HAS_NO_REAL_SDCARD := true
RECOVERY_SDCARD_ON_DATA := true
TW_PREPARE_DATA_MEDIA_EARLY := true


# ------------------------------------------------------------------ YARP (GUI2)
# TWRP-Test twrp-16.0 branch builds YARP (LVGL gui2). These flags mirror the
# reference device tree xiaomi-mt6991-twrp/twrp_device_xiaomi_dash.
TW_INCLUDE_OMAPI := true
TW_INCLUDE_NTFS_3G := true
TW_INCLUDE_LOGCAT := true
TARGET_USES_LOGD := true
TW_ENABLE_ALL_PARTITION_TOOLS := true
# Use the stock AIDL vibrator HAL (android.hardware.vibrator IVibrator/default).
TW_SUPPORT_INPUT_AIDL_HAPTICS := true
TW_SUPPORT_INPUT_AIDL_HAPTICS_FQNAME := IVibrator/default
TW_RECOVERY_ADDITIONAL_RELINK_LIBRARY_FILES += \
    $(TARGET_OUT_SHARED_LIBRARIES)/libfs_mgr_binder.so \
    $(TARGET_OUT_SHARED_LIBRARIES)/libsnapshot.so

# ------------------------------------------------------------------- Build glue
TARGET_RECOVERY_FSTAB := $(DEVICE_PATH)/recovery.fstab
TARGET_RECOVERY_DEVICE_DIRS += $(DEVICE_PATH)
TARGET_OTA_ASSERT_DEVICE := PLF110,OP60F9L1,op60f9l1,subaru,ossi
# Touch-driven haptics daemon (regulator-vibrator LED device).  See
# vibrator/vibrator_touchd.c; installed to /system/bin in the recovery ramdisk.
TARGET_RECOVERY_DEVICE_MODULES += vibrator_touchd

# ------------------------------------------------------------------- Workarounds
BUILD_BROKEN_ELF_PREBUILT_PRODUCT_COPY_FILES := true
BUILD_BROKEN_DUP_RULES := true
BUILD_BROKEN_MISSING_REQUIRED_MODULES := true
