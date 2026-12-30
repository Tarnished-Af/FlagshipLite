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
  PluginLockMediatorImpl SwipeToCollapseViewModel ShadeExpansionStateManager \
  SecQuickSettingScene SecQpBlurController EditableContainer SpannableGrid \
  BackgroundBlurDrawable SecPanelWindowBlurInteractor SecPanelWindowBlurBinder \
  ImmersiveScrollAnimator; do
  setprop "log.tag.$t" E 2>/dev/null || true
done
(
  if [ -f "$MODDIR/$LATE_APP_DIR/SystemUI.apk" ]; then
    # Wait for stock SystemUI to finish booting, then late-mount patched SystemUI
    # in PID 1's mount namespace (propagates shared:9 -> zygote64 master:9) and restart once.
    sleep 10
    old_pid=$(pidof com.android.systemui)
    if ! ns1 mount -o bind "$MODDIR/$LATE_APP_DIR" "$APP_DIR"; then
      off "Could not late-mount patched System UI."
      exit
    fi
    if [ -n "$old_pid" ]; then
      kill_pid $old_pid
    fi
    first=
    i=0
    while [ "$i" -lt 15 ]; do
      sleep 1
      cur=$(pidof com.android.systemui)
      if [ -n "$cur" ] && [ "$cur" != "$old_pid" ]; then
        first=$cur
        break
      fi
      i=$((i + 1))
    done
    status=$(tool status "$APK")
    if [ -z "$first" ]; then
      unmount_late
      cur=$(pidof com.android.systemui)
      [ -z "$cur" ] || kill_pid $cur
      echo "$(date) late-mount System UI failed to restart (old=$old_pid), $status" >> "$MODDIR/log.txt"
      off "System UI did not restart after late-mount; restored stock."
      exit
    fi
    case "$status" in
      *status=speed]*) ;;
      *)
        unmount_late
        kill_pid $first
        echo "$(date) late-mount System UI $first, bad status: $status" >> "$MODDIR/log.txt"
        off "Android stopped using the compiled code; restored stock."
        exit
        ;;
    esac
    sleep 60
    last=$(pidof com.android.systemui)
    status=$(tool status "$APK")
    echo "$(date) late-mount System UI $first, 60 s later $last, $status" >> "$MODDIR/log.txt"
    case "$status" in
      *status=speed]*) ;;
      *)
        unmount_late
        [ -z "$last" ] || kill_pid $last
        off "Android stopped using the compiled code; restored stock."
        exit
        ;;
    esac
    if [ -z "$last" ] || [ "$first" != "$last" ]; then
      unmount_late
      [ -z "$last" ] || kill_pid $last
      off "System UI restarted during its first minute; restored stock."
      exit
    fi
    rm -f "$MODDIR/.starting"
  else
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
  fi
) &
