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

- [✓] Fastbootd（FBD）：正常
- [✓] 显示（1080×2392，亮度可调）：正常
- [✓] ADB / ADB sideload：正常
- [~] 触摸（Synaptics S3910 / FocalTech FT3683G）：驱动已加载，待确认交互
- [ ] /data 解密（Trustonic KeyMint 3 + FBE + metadata 加密）：待验证
- [ ] MTP / USB-OTG：待验证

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

## 多内核版本：每个内核版本一份专属镜像

YARP 用户态（recovery 分片）与固件版本无关，但**内核模块带 vermagic，必须与目标固件的内核完全一致**（ColorOS 15 = 6.1.115，ColorOS 16 = 6.1.157）。所以每个内核版本单独产出一份镜像，用 `--mode cross` 打包：

```
# 该版本原厂 vendor_boot：提供 modules、first-stage fstab、DTB 与 AVB 参数
xz -dc stock/vendor_boot-16.0.8.302.img.xz > stock/vendor_boot.img

python3 device/oneplus/op60f9l1/tools/pack_vendor_boot.py \
  --mode cross \
  --stock stock/vendor_boot.img \
  --recovery out/target/product/op60f9l1/vendor_boot.img \
  --out vendor_boot_yarp.img \
  --out-aosp vendor_boot_yarp_aosp.img
```

`--mode cross` 会把原厂 PLATFORM 分片裁剪到「内核模块 + first-stage fstab」，再与同一次编译的 YARP recovery 分片、原厂 DTB、原厂 AVB 参数拼成 64 MiB 的 `vendor_boot.img`。

新增一个内核版本时：

1. 把该版本原厂 `vendor_boot.img` 压缩成 `stock/vendor_boot-<固件版本>.img.xz` 放进构建仓库；
2. 在构建仓库 workflow 的 `VERSIONS` 列表里加一行 `<固件版本>|<内核版本>|vendor_boot-<固件版本>.img.xz`；
3. CI 会自动多产出一份该内核版本的镜像，并发布到 `yarp-<固件版本>-<内核版本>` 预发布。

## 刷入教程

```
1. 重启至 bootloader/fastboot 模式
   adb reboot bootloader

2. 去除 avb
   fastboot --disable-verity --disable-verification flash vbmeta vbmeta.img

3. 刷入 yarp 镜像
   fastboot flash vendor_boot vendor_boot_yarp.img

4. 重启
   fastboot reboot

5. 见效
   adb reboot recovery
```

基线版本：PLF110 16.0.8.302（Android 16，内核 6.1.157）与 PLF110 15.0.2.104（Android 15，内核 6.1.115）。不要混用其它固件版本的 vendor_boot。
