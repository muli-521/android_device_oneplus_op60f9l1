#!/system/bin/sh
# Early Trustonic TEE + KeyMint + Gatekeeper + keystore2 bring-up.
#
# Why this exists (timing):
#   TWRP's TWPartitionManager::Init() sets twrp.storage.ready=1 and then calls
#   DecryptData() a few lines later (partitionmanager.cpp).   DecryptData() does
#   the FBE metadata decryption (dm-default-key) via
#   android::vold::fscrypt_mount_metadata_encrypted(), which needs keystore2 ->
#   AIDL KeyMint HAL (vendor.keymint-trustonic) -> Trustonic TEE (mcDriverDaemon)
#   to be ready *right there*.  The old async path (mount-vendor triggered on
#   twrp.storage.ready=1, then trustonic_start.sh polling) always lost that race,
#   so the boot-time decrypt failed ("Unable to decrypt metadata encryption")
#   and the UI later reports "凭据不正确" whatever password you enter.
#
#   So this script is exec'd (synchronous, blocking init) from `on post-fs-data`,
#   i.e. before `on boot` -> class_start default starts the recovery binary.
#
# Note: does not need the stock vendor partition; the TEE stack is the bundled
#       one in the recovery ramdisk's /vendor.
LOG=/tmp/early_tee.log
exec >"$LOG" 2>&1

echo "early_tee: start"

# 1) persist partition -> /mnt/persist (mcRegistry/Store_1.tf lives there)
#    Wait a moment in case the by-name symlink appears late.
n=0
while [ ! -e /dev/block/by-name/persist ] && [ "$n" -lt 10 ]; do
    sleep 1
    n=$((n + 1))
done
mkdir -p /mnt/persist 2>/dev/null
if ! grep -q ' /mnt/persist ' /proc/mounts; then
    mount -t ext4 /dev/block/by-name/persist /mnt/persist 2>/dev/null
fi
mkdir -p /mnt/persist/mcRegistry /mnt/persist/keybox 2>/dev/null
chown system:system /mnt/persist 2>/dev/null
chown system:system /mnt/persist/mcRegistry 2>/dev/null
chown system:system /mnt/persist/keybox 2>/dev/null
chmod 0771 /mnt/persist 2>/dev/null
chmod 0771 /mnt/persist/mcRegistry 2>/dev/null
chmod 0771 /mnt/persist/keybox 2>/dev/null
echo "early_tee: persist mounted, mcRegistry=$( [ -f /mnt/persist/mcRegistry/Store_1.tf ] && echo ok || echo missing )"

# 2) TEE daemon (service mobicore, no priority -20 anymore)
setprop ctl.start mobicore
i=0
stable=0
while [ "$i" -lt 30 ]; do
    if pidof mcDriverDaemon >/dev/null 2>&1; then
        stable=$((stable + 1))
        [ "$stable" -ge 3 ] && break
    else
        stable=0
    fi
    sleep 1
    i=$((i + 1))
done
echo "early_tee: waited ${i}s for mobicore, stable=${stable}, svc=$(getprop init.svc.mobicore)"

# 2b) Dynamic KeyMint VersionInfo (BEFORE the KeyMint HAL starts).
#
# The /metadata keyblob is bound to:
#   os_version        = ro.build.version.release
#   os_patchlevel     = ro.build.version.security_patch
#   vendor_patchlevel = ro.vendor.build.security_patch
# and each OTA bumps them (16.0.8.302 -> 2026-06-01, 16.0.9 -> 2026-07-01,
# 16.1 -> 2026-08-01).  HAL_Configure reads these props once when the KeyMint
# HAL process starts; a stale value makes keystore2 begin() return
# KEY_REQUIRES_UPGRADE and metadata decryption fails.
#
# This runs in post-fs-data, BEFORE TWRP has mapped the super logical
# partitions, so map the active slot's system/vendor ourselves with lptools,
# read their build.prop, unmount/unmap again (leaving the mapper clean for
# TWRP), then override the recovery props with resetprop.  Overriding here
# (instead of only in trustonic_start.sh, which runs after TWRP sets
# twrp.storage.ready) is what makes the HAL pick the fresh values up: by then
# keymint-trustonic is already running with the old VersionInfo.
dyn_slot="$(getprop ro.boot.slot_suffix)"
dyn_sys_mnt=/tmp/dyn_sys
dyn_ven_mnt=/tmp/dyn_ven
dyn_release=""
dyn_sys_patch=""
dyn_ven_patch=""
mkdir -p /dev/block/mapper 2>/dev/null
for _p in "system${dyn_slot}" "vendor${dyn_slot}"; do
    lptools map "$_p" >/dev/null 2>&1
