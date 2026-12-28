#!/system/bin/sh
# Safe uninstall fallback (runs if removed directly from KernelSU Manager):
# leave all other stock apps and user data intact; clean only FlagshipLite's
# /data apps, config, ClockPack (if swapped), and Samsung updater state.
MODDIR=${0%/*}
TAB=$(printf '\t')
REENABLE_CP=0
if [ -f "$MODDIR/features/whiteouts.tsv" ] \
  && grep -Fq "system/priv-app/ClockPack_v80${TAB}aod_wallpaper" "$MODDIR/features/whiteouts.tsv" 2>/dev/null; then
  REENABLE_CP=1
fi
rm -rf /data/adb/a36_flagship
(
  i=0
  until pm list users >/dev/null 2>&1 || [ "$i" -ge 60 ]; do sleep 5; i=$((i + 1)); done
  [ "$REENABLE_CP" = 1 ] && pm enable --user 0 com.samsung.android.app.clockpack
  pm enable --user 0 com.sec.android.soagent
  pm enable --user 0 com.wssyncmldm
  pm uninstall io.github.tarnishedaf.dexbutton
  pm uninstall com.samsung.android.offline.languagemodel
  pm uninstall-system-updates com.sec.android.mimage.photoretouching
) </dev/null >/dev/null 2>&1 &
exit 0
