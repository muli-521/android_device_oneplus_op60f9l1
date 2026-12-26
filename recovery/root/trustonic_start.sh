#!/system/bin/sh
# Start the Trustonic key HALs once the TEE daemon is actually usable.
#
# Why a script instead of a property trigger:
#   * mcDriverDaemon signals readiness by writing "ro.vendor.trustonic.ready",
#     but "ro." properties are read-only in recovery, so the write fails with
#     PROP_ERROR_READ_ONLY_PROPERTY and the trigger never fires.
#   * Triggering on "init.svc.mobicore=running" is too early: the service is
#     reported running as soon as it is forked, before DrAndroid is loaded, and
#     the KeyMint HAL then aborts because mcOpenSession is not available yet.
#
# So poll for the TEE to be genuinely reachable:
#   1. mcDriverDaemon must be alive and not stuck in the 5-second crash loop
#      that a missing registry produces, and
#   2. it must have been alive for a few consecutive seconds, which is the
#      case only after the MobiCore session came up.
#
# Once both hold, start the KeyMint / Gatekeeper HALs; they register with
# hwservicemanager and let keystore2 (started from keystore2.rc) decrypt the
# FBE metadata key.

stable=0
i=0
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

echo "trustonic_start: waited ${i}s, stable=${stable}"

# ------------------------------------------- dynamic KeyMint version info
# The /metadata keyblob's KeyMint VersionInfo is bound to
#   os_version        = ro.build.version.release
#   os_patchlevel     = ro.build.version.security_patch
#   vendor_patchlevel = ro.vendor.build.security_patch
# and all three change across OTAs / Android upgrades (release 16 -> 17,
# security patch 16.0.8.302 -> 2026-06-01, 16.0.9 -> 2026-07-01; the vendor
# patch date follows the same schedule).  A mismatch makes keystore2 begin()
# return KEY_REQUIRES_UPGRADE and upgradeKey() cannot downgrade the blob ->
# metadata decryption fails.  Instead of baking these values into the build
# props (they go stale on the next OTA), read the installed system/vendor
# values here, right before the KeyMint HAL (HAL_Configure builds the
# VersionInfo from these props) is started, and override the recovery props
# with resetprop.  release_or_codename is kept in sync with release.
#
# /vendor is already mounted at /mnt/vendor by mount_vendor.sh; system is the
# already-mapped logical partition (mapper/<name>_<slot> or the by-name
# symlink TWRP creates for it).
slot="$(getprop ro.boot.slot_suffix)"
sys_release=""
sys_patch=""
sysmnt="/tmp/dynpatch_system"
mkdir -p "$sysmnt" 2>/dev/null
for sysdev in "/dev/block/mapper/system${slot}" "/dev/block/by-name/system"; do
    if mount -t erofs -o ro "$sysdev" "$sysmnt" 2>/dev/null; then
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

setprop ctl.start vendor.keymint-trustonic
setprop ctl.start vendor.gatekeeper-default
