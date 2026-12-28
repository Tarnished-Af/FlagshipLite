#!/system/bin/sh
MODDIR=${0%/*}
. "$MODDIR/common.sh"
# Right after DFRoot, System UI is still stock.
[ ! -f "$MODDIR/skip_mount" ] || exit 0
# Silence only the noisy quick-panel/UI tags (non-persistent; leaves zygote untouched).
for t in QuickPanelLog PanelSplitOpenAnimator View WindowManager SurfaceFlinger \
  ActivityManager SDM collectAsStateWithControl KeyguardUpdateMonitor \
  QuickTileBoxItemLayout NowBarCardViewModel NowBarGradientBlurController \
  QuickTile NotificationPanelView SecPanelSplitHelper BlurChoreographer \
  PluginLockMediatorImpl; do
  setprop "log.tag.$t" E 2>/dev/null || true
done
(
  sleep 10
  first=$(pidof com.android.systemui)
  sleep 60
  last=$(pidof com.android.systemui)
  status=$(tool status "$APK")
  echo "$(date) System UI $first, 60 s later $last, $status" >> "$MODDIR/log.txt"
  case "$status" in
    *status=speed]*) ;;
    *) off "Android stopped using the compiled code. Flash the module again."; exit ;;
  esac
  if [ -z "$first" ] || [ "$first" != "$last" ]; then
    off "System UI restarted during its first minute."
    exit
  fi
  rm -f "$MODDIR/.starting"
) &
