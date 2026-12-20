#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""
vboot_v4.py - Android vendor_boot v3/v4 inspector, unpacker and recovery-fragment replacer.

Why this exists:
  * twrpdtgen/AIK cannot parse vendor_boot.img ("AIK extraction failed").
  * The official unpack_bootimg works, but this script also prints every value that
    BoardConfig.mk needs and can swap ONLY the type-2 "recovery" fragment of a stock
    vendor_boot.img (keeping platform ramdisk, DTB, cmdline, bootconfig, AVB layout).

Header structs (packed, little endian, from system/tools/mkbootimg/include/bootimg/bootimg.h):
  vendor_boot_img_hdr_v3 (2112 bytes):
    magic[8], header_version u32, page_size u32, kernel_addr u32, ramdisk_addr u32,
    vendor_ramdisk_size u32, cmdline[2048], tags_addr u32, name[16], header_size u32,
    dtb_size u32, dtb_addr u64
  vendor_boot_img_hdr_v4 (2128 bytes): v3 + vendor_ramdisk_table_size u32,
    vendor_ramdisk_table_entry_num u32, vendor_ramdisk_table_entry_size u32,
    bootconfig_size u32
  vendor_ramdisk_table_entry_v4 (normally 108 bytes):
    ramdisk_size u32, ramdisk_offset u32, ramdisk_type u32, ramdisk_name[32],
    board_id[16] u32

Layout (v4):
  [header pages][vendor_ramdisk section][dtb][vendor_ramdisk_table][bootconfig]
  Each section starts on a page_size boundary.

Usage:
  python3 vboot_v4.py info vendor_boot.img [--json]
  python3 vboot_v4.py unpack vendor_boot.img -o vb_out
  python3 vboot_v4.py mkargs vendor_boot.img
  python3 vboot_v4.py replace vendor_boot.img --recovery new_recovery.cpio.gz -o vendor_boot_new.img
  python3 vboot_v4.py replace vendor_boot.img --recovery new_recovery.cpio.gz -o vendor_boot_new.img --add
