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
#
# PERSIST MUST NOT LIVE UNDER /mnt/vendor:
#   /mnt/vendor is an erofs (read-only) mount, so a mountpoint below it cannot
#   be created and the persist partition cannot be mounted there at all.
#   mcDriverDaemon was therefore started with --P1 /mnt/vendor/persist/mcRegistry,
#   a path that never existed, so it aborted with status 6 and init restarted it
#   every five seconds.  The TEE never came up, the KeyMint/Gatekeeper HALs
#   never started, and FBE metadata decryption was impossible.
#   Persist is mounted at /mnt/persist instead and the daemon is pointed there.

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

# Trustonic registry + keybox live on the persist partition.  Mount it outside
# of /mnt/vendor so the read-only erofs mount does not shadow it.
mkdir -p /mnt/persist 2>/dev/null
mount -t ext4 /dev/block/by-name/persist /mnt/persist 2>/dev/null
mkdir -p /mnt/persist/mcRegistry 2>/dev/null
mkdir -p /mnt/persist/keybox 2>/dev/null
chown system:system /mnt/persist 2>/dev/null
chown system:system /mnt/persist/mcRegistry 2>/dev/null
chown system:system /mnt/persist/keybox 2>/dev/null
chmod 0771 /mnt/persist 2>/dev/null
chmod 0771 /mnt/persist/mcRegistry 2>/dev/null
chmod 0771 /mnt/persist/keybox 2>/dev/null

echo "mount_vendor: vendor=$( [ -d /mnt/vendor/bin ] && echo ok || echo fail ) odm=$( [ -d /mnt/odm/bin ] && echo ok || echo fail ) persist=$( [ -d /mnt/persist/mcRegistry ] && echo ok || echo fail )"

# Start the Trustonic TEE daemon now that its registry is reachable.
setprop ctl.start mobicore
# ...and wait for it to be genuinely up before the key HALs are started.
setprop ctl.start trustonic-start

# The vibrator HAL needs the odm side; start it once odm is there.
setprop ctl.start vendor.oplus.vibrator
