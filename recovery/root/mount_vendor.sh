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
# The super logical partitions (dm-N) are created by TWRP's lpmapper, so we wait
# for /dev/block/dm-3 to appear before mounting.

i=0
while [ ! -e /dev/block/dm-3 ] && [ "$i" -lt 120 ]; do
    sleep 1
    i=$((i + 1))
done

mkdir -p /mnt/vendor /mnt/odm /mnt/vendor_dlkm /mnt/odm_dlkm 2>/dev/null

mount -t erofs /dev/block/dm-3 /mnt/vendor 2>/dev/null
mount -t erofs /dev/block/dm-2 /mnt/odm 2>/dev/null
mount -t erofs /dev/block/dm-7 /mnt/vendor_dlkm 2>/dev/null
mount -t erofs /dev/block/dm-8 /mnt/odm_dlkm 2>/dev/null

echo "mount_vendor: vendor=$( [ -d /mnt/vendor/bin ] && echo ok || echo fail ) odm=$( [ -d /mnt/odm/bin ] && echo ok || echo fail )"

# The vibrator HAL needs the odm side; start it once odm is there.
setprop ctl.start vendor.oplus.vibrator
