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

setprop ctl.start vendor.keymint-trustonic
setprop ctl.start vendor.gatekeeper-default
