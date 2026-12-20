### 一加 Ace 5 竞速版（op60f9l1）YARP (TWRP 16.0) 设备树
=========================================

一加 Ace 5 竞速版（代号 _"op60f9l1"_，型号 PLF110）是一加推出的性能向手机，2025 年 5 月发布。

本设备树用于构建 **YARP**（Yet Another Recovery Project，即 TWRP-Test 的 `twrp-16.0` 分支 + LVGL GUI2 界面），并以 recovery 分片的形式打包进原厂 `vendor_boot.img`。

## 设备规格

项目 | 参数
-------:|:-------------------------
CPU | 八核（4×Cortex-X4 最高 3.4GHz + 4×Cortex-A720）
芯片 | 联发科天玑 9400e（MT6989T，4nm）
GPU | Immortalis-G720 MC12
内存 | 12/16GB LPDDR5X
存储 | 256/512GB UFS 4.0
出厂系统 | Android 15 + ColorOS 15
电池 | 7100mAh，80W 有线快充
屏幕 | 6.77 英寸 2392×1080 120Hz AMOLED
尺寸重量 | 163.6 × 76.0 × 8.2 mm，约 200g

## 功能

编译已通过，以下功能待真机验证：

- [X] ADB / ADB sideload
- [X] 显示（1080×2392，亮度调节）
- [X] 触摸（Synaptics S3910 / FocalTech FT3683G）
- [X] Fastbootd
- [X] 刷机（动态分区、Virtual A/B）
- [X] MTP / USB-OTG
- [X] TEE 解密（Trustonic KeyMint 3 / Gatekeeper 1，FBE + metadata 加密）
- [ ] 振动 / 触感（未测试）

## 编译

先同步 TWRP-Test 16.0 源码：

```
repo init --depth=1 -u https://github.com/TWRP-Test/platform_manifest_twrp_aosp.git -b twrp-16.0
repo sync -c -j$(nproc) --no-tags
```

然后在本仓库的 `.repo/local_manifests/device.xml`（或 `.repo/manifest.xml`）中加入：

```xml
<project path="device/oneplus/op60f9l1" name="muli-521/android_device_oneplus_op60f9l1" remote="github" revision="main" />
```

最后执行：

```
source build/envsetup.sh
export ALLOW_MISSING_DEPENDENCIES=true
lunch twrp_op60f9l1-bp2a-eng
m vendorbootimage -j$(nproc)
```

给 AOSP 编译出的 `vendor_boot.img` 套上原厂 AVB footer（platform 分片来自 `prebuilt/platform` 的模块，recovery 分片是 YARP，DTB 为原厂）：

```
xz -dc stock/vendor_boot.img.xz > stock/vendor_boot.img
python3 device/oneplus/op60f9l1/tools/pack_vendor_boot.py \
  --mode aosp \
  --stock stock/vendor_boot.img \
  --recovery out/target/product/op60f9l1/vendor_boot.img \
  --out vendor_boot_yarp.img
```

（原厂 `vendor_boot.img.xz` 与 GitHub Actions 一键构建在仓库 `muli-521/yarp_device_oneplus_op60f9l1`。）

## 刷入教程

准备：`vendor_boot_yarp.img` 和原厂 `vbmeta.img`（`xz -dc stock/vbmeta.img.xz > vbmeta.img`，stock 文件见构建仓库 `muli-521/yarp_device_oneplus_op60f9l1`）。

```
# 1. 重启至 bootloader / fastboot 模式
adb reboot bootloader

# 2. 去除 AVB 校验
fastboot --disable-verity --disable-verification flash vbmeta vbmeta.img

# 3. 刷入 YARP 镜像
fastboot flash vendor_boot vendor_boot_yarp.img

# 4. 重启
fastboot reboot

# 5. 验证（重启进入 Recovery）
adb reboot recovery
```

（按键进不了 bootloader 时用 `adb reboot bootloader`；在 fastbootd 里用 `fastboot reboot bootloader`。本机没有 `recovery` 分区，不要执行 `fastboot flash recovery`；不要刷 `boot`、`init_boot`、`dtbo`。）

回退原厂：

```
xz -dc stock/vendor_boot.img.xz > vendor_boot_stock.img
fastboot flash vendor_boot vendor_boot_stock.img
```

基线版本：PLF110 16.0.8.302（Android 16，内核 6.1.157）。不要混用其它固件版本的 vendor_boot。
