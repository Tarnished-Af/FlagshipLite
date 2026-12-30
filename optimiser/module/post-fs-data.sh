#!/system/bin/sh
# Runs on a soft reboot, before modules are mounted.
MODDIR=${0%/*}
. "$MODDIR/common.sh"
# Clear any late bind-mount from the previous boot so PackageManager scans stock SystemUI.apk.
[ ! -f "$MODDIR/$LATE_APP_DIR/SystemUI.apk" ] || unmount_late
if [ -f "$MODDIR/.starting" ]; then
  off "the last start did not finish."
elif [ "$(system_id)" != "$(cat "$MODDIR/system_id")" ]; then
  off "Android was updated. Flash the module again."
else
  touch "$MODDIR/.starting"
  rm -f "$MODDIR/skip_mount"
  # Drops an old "Switched itself off" note.
  sed -i "s/^description=.*/$(cat "$MODDIR/description.txt")/" "$MODDIR/module.prop"
  # Soft reboot skips init.svc.zygote=restarting, leaving stale HyPer CPU locks from dead PIDs.
  if [ "$(getprop init.svc.vendor.samsung.hardware.hyper-default)" = running ]; then
    stop vendor.samsung.hardware.hyper-default
    start vendor.samsung.hardware.hyper-default
  fi
fi