done
mkdir -p "$dyn_sys_mnt" "$dyn_ven_mnt" 2>/dev/null
if [ -e "/dev/block/mapper/system${dyn_slot}" ] && \
   mount -t erofs -o ro "/dev/block/mapper/system${dyn_slot}" "$dyn_sys_mnt" 2>/dev/null; then
    dyn_release="$(grep -m1 '^ro.build.version.release=' "$dyn_sys_mnt/system/build.prop" 2>/dev/null | cut -d= -f2)"
    dyn_sys_patch="$(grep -m1 '^ro.build.version.security_patch=' "$dyn_sys_mnt/system/build.prop" 2>/dev/null | cut -d= -f2)"
    umount "$dyn_sys_mnt" 2>/dev/null
fi
if [ -e "/dev/block/mapper/vendor${dyn_slot}" ] && \
   mount -t erofs -o ro "/dev/block/mapper/vendor${dyn_slot}" "$dyn_ven_mnt" 2>/dev/null; then
    dyn_ven_patch="$(grep -m1 '^ro.vendor.build.security_patch=' "$dyn_ven_mnt/build.prop" 2>/dev/null | cut -d= -f2)"
    umount "$dyn_ven_mnt" 2>/dev/null
fi
rmdir "$dyn_sys_mnt" "$dyn_ven_mnt" 2>/dev/null
lptools unmap "system${dyn_slot}" >/dev/null 2>&1
lptools unmap "vendor${dyn_slot}" >/dev/null 2>&1
if [ -n "$dyn_release" ]; then
    resetprop ro.build.version.release "$dyn_release" 2>/dev/null
    resetprop ro.build.version.release_or_codename "$dyn_release" 2>/dev/null
fi
if [ -n "$dyn_sys_patch" ]; then
    resetprop ro.build.version.security_patch "$dyn_sys_patch" 2>/dev/null
fi
if [ -n "$dyn_ven_patch" ]; then
    resetprop ro.vendor.build.security_patch "$dyn_ven_patch" 2>/dev/null
fi
echo "early_tee: dynamic version info: release=${dyn_release:-<keep>} system_patch=${dyn_sys_patch:-<keep>} vendor_patch=${dyn_ven_patch:-<keep>}"

# 3) KeyMint / Gatekeeper HALs
setprop ctl.start vendor.keymint-trustonic
setprop ctl.start vendor.gatekeeper-default
j=0
while [ "$j" -lt 30 ]; do
    [ "$(getprop init.svc.vendor.keymint-trustonic)" = "running" ] && break
    sleep 1
    j=$((j + 1))
done
echo "early_tee: keymint=$(getprop init.svc.vendor.keymint-trustonic) gatekeeper=$(getprop init.svc.vendor.gatekeeper-default) after ${j}s"

# 4) keystore2.  Its rc trigger (on init.svc.vendor.keymint-trustonic=running)
#    would not run until this exec finishes (action queue is blocked while an
#    exec service is running), so start it explicitly.
setprop ctl.start keystore2
sleep 2
echo "early_tee: keystore2=$(getprop init.svc.keystore2)"

echo "early_tee: done"
