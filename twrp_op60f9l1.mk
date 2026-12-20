# SPDX-License-Identifier: Apache-2.0
DEVICE_PATH := device/oneplus/op60f9l1

PRODUCT_DEVICE := op60f9l1
PRODUCT_NAME := twrp_op60f9l1
PRODUCT_BRAND := OnePlus
PRODUCT_MODEL := PLF110
PRODUCT_MANUFACTURER := OnePlus

# Device shipped with Android 15 (first_api_level=35), currently runs Android 16.
PRODUCT_SHIPPING_API_LEVEL := 35

$(call inherit-product, $(DEVICE_PATH)/device.mk)
