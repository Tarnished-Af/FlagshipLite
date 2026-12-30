# Shared by the installer and the scripts. MODDIR must be set.
MOD_APP_DIR=system/system_ext/priv-app/SystemUI
LATE_APP_DIR=late/SystemUI
if [ -f "$MODDIR/apk_path" ]; then
  APK=$(cat "$MODDIR/apk_path")
else
  APK=/system_ext/priv-app/SystemUI/SystemUI.apk
fi
APP_DIR=${APK%/SystemUI.apk}
tool() { CLASSPATH=$MODDIR/tool.dex /system/bin/app_process /system/bin Tool "$@" 2>&1; }
# Run in PID 1's mount namespace so /system_ext (shared:9) propagates to zygote64 (master:9).
ns1() {
  if [ -x /data/adb/ksu/bin/busybox ] && /data/adb/ksu/bin/busybox nsenter -t 1 -m -- true 2>/dev/null; then
    /data/adb/ksu/bin/busybox nsenter -t 1 -m -- "$@"
  elif command -v nsenter >/dev/null 2>&1 && nsenter -t 1 -m -- true 2>/dev/null; then
    nsenter -t 1 -m -- "$@"
  else
    "$@"
  fi
}
unmount_late() {
  ns1 umount "$APP_DIR" 2>/dev/null || ns1 umount -l "$APP_DIR" 2>/dev/null || true
}
kill_pid() { kill "$@" 2>/dev/null || true; }
# The compiled code only fits this firmware and these Android components.
system_id() { { getprop ro.build.version.incremental; ls -d /apex/*@* | sort; } | sha256sum | cut -d' ' -f1; }
# Stock System UI from the next soft reboot on, until switched on again in KernelSU.
off() {
  touch "$MODDIR/disable" "$MODDIR/skip_mount"
  rm -f "$MODDIR/.starting"
  echo "$(date) off: $1" >> "$MODDIR/log.txt"
  sed -i "s/^description=.*/description=Switched itself off: $1/" "$MODDIR/module.prop"
}
