# SPDX-License-Identifier: Apache-2.0
# TWRP product configuration for OnePlus Ace 5 Racing (PLF110 / op60f9l1)

DEVICE_PATH := device/oneplus/op60f9l1

$(call inherit-product, $(SRC_TARGET_DIR)/product/core_64_bit_only.mk)
$(call inherit-product, $(SRC_TARGET_DIR)/product/base.mk)
$(call inherit-product, $(SRC_TARGET_DIR)/product/ramdisk_stub.mk)
$(call inherit-product, $(SRC_TARGET_DIR)/product/emulated_storage.mk)
$(call inherit-product, vendor/twrp/config/common.mk)

# ---------------------------------------------------------------------------
# Stock platform-ramdisk pieces used when building vendor_boot.img natively.
#   first_stage_ramdisk/fstab.mt6989 : stock first-stage fstab
#   lib/modules/*                    : 276 stock modules + modules.load.recovery
#                                      (includes aa600 panel + s3910/ft3683 touch)
# ---------------------------------------------------------------------------
PRODUCT_COPY_FILES += \
    $(call find-copy-subdir-files,*,$(DEVICE_PATH)/prebuilt/platform,$(TARGET_COPY_OUT_VENDOR_RAMDISK))

# Inputs under recovery/root are picked up by TARGET_RECOVERY_DEVICE_DIRS in
# BoardConfig.mk, so they land in the standalone recovery fragment.

# ---------------------------------------------------------------------------
# Virtual A/B + dynamic partitions
# ---------------------------------------------------------------------------
PRODUCT_USE_DYNAMIC_PARTITIONS := true
AB_OTA_UPDATER := true
AB_OTA_PARTITIONS += \
    boot \
    dtbo \
    init_boot \
    odm \
    odm_dlkm \
    product \
    system \
    system_dlkm \
    system_ext \
    vbmeta \
    vbmeta_system \
    vbmeta_vendor \
    vendor \
    vendor_boot \
    vendor_dlkm \
    my_bigball \
    my_carrier \
    my_company \
    my_engineering \
    my_heytap \
    my_manifest \
    my_preload \
    my_product \
    my_region \
    my_stock

PRODUCT_VIRTUAL_AB_OTA := true
PRODUCT_VIRTUAL_AB_COMPRESSION := true

PRODUCT_VENDOR_PROPERTIES += \
    ro.virtual_ab.enabled=true \
    ro.virtual_ab.compression.enabled=true \
    ro.virtual_ab.compression.xor.enabled=true \
    ro.virtual_ab.compression.threads=true \
    ro.virtual_ab.userspace.snapshots.enabled=true \
    ro.virtual_ab.batch_writes=true \
    ro.virtual_ab.io_uring.enabled=true

# ---------------------------------------------------------------------------
# Image build switches: only vendor_boot (and recovery ramdisk) are produced.
# ---------------------------------------------------------------------------
PRODUCT_BUILD_VENDOR_BOOT_IMAGE := true
PRODUCT_BUILD_RECOVERY_IMAGE := true
PRODUCT_BUILD_BOOT_IMAGE := false
PRODUCT_BUILD_INIT_BOOT_IMAGE := false
PRODUCT_BUILD_VBMETA_IMAGE := false
PRODUCT_BUILD_DEBUG_BOOT_IMAGE := false
PRODUCT_BUILD_DEBUG_VENDOR_BOOT_IMAGE := false
PRODUCT_BUILD_SYSTEM_IMAGE := false
PRODUCT_BUILD_SYSTEM_EXT_IMAGE := false
PRODUCT_BUILD_PRODUCT_IMAGE := false
PRODUCT_BUILD_VENDOR_IMAGE := false
PRODUCT_BUILD_ODM_IMAGE := false
PRODUCT_BUILD_SYSTEM_DLKM_IMAGE := false
PRODUCT_BUILD_VENDOR_DLKM_IMAGE := false
PRODUCT_BUILD_ODM_DLKM_IMAGE := false

# ---------------------------------------------------------------------------
# Recovery packages (adb, sideload, fastbootd, snapshot merge)
# ---------------------------------------------------------------------------
PRODUCT_PACKAGES += \
    android.hardware.boot-V1-ndk.recovery \
    android.hardware.boot@1.1.recovery \
    android.hardware.boot-service.default_recovery \
    android.hardware.fastboot-service.example_recovery \
    android.hardware.health-service.example_recovery \
    fastbootd \
    hwservicemanager.recovery \
    libdl_android.recovery \
    snapuserd.recovery \
    update_engine_sideload

# ---------------------------------------------------------------------------
# Properties
# ---------------------------------------------------------------------------
PRODUCT_PROPERTY_OVERRIDES += \
    ro.hardware.gatekeeper=trustonic \
    ro.hardware.kmsetkey=trustonic \
    ro.hardware.hwcomposer=mtk_common \
    ro.hardware.gralloc=common \
    ro.crypto.volume.filenames_mode=aes-256-cts \
    ro.recovery.usb.vid=18D1 \
    twrp.drm.direct_scanout=false

