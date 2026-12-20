#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""
Rebuild the in-tree prebuilts from an official PLF110 stock dump.

  python3 extract_prebuilts.py \
      --images /run/media/muli/Data/Administrator/Desktop/tool/images \
      --blobs-tar /run/media/muli/Data/ANI-DT-Forge/local_blobs_op60f9l1.tar

Outputs (inside device/oneplus/op60f9l1):
  prebuilt/dtb/op60f9l1.dtb                         stock vendor_boot dtb section
  prebuilt/platform/first_stage_ramdisk/fstab.mt6989
  prebuilt/platform/lib/modules/*                   all stock vendor_boot modules
  recovery/root/vendor/...                          Trustonic TEE + ueventd + VINTF
  recovery/root/odm/firmware/tp/24825/*             touch firmware/config

Run this after every firmware update so the GKI modules, panel/touch drivers and
TEE blobs match the stock boot.img/vendor_boot.img you are booting against.
"""
import argparse
import io
import os
import shutil
import subprocess
import sys
import tarfile
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
TREE = os.path.dirname(HERE)
sys.path.insert(0, HERE)
from vboot_v4 import VendorBoot  # noqa: E402

TEE_BINS = [
    "vendor/bin/mcDriverDaemon",
    "vendor/bin/hw/android.hardware.gatekeeper-service.trustonic",
    "vendor/bin/hw/android.hardware.security.keymint@3.0-service.trustonic",
]
TEE_LIBS = [
    "vendor/lib64/libMcClient.so",
    "vendor/lib64/libsecurity_event_dcs.so",
    "vendor/lib64/vendor.oplus.hardware.commondcs-V1-ndk.so",
    "vendor/lib64/android.hardware.gatekeeper-V1-ndk.so",
    "vendor/lib64/android.hardware.security.keymint-V3-ndk.so",
    "vendor/lib64/android.hardware.security.secureclock-V1-ndk.so",
    "vendor/lib64/android.hardware.security.sharedsecret-V1-ndk.so",
    "vendor/lib64/android.hardware.security.rkp-V3-ndk.so",
]
TEE_ETC = [
    "vendor/etc/ueventd.rc",
    "vendor/etc/vintf/manifest/android.hardware.gatekeeper-service.trustonic.xml",
    "vendor/etc/vintf/manifest/android.hardware.security.keymint-service.trustonic.xml",
    "vendor/etc/vintf/manifest/android.hardware.security.secureclock-service.trustonic.xml",
    "vendor/etc/vintf/manifest/android.hardware.security.sharedsecret-service.trustonic.xml",
]
TAR_PREFIXES = [
    "vendor/app/mcRegistry/",
    "odm/firmware/tp/24825/",
]


def copy_file(src, dst):
    os.makedirs(os.path.dirname(dst), exist_ok=True)
    shutil.copyfile(src, dst)
    shutil.copymode(src, dst)


def extract_platform(vb: VendorBoot, tmp: str):
    plat = vb.ramdisk_table[0]["data"]
    lz4 = os.path.join(tmp, "platform.cpio.lz4")
    cpio = os.path.join(tmp, "platform.cpio")
    root = os.path.join(tmp, "platform_root")
    with open(lz4, "wb") as fh:
        fh.write(plat)
    with open(cpio, "wb") as out:
        subprocess.run(["lz4", "-d", "-c", lz4], stdout=out, check=True)
    os.makedirs(root, exist_ok=True)
    with open(cpio, "rb") as inp:
        subprocess.run(["cpio", "-idmu", "--no-absolute-filenames"], cwd=root,
                       stdin=inp, check=True, stdout=subprocess.DEVNULL,
                       stderr=subprocess.DEVNULL)

    dst_fstab = os.path.join(TREE, "prebuilt/platform/first_stage_ramdisk/fstab.mt6989")
    copy_file(os.path.join(root, "first_stage_ramdisk/fstab.mt6989"), dst_fstab)
    dst_mods = os.path.join(TREE, "prebuilt/platform/lib/modules")
    if os.path.isdir(dst_mods):
        shutil.rmtree(dst_mods)
    shutil.copytree(os.path.join(root, "lib/modules"), dst_mods)
    n = len([x for x in os.listdir(dst_mods) if x.endswith(".ko")])
    print("platform: fstab.mt6989 + %d modules (incl. modules.load.recovery)" % n)


def extract_blobs(tar_path: str):
    root = os.path.join(TREE, "recovery/root")
    wanted = set(TEE_BINS + TEE_LIBS + TEE_ETC)
    n = 0
    with tarfile.open(tar_path, "r:*") as tf:
        for m in tf.getmembers():
            if not m.isfile():
                continue
            name = m.name[2:] if m.name.startswith("./") else m.name
            if name in wanted or any(name.startswith(p) for p in TAR_PREFIXES):
                f = tf.extractfile(m)
                if f is None:
                    continue
                dst = os.path.join(root, name)
                os.makedirs(os.path.dirname(dst), exist_ok=True)
                with open(dst, "wb") as out:
                    shutil.copyfileobj(f, out)
                os.chmod(dst, m.mode & 0o777 or 0o644)
                n += 1
    print("blobs: extracted %d files from %s" % (n, tar_path))


def extract_roots(vendor_root: str, odm_root: str):
    """Copy TEE + touch blobs from extracted vendor/odm filesystem roots."""
    vr = os.path.abspath(vendor_root)
    orr = os.path.abspath(odm_root) if odm_root else ""
    out_vendor = os.path.join(TREE, "recovery/root/vendor")
    out_odm = os.path.join(TREE, "recovery/root/odm")
    n = 0
    rels = [
        "bin/mcDriverDaemon",
        "bin/hw/android.hardware.gatekeeper-service.trustonic",
        "bin/hw/android.hardware.security.keymint@3.0-service.trustonic",
        "etc/ueventd.rc",
        "etc/vintf/manifest/android.hardware.gatekeeper-service.trustonic.xml",
        "etc/vintf/manifest/android.hardware.security.keymint-service.trustonic.xml",
        "etc/vintf/manifest/android.hardware.security.secureclock-service.trustonic.xml",
        "etc/vintf/manifest/android.hardware.security.sharedsecret-service.trustonic.xml",
    ] + [x[len("vendor/"):] for x in TEE_LIBS]
    for rel in rels:
        src = os.path.join(vr, rel)
        if not os.path.isfile(src):
            print("WARN: missing in vendor root: %s" % rel)
            continue
        dst = os.path.join(out_vendor, rel)
        os.makedirs(os.path.dirname(dst), exist_ok=True)
        shutil.copyfile(src, dst)
        shutil.copymode(src, dst)
        n += 1
    mc = os.path.join(vr, "app/mcRegistry")
    if os.path.isdir(mc):
        dst = os.path.join(out_vendor, "app/mcRegistry")
        os.makedirs(dst, exist_ok=True)
        for name in os.listdir(mc):
            src = os.path.join(mc, name)
            if os.path.isfile(src):
                shutil.copyfile(src, os.path.join(dst, name))
                shutil.copymode(src, os.path.join(dst, name))
                n += 1
    if orr:
        tp = os.path.join(orr, "firmware/tp/24825")
        if os.path.isdir(tp):
            dst = os.path.join(out_odm, "firmware/tp/24825")
            os.makedirs(dst, exist_ok=True)
            for name in os.listdir(tp):
                src = os.path.join(tp, name)
                if os.path.isfile(src):
                    shutil.copyfile(src, os.path.join(dst, name))
                    shutil.copymode(src, os.path.join(dst, name))
                    n += 1
        # Trustonic TAs that live on odm (mcDriverDaemon -r /odm/vendor/app/mcRegistry/...)
        omc = os.path.join(orr, "vendor/app/mcRegistry")
        if os.path.isdir(omc):
            dst = os.path.join(out_odm, "vendor/app/mcRegistry")
            os.makedirs(dst, exist_ok=True)
            for name in os.listdir(omc):
                src = os.path.join(omc, name)
                if os.path.isfile(src):
                    shutil.copyfile(src, os.path.join(dst, name))
                    shutil.copymode(src, os.path.join(dst, name))
                    n += 1
    print("roots: copied %d files from vendor%s" % (n, "+odm" if orr else ""))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--images", default=os.environ.get("STOCK_IMAGES", ""),
                    help="directory containing vendor_boot.img")
    ap.add_argument("--blobs-tar", default="",
                    help="local_blobs_*.tar from ANI-DeviceTree-Forge (Android 16 dump)")
    ap.add_argument("--vendor-root", default="",
                    help="extracted vendor.img root (preferred, version-matched)")
    ap.add_argument("--odm-root", default="",
                    help="extracted odm.img root (for /odm/firmware/tp/24825)")
    args = ap.parse_args()
    if not args.images:
        ap.error("--images (or STOCK_IMAGES) is required")
    vb_path = os.path.join(args.images, "vendor_boot.img")
    if not os.path.isfile(vb_path):
        ap.error("missing %s" % vb_path)
    vb = VendorBoot(vb_path)

    dst_dtb = os.path.join(TREE, "prebuilt/dtb/op60f9l1.dtb")
    os.makedirs(os.path.dirname(dst_dtb), exist_ok=True)
    with open(dst_dtb, "wb") as fh:
        fh.write(vb.dtb)
    print("dtb: wrote %d bytes (starts %s)" % (len(vb.dtb), vb.dtb[:4].hex()))

    tmp = tempfile.mkdtemp(prefix="op60f9l1_extract_")
    try:
        extract_platform(vb, tmp)
    finally:
        shutil.rmtree(tmp, ignore_errors=True)

    if args.vendor_root:
        extract_roots(args.vendor_root, args.odm_root)
    if args.blobs_tar:
        extract_blobs(args.blobs_tar)

    print("done.  Next: python3 %s --stock %s --selftest"
          % (os.path.join(HERE, "pack_vendor_boot.py"), vb_path))


if __name__ == "__main__":
    main()
