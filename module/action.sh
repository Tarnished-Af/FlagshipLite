#!/system/bin/sh
# Action button: planned cold reboot with Smart Suggestions switched off first.
# Without that, a stock (non-root) boot can crash on the module-updated app.

TARGET_APP="com.samsung.android.smartsuggestions"
CP_PKG="com.samsung.android.app.clockpack"
TAB=$(printf '\t')
HERE="${0%/*}"
KEYLOG=""
LISTENER=""
PRESSED=""
POLL_DELAY=0.1

abort_on_signal() {
  exit 130
}

show_intro() {
  echo "== FlagshipLite: planned cold reboot =="
  echo
  echo "If Now Brief is on, Smart Suggestions is turned off for user 0 first."
  echo "The phone then restarts. After the next boot, run DFRoot and a soft"
  echo "reboot; boot-completed.sh turns the app back on."
  echo
  echo "Press VOLUME DOWN to reboot now."
  echo "Press VOLUME UP, or wait 15 s, to cancel."
}

stop_listener() {
  if [ -n "$LISTENER" ]; then
    kill "$LISTENER" 2>/dev/null
    wait "$LISTENER" 2>/dev/null
    LISTENER=""
  fi
  [ -n "$KEYLOG" ] && rm -f "$KEYLOG"
}

# Prints "down" or "up" for the first volume key press found in the log.
first_volume_press() {
  awk '
    /EV_KEY[ \t]+KEY_VOLUMEUP[ \t]+DOWN/   { print "up";   exit }
    /EV_KEY[ \t]+KEY_VOLUMEDOWN[ \t]+DOWN/ { print "down"; exit }
  ' "$KEYLOG"
}

# Sets PRESSED (not a subshell, so signal traps stay responsive).
wait_for_key() {
  rounds=0
  PRESSED=""
  while [ "$rounds" -lt 150 ]; do
    kill -0 "$LISTENER" 2>/dev/null || break
    PRESSED=$(first_volume_press)
    [ -n "$PRESSED" ] && break
    sleep "$POLL_DELAY"
    rounds=$((rounds + 1))
  done
}

show_intro

KEYLOG=$(mktemp "$HERE/.reboot-key.XXXXXX") || exit 1
trap stop_listener EXIT
trap abort_on_signal INT TERM

getevent -ql >"$KEYLOG" 2>/dev/null &
LISTENER=$!

wait_for_key

stop_listener
trap - EXIT
trap - INT TERM

if [ "$PRESSED" != "down" ]; then
  echo "Cancelled."
  exit 0
fi

NEED_WAIT=0

if sh "$HERE/bin/a36ff" enabled now_brief; then
  echo "Turning off $TARGET_APP ..."
  am force-stop "$TARGET_APP" >/dev/null 2>&1
  if ! pm disable-user --user 0 "$TARGET_APP"; then
    echo "ERROR: could not disable $TARGET_APP. Not rebooting."
    exit 1
  fi
  NEED_WAIT=1
else
  echo "Now Brief is off, so Smart Suggestions does not need to be turned off."
fi

if [ -f "$HERE/features/whiteouts.tsv" ] \
  && grep -Fq "system/priv-app/ClockPack_v80${TAB}aod_wallpaper" "$HERE/features/whiteouts.tsv" 2>/dev/null \
  && sh "$HERE/bin/a36ff" enabled aod_wallpaper \
  && pm list packages -d --user 0 "$CP_PKG" 2>/dev/null | grep -Fxq "package:$CP_PKG"; then
  echo "Turning $CP_PKG back on for stock boot ..."
  if ! pm enable --user 0 "$CP_PKG"; then
    echo "ERROR: could not re-enable $CP_PKG. Not rebooting."
    exit 1
  fi
  NEED_WAIT=1
fi

if [ "$NEED_WAIT" = 1 ]; then
  echo "Giving PackageManager time to write its state to disk ..."
  sleep 11
fi
sync
echo "Restarting now."
svc power reboot || reboot
