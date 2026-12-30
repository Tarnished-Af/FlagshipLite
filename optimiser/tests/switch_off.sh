#!/bin/sh
# Runs the module's start scripts with stand-ins for Android's commands and
# checks when the module stays on and when it switches itself off.
# Usage: sh tests/switch_off.sh
set -eu
HERE=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
mkdir "$T/bin"
cat > "$T/bin/getprop" <<EOF
#!/bin/sh
case "\$1" in
  init.svc.vendor.samsung.hardware.hyper-default) [ -f "$T/hyper" ] && cat "$T/hyper" || true ;;
  *) cat "$T/firmware" ;;
esac
EOF
printf '#!/bin/sh\necho "$1=$2" >> "%s/props"\n' "$T" > "$T/bin/setprop"
printf '#!/bin/sh\necho "stop $1" >> "%s/svcs"\n' "$T" > "$T/bin/stop"
printf '#!/bin/sh\necho "start $1" >> "%s/svcs"\n' "$T" > "$T/bin/start"
printf '#!/bin/sh\necho "[status=$(cat %s/status)] [reason=unknown]"\n' "$T" > "$T/bin/tool"
printf '#!/bin/sh\n' > "$T/bin/sleep"
cat > "$T/bin/nsenter" <<EOF
#!/bin/sh
# Accepts: nsenter -t 1 -m -- cmd ...
while [ "\$#" -gt 0 ]; do
  case "\$1" in
    --) shift; break ;;
    *) shift ;;
  esac
done
[ "\$#" -gt 0 ] || exit 0
if [ "\$1" = true ]; then exit 0; fi
echo "ns1 \$*" >> "$T/mounts"
exec "\$@"
EOF
cat > "$T/bin/mount" <<EOF
#!/bin/sh
echo "mount \$*" >> "$T/mounts"
[ ! -f "$T/mount_fail" ] || exit 1
EOF
cat > "$T/bin/umount" <<EOF
#!/bin/sh
echo "umount \$*" >> "$T/mounts"
EOF
cat > "$T/bin/kill" <<EOF
#!/bin/sh
echo "kill \$*" >> "$T/kills"
EOF
chmod +x "$T/bin"/*
PATH=$T/bin:$PATH
M=$T/module

pid() { printf '#!/bin/sh\necho %s\n' "$1" > "$T/bin/pidof"; chmod +x "$T/bin/pidof"; }
pid_seq() {
  printf '%s\n' "$@" > "$T/pids"
  cat > "$T/bin/pidof" <<EOF
#!/bin/sh
p=\$(head -n 1 "$T/pids" 2>/dev/null || true)
tail -n +2 "$T/pids" > "$T/pids.next" 2>/dev/null || true
mv "$T/pids.next" "$T/pids"
[ -n "\$p" ] && echo "\$p"
EOF
  chmod +x "$T/bin/pidof"
}

install_module() {
  rm -rf "$M" "$T/mount_fail"
  cp -r "$HERE/module" "$M"
  sed -i 's/^tool() .*/tool() { command tool; }/' "$M/common.sh"
  sed -i "s|^kill_pid() .*|kill_pid() { \"$T/bin/kill\" \"\$@\"; }|" "$M/common.sh"
  echo A > "$T/firmware"; echo speed > "$T/status"; pid 100
  : > "$T/mounts"; : > "$T/kills"
  (MODDIR=$M; . "$M/common.sh"; system_id > "$M/system_id" 2>/dev/null)
  grep '^description=' "$M/module.prop" > "$M/description.txt"
}

enable_late() {
  mkdir -p "$M/late/SystemUI/oat/arm64"
  : > "$M/late/SystemUI/SystemUI.apk"
}

# The background part of boot-completed.sh holds this pipe open until it ends.
stage() { sh "$M/$1.sh" 2>/dev/null | cat; }

expect() {
  now=$(cd "$M" && for f in disable skip_mount .starting; do [ ! -f $f ] || printf '%s ' $f; done)
  [ "$now" = "$2" ] || { echo "FAIL $1: '$now', expected '$2'"; exit 1; }
  echo "ok   $1"
}

install_module; : > "$T/props"; stage post-fs-data; expect "soft reboot starts" ".starting "
stage boot-completed; expect "good start stays on" ""
grep -Fxq 'log.tag.QuickPanelLog=E' "$T/props" || { echo "FAIL log.tag not set"; exit 1; }
echo "ok   per-tag log suppression applied"
: > "$T/props"
stage late-load; expect "DFRoot waits for the soft reboot" "skip_mount "
stage boot-completed; expect "and changes nothing else" "skip_mount "
[ ! -s "$T/props" ] || { echo "FAIL log.tag set during skip_mount"; exit 1; }
echo "ok   log suppression skipped on stock"
stage post-fs-data; stage boot-completed; expect "next soft reboot is on again" ""

