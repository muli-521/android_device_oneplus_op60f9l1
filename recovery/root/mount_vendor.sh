#!/system/bin/sh
# Mount the stock vendor/odm partitions of the running firmware.
#
# Why: the recovery ramdisk carries its own copy of the Trustonic stack, but a few
# things are only available in the real vendor/odm partitions:
#   * /odm/bin/hw/vendor.oplus.hardware.vibrator-service  (AIDL vibrator HAL)
#   * vendor libs the HAL needs at runtime
# They are mounted under /mnt/... so that the ramdisk's own /vendor (which holds
# our bundled KeyMint/Gatekeeper/mcRegistry blobs) is not shadowed.
#
# The super logical partitions must be addressed by NAME.  /dev/block/mapper
# creates vendor_a / odm_a / vendor_dlkm_a / odm_dlkm_a but dm-N numbers are
# allocator-assigned: on this device dm-3 was my_company and dm-2 my_carrier,
# so the old "mount dm-3 as vendor" mounted the wrong filesystems.  /mnt/vendor
# was not the real vendor partition and /mnt/odm had no
# bin/hw/vendor.oplus.hardware.vibrator-service (vibrator HAL couldn't start).
#
# persist: /mnt/vendor is an erofs read-only mount, so a persist mountpoint
# cannot be created below it; the persist partition is mounted at /mnt/persist
# (mcDriverDaemon --P1 /mnt/persist/mcRegistry).  Some stock components still
# look for /mnt/vendor/persist (e.g. the Trustonic KeyMint HAL reads
# /mnt/vendor/persist/keybox/...), so afterwards /mnt/vendor gets a tmpfs-
# backed overlayfs upper layer where the persist dir exists, bind-mounted to
# /mnt/persist.

i=0
while [ ! -e /dev/block/by-name/vendor ] && [ "$i" -lt 120 ]; do
    sleep 1
    i=$((i + 1))
done

mkdir -p /mnt/vendor /mnt/odm /mnt/vendor_dlkm /mnt/odm_dlkm 2>/dev/null

mount -t erofs /dev/block/by-name/vendor /mnt/vendor 2>/dev/null
mount -t erofs /dev/block/by-name/odm /mnt/odm 2>/dev/null
mount -t erofs /dev/block/by-name/vendor_dlkm /mnt/vendor_dlkm 2>/dev/null
mount -t erofs /dev/block/by-name/odm_dlkm /mnt/odm_dlkm 2>/dev/null

# Trustonic registry + keybox live on the persist partition.
mkdir -p /mnt/persist 2>/dev/null
grep -q ' /mnt/persist ' /proc/mounts || mount -t ext4 /dev/block/by-name/persist /mnt/persist 2>/dev/null
mkdir -p /mnt/persist/mcRegistry /mnt/persist/keybox 2>/dev/null
chown system:system /mnt/persist 2>/dev/null
chown system:system /mnt/persist/mcRegistry 2>/dev/null
chown system:system /mnt/persist/keybox 2>/dev/null
chmod 0771 /mnt/persist 2>/dev/null
chmod 0771 /mnt/persist/mcRegistry 2>/dev/null
chmod 0771 /mnt/persist/keybox 2>/dev/null

# Make /mnt/vendor/persist available for stock components that hardcode it.
if [ -d /mnt/vendor ] && [ ! -d /mnt/vendor/persist ]; then
    mkdir -p /tmp/vendor-ovl/upper /tmp/vendor-ovl/work 2>/dev/null
    if mount -t overlay overlay \
        -o lowerdir=/mnt/vendor,upperdir=/tmp/vendor-ovl/upper,workdir=/tmp/vendor-ovl/work \
        /mnt/vendor 2>/dev/null; then
        mkdir -p /mnt/vendor/persist 2>/dev/null
    fi
fi
if [ -d /mnt/vendor/persist ]; then
    mount --bind /mnt/persist /mnt/vendor/persist 2>/dev/null
fi

echo "mount_vendor: vendor=$( [ -d /mnt/vendor/bin ] && echo ok || echo fail ) odm=$( [ -d /mnt/odm/bin ] && echo ok || echo fail ) persist=$( [ -d /mnt/persist/mcRegistry ] && echo ok || echo fail )"

# Start the Trustonic TEE daemon now that its registry is reachable (no-op if
# early_tee.sh already started it before recovery).
setprop ctl.start mobicore
setprop ctl.start trustonic-start

# Haptics are driven directly by TWRP's vibrate() (patch_haptics.py pulses
# /sys/class/leds/vibrator/brightness per button/keyboard/action channel).
# Neither the legacy touch-only vibrator_touchd daemon nor the stock Oplus
# AIDL vibrator HAL is started anymore:
#   * vibrator_touchd pulsed tw_button_vibrate on every finger-down, masking
#     the keyboard / action channels;
#   * vendor.oplus.vibrator is started from /mnt/odm and keeps files on the
#     odm_a filesystem mapped/open, so the odm_a device-mapper mapping stays
#     busy.  Format Data -> CheckPendingMerges -> UnmapSuperDevices then fails
#     at dm.DeleteDeviceIfExists("odm_a") (EBUSY) and the wipe aborts with
#     "E:Unable to unmap dynamic partitions".  The stock HAL can't drive this
#     regulator-vibrator hardware in recovery anyway.
