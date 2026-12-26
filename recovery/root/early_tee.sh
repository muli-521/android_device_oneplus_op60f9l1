#!/system/bin/sh
# Early Trustonic TEE bring-up.
#
# Why this exists (timing):
#   TWRP's TWPartitionManager::Init() sets twrp.storage.ready=1 and calls
#   DecryptData() a few lines later (partitionmanager.cpp).  DecryptData() does
#   the FBE metadata decryption (dm-default-key) via
#   android::vold::fscrypt_mount_metadata_encrypted(), which needs keystore2 ->
#   AIDL KeyMint HAL (vendor.keymint-trustonic) -> Trustonic TEE (mcDriverDaemon)
#   to be ready *right there*.  The old async path (mount-vendor triggered on
#   twrp.storage.ready=1, then trustonic_start.sh polling) always lost that race,
#   so the boot-time decrypt failed ("Unable to decrypt metadata encryption")
#   and the UI later reports "凭据不正确" whatever password you enter.
#
#   So this script is exec'd (synchronous, blocking init) from `on post-fs-data`,
#   i.e. before `on boot` -> class_start default starts the recovery binary, and
#   brings up persist + the TEE daemon.
#
#   It deliberately does NOT start the KeyMint/Gatekeeper HALs or keystore2:
#   HAL_Configure reads the KeyMint VersionInfo props
#     ro.build.version.release / ro.build.version.security_patch /
#     ro.vendor.build.security_patch
#   once when the HAL process starts, and those change with every OTA
#   (16.0.8.302 = 2026-06-01, 16.0.9 = 2026-07-01, 16.1 = 2026-08-01,
#   ColorOS 17 = 2026-09-01).  Starting the HAL here pinned the stale
#   build-time values, so dynamic patch-date overrides came too late and
#   decryption failed on every OTA that bumped the date.
#   The props are read dynamically from the installed system/vendor by
#   trustonic_start.sh, which then starts the HALs + keystore2 and sets
#   sys.op60f9l1.tee_ready=1.  TWRP's patch (patch_twrp.py) waits for that flag
#   before DecryptData().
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
# Let trustonic_start.sh skip its own 3s stability loop.
[ "$stable" -ge 3 ] && setprop sys.op60f9l1.mobicore_ok 1

echo "early_tee: done (TEE daemon up; KeyMint/keystore2 start from trustonic_start.sh after dynamic props)"
