#!/system/bin/sh
# Override the dynamic KeyMint VersionInfo props and then start the Trustonic
# KeyMint / Gatekeeper HALs + keystore2.
#
# Trigger path: TWRP sets twrp.storage.ready=1 -> init starts mount-vendor
# (mount_vendor.sh) -> which does `setprop ctl.start trustonic-start` (this
# script).  TWRP's patch (patch_twrp.py) waits for sys.op60f9l1.tee_ready=1
# before DecryptData(), so the work done here completes synchronously with
# respect to decryption (no race).
#
# Why the dynamic props matter: HAL_Configure reads
#   ro.build.version.release / ro.build.version.security_patch /
#   ro.vendor.build.security_patch
# once when the KeyMint HAL process starts; the /metadata keyblob's KeyMint
# VersionInfo is bound to them and they change with every OTA
# (16.0.8.302 -> 2026-06-01, 16.0.9 -> 2026-07-01, 16.1 -> 2026-08-01,
# ColorOS 17 -> 2026-09-01).  A mismatch makes keystore2 begin() return
# KEY_REQUIRES_UPGRADE (upgradeKey cannot downgrade the blob) -> metadata
# decryption fails.  So read the installed system/vendor values here first,
# override the recovery props with resetprop, and only then start the HALs.

# 1) wait for the TEE daemon unless early_tee.sh already confirmed it
stable=0
i=0
if [ "$(getprop sys.op60f9l1.mobicore_ok)" != "1" ]; then
    while [ "$i" -lt 60 ]; do
        if pidof mcDriverDaemon > /dev/null 2>&1; then
            stable=$((stable + 1))
            # Three consecutive checks one second apart mean the daemon survived
            # its usual startup window and the TEE session is up.
            if [ "$stable" -ge 3 ]; then
                break
            fi
        else
            stable=0
        fi
        sleep 1
        i=$((i + 1))
    done
fi
echo "trustonic_start: waited ${i}s, stable=${stable}"

# ------------------------------------------- dynamic KeyMint version info
# /vendor is mounted at /mnt/vendor by mount_vendor.sh (with a fallback below);
# system is the already-mapped logical partition (mapper/<name>_<slot> or the
# by-name symlink TWRP creates for it).
slot="$(getprop ro.boot.slot_suffix)"
sys_release=""
sys_patch=""
sysmnt="/tmp/dynpatch_system"
mkdir -p "$sysmnt" 2>/dev/null
for sysdev in "/dev/block/mapper/system${slot}" "/dev/block/by-name/system"; do
    if mount -t erofs -o ro "$sysdev" "$sysmnt" 2>/dev/null || \
       mount -t ext4 -o ro "$sysdev" "$sysmnt" 2>/dev/null; then
        sys_release="$(grep -m1 '^ro.build.version.release=' "$sysmnt/system/build.prop" 2>/dev/null | cut -d= -f2)"
        sys_patch="$(grep -m1 '^ro.build.version.security_patch=' "$sysmnt/system/build.prop" 2>/dev/null | cut -d= -f2)"
        umount "$sysmnt" 2>/dev/null
        break
    fi
done
rmdir "$sysmnt" 2>/dev/null

ven_patch=""
if [ -f /mnt/vendor/build.prop ]; then
    ven_patch="$(grep -m1 '^ro.vendor.build.security_patch=' /mnt/vendor/build.prop 2>/dev/null | cut -d= -f2)"
fi
if [ -z "$ven_patch" ]; then
    venmnt="/tmp/dynpatch_vendor"
    mkdir -p "$venmnt" 2>/dev/null
    for vendev in "/dev/block/mapper/vendor${slot}" "/dev/block/by-name/vendor"; do
        if [ -e "$vendev" ]; then
            if mount -t erofs -o ro "$vendev" "$venmnt" 2>/dev/null || \
               mount -t ext4 -o ro "$vendev" "$venmnt" 2>/dev/null; then
                ven_patch="$(grep -m1 '^ro.vendor.build.security_patch=' "$venmnt/build.prop" 2>/dev/null | cut -d= -f2)"
                umount "$venmnt" 2>/dev/null
                break
            fi
        fi
    done
    rmdir "$venmnt" 2>/dev/null
fi

if [ -n "$sys_release" ]; then
    resetprop ro.build.version.release "$sys_release" 2>/dev/null
    resetprop ro.build.version.release_or_codename "$sys_release" 2>/dev/null
fi
if [ -n "$sys_patch" ]; then
    resetprop ro.build.version.security_patch "$sys_patch" 2>/dev/null
fi
if [ -n "$ven_patch" ]; then
    resetprop ro.vendor.build.security_patch "$ven_patch" 2>/dev/null
fi
echo "trustonic_start: dynamic version info: release=${sys_release:-<keep>} system_patch=${sys_patch:-<keep>} vendor_patch=${ven_patch:-<keep>}"

# 2) start the HALs (and keystore2) now that the props are current, and wait
#    until they are running.  keystore2's own rc trigger would queue behind
#    this script's service action, so start it explicitly.
setprop ctl.start vendor.keymint-trustonic
setprop ctl.start vendor.gatekeeper-default
j=0
while [ "$j" -lt 30 ]; do
    [ "$(getprop init.svc.vendor.keymint-trustonic)" = "running" ] && break
    sleep 1
    j=$((j + 1))
done
setprop ctl.start keystore2
k=0
while [ "$k" -lt 30 ]; do
    [ "$(getprop init.svc.keystore2)" = "running" ] && break
    sleep 1
    k=$((k + 1))
done
sleep 2
echo "trustonic_start: keymint=$(getprop init.svc.vendor.keymint-trustonic) gatekeeper=$(getprop init.svc.vendor.gatekeeper-default) keystore2=$(getprop init.svc.keystore2)"
# Release TWRP's patch, which is waiting for this before DecryptData().
setprop sys.op60f9l1.tee_ready 1
