### 一加 Ace 5 竞速版（op60f9l1）YARP (TWRP 16.0) 设备树
=========================================

一加 Ace 5 竞速版（代号 _"op60f9l1"_，型号 PLF110）是一加推出的性能向手机，2025 年 5 月发布。

本设备树用于构建 **YARP**（Yet Another Recovery Project，即 TWRP-Test 的 `twrp-16.0` 分支 + LVGL GUI2 界面），并以 recovery 分片的形式打包进原厂 `vendor_boot.img`。

> **注意：本设备树仅适合编译 Recovery（YARP/TWRP）。** 它只产出 `vendor_boot` 里的 recovery 分片，不含完整 ROM 编译所需的内核源码、vendor 二进制与完整 sepolicy，不能用于编译完整系统镜像。

## 设备规格

项目 | 参数
-------:|:-------------------------
CPU | 八核（4×Cortex-X4 最高 3.4GHz + 4×Cortex-A720）
芯片 | 联发科天玑 9400e（MT6989T，4nm）
GPU | Immortalis-G720 MC12
内存 | 12/16GB LPDDR5X
存储 | 256/512GB UFS 4.0（12+256 / 16+256 / 12+512 / 16+512）
系统 | Android 15-17 + ColorOS 15-17（仍在更新）
内核 | 6.1.115 / 6.1.134 / 6.1.157 / 6.1.172
电池 | 7100mAh，80W 有线快充
屏幕 | 6.77 英寸 2392×1080 120Hz AMOLED
尺寸重量 | 163.6 × 76.0 × 8.2 mm，约 200g
