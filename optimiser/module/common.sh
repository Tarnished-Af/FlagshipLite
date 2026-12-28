# Shared by the installer and the scripts. MODDIR must be set.
MOD_APP_DIR=system/system_ext/priv-app/SystemUI
if [ -f "$MODDIR/apk_path" ]; then
  APK=$(cat "$MODDIR/apk_path")
else
  APK=/system_ext/priv-app/SystemUI/SystemUI.apk
fi
APP_DIR=${APK%/SystemUI.apk}
tool() { CLASSPATH=$MODDIR/tool.dex /system/bin/app_process /system/bin Tool "$@" 2>&1; }
# The compiled code only fits this firmware and these Android components.
system_id() { { getprop ro.build.version.incremental; ls -d /apex/*@* | sort; } | sha256sum | cut -d' ' -f1; }
# Stock System UI from the next soft reboot on, until switched on again in KernelSU.
off() {
  touch "$MODDIR/disable" "$MODDIR/skip_mount"
  rm -f "$MODDIR/.starting"
  echo "$(date) off: $1" >> "$MODDIR/log.txt"
  sed -i "s/^description=.*/description=Switched itself off: $1/" "$MODDIR/module.prop"
}