# ---------------------------------------------------------------------------
# Keymaster / KeyMint version used for FBE metadata decryption.
#
# TWRP's Keymaster_Ver auto-detection searches the VINTF manifest for the
# *HIDL* HAL "android.hardware.keymaster".  This device only exposes the AIDL
# HAL "android.hardware.security.keymint" (v3), so detection yields an empty
# string and metadata decryption silently fails:
#   I:Keymaster_Ver::Unable to find vendor manifest on the device. Setting to default value.
#   I:Keymaster_Ver::Using keymaster version '' for decryption
#   I:Unable to decrypt metadata encryption
# With TW_FORCE_KEYMASTER_VER := true (BoardConfig.mk) TWRP reads this
# property instead.  "4.0" is normalised to "4.x", which selects the AIDL
# KeyMint 3 service (android.hardware.security.keymint@3.0-service).
# ---------------------------------------------------------------------------
PRODUCT_PROPERTY_OVERRIDES += \
    keymaster_ver=4.0

# KeyMint key-blob upgrade:
# The metadata-encryption key blob in /metadata/vold/metadata_encryption/key
# is bound to the KeyMint VersionInfo it was created/last-upgraded with:
#   os_version = ro.build.version.release, os_patchlevel =
#   ro.build.version.security_patch, vendor_patchlevel =
#   ro.vendor.build.security_patch (Trustonic HAL reads exactly these three).
# TWRP's build sets ro.build.version.security_patch=2025-06-05 (build system
# PLATFORM_SECURITY_PATCH) while the stock system reports its own patch date
# (16.0.9: 2026-07-01; 16.0.8.302: 2026-06-01).
# A mismatch makes keystore2 begin() return KEY_REQUIRES_UPGRADE
# and then upgradeKey() fails with INVALID_ARGUMENT (cannot rebind the blob
# to a lower patch level) -> "decryptWithKeystoreKey failed" -> metadata not
# decrypted.  Overriding the prop to the stock system value makes the
# VersionInfo match and begin() succeeds directly.
# (This prop is generated in the system build.prop; our override lives in the
# vendor build.prop which is merged AFTER it in /prop.default, and init's
# property loader lets the later value win - see PropertyLoadBootDefaults.)
PRODUCT_PROPERTY_OVERRIDES += \
    ro.build.version.security_patch=2026-07-01

# Touch-driven haptics daemon (see vibrator/vibrator_touchd.c).
PRODUCT_PACKAGES += \
    vibrator_touchd

# Trustonic KeyMint HAL (HAL_Configure) reads these three props to build the
# KeyMint VersionInfo passed to the TA:
#   ro.build.version.release / ro.build.version.security_patch /
#   ro.vendor.build.security_patch
# Recovery's prop.default has the first two, but ro.vendor.build.security_patch
# comes from the vendor build.prop which TWRP does not load, so it was empty.
# HAL_Configure() then failed ("Failed to read version info.") -> the HAL never
# opened its TEE session -> every keystore2 operation (including the metadata
# decrypt createOperation) failed with SECURE_HW_COMMUNICATION_FAILED (-49).
# Value is the stock vendor's own ro.vendor.build.security_patch (16.0.9:
# 2026-07-01; 16.0.8.302 was 2026-06-01).
# NOTE: do NOT add this through PRODUCT_PROPERTY_OVERRIDES.  The build system
# already emits "ro.vendor.build.security_patch=$(VENDOR_SECURITY_PATCH)" into
# vendor/build.prop (core/sysprop_config.mk); with VENDOR_SECURITY_PATCH empty
# that is an empty assignment, and a second one here makes post_process_props
# abort with "found duplicate sysprop assignments".  The value is therefore set
# via VENDOR_SECURITY_PATCH in BoardConfig.mk instead.

# The stock recovery getprop reports persist.sys.locale=zh-Hans-CN and
# persist.sys.usb.config=adb; TWRP sets sys.usb.config itself in
# init.recovery.mt6989.rc, so do not force persist.sys.usb.config here.

# ---------------------------------------------------------------------------
# Recovery OTA verification keys.
# TWRP's recovery otacerts.zip only carries the default (lineage) key, so
# "verify zip signature" on an official ColorOS OTA package always fails.
# ColorOS signs full OTA zips with the key shipped in the stock system's
# /my_engineering/etc/security/otacerts.zip (local_OTA.x509.pem).  Adding it
# here puts it into recovery's /system/etc/security/otacerts.zip alongside the
# default key so stock packages verify correctly.
# ---------------------------------------------------------------------------
PRODUCT_EXTRA_RECOVERY_KEYS += \
    $(DEVICE_PATH)/prebuilt/otacerts/local_OTA