# Verify apk_path override for /system/system_ext/... layout
echo '/system/system_ext/priv-app/SystemUI/SystemUI.apk' > "$M/apk_path"
got=$(MODDIR=$M; . "$M/common.sh"; echo "$APK|$APP_DIR")
[ "$got" = "/system/system_ext/priv-app/SystemUI/SystemUI.apk|/system/system_ext/priv-app/SystemUI" ] ||
  { echo "FAIL apk_path: $got"; exit 1; }
echo "ok   apk_path override"

stage post-fs-data; stage late-load; expect "force restart during a start" "disable skip_mount "
grep -q '^description=Switched itself off' "$M/module.prop"
rm "$M/disable"; stage post-fs-data; expect "switched on again by hand" ".starting "
cmp -s "$M/module.prop" "$HERE/module/module.prop" || { echo "FAIL old note stays"; exit 1; }

install_module; stage post-fs-data; stage post-fs-data; expect "two starts, none finished" "disable skip_mount "
install_module; echo B > "$T/firmware"; stage post-fs-data; expect "Android updated" "disable skip_mount "
install_module; echo verify > "$T/status"; stage post-fs-data; stage boot-completed; expect "compiled code not used" "disable skip_mount "
install_module; pid '$$'; stage post-fs-data; stage boot-completed; expect "System UI restarted" "disable skip_mount "

# Verify HyPer HAL reset on soft reboot when running, and skip otherwise
install_module; echo running > "$T/hyper"; : > "$T/svcs"; stage post-fs-data
[ "$(cat "$T/svcs")" = "$(printf 'stop vendor.samsung.hardware.hyper-default\nstart vendor.samsung.hardware.hyper-default')" ] ||
  { echo "FAIL hyper HAL not restarted when running: $(cat "$T/svcs")"; exit 1; }
echo "ok   HyPer HAL restarted when running"

install_module; echo stopped > "$T/hyper"; : > "$T/svcs"; stage post-fs-data
[ ! -s "$T/svcs" ] || { echo "FAIL hyper HAL restarted when stopped: $(cat "$T/svcs")"; exit 1; }
echo "ok   HyPer HAL skipped when not running"

# Late-mount mode: post-fs-data clears stale mount, boot-completed mounts + restarts once and stays on
install_module; enable_late
pid_seq 100 200 200
stage post-fs-data
grep -q 'ns1 umount /system_ext/priv-app/SystemUI' "$T/mounts" || { echo "FAIL post-fs-data did not unmount stale late mount"; exit 1; }
echo "ok   late-mount post-fs-data unmounts stale mount"
: > "$T/mounts"; : > "$T/kills"
stage boot-completed
expect "late-mount good start stays on" ""
grep -q "ns1 mount -o bind $M/late/SystemUI /system_ext/priv-app/SystemUI" "$T/mounts" || { echo "FAIL late-mount did not bind-mount in ns1"; exit 1; }
grep -q 'kill 100' "$T/kills" || { echo "FAIL late-mount did not restart stock SystemUI"; exit 1; }
! grep -q 'umount' "$T/mounts" || { echo "FAIL late-mount unmounted on good start"; exit 1; }
echo "ok   late-mount bind-mounted and restarted SystemUI once"

# Late-mount mode: crash within 60 s unmounts and restarts stock SystemUI
install_module; enable_late
pid_seq 100 200 300
stage post-fs-data; : > "$T/mounts"; : > "$T/kills"
stage boot-completed
expect "late-mount crash within 60 s switches off" "disable skip_mount "
grep -q 'ns1 umount /system_ext/priv-app/SystemUI' "$T/mounts" || { echo "FAIL late-mount did not unmount on crash"; exit 1; }
grep -q 'kill 300' "$T/kills" || { echo "FAIL late-mount did not restart stock after unmount"; exit 1; }
echo "ok   late-mount crash auto-unmounts and restores stock"

# Late-mount mode: bad dexopt status unmounts and restarts stock
install_module; enable_late
echo verify > "$T/status"
pid_seq 100 200
stage post-fs-data; : > "$T/mounts"; : > "$T/kills"
stage boot-completed
expect "late-mount bad status switches off" "disable skip_mount "
grep -q 'ns1 umount /system_ext/priv-app/SystemUI' "$T/mounts" || { echo "FAIL late-mount did not unmount on bad status"; exit 1; }
grep -q 'kill 200' "$T/kills" || { echo "FAIL late-mount did not kill bad-status SystemUI"; exit 1; }
echo "ok   late-mount bad status auto-unmounts and restores stock"

# Late-mount mode: mount failure switches off without killing SystemUI
install_module; enable_late
touch "$T/mount_fail"
pid_seq 100
stage post-fs-data; : > "$T/mounts"; : > "$T/kills"
stage boot-completed
expect "late-mount mount failure switches off" "disable skip_mount "
[ ! -s "$T/kills" ] || { echo "FAIL killed SystemUI when mount failed"; exit 1; }
echo "ok   late-mount mount failure leaves stock SystemUI untouched"