"""

import argparse
import json
import os
import struct
import sys

MAGIC = b"VNDRBOOT"
V3_SIZE = 2112
V4_SIZE = 2128
TYPE_NAMES = {0: "NONE", 1: "PLATFORM", 2: "RECOVERY", 3: "DLKM"}


def u32(buf, off):
    return struct.unpack_from("<I", buf, off)[0]


def u64(buf, off):
    return struct.unpack_from("<Q", buf, off)[0]


def align_up(value, page):
    return ((value + page - 1) // page) * page


def cstr(raw):
    return raw.split(b"\x00", 1)[0].decode("utf-8", errors="replace")


def detect_ext(blob):
    if blob[:2] == b"\x1f\x8b":
        return ".cpio.gz"
    if blob[:4] in (b"\x04\x22\x4d\x18", b"\x02\x21\x4c\x18"):
        return ".cpio.lz4"
    if blob[:4] == b"\x28\xb5\x2f\xfd":
        return ".cpio.zst"
    if blob[:6] == b"\xfd7zXZ\x00":
        return ".cpio.xz"
    return ".cpio"


class VendorBoot:
    def __init__(self, path):
        with open(path, "rb") as fh:
            self.blob = fh.read()
        self.path = path
        self._parse()

    def _parse(self):
        b = self.blob
        if len(b) < V3_SIZE:
            raise ValueError("file too small to be a vendor_boot image (%d bytes)" % len(b))
        if b[:8] != MAGIC:
            raise ValueError(
                "bad magic %r (expected b'VNDRBOOT'). Is this really vendor_boot.img? "
                "boot.img/init_boot.img use the 'ANDROID!' magic." % b[:8]
            )
        self.magic = b[:8]
        self.header_version = u32(b, 0x08)
        self.page_size = u32(b, 0x0C)
        self.kernel_addr = u32(b, 0x10)
        self.ramdisk_addr = u32(b, 0x14)
        self.vendor_ramdisk_size = u32(b, 0x18)
        self.cmdline = cstr(b[0x1C:0x1C + 2048])
        self.tags_addr = u32(b, 0x81C)
        self.name = cstr(b[0x820:0x830])
        self.header_size_field = u32(b, 0x830)
        self.dtb_size = u32(b, 0x834)
        self.dtb_addr = u64(b, 0x838)

        if self.header_version < 3:
            raise ValueError("unsupported vendor_boot header_version %d" % self.header_version)

        self.ramdisk_table = []
        self.table_size = 0
        self.bootconfig_size = 0
        self.bootconfig = b""
        self.entry_num = 0
        self.entry_size = 0
        if self.header_version >= 4:
            if len(b) < V4_SIZE:
                raise ValueError("truncated v4 header")
            self.table_size = u32(b, 0x840)
            self.entry_num = u32(b, 0x844)
            self.entry_size = u32(b, 0x848)
            self.bootconfig_size = u32(b, 0x84C)

        page = self.page_size or 4096
        if page & (page - 1):
            raise ValueError("page_size %d is not a power of two" % page)
        self.header_size = max(self.header_size_field, V4_SIZE if self.header_version >= 4 else V3_SIZE)
        self.off_ramdisk = align_up(self.header_size, page)
        self.off_dtb = align_up(self.off_ramdisk + self.vendor_ramdisk_size, page)
        self.off_table = align_up(self.off_dtb + self.dtb_size, page)
        self.off_bootconfig = align_up(self.off_table + self.table_size, page)
        self.logical_size = self.off_bootconfig + self.bootconfig_size

        if self.off_dtb + self.dtb_size > len(b):
            raise ValueError("image truncated before DTB end")

        self.ramdisk_section = b[self.off_ramdisk:self.off_ramdisk + self.vendor_ramdisk_size]
        self.dtb = b[self.off_dtb:self.off_dtb + self.dtb_size]

        if self.header_version >= 4 and self.bootconfig_size:
            end = self.off_bootconfig + self.bootconfig_size
            if end > len(b):
                raise ValueError("image truncated before bootconfig end")
            self.bootconfig = b[self.off_bootconfig:end]
            if not self.off_bootconfig:
                pass

        if self.header_version >= 4:
            table_start = self.off_table
            if table_start + self.table_size > len(b):
                raise ValueError("image truncated before ramdisk table end")
            if self.entry_size < 44 or self.entry_size * self.entry_num > self.table_size + self.entry_size:
                raise ValueError("bogus ramdisk table geometry")
            for i in range(self.entry_num):
                eo = table_start + i * self.entry_size
                size, offset, rtype = struct.unpack_from("<III", b, eo)
                name = cstr(b[eo + 12:eo + 44])
                ids = list(struct.unpack_from("<16I", b, eo + 44)) if self.entry_size >= 108 else []
                if offset + size > len(self.ramdisk_section):
                    raise ValueError("ramdisk fragment %d (%s) out of range" % (i, name))
                self.ramdisk_table.append(
                    {
                        "index": i,
                        "size": size,
                        "offset": offset,
                        "type": rtype,
                        "type_name": TYPE_NAMES.get(rtype, "UNKNOWN(%d)" % rtype),
                        "name": name,
                        "board_id": ids,
                        "data": self.ramdisk_section[offset:offset + size],
                    }
                )
            if not self.ramdisk_table:
                # v4 without table (unusual): treat the whole section as one platform fragment
                self.ramdisk_table.append(
                    {
                        "index": 0,
                        "size": len(self.ramdisk_section),
                        "offset": 0,
                        "type": 1,
                        "type_name": "PLATFORM",
                        "name": "platform",
                        "board_id": [0] * 16,
                        "data": self.ramdisk_section,
                    }
                )

    # ------------------------------------------------------------------ output helpers
    def as_dict(self):
        return {
            "file": os.path.abspath(self.path),
            "file_size": len(self.blob),
            "logical_size": self.logical_size,
            "magic": self.magic.decode("ascii", "replace"),
            "header_version": self.header_version,
            "page_size": self.page_size,
            "kernel_addr": "0x%08x" % self.kernel_addr,
            "ramdisk_addr": "0x%08x" % self.ramdisk_addr,
            "tags_addr": "0x%08x" % self.tags_addr,
            "dtb_addr": "0x%016x" % self.dtb_addr,
            "dtb_size": self.dtb_size,
            "vendor_ramdisk_size": self.vendor_ramdisk_size,
            "bootconfig_size": self.bootconfig_size,
            "name": self.name,
            "cmdline": self.cmdline,
            "offsets": {
                "header": 0,
                "vendor_ramdisk": self.off_ramdisk,
                "dtb": self.off_dtb,
                "ramdisk_table": self.off_table,
                "bootconfig": self.off_bootconfig,
            },
            "ramdisk_table": [
                {
                    "index": e["index"],
                    "name": e["name"],
                    "type": e["type"],
                    "type_name": e["type_name"],
                    "size": e["size"],
                    "offset": e["offset"],
                    "compression_hint": detect_ext(e["data"]),
                }
                for e in self.ramdisk_table
            ],
        }

    def print_info(self):
        d = self.as_dict()
        print("== vendor_boot ==")
        print("file              : %s (%d bytes)" % (d["file"], d["file_size"]))
        print("magic / version   : %s / v%d" % (d["magic"], d["header_version"]))
        print("page_size         : %d (0x%x)" % (d["page_size"], d["page_size"]))
        print("kernel_addr       : %s" % d["kernel_addr"])
        print("ramdisk_addr      : %s" % d["ramdisk_addr"])
        print("tags_addr         : %s" % d["tags_addr"])
        print("dtb_addr          : %s" % d["dtb_addr"])
        print("dtb_size          : %d" % d["dtb_size"])
        print("vendor_ramdisk_sz : %d" % d["vendor_ramdisk_size"])
        print("bootconfig_size   : %d" % d["bootconfig_size"])
        print("name              : %r" % d["name"])
        print("cmdline           : %s" % (d["cmdline"] or "<empty>"))
        print("section offsets   : ramdisk=0x%x dtb=0x%x table=0x%x bootconfig=0x%x"
              % (d["offsets"]["vendor_ramdisk"], d["offsets"]["dtb"],
                 d["offsets"]["ramdisk_table"], d["offsets"]["bootconfig"]))
        print("ramdisk table     : entry_num=%d entry_size=%d table_size=%d"
              % (self.entry_num, self.entry_size, self.table_size))
        for e in d["ramdisk_table"]:
            print("  [%d] type=%d(%s) name=%-16s offset=0x%-8x size=%-9d hint=%s"
                  % (e["index"], e["type"], e["type_name"], e["name"], e["offset"],
                     e["size"], e["compression_hint"]))
            if self.ramdisk_table[e["index"]]["board_id"] and any(
                    self.ramdisk_table[e["index"]]["board_id"]):
                ids = self.ramdisk_table[e["index"]]["board_id"]
                print("      board_id[0..3]=0x%x,0x%x,0x%x,0x%x" % (ids[0], ids[1], ids[2], ids[3]))
        if self.bootconfig:
            print("-- bootconfig --")
            try:
                print(self.bootconfig.decode("utf-8", "replace").rstrip("\n"))
            except Exception:
                pass

    def print_mkargs(self, partition_size=None):
        print("# ---- generated from %s ----" % os.path.basename(self.path))
        print("BOARD_BOOT_HEADER_VERSION := %d" % max(self.header_version, 4))
        print("BOARD_KERNEL_PAGESIZE := %d" % self.page_size)
        print("BOARD_KERNEL_BASE := 0x00000000")
        print("BOARD_MKBOOTIMG_ARGS += --header_version %d \\" % max(self.header_version, 4))
        print("    --kernel_offset 0x%08x \\" % self.kernel_addr)
        print("    --ramdisk_offset 0x%08x \\" % self.ramdisk_addr)
        print("    --tags_offset 0x%08x \\" % self.tags_addr)
        print("    --dtb_offset 0x%08x \\" % self.dtb_addr)
        print('    --board "%s"' % self.name)
        print("BOARD_KERNEL_CMDLINE := %s" % self.cmdline)
        if self.bootconfig:
            params = [l for l in self.bootconfig.decode("utf-8", "replace").splitlines() if l and not l.startswith("#")]
            print("# stock bootconfig (only copy to BOARD_BOOTCONFIG if you know you need it):")
            print("#   " + " ".join(params))
        print("BOARD_VENDOR_BOOTIMAGE_PARTITION_SIZE := %s   # TODO: fastboot getvar partition-size:vendor_boot_a"
              % (partition_size if partition_size else "<BYTES>"))

    # ------------------------------------------------------------------ unpack
    def unpack(self, outdir):
        os.makedirs(outdir, exist_ok=True)
        with open(os.path.join(outdir, "cmdline.txt"), "w", encoding="utf-8") as fh:
            fh.write(self.cmdline + "\n")
        with open(os.path.join(outdir, "dtb"), "wb") as fh:
            fh.write(self.dtb)
        if self.bootconfig:
            with open(os.path.join(outdir, "bootconfig"), "wb") as fh:
                fh.write(self.bootconfig)
        if self.header_version >= 4:
            lines = []
            for e in self.ramdisk_table:
                ext = detect_ext(e["data"])
                fname = "%02d_%s_%s%s" % (e["index"], e["type_name"].lower(),
                                          e["name"] or "unnamed", ext)
                with open(os.path.join(outdir, fname), "wb") as fh:
                    fh.write(e["data"])
                lines.append("%d\t%s\t%d\t0x%x\t%d\t%s" % (
                    e["index"], e["name"], e["type"], e["offset"], e["size"], fname))
            with open(os.path.join(outdir, "vendor_ramdisk_table.txt"), "w", encoding="utf-8") as fh:
                fh.write("index\tname\ttype\toffset\tsize\tfile\n")
                fh.write("\n".join(lines) + "\n")
        else:
            ext = detect_ext(self.ramdisk_section)
            with open(os.path.join(outdir, "00_platform_vendor-ramdisk" + ext), "wb") as fh:
                fh.write(self.ramdisk_section)
        with open(os.path.join(outdir, "info.json"), "w", encoding="utf-8") as fh:
            json.dump(self.as_dict(), fh, indent=2, ensure_ascii=False)
        print("unpacked to %s" % os.path.abspath(outdir))
        for name in sorted(os.listdir(outdir)):
            print("  " + name)

    # ------------------------------------------------------------------ replace recovery fragment
    def build_with_recovery(self, new_recovery, add_if_missing=False, platform_data=None):
        entries = []
        for e in self.ramdisk_table:
            entries.append({
                "size": e["size"], "type": e["type"], "name": e["name"],
                "board_id": list(e["board_id"]) + [0] * (16 - len(e["board_id"])),
                "data": e["data"],
            })
        target = None
        for e in entries:
            if e["type"] == 2 or e["name"] == "recovery":
                target = e
                break
        if target is None:
            if not add_if_missing:
                raise SystemExit(
                    "stock vendor_boot has no type-2 'recovery' fragment.\n"
                    "Inspect the table above: recovery may live in init_boot/boot on this firmware.\n"
                    "Re-run with --add to append a 'recovery' fragment anyway (only if the bootloader loads type-2)."
                )
            target = {"size": 0, "type": 2, "name": "recovery", "board_id": [0] * 16, "data": b""}
            entries.append(target)
        target["data"] = new_recovery
        target["size"] = len(new_recovery)

        if platform_data is not None:
            plat = None
            for e in entries:
                if e["type"] == 1:
                    plat = e
                    break
            if plat is None:
                raise SystemExit("stock vendor_boot has no type-1 PLATFORM fragment")
            plat["data"] = platform_data
            plat["size"] = len(platform_data)

        page = self.page_size
        ramdisk = bytearray()
        for e in entries:
            e["offset"] = len(ramdisk)
            ramdisk += e["data"]
        vendor_ramdisk_size = len(ramdisk)

        # rebuild table
        entry_size = self.entry_size if self.entry_size >= 108 else 108
        table = bytearray()
        for e in entries:
            name_raw = e["name"].encode("utf-8")[:31]
            name_raw = name_raw + b"\x00" * (32 - len(name_raw))
            ids = (e["board_id"] + [0] * 16)[:16]
            rec = struct.pack("<III", e["size"], e["offset"], e["type"]) + name_raw + struct.pack("<16I", *ids)
            rec = rec[:entry_size].ljust(entry_size, b"\x00")
            table += rec
        table_size = len(table)
        entry_num = len(entries)

        header = bytearray(V4_SIZE)
        header[0:8] = MAGIC
        struct.pack_into("<IIIII", header, 0x08, self.header_version, page,
                         self.kernel_addr, self.ramdisk_addr, vendor_ramdisk_size)
        cmd = self.cmdline.encode("utf-8")[:2047]
        header[0x1C:0x1C + len(cmd)] = cmd
        struct.pack_into("<I", header, 0x81C, self.tags_addr)
        nm = self.name.encode("utf-8")[:15]
        header[0x820:0x820 + len(nm)] = nm
        struct.pack_into("<I", header, 0x830, V4_SIZE)
        struct.pack_into("<I", header, 0x834, self.dtb_size)
        struct.pack_into("<Q", header, 0x838, self.dtb_addr)
        struct.pack_into("<IIII", header, 0x840, table_size, entry_num, entry_size,
                         len(self.bootconfig))

        out = bytearray()
        out += bytes(header).ljust(align_up(V4_SIZE, page), b"\x00")
        out += bytes(ramdisk).ljust(align_up(len(ramdisk), page), b"\x00")
        out += self.dtb.ljust(align_up(len(self.dtb), page), b"\x00")
        out += bytes(table).ljust(align_up(len(table), page), b"\x00")
        if self.bootconfig:
            out += self.bootconfig.ljust(align_up(len(self.bootconfig), page), b"\x00")
        return bytes(out)


def cmd_replace(args):
    vb = VendorBoot(args.image)
    with open(args.recovery, "rb") as fh:
        new_recovery = fh.read()
    if len(new_recovery) < 6:
        raise SystemExit("recovery fragment is suspiciously small: %d bytes" % len(new_recovery))
    out = vb.build_with_recovery(new_recovery, add_if_missing=args.add)
    if args.pad_to:
        if len(out) > args.pad_to:
            raise SystemExit("rebuilt image (%d) exceeds --pad-to %d" % (len(out), args.pad_to))
        out = out + b"\x00" * (args.pad_to - len(out))
    with open(args.output, "wb") as fh:
        fh.write(out)
    print("wrote %s (%d bytes, logical %d)" % (args.output, len(out), vb.logical_size))
    print("next: verify with `python3 %s info %s`" % (os.path.basename(__file__), args.output))
    if not args.pad_to:
        print("note: no AVB footer was added. For unlocked bootloaders this is normally fine;")
        print("      if you want a structurally complete image see the guide's avbtool command.")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)

    p_info = sub.add_parser("info", help="print header, ramdisk table and bootconfig")
    p_info.add_argument("image")
    p_info.add_argument("--json", action="store_true")

    p_unpack = sub.add_parser("unpack", help="extract fragments, dtb, bootconfig, cmdline")
    p_unpack.add_argument("image")
    p_unpack.add_argument("-o", "--out", default="vb_out")

    p_args = sub.add_parser("mkargs", help="print BoardConfig.mk values derived from the header")
    p_args.add_argument("image")
    p_args.add_argument("--partition-size", type=int, default=None)

    p_rep = sub.add_parser("replace", help="replace the recovery fragment and rebuild vendor_boot")
    p_rep.add_argument("image")
    p_rep.add_argument("--recovery", required=True, help="new recovery ramdisk (cpio/cpio.gz/cpio.lz4)")
    p_rep.add_argument("-o", "--output", required=True)
    p_rep.add_argument("--add", action="store_true", help="append a recovery fragment if stock has none")
    p_rep.add_argument("--pad-to", type=int, default=None, help="zero-pad output to N bytes (partition size)")

    args = ap.parse_args()
    try:
        if args.cmd == "info":
            vb = VendorBoot(args.image)
            if args.json:
                print(json.dumps(vb.as_dict(), indent=2, ensure_ascii=False))
            else:
                vb.print_info()
        elif args.cmd == "unpack":
            VendorBoot(args.image).unpack(args.out)
        elif args.cmd == "mkargs":
            VendorBoot(args.image).print_mkargs(args.partition_size)
        elif args.cmd == "replace":
            cmd_replace(args)
    except (ValueError, OSError) as exc:
        print("error: %s" % exc, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
