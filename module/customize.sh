#!/system/bin/sh

[ -d "$MODPATH/payload/system" ] && [ -f "$MODPATH/features/files.tsv" ] || abort "! Module payload is incomplete"

# Two modules replacing the same files would fight over them.
_other=/data/adb/modules/a36_highend_blur
if [ -d "$_other" ] && [ ! -f "$_other/disable" ] && [ ! -f "$_other/remove" ]; then
  abort "! The original A36 to Flagship module is still active. Disable it, soft reboot, then flash this again."
fi

# Our blur code is part of this module now. Its uninstall script would take the
# live blur flag out of this module, so it must not run.
_test=/data/adb/modules/a36_own_blur_test
if [ -d "$_test" ]; then
  printf '#!/system/bin/sh\nexit 0\n' > "$_test/uninstall.sh"
  touch "$_test/remove"
  ui_print "- The separate blur test module will be removed at the next soft reboot."
fi

FW=$(getprop ro.build.version.incremental)
if [ -d "$MODPATH/targets" ]; then
  if [ -z "$FW" ] || [ ! -d "$MODPATH/targets/$FW" ]; then
    _sup=$(ls "$MODPATH/targets" 2>/dev/null | tr '\n' ' ')
    abort "! Unsupported firmware '${FW:-unknown}'. Supported: ${_sup}Nothing was changed."
  fi
  _tdir="$MODPATH/targets/$FW"
  _model=$(sed -n 's/^model=//p' "$_tdir/meta.prop" | head -n 1)
  _desc=$(sed -n 's/^description=//p' "$_tdir/meta.prop" | head -n 1)
  _omit=$(sed -n 's/^omit_features=//p' "$_tdir/meta.prop" | head -n 1)
  ui_print "- Detected firmware $FW (${_model:-unknown})"

  cp -f "$_tdir"/patch/* "$MODPATH/patch/" || abort "! Could not apply target patch tables"
  cp -f "$_tdir"/features/* "$MODPATH/features/" || abort "! Could not apply target feature tables"
  if [ -d "$_tdir/payload" ]; then
    cp -R "$_tdir/payload/." "$MODPATH/payload/" || abort "! Could not copy target payload files"
  fi
  for _of in $_omit; do
    rm -f "$MODPATH/features/$_of.prop" "$MODPATH/features/$_of.system.prop"
  done
  if [ -f "$_tdir/umount.tsv" ]; then
    _tab=$(printf '\t')
    while IFS="$_tab" read -r _uf _up; do
      [ -n "$_uf" ] && [ -n "$_up" ] && [ -f "$MODPATH/features/$_uf.prop" ] || continue
      if grep -q '^umount=' "$MODPATH/features/$_uf.prop"; then
        grep -q "$_up" "$MODPATH/features/$_uf.prop" ||
          sed -i "s/^umount=.*/& $_up/" "$MODPATH/features/$_uf.prop"
      else
        printf 'umount=%s\n' "$_up" >> "$MODPATH/features/$_uf.prop"
      fi
    done < "$_tdir/umount.tsv"
  fi
  if [ -n "$_desc" ]; then
    awk -v d="$_desc" '/^description=/ { print "description=" d; next } { print }' \
      "$MODPATH/module.prop" > "$MODPATH/module.prop.tmp" &&
      mv "$MODPATH/module.prop.tmp" "$MODPATH/module.prop"
  fi
  if [ -f "$MODPATH/features/live_blur.prop" ]; then
    sed -i "s/A366EXXUCDZIF/$FW/g" "$MODPATH/features/live_blur.prop"
  fi
  rm -rf "$MODPATH/targets"
fi

set_perm_recursive "$MODPATH" 0 0 0755 0644
for _s in action.sh boot-completed.sh uninstall.sh bin/a36ff bin/dex-watch.sh; do
  set_perm "$MODPATH/$_s" 0 0 0755
done

# Keep a stock copy of the flag file. The live file may already be patched by
# an earlier version, so every key this module knows goes back to stock first.
ui_print "- Reading /system/etc/floating_feature.xml..."
. "$MODPATH/lib/ff_patch.sh"
mkdir -p "$MODPATH/base"
{ printf 'KEY\tACTION\tVALUE\n'; sed 1d "$MODPATH/patch/feature_flags.tsv" | cut -f 1,3,4; } > "$MODPATH/base/reset.tsv"
ff_patch_file "${A36FF_SYSROOT:-}/system/etc/floating_feature.xml" "$MODPATH/base/reset.tsv" "$MODPATH/base/floating_feature.xml"
rm -f "$MODPATH/base/reset.tsv"

# Carry over what is applied now, so features you turned off stay off cleanly.
_live="${A36FF_DATA:-/data/adb}/modules/${MODPATH##*/}"
for _s in .applied .remove; do
  [ -f "$_live/$_s" ] && cp "$_live/$_s" "$MODPATH/$_s"
done

ui_print "- Building your feature set..."
sh "$MODPATH/bin/a36ff" apply 2>&1 | while IFS= read -r _l; do ui_print "  $_l"; done
[ -f "$MODPATH/system/etc/floating_feature.xml" ] || abort "! Could not build the feature set"

# Block Samsung software updates by default unless the user explicitly allowed them.
sh "$MODPATH/bin/a36ff" updates init 2>&1 | while IFS= read -r _l; do ui_print "  $_l"; done

ui_print "- FlagshipLite installed."
sh "$MODPATH/bin/a36ff" umount | while IFS= read -r _l; do ui_print "  $_l"; done
sh "$MODPATH/bin/a36ff" files | while IFS= read -r _l; do ui_print "  $_l"; done
ui_print "- Choose features on the module's screen in KernelSU Manager."
ui_print "- Use the module Action button before planned cold reboots."
