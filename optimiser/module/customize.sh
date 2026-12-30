#!/system/bin/sh
MODDIR=$MODPATH
. "$MODPATH/common.sh"

FW=$(getprop ro.build.version.incremental)
if [ ! -f "$MODPATH/patches/$FW.txt" ]; then
  supported=$(for f in "$MODPATH"/patches/*.txt; do [ -f "$f" ] && basename "$f" .txt; done | tr '\n' ' ')
  abort "! This module does not support firmware $FW yet (supported: ${supported% }). Nothing was changed."
fi
cp "$MODPATH/patches/$FW.txt" "$MODPATH/patch.txt"
if grep -q '^inject ' "$MODPATH/patch.txt"; then
  NEW_REL=$LATE_APP_DIR
else
  NEW_REL=$MOD_APP_DIR
fi
NEW=$MODPATH/$NEW_REL
OAT=$NEW/oat/arm64
[ "$KSU_METAMODULE" = hybrid_mount ] || abort "! Hybrid Mount must be on. Nothing was changed."
REAL_APK=$(pm path com.android.systemui | tr -d '\r' | sed 's/^package://')
case "$REAL_APK" in
  /system_ext/priv-app/SystemUI/SystemUI.apk|/system/system_ext/priv-app/SystemUI/SystemUI.apk) ;;
  *) abort "! System UI does not run from $REAL_APK. Nothing was changed." ;;
esac
printf '%s\n' "$REAL_APK" > "$MODPATH/apk_path"
APK=$REAL_APK
APP_DIR=${APK%/SystemUI.apk}
for other in /data/adb/modules/*/$MOD_APP_DIR/SystemUI.apk; do
  # Version 1.0 was first tried under the name a36_sysui_test.
  case "$other" in */a36_quick_panel/*|*/a36_sysui_test/*) continue ;; esac
  [ ! -f "$other" ] || abort "! ${other%%/system/*} also replaces System UI. Remove it, soft reboot, then flash again. Nothing was changed."
done
free=$(df -k /data | tail -n 1 | awk '{print $4}')
[ "$free" -gt 2000000 ] || abort "! This needs 2 GB of free space. Nothing was changed."
chmod 0444 "$MODPATH/tool.dex"
[ ! -f "$MODPATH/extra.dex" ] || chmod 0444 "$MODPATH/extra.dex"

label=$(/system/bin/ls -Z "$APK" | awk '{print $1}')
box=/data/adb/ksu/bin/busybox
[ -x "$box" ] || abort "! KernelSU's busybox is missing. Nothing was changed."

cat > "$MODPATH/check.sh" <<'CHECK'
MODDIR=$1
NEW_REL=$2
. "$MODDIR/common.sh"
mount -o bind "$MODDIR/$NEW_REL" "$APP_DIR" || exit 1
tool which "$APK" "$MODDIR/patch.txt"
tool status "$APK"
umount "$APP_DIR"
CHECK

verify_compiled() {
  # With the original date, Android keeps the app's record instead of reading it anew.
  touch -r "$APK" "$NEW/SystemUI.apk"
  [ "$(stat -c %Y "$NEW/SystemUI.apk")" = "$(stat -c %Y "$APK")" ] ||
    abort "! Could not keep the file date. Nothing was changed."
  set_perm_recursive "$MODPATH" 0 0 0755 0644
  set_perm_recursive "$NEW" 0 0 0755 0644 "$label"
  check=$("$box" unshare -m /system/bin/sh "$MODPATH/check.sh" "$MODPATH" "$NEW_REL" 2>&1)
  echo "$check" > "$MODPATH/check.txt"
  ui_print "  $(echo "$check" | tr '\n' ' ')"
  case "$check" in
    changed*status=speed]*) return 0 ;;
    *) return 1 ;;
  esac
}

# An update with the same System UI changes takes over the compiled copy.
mkdir -p "$OAT"
reused=
for old in /data/adb/modules/a36_quick_panel /data/adb/modules/a36_sysui_test; do
  [ -f "$old/$NEW_REL/oat/arm64/SystemUI.odex" ] || continue
  cmp -s "$old/patch.txt" "$MODPATH/patch.txt" || continue
  if [ -f "$MODPATH/extra.dex" ] || [ -f "$old/extra.dex" ]; then
    cmp -s "$old/extra.dex" "$MODPATH/extra.dex" || continue
  fi
  [ "$(cat "$old/system_id" 2>/dev/null)" = "$(system_id)" ] || continue
  ui_print "- Taking over the compiled System UI of the installed version"
  cp -p "$old/$NEW_REL/SystemUI.apk" "$NEW/SystemUI.apk" &&
    cp -p "$old/$NEW_REL/oat/arm64/"* "$OAT/" || abort "! Copying failed. Nothing was changed."
  ui_print "- Checking that Android accepts the compiled code"
  if verify_compiled; then
    reused=1
  else
    rm -rf "$NEW/SystemUI.apk" "$OAT"/*
    if [ "$(tool which "$APK" "$MODPATH/patch.txt")" = stock ]; then
      ui_print "- Could not reuse the old compiled copy; compiling fresh"
    else
      abort "! Could not reuse the old compiled System UI while it is active. Turn this module off, soft reboot, then flash again. Nothing was changed."
    fi
  fi
  break
done

if [ -z "$reused" ]; then
  ui_print "- Changing a few small places in a copy of System UI"
  result=$(tool patch "$APK" "$NEW/SystemUI.apk" "$MODPATH/patch.txt")
  case "$result" in
    patched) ;;
    *"code is changed"*) abort "! The changed System UI is running. Turn this module off, soft reboot, then flash again. Nothing was changed." ;;
    *) abort "! $result. Nothing was changed." ;;
  esac

  # Changed code no longer matches the compiled code on the phone, so it is
  # compiled here. Otherwise System UI would start slowly.
  ui_print "- Compiling it. This can take a few minutes; keep the screen on"
  for key in BOOTCLASSPATH DEX2OATBOOTCLASSPATH; do
    eval "value=\${$key:-}"
    if [ -z "$value" ]; then
      for p in $(pidof zygote64 2>/dev/null) $(pidof system_server 2>/dev/null) 1; do
        [ -r "/proc/$p/environ" ] || continue
        value=$(tr '\0' '\n' < "/proc/$p/environ" 2>/dev/null | sed -n "s/^$key=//p")
        [ -n "$value" ] && break
      done
    fi
    [ -n "$value" ] || abort "! Could not read $key. Nothing was changed."
    export "$key=$value"
  done
  # The same shared libraries as the compiled code in use, without their checksums.
  context=
  for old in \
    /data/dalvik-cache/arm64/system_ext@priv-app@SystemUI@SystemUI.apk@classes.dex \
    /data/dalvik-cache/arm64/system@system_ext@priv-app@SystemUI@SystemUI.apk@classes.dex \
    $APP_DIR/oat/arm64/SystemUI.odex; do
    [ -f "$old" ] || continue
    context=$(head -c 65536 "$old" | tr '\0' '\n' | grep -a -m 1 -A 1 '^classpath$' | tail -n 1 | sed 's/\*[0-9]*//g')
    case "$context" in PCL*) break ;; *) context= ;; esac
  done
  [ -n "$context" ] || abort "! Could not read how System UI was compiled. Nothing was changed."
  /apex/com.android.art/bin/dex2oat64 --dex-file="$NEW/SystemUI.apk" --dex-location="$APK" \
    --oat-file="$OAT/SystemUI.odex" --instruction-set=arm64 --compiler-filter=speed \
    --class-loader-context="$context" > "$MODPATH/compile.txt" 2>&1 ||
    { tail -n 5 "$MODPATH/compile.txt"; abort "! Compiling failed. Nothing was changed."; }

  ui_print "- Checking that Android accepts the compiled code"
  verify_compiled || abort "! Android would not use this compiled code. Nothing was changed."
fi

system_id > "$MODPATH/system_id"
grep "^description=" "$MODPATH/module.prop" > "$MODPATH/description.txt"
[ ! -d /data/adb/modules/a36_sysui_test ] || touch /data/adb/modules/a36_sysui_test/remove
ui_print "- Ready. Soft reboot once to switch it on."
