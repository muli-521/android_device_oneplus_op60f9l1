# SPDX-License-Identifier: Apache-2.0
DEVICE_PATH := device/oneplus/op60f9l1

PRODUCT_DEVICE := op60f9l1
PRODUCT_NAME := twrp_op60f9l1
PRODUCT_BRAND := OnePlus
# ro.product.model is what TWRP's MTP server (mtp/twrp/TwrpMtpServer.cpp) reports
# as the MTP device model name, i.e. the name shown by the computer.  Use the
# SoC name instead of the PLF110 marketing model.
PRODUCT_MODEL := MTK9400e
PRODUCT_MANUFACTURER := OnePlus

# Device shipped with Android 15 (first_api_level=35), currently runs Android 16.
PRODUCT_SHIPPING_API_LEVEL := 35

$(call inherit-product, $(DEVICE_PATH)/device.mk)
