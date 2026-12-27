#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""
pack_vendor_boot.py - replace ONLY the type-2 "recovery" fragment inside a stock
OnePlus PLF110 (op60f9l1) vendor_boot v4 image, then rebuild its AVB hash footer.

Why this exists
---------------
PLF110 has no recovery partition.  Its stock vendor_boot.img (64 MiB) carries two
vendor ramdisk fragments:

    #0  type=1 PLATFORM  (42,170,624 bytes)  -> first stage, modules.load.recovery, ...
    #1  type=2 RECOVERY  (13,209,100 bytes)  -> stock recovery overlay

When the bootloader enters recovery it concatenates fragment #0 then fragment #1
(fragment #1 overrides files from #0).  During a normal boot only #0 is used.
Therefore the safest way to install TWRP is to replace fragment #1 and leave the
platform fragment, DTB, bootconfig, header geometry and partition size untouched.

The stock vendor_boot AVB footer is an *unsigned* hash footer (algorithm NONE),
so it can be regenerated locally with `avbtool add_hash_footer` after swapping
the fragment.  This is exactly what this tool does.

Usage
-----
  # 1) sanity check: rebuild the stock image with its own recovery fragment
  python3 pack_vendor_boot.py --stock vendor_boot.img --selftest

  # 2) pack TWRP:
  #    a) from a TWRP recovery.img (ANDROID! boot image, ramdisk is extracted)
  python3 pack_vendor_boot.py --stock vendor_boot.img \
      --recovery out/target/product/op60f9l1/recovery.img \
      --out vendor_boot_twrp.img

  #    b) from a TWRP-built vendor_boot.img (the type-2 fragment is extracted)
  python3 pack_vendor_boot.py --stock vendor_boot.img \
      --recovery out/target/product/op60f9l1/vendor_boot.img \
      --out vendor_boot_twrp.img

  #    c) from a raw cpio / cpio.gz / cpio.lz4 fragment
  python3 pack_vendor_boot.py --stock vendor_boot.img \
      --recovery twrp_ramdisk.cpio --out vendor_boot_twrp.img

Requirements: Python 3.8+, lz4 CLI, gzip, unpack_bootimg (Android 11+), avbtool.
"""

import argparse
import gzip
import json
import os
import re
import shutil
import struct
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from vboot_v4 import VendorBoot, align_up  # noqa: E402

AVBF_MAGIC = b"AVBf"
LZ4_LEGACY = b"\x02\x21\x4c\x18"
LZ4_FRAME = b"\x04\x22\x4d\x18"
GZIP_MAGIC = b"\x1f\x8b"


def run(cmd, **kw):
    return subprocess.run(cmd, check=True, text=True, stdout=subprocess.PIPE,
                          stderr=subprocess.STDOUT, **kw).stdout


def lz4_legacy(data: bytes) -> bytes:
    p = subprocess.run(["lz4", "-l", "-12", "-c"], input=data,
                       stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if p.returncode != 0:
        raise SystemExit("lz4 legacy compression failed: %s" %
                         p.stderr.decode("utf-8", "replace").strip())
    return p.stdout


def decompress_any(data: bytes) -> bytes:
    """Return an uncompressed cpio archive from gzip/lz4-frame/lz4-legacy/raw."""
    if data[:2] == GZIP_MAGIC:
        return gzip.decompress(data)
    if data[:4] == LZ4_LEGACY:
        p = subprocess.run(["lz4", "-d", "-c"], input=data,
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        if p.returncode != 0:
            raise SystemExit("lz4 -d failed: %s" % p.stderr.decode("utf-8", "replace"))
        return p.stdout
    if data[:4] == LZ4_FRAME:
        p = subprocess.run(["lz4", "-d", "-c"], input=data,
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        if p.returncode != 0:
            raise SystemExit("lz4 -d failed: %s" % p.stderr.decode("utf-8", "replace"))
        return p.stdout
    if data[:6] in (b"070701", b"070702"):
        return data
    raise SystemExit(
        "unrecognised ramdisk magic %s (expected cpio, gzip, lz4-legacy or lz4-frame)"
        % data[:8].hex())


def ramdisk_from_boot_image(path: str) -> bytes:
    tmp = tempfile.mkdtemp(prefix="unpack_bootimg_")
    try:
        out = run(["unpack_bootimg", "--boot_img", path, "--out", tmp])
        rd = os.path.join(tmp, "ramdisk")
        if not os.path.exists(rd) or os.path.getsize(rd) == 0:
            raise SystemExit("no ramdisk found in %s\n%s" % (path, out))
        with open(rd, "rb") as fh:
            return fh.read()
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def load_recovery_fragment(path: str) -> bytes:
    """Accept TWRP recovery.img, TWRP vendor_boot.img, or raw cpio(.gz/.lz4)."""
    with open(path, "rb") as fh:
        blob = fh.read()
    if blob[:8] == b"ANDROID!":
        print("input: Android boot image (TWRP recovery.img), extracting ramdisk")
        data = ramdisk_from_boot_image(path)
    elif blob[:8] == b"VNDRBOOT":
        print("input: vendor_boot image, extracting type-2 recovery fragment")
        vb = VendorBoot(path)
        data = None
        for e in vb.ramdisk_table:
            if e["type"] == 2 or e["name"] == "recovery":
                data = e["data"]
                break
        if data is None:
            raise SystemExit("input vendor_boot has no type-2 recovery fragment")
    else:
        print("input: raw ramdisk fragment")
        data = blob

    if data[:4] == LZ4_LEGACY:
        print("recovery fragment: lz4 legacy, kept as-is (%d bytes)" % len(data))
        return data
    raw = decompress_any(data)
    out = lz4_legacy(raw)
    print("recovery fragment: repacked as lz4 legacy (%d -> %d bytes)" % (len(raw), len(out)))
    return out


def avb_params(stock_path: str):
    """Read salt, partition name and vendor_boot fingerprint from stock image."""
    info = run(["avbtool", "info_image", "--image", stock_path])
    salt = re.search(r"Salt:\s+([0-9a-fA-F]+)", info)
    fp = re.search(r"com\.android\.build\.vendor_boot\.fingerprint\s*->\s*'([^']+)'", info)
    m = re.search(r"Original image size:\s+(\d+)", info)
    part = re.search(r"Image size:\s+(\d+) bytes", info)
    algo = re.search(r"Algorithm:\s+(\S+)", info)
    if not salt or not m:
        raise SystemExit("cannot parse stock AVB footer with avbtool:\n" + info)
    if algo and algo.group(1) != "NONE":
        print("WARNING: stock vendor_boot footer algorithm is %s, not NONE. "
              "Re-adding an unsigned hash footer will not match the original trust chain."
              % algo.group(1))
    return {
        "salt": salt.group(1),
        "fingerprint": fp.group(1) if fp else None,
        "original_image_size": int(m.group(1)),
        "partition_size": int(part.group(1)) if part else None,
        "info": info,
    }


def add_avb_footer(raw_path: str, params: dict, partition_size: int) -> None:
    cmd = [
        "avbtool", "add_hash_footer",
        "--image", raw_path,
        "--partition_size", str(partition_size),
        "--partition_name", "vendor_boot",
        "--hash_algorithm", "sha256",
        "--salt", params["salt"],
        "--algorithm", "NONE",
    ]
    if params.get("fingerprint"):
        cmd += ["--prop", "com.android.build.vendor_boot.fingerprint:" + params["fingerprint"]]
    out = run(cmd)
    if out.strip():
        print(out.strip())


def choose_page_aligned(raw: bytes, page: int) -> bytes:
    pad = align_up(len(raw), page) - len(raw)
    return raw + b"\x00" * pad


CPIO_MAGIC = b"070701"


def cpio_newc_filter(data: bytes, keep) -> bytes:
    """Keep only the entries whose name satisfies keep(name); return a new cpio.

    Used to shrink the stock PLATFORM fragment down to what recovery really needs
    (kernel modules + first-stage fstab), so that a stock-firmware specific
    platform can live next to the full YARP recovery fragment in 64 MiB.
    """
    out = bytearray()
    pos = 0
    total = len(data)
    kept = 0
    while pos + 110 <= total:
        hdr = data[pos:pos + 110]
        if hdr[:6] != CPIO_MAGIC:
            break
        filesize = int(hdr[6 + 6 * 8:6 + 7 * 8], 16)
        namesize = int(hdr[6 + 11 * 8:6 + 12 * 8], 16)
        name_off = pos + 110
        name_raw = data[name_off:name_off + namesize]
        name = name_raw.rstrip(b"\x00").decode("utf-8", "replace")
        data_off = (name_off + namesize + 3) & ~3
        content = data[data_off:data_off + filesize]
        next_pos = (data_off + filesize + 3) & ~3

        norm = name[2:] if name.startswith("./") else name
        if name == "TRAILER!!!" or keep(norm):
            out += hdr
            out += name_raw
            out += b"\x00" * ((-len(out)) % 4)
            out += content
            out += b"\x00" * ((-len(out)) % 4)
            kept += 1
        pos = next_pos
        if name == "TRAILER!!!":
            break
    if not kept:
        raise SystemExit("cpio filter kept nothing")
    return bytes(out)


# Keep the EXACT same layout as the device-tree's prebuilt/platform directory:
# kernel modules + module list metadata + first_stage fstab ONLY.
# Do NOT keep the whole first_stage_ramdisk/ directory: fsck.f2fs, snapuserd,
# linker64, libc... add ~3.5 MB compressed (platform grew from 12.2 MB to
# 15.7 MB) and push the whole vendor_boot logical image to ~65.7 MB.  On
# op60f9l1 (ColorOS 17, 64 MiB vendor_boot) such an image fails to boot;
# 62.2 MB is verified working.
PLATFORM_MODULE_LIST_FILES = (
    "modules.alias",
    "modules.dep",
    "modules.load",
    "modules.load.recovery",
    "modules.softdep",
)

# Empirically verified upper bound for --mode cross logical image size (lz4
# legacy fragments only; gzip/xz/zstd fragments are NOT unpacked by the kernel
# here). Verified working: 62,205,952 bytes; failing: 65,724,416 bytes.
CROSS_MAX_LOGICAL = 64000000


def _keep_platform_entry(name: str) -> bool:
    if name in ("lib", "lib/modules"):
        return True
    if name.startswith("lib/modules/"):
        base = name.rsplit("/", 1)[-1]
        return base.endswith(".ko") or base in PLATFORM_MODULE_LIST_FILES
    return name in ("first_stage_ramdisk", "first_stage_ramdisk/fstab.mt6989")


def trim_platform_fragment(fragment: bytes) -> bytes:
    """Stock PLATFORM fragment -> prebuilt-style modules + fstab, lz4 legacy."""
    raw = decompress_any(fragment)
    filtered = cpio_newc_filter(raw, _keep_platform_entry)
    out = lz4_legacy(filtered)
    print("platform fragment: %d -> %d bytes (modules + module lists + fstab)"
          % (len(fragment), len(out)))
    return out


def main():
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--stock", required=True, help="stock vendor_boot.img")
    ap.add_argument("--recovery", help="TWRP recovery.img / vendor_boot.img / raw cpio fragment")
    ap.add_argument("--out", help="output vendor_boot image")
    ap.add_argument("--mode", choices=("stock", "aosp", "cross"), default="stock",
                    help="stock: replace recovery fragment inside stock vendor_boot; "
                         "aosp: seal the AOSP-built vendor_boot (own platform fragment + "
                         "recovery fragment + DTB) with the stock AVB footer parameters; "
                         "cross: keep the target firmware's stock PLATFORM fragment "
                         "(trimmed to modules + first-stage fstab), DTB and AVB parameters, "
                         "but take the recovery fragment from the AOSP build -- this is how "
                         "one YARP build serves several kernel versions")
    ap.add_argument("--out-aosp", help="additionally write the same image without AVB footer")
    ap.add_argument("--skip-avb", action="store_true",
                    help="do not regenerate AVB footer (debug only)")
    ap.add_argument("--selftest", action="store_true",
                    help="rebuild stock image with its own recovery fragment and verify")
    args = ap.parse_args()

    for tool in ("avbtool",):
        if not args.skip_avb and shutil.which(tool) is None:
            raise SystemExit("missing %s in PATH" % tool)

    stock = VendorBoot(args.stock)
    if stock.header_version < 4:
        raise SystemExit("only vendor_boot v4 is supported (got v%d)" % stock.header_version)
    stock_size = os.path.getsize(args.stock)
    page = stock.page_size

    avb = None
    if not args.skip_avb:
        try:
            avb = avb_params(args.stock)
        except Exception as exc:
            if args.selftest:
                print("WARN: avbtool info_image failed: %s" % exc)
            else:
                raise

    if args.selftest:
        rec = None
        for e in stock.ramdisk_table:
            if e["type"] == 2 or e["name"] == "recovery":
                rec = e["data"]
                break
        if rec is None:
            raise SystemExit("stock vendor_boot has no recovery fragment")
        raw = stock.build_with_recovery(rec)
        orig_vbmeta_off = avb["original_image_size"] if avb else len(raw)
        prefix_ok = raw == stock.blob[:len(raw)]
        print("selftest: rebuilt logical image %d bytes, original vbmeta offset %d, prefix_equal=%s"
              % (len(raw), orig_vbmeta_off, prefix_ok))
        if not prefix_ok:
            old = stock.blob[:len(raw)]
            for i, (a, b) in enumerate(zip(old, raw)):
                if a != b:
                    print("  first diff at 0x%x: stock=%02x rebuilt=%02x" % (i, a, b))
                    break
            raise SystemExit(1)
        if avb and not args.skip_avb:
            tmpdir = tempfile.mkdtemp(prefix="vb_selftest_")
            try:
                tmp = os.path.join(tmpdir, "vendor_boot.img")
                with open(tmp, "wb") as fh:
                    fh.write(raw)
                add_avb_footer(tmp, avb, stock_size)
                info = run(["avbtool", "info_image", "--image", tmp])
                digest = re.search(r"Digest:\s+([0-9a-f]+)", info)
                print("selftest: AVB footer rebuilt, output %d bytes, digest=%s"
                      % (os.path.getsize(tmp), digest.group(1) if digest else "?"))
                out_raw = open(tmp, "rb").read()
                if len(out_raw) != stock_size or out_raw[-64:-60] != AVBF_MAGIC:
                    raise SystemExit("AVB footer layout mismatch")
            finally:
                shutil.rmtree(tmpdir, ignore_errors=True)
        print("SELFTEST OK")
        return 0

    if not args.recovery or not args.out:
        ap.error("--recovery and --out are required unless --selftest is used")

    if args.mode == "cross":
        # Target firmware's stock vendor_boot provides: PLATFORM fragment (trimmed to
        # modules + first-stage fstab), DTB, header geometry and AVB parameters.
        # The AOSP build provides the version-independent YARP recovery fragment.
        with open(args.recovery, "rb") as fh:
            blob = fh.read()
        if blob[:8] != b"VNDRBOOT":
            raise SystemExit("--mode cross expects an AOSP-built vendor_boot.img")
        aosp = VendorBoot(args.recovery)
        rec = None
        for e in aosp.ramdisk_table:
            if e["type"] == 2 or e["name"] == "recovery":
                rec = e["data"]
                break
        if rec is None:
            raise SystemExit("AOSP vendor_boot has no type-2 recovery fragment")
        plat = None
        for e in stock.ramdisk_table:
            if e["type"] == 1:
                plat = e["data"]
                break
        if plat is None:
            raise SystemExit("stock vendor_boot has no type-1 PLATFORM fragment")
        plat_new = trim_platform_fragment(plat)
        raw = stock.build_with_recovery(rec, platform_data=plat_new)
        raw = choose_page_aligned(raw, page)

        vbmeta_reserve = 0
        if avb:
            m = re.search(r"VBMeta size:\s+(\d+) bytes", avb["info"])
            vbmeta_reserve = int(m.group(1)) if m else 640
        limit = stock_size - (64 if not args.skip_avb else 0) - vbmeta_reserve
        cross_limit = min(limit, CROSS_MAX_LOGICAL)
        if len(raw) > cross_limit:
            raise SystemExit(
                "cross image too large: logical image %d bytes exceeds limit %d "
                "(need to free %d bytes; >~64 MB logical images fail to boot "
                "on this device)" % (len(raw), cross_limit, len(raw) - cross_limit))
        print("mode cross: logical image %d bytes, limit %d, free %d bytes"
              % (len(raw), cross_limit, cross_limit - len(raw)))

        tmpdir = tempfile.mkdtemp(prefix="vb_cross_")
        try:
            work = os.path.join(tmpdir, "vendor_boot.img")
            with open(work, "wb") as fh:
                fh.write(raw)
            if avb:
                add_avb_footer(work, avb, stock_size)
            else:
                with open(work, "ab") as fh:
                    fh.write(b"\x00" * (stock_size - len(raw)))
            out_dir = os.path.dirname(os.path.abspath(args.out))
            os.makedirs(out_dir, exist_ok=True)
            shutil.copyfile(work, args.out)
            print("wrote %s (%d bytes)" % (args.out, os.path.getsize(args.out)))
            if args.out_aosp:
                with open(args.out_aosp, "wb") as fh:
                    fh.write(raw + b"\x00" * (stock_size - len(raw)))
                print("wrote %s (%d bytes, no AVB footer)"
                      % (args.out_aosp, os.path.getsize(args.out_aosp)))
            if avb:
                info = run(["avbtool", "info_image", "--image", args.out])
                digest = re.search(r"Digest:\s+([0-9a-f]+)", info)
                print("AVB footer rebuilt, digest=%s" % (digest.group(1) if digest else "?"))
        finally:
            shutil.rmtree(tmpdir, ignore_errors=True)
        return 0

    if args.mode == "aosp":
        # Use the AOSP-built vendor_boot directly (platform fragment from
        # prebuilt/platform + YARP recovery fragment + DTB), then re-seal it
        # with the stock AVB hash footer parameters (salt/fingerprint/size).
        with open(args.recovery, "rb") as fh:
            blob = fh.read()
        if blob[:8] != b"VNDRBOOT":
            raise SystemExit("--mode aosp expects an AOSP vendor_boot.img")
        raw = choose_page_aligned(blob, page)
        vbmeta_reserve = 0
        if avb:
            m = re.search(r"VBMeta size:\s+(\d+) bytes", avb["info"])
            vbmeta_reserve = int(m.group(1)) if m else 640
        limit = stock_size - (64 if not args.skip_avb else 0) - vbmeta_reserve
        if len(raw) > limit:
            raise SystemExit(
                "AOSP vendor_boot too large: logical image %d bytes exceeds limit %d "
                "(need to free %d bytes)" % (len(raw), limit, len(raw) - limit))
        print("mode aosp: logical image %d bytes, limit %d, free %d bytes"
              % (len(raw), limit, limit - len(raw)))
        tmpdir = tempfile.mkdtemp(prefix="vb_seal_")
        try:
            work = os.path.join(tmpdir, "vendor_boot.img")
            with open(work, "wb") as fh:
                fh.write(raw)
            if avb:
                add_avb_footer(work, avb, stock_size)
            out_dir = os.path.dirname(os.path.abspath(args.out))
            os.makedirs(out_dir, exist_ok=True)
            with open(work, "rb") as fh, open(args.out, "wb") as out:
                shutil.copyfileobj(fh, out)
            print("wrote %s (%d bytes)" % (args.out, os.path.getsize(args.out)))
            if avb:
                info = run(["avbtool", "info_image", "--image", args.out])
                digest = re.search(r"Digest:\s+([0-9a-f]+)", info)
                print("AVB footer rebuilt, digest=%s" % (digest.group(1) if digest else "?"))
        finally:
            shutil.rmtree(tmpdir, ignore_errors=True)
        return 0

    new_rec = load_recovery_fragment(args.recovery)
    raw = stock.build_with_recovery(new_rec)
    raw = choose_page_aligned(raw, page)
    # reserve room for vbmeta + AVB footer (vbmeta size from stock footer, 64-byte footer)
    vbmeta_reserve = 0
    if avb:
        m = re.search(r"VBMeta size:\s+(\d+) bytes", avb["info"])
        vbmeta_reserve = int(m.group(1)) if m else 640
    limit = stock_size - (64 if not args.skip_avb else 0)
    if avb:
        limit -= vbmeta_reserve
    if len(raw) > limit:
        raise SystemExit(
            "recovery fragment too large: new logical image %d bytes exceeds limit %d "
            "(need to free %d bytes; about %.2f MiB of compressed ramdisk)"
            % (len(raw), limit, len(raw) - limit, (limit - (len(raw) - len(new_rec))) / 1048576.0))

    tmpdir = tempfile.mkdtemp(prefix="vb_pack_")
    try:
        work = os.path.join(tmpdir, "vendor_boot.img")
        with open(work, "wb") as fh:
            fh.write(raw)
        if avb:
            add_avb_footer(work, avb, stock_size)
        else:
            with open(work, "ab") as fh:
                fh.write(b"\x00" * (stock_size - len(raw)))
        if os.path.getsize(work) != stock_size:
            raise SystemExit("unexpected output size %d (want %d)" % (os.path.getsize(work), stock_size))
        shutil.copyfile(work, args.out)
    finally:
        shutil.rmtree(tmpdir, ignore_errors=True)

    print("wrote %s (%d bytes)" % (args.out, os.path.getsize(args.out)))
    print("verify: python3 %s info %s" % (os.path.join(HERE, "vboot_v4.py"), args.out))
    return 0


if __name__ == "__main__":
    sys.exit(main())
