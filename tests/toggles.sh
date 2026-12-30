#!/bin/sh
# Builds the module from small stand-in files and exercises every toggle on
# this computer. Uses no Samsung files and no phone.
#
# Usage: sh tests/toggles.sh   (needs python3; uses busybox and mksh if installed)
set -eu

REPO=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
W=$(mktemp -d "${TMPDIR:-/tmp}/a36ff-test.XXXXXX")
trap 'rm -rf "$W"' EXIT
PASS=0
ok() { PASS=$((PASS + 1)); printf '[PASS] %s\n' "$1"; }
die() { printf '[FAIL] %s\n' "$1" >&2; exit 1; }

# --- 1. Real build.sh, stand-in inputs -------------------------------------
mkdir -p "$W/repo" "$W/in" "$W/tools"
cp -r "$REPO/build.sh" "$REPO/module" "$REPO/patch" "$REPO/targets" "$REPO/manifest.json" "$W/repo/"
mkdir "$W/repo/native"; cp -r "$REPO/native/prebuilt" "$W/repo/native/"
cat > "$W/tools/aapt2" <<'T'
#!/usr/bin/env python3
import sys, zipfile
info = zipfile.ZipFile(sys.argv[3]).read("info").decode().split()
if sys.argv[2] == "badging":
    print(f"package: name='{info[0]}' versionCode='{info[1]}'")
else:
    print("uses-permission: name='android.permission.READ_MEDIA_IMAGES'")
T
cat > "$W/tools/apksigner" <<'T'
#!/bin/sh
echo "Signer #1 certificate SHA-256 digest: 340e7a9f"
T
chmod +x "$W/tools/aapt2" "$W/tools/apksigner"
python3 - "$W" <<'P'
import hashlib, json, os, sys, zipfile
w = sys.argv[1]
mp = f"{w}/repo/manifest.json"
m = json.load(open(mp))
def seal(e, data):
    e["size"], e["sha256"] = len(data), hashlib.sha256(data).hexdigest()
for e in m["mediasearch_libs"]:
    seal(e, b"lib " + e["path"].encode())
for i, e in enumerate(m["apks"]):
    p = f"{w}/in/{i}.apk"
    with zipfile.ZipFile(p, "w") as z:
        z.writestr("info", f"{e['package']} {e['versionCode']}")
        for l in m["mediasearch_libs"]:
            if l["apk_package"] == e["package"]:
                z.writestr(l["apk_entry"], b"lib " + l["path"].encode())
    seal(e, open(p, "rb").read())
    e["signing_cert_sha256"] = "34:0E:7A:9F"
json.dump(m, open(mp, "w"))

# Stock flag file: the stock value of every known key plus unrelated keys.
rows = [l.rstrip("\n").split("\t") for l in open(f"{w}/repo/patch/feature_flags.tsv")][1:]
body = [("SEC_FLOATING_FEATURE_LCD_CONFIG_HFR_MODE", "2"), ("SEC_FLOATING_FEATURE_LCD_CONFIG_AOD_REFRESH_RATE", "0")]
body += [(r[0], r[3]) for r in rows if r[2] == "set"]
open(f"{w}/stock.xml", "w").write(
    '<?xml  version="1.0" encoding="UTF-8" ?>\n<SecFloatingFeatureSet>\n'
    + "".join(f"    <{k}>{v}</{k}>\n" for k, v in body) + "</SecFloatingFeatureSet>\n")
P
[ -z "${A36_STOCK_XML:-}" ] || cp "$A36_STOCK_XML" "$W/stock.xml"
PATH="$W/tools:$PATH" sh "$W/repo/build.sh" --firmware A366EXXUCDZIF --apks "$W/in" --out "$W/out" >"$W/build.log" 2>&1 \
  || { cat "$W/build.log"; die "build.sh"; }
ZIP=$(ls "$W"/out/*.zip)
ok "build.sh packs every file and maps it to a feature"
# No tools and no inputs needed for the code-only zip.
sh "$W/repo/build.sh" --firmware A366EXXUCDZIF --no-apks --out "$W/out2" >"$W/build.log" 2>&1 || { cat "$W/build.log"; die "--no-apks"; }
python3 - "$W" "$ZIP" <<'P'
import glob, sys, zipfile
full = {i.filename: i.CRC for i in zipfile.ZipFile(sys.argv[2]).infolist()}
code = {i.filename: i.CRC for i in zipfile.ZipFile(glob.glob(f"{sys.argv[1]}/out2/*code-only.zip")[0]).infolist()}
assert [n for n in code if n.endswith((".apk", ".so"))] == ["payload/system/lib64/libcompiler_rt.so", "assets/apks/DexButton_1.0.apk", "payload/system/product/overlay/A36NotiHighlightsOverlay.apk"]  # our own
assert "bin/dex4e1-ctl.sh" not in code
missing = {n for n in full if n not in code}
assert len(missing) == 7 + 4, missing            # APKs, MediaSearch libraries
P
ok "--no-apks leaves out exactly the APKs and what is inside them"

# Universal zip (default, no --firmware): all 4 targets, direct APKMirror links, auto-detect customize.sh.
sh "$W/repo/build.sh" --no-apks --out "$W/out_univ" >"$W/build.log" 2>&1 || { cat "$W/build.log"; die "universal build"; }
python3 - "$W" "$REPO" <<'P'
import glob, hashlib, os, subprocess, sys, zipfile
w, repo = sys.argv[1], sys.argv[2]
zpath = glob.glob(f"{w}/out_univ/FlagshipLite-*-code-only.zip")[0]
assert os.path.basename(zpath).startswith("FlagshipLite-2."), zpath
expected_fws = ["A366EXXUCDZIF", "A366BXXUCDZIF", "A366BXXSDDZK4", "M366BXXU8CZJ5"]
exp_so = hashlib.sha256(open(f"{repo}/native/prebuilt/libcompiler_rt.so", "rb").read()).hexdigest()
with zipfile.ZipFile(zpath) as z:
    names = z.namelist()
    assert [n for n in names if n.endswith((".apk", ".so"))] == [
        "payload/system/lib64/libcompiler_rt.so", "assets/apks/DexButton_1.0.apk", "payload/system/product/overlay/A36NotiHighlightsOverlay.apk"
    ]
    assert "bin/dex4e1-ctl.sh" not in names
    assert hashlib.sha256(z.read("payload/system/lib64/libcompiler_rt.so")).hexdigest() == exp_so
    assert not any(n.startswith("targets/M366BXXU8CZJ5-aod/") for n in names)
    for fw in expected_fws:
        assert f"targets/{fw}/meta.prop" in names, fw
        assert f"targets/{fw}/patch/feature_flags.tsv" in names, fw
        apps = z.read(f"targets/{fw}/features/apps.tsv").decode()
        needs = z.read(f"targets/{fw}/features/needs.tsv").decode()
        if fw == "M366BXXU8CZJ5":
            assert "PhotoEditor 3.9.09.16\tPhotoEditor_3.9.09.16.apk\t" in apps, fw
            assert "AODService_v80 8.9.68.10" in needs, fw
            assert f"targets/{fw}/features/whiteouts.tsv" in names, fw
        else:
            assert "PhotoEditor 3.9.10.15\tPhotoEditor_3.9.10.15.apk\t" in apps, fw
        for src_name, txt in (("apps.tsv", apps), ("needs.tsv", needs)):
            for line in txt.splitlines():
                cols = line.split("\t")
                urls = [c for c in cols if c.startswith("http")]
                for u in urls:
                    assert u.startswith("https://www.apkmirror.com/apk/samsung-electronics-co-ltd/"), (fw, src_name, u)
                    assert "?post_type=app_release" not in u, (fw, src_name, u)
    # Simulate customize.sh auto-detection for unknown firmware and all 4 supported firmwares.
    def run_customize(fw, stock_xml_text):
        d = f"{w}/cust-{fw}"
        os.makedirs(f"{d}/mod", exist_ok=True)
        os.makedirs(f"{d}/sys/system/etc", exist_ok=True)
        os.makedirs(f"{d}/bin", exist_ok=True)
        os.makedirs(f"{d}/dl", exist_ok=True)
        z.extractall(f"{d}/mod")
        open(f"{d}/sys/system/etc/floating_feature.xml", "w").write(stock_xml_text)
        with open(f"{d}/bin/getprop", "w") as gp:
            gp.write(f'#!/bin/sh\ncase "$1" in\n  ro.build.version.incremental) echo "{fw}" ;;\n  ro.product.model) echo "TEST" ;;\nesac\n')
        os.chmod(f"{d}/bin/getprop", 0o755)
        harness = f"""
MODPATH="{d}/mod"
ui_print() {{ printf '%s\\n' "$*"; }}
abort() {{ printf 'ABORT: %s\\n' "$*" >&2; exit 1; }}
set_perm_recursive() {{ :; }}
set_perm() {{ :; }}
. "$MODPATH/customize.sh"
"""
        env = dict(
            os.environ,
            PATH=f"{d}/bin:" + os.environ["PATH"],
            A36FF_SYSROOT=f"{d}/sys",
            A36FF_DATA=f"{d}/data",
            A36FF_CONF_DIR=f"{d}/conf",
            A36FF_DOWNLOADS=f"{d}/dl",
            A36FF_NO_LABEL="1",
            A36FF_SHELL="1",
            A36FF_FLUSH_WAIT="0",
        )
        return subprocess.run(["sh", "-c", harness], env=env, text=True, capture_output=True), f"{d}/mod"

    # Already-patched XML containing BEST_FACE_MODE=GENIMAGE to verify customize.sh strips it on upgrade.
    base_stock = open(f"{w}/stock.xml").read().replace(
        "</SecFloatingFeatureSet>",
        "    <SEC_FLOATING_FEATURE_GALLERY_CONFIG_BEST_FACE_MODE>GENIMAGE</SEC_FLOATING_FEATURE_GALLERY_CONFIG_BEST_FACE_MODE>\n</SecFloatingFeatureSet>",
    )
    r_bad, _ = run_customize("UNKNOWN_FW", base_stock)
    assert r_bad.returncode != 0 and "Unsupported firmware" in r_bad.stderr, (r_bad.returncode, r_bad.stderr)
    for fw in expected_fws:
        r_ok, mdir = run_customize(fw, base_stock)
        assert r_ok.returncode == 0, (fw, r_ok.stdout, r_ok.stderr)
        assert not os.path.exists(f"{mdir}/targets"), fw
        assert fw in open(f"{mdir}/module.prop").read(), fw
        assert fw in open(f"{mdir}/features/live_blur.prop").read(), fw
        out_xml = open(f"{mdir}/system/etc/floating_feature.xml").read()
        assert "SEC_FLOATING_FEATURE_GALLERY_CONFIG_BEST_FACE_MODE" not in out_xml, fw
        assert os.path.exists(f"{mdir}/features/aod_wallpaper.prop"), fw
        if fw == "M366BXXU8CZJ5":
            assert os.path.exists(f"{mdir}/payload/system/etc/permissions/privapp-permissions-com.samsung.android.liveeffectservice.xml")
            assert os.path.exists(f"{mdir}/payload/system/etc/permissions/privapp-permissions-com.samsung.android.app.aodservice.xml")
            assert os.path.exists(f"{mdir}/features/whiteouts.tsv")
            assert "PhotoEditor 3.9.09.16\tPhotoEditor_3.9.09.16.apk\t" in open(f"{mdir}/features/apps.tsv").read()
P
ok "universal zip packs all 4 targets, direct APKMirror links, and auto-detects firmware in customize.sh"

# Firmware target build: overrides stock flags and firmware strings, uses unified blur lib and PhotoEditor 3.9.10.15.
sh "$W/repo/build.sh" --firmware A366BXXSDDZK4 --no-apks --out "$W/out3" >"$W/build.log" 2>&1 || { cat "$W/build.log"; die "--firmware A366BXXSDDZK4"; }
if sh "$W/repo/build.sh" --firmware UNKNOWN_FW --no-apks --out "$W/out3" >/dev/null 2>&1; then die "accepted unknown firmware"; fi
python3 - "$W" "$REPO" <<'P'
import glob, hashlib, sys, zipfile
w, repo = sys.argv[1], sys.argv[2]
zpath = glob.glob(f"{w}/out3/FlagshipLite-A366BXXSDDZK4-*-code-only.zip")[0]
with zipfile.ZipFile(zpath) as z:
    assert [n for n in z.namelist() if n.endswith((".apk", ".so"))] == [
        "payload/system/lib64/libcompiler_rt.so", "assets/apks/DexButton_1.0.apk", "payload/system/product/overlay/A36NotiHighlightsOverlay.apk"
    ]
    got_so = hashlib.sha256(z.read("payload/system/lib64/libcompiler_rt.so")).hexdigest()
    exp_so = hashlib.sha256(open(f"{repo}/native/prebuilt/libcompiler_rt.so", "rb").read()).hexdigest()
    assert got_so == exp_so, (got_so, exp_so)
    t = z.read("features/live_blur.prop").decode()
    assert "A366BXXSDDZK4" in t and "A366EXXUCDZIF" not in t, t
    assert "A366B" in z.read("module.prop").decode()
    assert "SEC_FLOATING_FEATURE_BATTERY_SUPPORT_BSOH_SETTINGS\textras\tset\tTRUE" in z.read("patch/feature_flags.tsv").decode()
    apps = z.read("features/apps.tsv").decode()
    assert "PhotoEditor 3.9.10.15\tPhotoEditor_3.9.10.15.apk\t" in apps
P
ok "--firmware A366BXXSDDZK4 packs unified blur lib, stock flags and PhotoEditor 3.9.10.15"

sh "$W/repo/build.sh" --firmware A366BXXUCDZIF --no-apks --out "$W/out3b" >"$W/build.log" 2>&1 || { cat "$W/build.log"; die "--firmware A366BXXUCDZIF"; }
python3 - "$W" "$REPO" <<'P'
import glob, hashlib, sys, zipfile
w, repo = sys.argv[1], sys.argv[2]
zpath = glob.glob(f"{w}/out3b/FlagshipLite-A366BXXUCDZIF-*-code-only.zip")[0]
with zipfile.ZipFile(zpath) as z:
    assert [n for n in z.namelist() if n.endswith((".apk", ".so"))] == [
        "payload/system/lib64/libcompiler_rt.so", "assets/apks/DexButton_1.0.apk", "payload/system/product/overlay/A36NotiHighlightsOverlay.apk"
    ]
    got_so = hashlib.sha256(z.read("payload/system/lib64/libcompiler_rt.so")).hexdigest()
    exp_so = hashlib.sha256(open(f"{repo}/native/prebuilt/libcompiler_rt.so", "rb").read()).hexdigest()
    assert got_so == exp_so, (got_so, exp_so)
    t = z.read("features/live_blur.prop").decode()
    assert "A366BXXUCDZIF" in t and "A366EXXUCDZIF" not in t, t
    assert "A366B" in z.read("module.prop").decode()
    assert "SEC_FLOATING_FEATURE_BATTERY_SUPPORT_BSOH_SETTINGS\textras\tset\tTRUE" in z.read("patch/feature_flags.tsv").decode()
    apps = z.read("features/apps.tsv").decode()
    assert "PhotoEditor 3.9.10.15\tPhotoEditor_3.9.10.15.apk\t" in apps
P
ok "--firmware A366BXXUCDZIF packs unified blur lib, stock flags and PhotoEditor 3.9.10.15"

# M36 target build: AODService_v80 + ClockPack whiteout, PhotoEditor 3.9.09.16, stock flags, unified blur lib, LiveEffectService.
sh "$W/repo/build.sh" --firmware M366BXXU8CZJ5 --no-apks --out "$W/out4" >"$W/build.log" 2>&1 || { cat "$W/build.log"; die "--firmware M366BXXU8CZJ5"; }
python3 - "$W" "$REPO" <<'P'
import glob, hashlib, json, os, subprocess, sys, zipfile
w, repo = sys.argv[1], sys.argv[2]
zpath = glob.glob(f"{w}/out4/FlagshipLite-M366BXXU8CZJ5-*-code-only.zip")[0]
with zipfile.ZipFile(zpath) as z:
    names = z.namelist()
    assert [n for n in names if n.endswith((".apk", ".so"))] == [
        "payload/system/lib64/libcompiler_rt.so", "assets/apks/DexButton_1.0.apk", "payload/system/product/overlay/A36NotiHighlightsOverlay.apk"
    ]
    got_so = hashlib.sha256(z.read("payload/system/lib64/libcompiler_rt.so")).hexdigest()
    exp_so = hashlib.sha256(open(f"{repo}/native/prebuilt/libcompiler_rt.so", "rb").read()).hexdigest()
    assert got_so == exp_so, (got_so, exp_so)
    t = z.read("features/live_blur.prop").decode()
    assert "M366BXXU8CZJ5" in t and "A366EXXUCDZIF" not in t, t
    mp = z.read("module.prop").decode()
    assert "id=a36_flagship_clean\n" in mp and "name=FlagshipLite\n" in mp and "M366B" in mp, mp
    feat_props = sorted(n for n in names if n.startswith("features/") and n.endswith(".prop") and not n.endswith(".system.prop"))
    assert "features/aod_wallpaper.prop" in feat_props and len(feat_props) == 15, feat_props
    ff_tsv = z.read("patch/feature_flags.tsv").decode()
    assert "SEC_FLOATING_FEATURE_FRAMEWORK_CONFIG_AOD_ITEM\taod_wallpaper\tremove\t" in ff_tsv
    assert "SEC_FLOATING_FEATURE_FRAMEWORK_CONFIG_CLOCKPACK_ITEM\taod_wallpaper\tset\tclockpackversion=7" in ff_tsv
    assert "SEC_FLOATING_FEATURE_LCD_SUPPORT_WIDE_COLOR_GAMUT\tlive_blur\tset\tTRUE" in ff_tsv
    assert "payload/system/etc/permissions/privapp-permissions-com.samsung.android.liveeffectservice.xml" in names
    assert "payload/system/etc/permissions/privapp-permissions-com.samsung.android.app.aodservice.xml" in names
    assert "system/priv-app/ClockPack_v80\taod_wallpaper" in z.read("features/whiteouts.tsv").decode()
    needs_m36 = z.read("features/needs.tsv").decode()
    assert "LiveEffectService 9.0.00.4" in needs_m36 and "AODService_v80 8.9.68.10" in needs_m36
    assert "PhotoEditor 3.9.09.16\tPhotoEditor_3.9.09.16.apk\t" in z.read("features/apps.tsv").decode()
    assert "umount=com.samsung.android.liveeffectservice" in z.read("features/camera_gallery.prop").decode()
    assert "umount=com.samsung.android.app.aodservice" in z.read("features/aod_wallpaper.prop").decode()
    m36mod = f"{w}/m36mod"
    z.extractall(m36mod)
# End-to-end a36ff apply on an M36-shaped stock XML (AOD_ITEM absent, WIDE_COLOR_GAMUT TRUE).
stock_lines = [l for l in open(f"{w}/stock.xml") if "SEC_FLOATING_FEATURE_FRAMEWORK_CONFIG_AOD_ITEM" not in l]
stock_lines.insert(-1, "    <SEC_FLOATING_FEATURE_LCD_SUPPORT_WIDE_COLOR_GAMUT>TRUE</SEC_FLOATING_FEATURE_LCD_SUPPORT_WIDE_COLOR_GAMUT>\n")
open(f"{w}/m36_stock.xml", "w").write("".join(stock_lines))
os.makedirs(f"{m36mod}/base", exist_ok=True)
subprocess.run(["sh", "-c", f"""
abort() {{ echo "$1" >&2; exit 1; }}
. "{m36mod}/lib/ff_patch.sh"
{{ printf 'KEY\\tACTION\\tVALUE\\n'; sed 1d "{m36mod}/patch/feature_flags.tsv" | cut -f 1,3,4; }} > "{m36mod}/base/reset.tsv"
ff_patch_file "{w}/m36_stock.xml" "{m36mod}/base/reset.tsv" "{m36mod}/base/floating_feature.xml" || exit 1
rm -f "{m36mod}/base/reset.tsv"
"""], check=True)
env = dict(os.environ, A36FF_NO_LABEL="1", A36FF_CONF_DIR=f"{w}/m36conf", A36FF_DOWNLOADS=f"{w}/empty_dl", A36FF_SHELL="1")
os.makedirs(f"{w}/empty_dl", exist_ok=True)
subprocess.run(["sh", f"{m36mod}/bin/a36ff", "apply"], env=env, check=True, stdout=subprocess.DEVNULL)
out_xml = open(f"{m36mod}/system/etc/floating_feature.xml").read()
assert "SEC_FLOATING_FEATURE_FRAMEWORK_CONFIG_AOD_ITEM" not in out_xml
assert "SEC_FLOATING_FEATURE_GALLERY_CONFIG_BEST_FACE_MODE" not in out_xml
assert "<SEC_FLOATING_FEATURE_LCD_CONFIG_AOD_FULLSCREEN>0</SEC_FLOATING_FEATURE_LCD_CONFIG_AOD_FULLSCREEN>" in out_xml
assert "<SEC_FLOATING_FEATURE_LCD_CONFIG_AOD_BRIGHTNESS_ANIMATION>0</SEC_FLOATING_FEATURE_LCD_CONFIG_AOD_BRIGHTNESS_ANIMATION>" in out_xml
assert "<SEC_FLOATING_FEATURE_LCD_SUPPORT_WIDE_COLOR_GAMUT>TRUE</SEC_FLOATING_FEATURE_LCD_SUPPORT_WIDE_COLOR_GAMUT>" in out_xml
j = json.loads(subprocess.check_output(["sh", f"{m36mod}/bin/a36ff", "json"], env=env, text=True))
fids = [f["id"] for f in j["features"]]
assert len(fids) == 15 and "aod_wallpaper" in fids, fids
# Alt hash allowlist check: wrong SHA-256 of matching size is rejected, allowlisted alt SHA-256 is accepted.
ssco_alt_data = b"A" * 17
ssco_alt_sha = hashlib.sha256(ssco_alt_data).hexdigest()
needs_p = f"{m36mod}/features/needs.tsv"
needs_txt = open(needs_p).read().splitlines()
for idx, line in enumerate(needs_txt):
    if line.startswith("system/priv-app/SemanticSearchCore/SemanticSearchCore.apk\t"):
        cols = line.split("\t")
        while len(cols) < 8:
            cols.append("")
        cols[7] = (cols[7] + " " if cols[7] else "") + f"{len(ssco_alt_data)}:{ssco_alt_sha}"
        needs_txt[idx] = "\t".join(cols)
open(needs_p, "w").write("\n".join(needs_txt) + "\n")
open(f"{w}/empty_dl/bad_ssco.apk", "wb").write(b"B" * len(ssco_alt_data))
bad_out = subprocess.check_output(["sh", f"{m36mod}/bin/a36ff", "import"], env=env, text=True)
assert "damaged or a different build" in bad_out and not os.path.exists(f"{m36mod}/payload/system/priv-app/SemanticSearchCore/SemanticSearchCore.apk")
open(f"{w}/empty_dl/good_alt_ssco.apk", "wb").write(ssco_alt_data)
j_alt = json.loads(subprocess.check_output(["sh", f"{m36mod}/bin/a36ff", "json"], env=env, text=True))
nl = [f for f in j_alt["features"] if f["id"] == "nl_search"][0]
assert any(x["name"].startswith("SemanticSearchCore") and x["found"] for x in nl["files"]), nl["files"]
good_out = subprocess.check_output(["sh", f"{m36mod}/bin/a36ff", "import"], env=env, text=True)
assert "Added SemanticSearchCore" in good_out and os.path.exists(f"{m36mod}/payload/system/priv-app/SemanticSearchCore/SemanticSearchCore.apk")
subprocess.run(["sh", f"{m36mod}/bin/a36ff", "off", "live_blur"], env=env, check=True, stdout=subprocess.DEVNULL)
out_xml2 = open(f"{m36mod}/system/etc/floating_feature.xml").read()
assert "<SEC_FLOATING_FEATURE_LCD_SUPPORT_WIDE_COLOR_GAMUT>TRUE</SEC_FLOATING_FEATURE_LCD_SUPPORT_WIDE_COLOR_GAMUT>" in out_xml2
assert "SEC_FLOATING_FEATURE_GRAPHICS_SUPPORT_3D_SURFACE_TRANSITION_FLAG" not in out_xml2
P
ok "--firmware M366BXXU8CZJ5 builds cleanly with M36 name, LiveEffectService, alt hashes and stock flags"

# M36 AOD target build: whiteout ClockPack_v80, auto-disable/re-enable com.samsung.android.app.clockpack.
sh "$W/repo/build.sh" --firmware M366BXXU8CZJ5-aod --no-apks --out "$W/out5" >"$W/build.log" 2>&1 || { cat "$W/build.log"; die "--firmware M366BXXU8CZJ5-aod"; }
python3 - "$W" <<'P'
import glob, os, subprocess, sys, zipfile
w = sys.argv[1]
zpath = glob.glob(f"{w}/out5/FlagshipLite-M36-M366BXXU8CZJ5-aod-*-code-only.zip")[0]
aodmod = f"{w}/m36aod"
with zipfile.ZipFile(zpath) as z:
    names = z.namelist()
    assert [n for n in names if n.endswith((".apk", ".so"))] == [
        "payload/system/lib64/libcompiler_rt.so", "assets/apks/DexButton_1.0.apk", "payload/system/product/overlay/A36NotiHighlightsOverlay.apk"
    ]
    assert "system/priv-app/ClockPack_v80\taod_wallpaper" in z.read("features/whiteouts.tsv").decode()
    assert "AODService_v80.apk" in z.read("features/needs.tsv").decode()
    z.extractall(aodmod)

os.makedirs(f"{aodmod}/base", exist_ok=True)
os.makedirs(f"{w}/aodbin", exist_ok=True)
os.makedirs(f"{w}/aod_dl", exist_ok=True)
subprocess.run(["sh", "-c", f"""
abort() {{ echo "$1" >&2; exit 1; }}
. "{aodmod}/lib/ff_patch.sh"
{{ printf 'KEY\\tACTION\\tVALUE\\n'; sed 1d "{aodmod}/patch/feature_flags.tsv" | cut -f 1,3,4; }} > "{aodmod}/base/reset.tsv"
ff_patch_file "{w}/m36_stock.xml" "{aodmod}/base/reset.tsv" "{aodmod}/base/floating_feature.xml" || exit 1
rm -f "{aodmod}/base/reset.tsv"
"""], check=True)

cp_state = f"{w}/cp_state"
calls = f"{w}/aod_calls"
open(cp_state, "w").write("enabled\n")
open(calls, "w").write("")
with open(f"{w}/aodbin/pm", "w") as f:
    f.write(f"""#!/bin/sh
echo "pm $*" >> "{calls}"
S=$(cat "{cp_state}")
case "$*" in
  "list packages -d --user 0 com.samsung.android.app.clockpack") [ "$S" = disabled ] && echo package:com.samsung.android.app.clockpack ;;
  "list packages --user 0 com.samsung.android.app.clockpack") echo package:com.samsung.android.app.clockpack ;;
  "disable-user --user 0 com.samsung.android.app.clockpack") [ "$S" = stuck ] && exit 1; echo disabled > "{cp_state}" ;;
  "enable --user 0 com.samsung.android.app.clockpack") [ "$S" = stuck ] && exit 1; echo enabled > "{cp_state}" ;;
esac
exit 0
""")
with open(f"{w}/aodbin/am", "w") as f:
    f.write(f'#!/bin/sh\necho "am $*" >> "{calls}"\n')
os.chmod(f"{w}/aodbin/pm", 0o755)
os.chmod(f"{w}/aodbin/am", 0o755)

env = dict(
    os.environ,
    PATH=f"{w}/aodbin:" + os.environ["PATH"],
    A36FF_NO_LABEL="1",
    A36FF_FLUSH_WAIT="0",
    A36FF_CONF_DIR=f"{w}/aodconf",
    A36FF_DOWNLOADS=f"{w}/aod_dl",
    A36FF_SHELL="1",
)
# 1. AODService APK missing -> aod_wallpaper is in wait state -> ClockPack stays enabled.
subprocess.run(["sh", f"{aodmod}/bin/a36ff", "apply"], env=env, check=True, stdout=subprocess.DEVNULL)
assert open(cp_state).read().strip() == "enabled"
assert "disable-user" not in open(calls).read()

# 2. Place AODService APK -> aod_wallpaper becomes active -> ClockPack is disabled.
os.makedirs(f"{aodmod}/payload/system/priv-app/AODService_v80", exist_ok=True)
open(f"{aodmod}/payload/system/priv-app/AODService_v80/AODService_v80.apk", "wb").write(b"aod")
subprocess.run(["sh", f"{aodmod}/bin/a36ff", "apply"], env=env, check=True, stdout=subprocess.DEVNULL)
assert open(cp_state).read().strip() == "disabled"
assert "pm disable-user --user 0 com.samsung.android.app.clockpack" in open(calls).read()
assert "SEC_FLOATING_FEATURE_GALLERY_CONFIG_BEST_FACE_MODE" not in open(f"{aodmod}/system/etc/floating_feature.xml").read()

# 3. Re-running apply while already disabled is a no-op for ClockPack.
open(calls, "w").write("")
subprocess.run(["sh", f"{aodmod}/bin/a36ff", "apply"], env=env, check=True, stdout=subprocess.DEVNULL)
assert "disable-user" not in open(calls).read()

# 4. Turning aod_wallpaper off re-enables ClockPack.
subprocess.run(["sh", f"{aodmod}/bin/a36ff", "off", "aod_wallpaper"], env=env, check=True, stdout=subprocess.DEVNULL)
assert open(cp_state).read().strip() == "enabled"
assert "pm enable --user 0 com.samsung.android.app.clockpack" in open(calls).read()

# 5. A failed disable aborts without changing config or applied state.
open(cp_state, "w").write("stuck\n")
r = subprocess.run(["sh", f"{aodmod}/bin/a36ff", "on", "aod_wallpaper"], env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
assert r.returncode != 0
assert "aod_wallpaper=off" in open(f"{w}/aodconf/features.conf").read()
P
ok "--firmware M366BXXU8CZJ5-aod disables ClockPack when AOD is on and re-enables it when off"

# --- 2. Reference: what 1.11.3 puts on the phone, with our blur file ---------------------------
cat > "$W/ref.sh" <<'T'
abort() { echo "$1" >&2; exit 1; }
. "$1/repo/module/lib/ff_patch.sh"
ff_patch_file "$1/stock.xml" "$1/repo/patch/floating_feature.patch.tsv" "$1/ref.xml"
T
sh "$W/ref.sh" "$W"
python3 - "$W" <<'P'
import json, sys
w = sys.argv[1]
m = json.load(open(f"{w}/repo/manifest.json"))
p = [e.get("module_path") or e["path"] for e in m["apks"] if not e.get("optional")]
p += [e["path"] for k in ("mediasearch_libs", "generated_xmls", "own") for e in m[k]]
open(f"{w}/ref.files", "w").write("".join(x + "\n" for x in sorted(p + ["system/etc/floating_feature.xml"]) if x.startswith("system/")))
P

cat > "$W/compare.py" <<'P'
# compare.py <work> <module> <on features...>: is the built module exactly right?
import json, os, re, sys
w, mod, on = sys.argv[1], sys.argv[2], set(sys.argv[3:])
kv = lambda p: re.findall(r"<(SEC_\w+)>([^<]*)</\1>", open(p).read())
got = kv(f"{mod}/system/etc/floating_feature.xml")
assert len(got) == len(dict(got)), "duplicate keys"
stock, ref = dict(kv(f"{w}/stock.xml")), dict(kv(f"{w}/ref.xml"))
want = dict(stock)
for l in open(f"{w}/repo/patch/feature_flags.tsv").read().splitlines()[1:]:
    k, f = l.split("\t")[:2]
    if f in on:
        want.pop(k, None)
        if k in ref: want[k] = ref[k]
assert dict(got) == want, set(want.items()) ^ set(got)
fmap = dict(l.split("\t") for l in open(f"{mod}/features/files.tsv").read().splitlines())
exp = {p for p, f in fmap.items() if f in on and p.startswith("system/")} | {"system/etc/floating_feature.xml"}
have = {os.path.relpath(os.path.join(r, f), mod) for r, _, fs in os.walk(f"{mod}/system") for f in fs}
assert have == exp, have ^ exp
for p in have - {"system/etc/floating_feature.xml"}:
    assert open(f"{mod}/{p}", "rb").read() == open(f"{mod}/payload/{p}", "rb").read(), p
assert bool(open(f"{mod}/system.prop").read()) == ("live_blur" in on), "system.prop"
json.loads(os.popen(f"A36FF_CONF_DIR={mod}/../../conf sh {mod}/bin/a36ff json").read())
P

# --- 3. Run the same checks in every shell we have -------------------------
suite() {
  SH=$1; NAME=$2; R="$W/run-$NAME"; M="$R/modules/a36_flagship_clean"; CALLS="$R/calls"
  mkdir -p "$M" "$R/bin" "$R/sys"
  python3 -c 'import sys,zipfile; zipfile.ZipFile(sys.argv[1]).extractall(sys.argv[2])' "$ZIP" "$M"
  : > "$CALLS"; echo enabled > "$R/ss"; echo enabled > "$R/upd-so"; echo enabled > "$R/upd-dm"; echo boot-1 > "$R/boot"
  cat > "$R/bin/pm" <<T
#!/bin/sh
echo "pm \$*" >> "$CALLS"
S=\$(cat "$R/ss")
SO=\$(cat "$R/upd-so")
DM=\$(cat "$R/upd-dm")
case "\$*" in
  "list packages -d --user 0 com.sec.android.soagent") [ "\$SO" = disabled ] && echo package:com.sec.android.soagent ;;
  "list packages -d --user 0 com.wssyncmldm") [ "\$DM" = disabled ] && echo package:com.wssyncmldm ;;
  "list packages --user 0 com.sec.android.soagent") echo package:com.sec.android.soagent ;;
  "list packages --user 0 com.wssyncmldm") echo package:com.wssyncmldm ;;
  "disable-user --user 0 com.sec.android.soagent") [ "\$SO" = stuck ] && exit 1; echo disabled > "$R/upd-so" ;;
  "disable-user --user 0 com.wssyncmldm") [ "\$DM" = stuck ] && exit 1; echo disabled > "$R/upd-dm" ;;
  "enable --user 0 com.sec.android.soagent") [ "\$SO" = stuck ] && exit 1; echo enabled > "$R/upd-so" ;;
  "enable --user 0 com.wssyncmldm") [ "\$DM" = stuck ] && exit 1; echo enabled > "$R/upd-dm" ;;
  "list packages -d"*) [ "\$S" = disabled ] && echo package:com.samsung.android.smartsuggestions ;;
  "list packages -s com.samsung.android.offline"*|"list packages -s io.github.tarnishedaf.dexbutton"|"list packages -s com.samsung.android.app.sketchbook"|"list packages -s com.samsung.android.vision.model") ;;
  "list packages -s"*) echo "package:\$4" ;;
  "path com.sec.android.mimage.photoretouching") cat "$R/pe-path" 2>/dev/null || echo "package:/data/app/PhotoEditor/base.apk" ;;
  "install "*) N=\$(wc -c | tr -d ' '); [ "\$N" = "\$4" ] || exit 1; echo "\$N" > "$R/app-size" ;;
  "list packages"*) echo package:com.samsung.android.smartsuggestions ;;
  disable-user*) [ "\$S" = stuck ] && exit 1; echo disabled > "$R/ss" ;;
esac
exit 0
T
  for t in am cmd; do printf '#!/bin/sh\necho "%s $*" >> "%s"\n' $t "$CALLS" > "$R/bin/$t"; done
  printf '#!/bin/sh\necho "    versionCode=$(cat "%s/code-$2" 2>/dev/null) minSdk=33"\n' "$R" > "$R/bin/dumpsys"
  chmod +x "$R/bin/pm" "$R/bin/am" "$R/bin/cmd" "$R/bin/dumpsys"
  mkdir -p "$R/dl"
  ff() {
    PATH="$R/bin:$PATH" A36FF_SHELL=1 A36FF_NO_LABEL=1 A36FF_FLUSH_WAIT=0 A36FF_BOOT_ID="$R/boot" \
      A36FF_CONF_DIR="$R/conf" A36FF_SYSROOT="$R/sys" A36FF_DOWNLOADS="$R/dl" A36FF_DATA="$R" $SH "$M/bin/a36ff" "$@"
  }
  check() { python3 "$W/compare.py" "$W" "$M" "$@"; }

  # Base file as customize.sh makes it, from an already patched live file.
  mkdir -p "$M/base"
  { printf 'KEY\tACTION\tVALUE\n'; sed 1d "$M/patch/feature_flags.tsv" | cut -f 1,3,4; } > "$R/reset.tsv"
  # shellcheck disable=SC2016
  $SH -c 'abort() { echo "$1" >&2; exit 1; }; . "$1/lib/ff_patch.sh"; ff_patch_file "$2" "$3" "$1/base/floating_feature.xml"' \
    x "$M" "$W/ref.xml" "$R/reset.tsv"
  python3 - "$W/stock.xml" "$M/base/floating_feature.xml" <<'P'
import re, sys
a, b = (dict(re.findall(r"<(SEC_\w+)>([^<]*)</\1>", open(p).read())) for p in sys.argv[1:])
assert a == b, set(a.items()) ^ set(b.items())
P
  ok "$NAME: stock flags are recovered from a file that is already patched"

  ALL=$(ls "$M/features" | sed -n 's/\.prop$//p' | grep -v '\.system$' | tr '\n' ' ')
  ff apply >/dev/null
  check $ALL
  (cd "$M" && find system -type f | sort) | cmp - "$W/ref.files"
  python3 - "$W/ref.xml" "$M/system/etc/floating_feature.xml" <<'P'
import re, sys
a, b = (dict(re.findall(r"<(SEC_\w+)>([^<]*)</\1>", open(p).read())) for p in sys.argv[1:])
assert a == b
P
  cmp "$M/system.prop" "$REPO/module/features/live_blur.system.prop"
  grep -q disable-user "$CALLS" && die "$NAME: default apply disabled an app"
  ok "$NAME: everything on equals 1.11.3 (flags, files, system.prop)"

  for f in $ALL; do
    rest=$(echo " $ALL" | sed "s/ $f / /")
    ff off "$f" >/dev/null; check $rest
    ff on "$f" >/dev/null; check $ALL
  done
  ok "$NAME: each feature off, then on again"

  # shellcheck disable=SC2086
  ff off $ALL >/dev/null; check
  for f in $ALL; do ff on "$f" >/dev/null; check "$f"; ff off "$f" >/dev/null; done
  ok "$NAME: all off, and each feature on alone"

  echo enabled > "$R/ss"; ff on now_brief >/dev/null
  ff off now_brief >/dev/null
  [ "$(cat "$R/ss")" = disabled ] || die "$NAME: Smart Suggestions left enabled"
  echo enabled > "$R/ss"; ff on now_brief >/dev/null
  echo stuck > "$R/ss"
  if ff off now_brief >/dev/null 2>&1; then die "$NAME: ignored a failed disable"; fi
  check now_brief
  grep -q '^now_brief=on$' "$R/conf/features.conf" || die "$NAME: failed apply changed the config"
  ok "$NAME: Now Brief off disables Smart Suggestions first; a failure changes nothing"

  mv "$M/payload/system/priv-app/HWResourceShare/HWResourceShare.apk" "$R/x"
  ff on camera_share | grep -q '^Waiting: Camera Share' || die "$NAME: missing file not reported"
  check now_brief; ff list | grep -q '^camera_share  *wait' || die "$NAME: wait state"
  ff off camera_share >/dev/null
  mv "$R/x" "$M/payload/system/priv-app/HWResourceShare/HWResourceShare.apk"; mv "$M/patch/feature_flags.tsv" "$R/x"
  if ff on extras >/dev/null 2>&1; then die "$NAME: ignored a failed build"; fi
  mv "$R/x" "$M/patch/feature_flags.tsv"; check now_brief
  [ ! -e "$M/.build" ] && [ ! -e "$M/.lock" ] || die "$NAME: leftovers"
  if ff on nonsense >/dev/null 2>&1; then die "$NAME: accepted an unknown feature"; fi
  if ff apply animations=maybe >/dev/null 2>&1; then die "$NAME: accepted a bad value"; fi
  ok "$NAME: a broken build or bad name leaves the module as it was"

  before=$(ls "$M/.old" | wc -l); echo boot-2 > "$R/boot"
  ff booted; [ "$before" -gt 0 ] && [ -z "$(ls "$M/.old")" ] || die "$NAME: old folders"
  ff list | grep -q 'Soft reboot needed' && die "$NAME: reboot flag stuck"
  ff on animations >/dev/null; [ "$(ls "$M/.old")" = boot-2.0 ] || die "$NAME: live folder not kept"
  ff list | grep -q 'Soft reboot needed' || die "$NAME: reboot flag missing"
  ok "$NAME: folders that may be mounted are kept until the next full boot"

  cp -r "$M/system" "$R/sys/"; ff check >/dev/null || die "$NAME: check"
  mkdir -p "$R/sys/system/lib64"; cp "$M/payload/system/lib64/libcompiler_rt.so" "$R/sys/system/lib64/"
  if ff check > "$R/c"; then die "$NAME: check missed a leftover"; fi
  grep -q 'LEFTOVER system/lib64/libcompiler_rt.so' "$R/c" || die "$NAME: check"
  ok "$NAME: check finds files that should not be there"

  # Apps in /data. The model is not bundled, so it must come from Download.
  PE=com.sec.android.mimage.photoretouching; LM=com.samsung.android.offline.languagemodel; DB=io.github.tarnishedaf.dexbutton; CS=com.samsung.android.app.sketchbook; VM=com.samsung.android.vision.model
  # shellcheck disable=SC2086
  ff on $ALL >/dev/null; rm -f "$M/.remove"; mv "$CALLS" "$CALLS.apps"; : > "$CALLS"
  if ff apps > "$R/a"; then die "$NAME: missing model not reported"; fi
  grep -q '^Installed PhotoEditor' "$R/a" && grep -q '^OfflineLanguageModel.*is not installed' "$R/a" || die "$NAME: apps"
  LMF=$(ls "$W"/out/OfflineLanguageModel*.apk)
  tr 'a-z' 'b-za' < "$LMF" > "$R/dl/bad.apk"
  if ff install offline_llm > "$R/a"; then die "$NAME: installed a damaged file"; fi
  grep -q 'damaged' "$R/a" || die "$NAME: damaged file message"
  rm "$R/dl/bad.apk"; cp "$LMF" "$R/dl/renamed (1).apk"
  ff install offline_llm | grep -q '^Installed OfflineLanguageModel' || die "$NAME: install from Download"
  [ "$(cat "$R/app-size")" = "$(wc -c < "$LMF" | tr -d ' ')" ] || die "$NAME: wrong file installed"
  grep -q "^cmd statusbar add-tile $DB/.DexTile" "$CALLS" || die "$NAME: DeX button not added"
  echo 391015100 > "$R/code-$PE"; echo 1 > "$R/code-$DB"; echo 400119000 > "$R/code-$LM"; echo 137906300 > "$R/code-$CS"; echo 300212310 > "$R/code-$VM"; : > "$CALLS"
  ff apps; grep -q '^pm install' "$CALLS" && die "$NAME: reinstalled a current app"
  ok "$NAME: apps install once, by size and checksum, under any file name"

  ff off photo_assist offline_llm >/dev/null
  grep -q '^pm uninstall' "$CALLS" && die "$NAME: removed an app before the reboot"
  ff on photo_assist >/dev/null; ff apps >/dev/null
  grep '^pm uninstall' "$CALLS" > "$R/a" || true
  echo "pm uninstall $LM" | cmp - "$R/a" || die "$NAME: wrong removal"
  : > "$CALLS"; ff apps; grep -q '^pm uninstall' "$CALLS" && die "$NAME: removed an app twice"
  ff off photo_assist >/dev/null; ff apps >/dev/null
  grep -Fxq "pm uninstall-system-updates $PE" "$CALLS" || die "$NAME: Photo Editor not reverted"
  ok "$NAME: turning a feature off removes only its own app, after the reboot, once"
  mv "$CALLS.apps" "$CALLS"

  # A zip without Samsung files, filled from Download.
  FULL=$M; M="$R/two/modules/a36_flagship_clean"; mkdir -p "$M"; rm -rf "$R/conf" "$R/dl"; mkdir -p "$R/dl/sub"
  python3 -c 'import sys,zipfile; zipfile.ZipFile(sys.argv[1]).extractall(sys.argv[2])' "$W"/out2/*code-only.zip "$M"
  mkdir -p "$M/base"; cp "$FULL/base/floating_feature.xml" "$M/base/"
  FREE="animations aod_wallpaper camera_gallery creative_studio dex extras live_blur offline_llm photo_assist weather_wallpaper"
  echo enabled > "$R/ss"
  : > "$CALLS"; ff apply | grep -q '^Waiting: Galaxy AI core' || die "$NAME: waiting not reported"
  # shellcheck disable=SC2086
  check $FREE
  [ ! -e "$M/.remove" ] || die "$NAME: missing files planned an app removal"
  [ "$(ff files | grep -c 'https://www.apkmirror.com')" = 6 ] || die "$NAME: download pages"
  i=0; for f in "$W"/in/*; do i=$((i + 1)); cp "$f" "$R/dl/sub/file ($i)"; done
  AI=$(awk -F '\t' '$5 ~ /^SamsungAiCore/ { print $4 }' "$M/features/needs.tsv")
  for f in "$R"/dl/sub/*; do
    case "$(sha256sum "$f")" in *"$AI"*) mv "$f" "$R/ai"; tr 'a-z' 'b-za' < "$R/ai" > "$f" ;; esac
  done
  ff import > "$R/a"; grep -q 'SamsungAiCore.*damaged' "$R/a" || die "$NAME: damaged APK accepted"
  # shellcheck disable=SC2046
  check $(echo "$ALL" | sed 's/galaxy_ai_core//')
  mv "$R/ai" "$R/dl/ai.apk"; ff import >/dev/null; check $ALL
  (cd "$M" && find system payload -type f ! -name '*.part' | sort) > "$R/a"
  (cd "$FULL" && ff_sys=$(cat "$W/ref.files") && printf '%s\n' "$ff_sys"; cd "$FULL" && find payload -type f) | sort | cmp - "$R/a" \
    || die "$NAME: imported module differs from the full one"
  ok "$NAME: a code-only zip works alone, and equals the full one once files are in Download"

  rm -rf "$R/dl"; mkdir "$R/dl"; OLD=$M; M="$R/two/modules_update/a36_flagship_clean"; mkdir -p "$M"
  python3 -c 'import sys,zipfile; zipfile.ZipFile(sys.argv[1]).extractall(sys.argv[2])' "$W"/out2/*code-only.zip "$M"
  mkdir -p "$M/base"; cp "$OLD/base/floating_feature.xml" "$M/base/"
  ff apply >/dev/null; check $ALL
  rm -rf "$M/payload" "$M/system" "$OLD/payload"
  python3 -c 'import sys,zipfile; zipfile.ZipFile(sys.argv[1]).extractall(sys.argv[2])' "$W"/out2/*code-only.zip "$M"
  ff apply >/dev/null; check $ALL
  ok "$NAME: updating reuses the files already installed, also from version 1.x"

  if grep -Ev '^(am force-stop|pm (list packages|disable-user --user 0)) ?.*com.samsung.android.smartsuggestions$' "$CALLS"; then
    die "$NAME: unexpected package command"
  fi
  ok "$NAME: switching features runs no other package command"

  # Software updates blocker (blocked by default via updates init, instant toggle, remembers user choice).
  [ "$(ff updates status)" = "allowed" ] || die "$NAME: initial updates status"
  ff json | grep -q '"updates":"allowed"' || die "$NAME: json updates allowed"
  ff updates init >/dev/null || die "$NAME: updates init default block"
  [ "$(ff updates status)" = "blocked" ] || die "$NAME: updates init did not block by default"
  [ "$(cat "$R/upd-so")" = "disabled" ] && [ "$(cat "$R/upd-dm")" = "disabled" ] || die "$NAME: updater pkgs not disabled by init"
  ff json | grep -q '"updates":"blocked"' || die "$NAME: json updates blocked"
  echo enabled > "$R/upd-so"
  [ "$(ff updates status)" = "partial" ] || die "$NAME: updates partial status"
  ff updates allow >/dev/null || die "$NAME: updates allow"
  [ "$(ff updates status)" = "allowed" ] || die "$NAME: updates re-enabled status"
  [ "$(cat "$R/upd-so")" = "enabled" ] && [ "$(cat "$R/upd-dm")" = "enabled" ] || die "$NAME: updater pkgs not enabled"
  ff updates init >/dev/null || die "$NAME: updates init after allow"
  [ "$(ff updates status)" = "allowed" ] || die "$NAME: updates init overrode user allow choice"
  ff updates block >/dev/null || die "$NAME: updates block"
  [ "$(ff updates status)" = "blocked" ] || die "$NAME: updates blocked status"
  echo enabled > "$R/upd-so"; echo enabled > "$R/upd-dm"
  echo stuck > "$R/upd-dm"
  if ff updates block >/dev/null 2>&1; then die "$NAME: updates block ignored failure"; fi
  echo enabled > "$R/upd-dm"
  ok "$NAME: software updates blocker defaults to blocked, respects user allow, and toggles both packages"

  # Samsung DeX: the picker first, then the touchpad once a screen is connected.
  mv "$R/bin/dumpsys" "$R/bin/dumpsys.apps"
  printf '#!/bin/sh\ncat "%s/display"\n' "$R" > "$R/bin/dumpsys"; chmod +x "$R/bin/dumpsys"
  echo '    mBaseDisplayInfo=DisplayInfo{"TV", displayId 6, FLAG_WIFI_DISPLAY}' > "$R/display"
  export A36FF_DEX_POLL=0.1 A36FF_DEX_SETTLE=0
  rm -f "$M/.booted"; ff dex >/dev/null 2>&1 && die "$NAME: DeX opened while it is off"
  ff booted; : > "$CALLS"
  ff dex touchpad 2>/dev/null && die "$NAME: touchpad opened without a DeX screen"
  ff dex >/dev/null; sleep 0.5
  [ "$(grep -c . "$CALLS")" = 1 ] && grep -q ConnectivityDialogHostActivity "$CALLS" || die "$NAME: DeX picker"
  echo '    mBaseDisplayInfo=DisplayInfo{"TV", displayId 7, FLAG_WIRELESS_DEX_DISPLAY}' > "$R/display"
  i=0; while [ "$i" -lt 50 ] && ! grep -q TouchpadActivity "$CALLS"; do sleep 0.1; i=$((i + 1)); done
  ff dex touchpad
  [ "$(grep -c TouchpadActivity "$CALLS")" = 2 ] || die "$NAME: DeX touchpad"
  mv "$R/bin/dumpsys.apps" "$R/bin/dumpsys"
  ok "$NAME: DeX opens the picker, then the touchpad once a screen is connected"

  # Safe uninstall: disables Smart Suggestions, re-enables updates, removes/reverts all 3 /data apps, marks remove.
  echo enabled > "$R/ss"
  echo disabled > "$R/upd-so"; echo disabled > "$R/upd-dm"
  echo 391015100 > "$R/code-$PE"; echo 1 > "$R/code-$DB"; echo 400119000 > "$R/code-$LM"; echo 137906300 > "$R/code-$CS"; echo 300212310 > "$R/code-$VM"
  : > "$CALLS"
  ff json | grep -q '"removing":false' || die "$NAME: json removing before uninstall"
  ff uninstall > "$R/uninst.out" || die "$NAME: uninstall failed"
  [ "$(cat "$R/ss")" = disabled ] || die "$NAME: uninstall left Smart Suggestions enabled"
  [ "$(cat "$R/upd-so")" = enabled ] && [ "$(cat "$R/upd-dm")" = enabled ] || die "$NAME: uninstall left updates blocked"
  grep -Fxq "pm uninstall $DB" "$CALLS" || die "$NAME: uninstall missed DeX Button"
  grep -Fxq "pm uninstall $LM" "$CALLS" || die "$NAME: uninstall missed OfflineLanguageModel"
  grep -Fxq "pm uninstall $CS" "$CALLS" || die "$NAME: uninstall missed CreativeStudio"
  grep -Fxq "pm uninstall $VM" "$CALLS" || die "$NAME: uninstall missed VisionModel"
  grep -Fxq "pm uninstall-system-updates $PE" "$CALLS" || die "$NAME: uninstall missed PhotoEditor revert"
  echo "package:/system/priv-app/PhotoEditor_Full/PhotoEditor_Full.apk" > "$R/pe-path"
  : > "$CALLS"
  ff uninstall | grep -q "already at its stock version" || die "$NAME: stock PhotoEditor not recognized"
  grep -q "pm uninstall-system-updates $PE" "$CALLS" && die "$NAME: called uninstall-system-updates on stock PhotoEditor"
  grep -q 'pm clear' "$CALLS" && die "$NAME: uninstall ran pm clear"
  [ ! -e "$R/conf" ] || die "$NAME: uninstall left config dir"
  [ -f "$M/remove" ] || die "$NAME: uninstall did not create remove flag"
  ff json | grep -q '"removing":true' || die "$NAME: json removing after uninstall"
  ok "$NAME: uninstall cleans apps, disables Smart Suggestions, re-enables updates and marks removal"
}

# The shells run side by side; each works in its own folder.
PIDS=""
run() { if command -v "${1%% *}" >/dev/null; then suite "$1" "$2" > "$W/log-$2" 2>&1 & PIDS="$PIDS $!:$2"; fi; }
run sh sh
run "busybox sh" busybox
run mksh mksh
BAD=0
for p in $PIDS; do
  wait "${p%%:*}" || BAD=1
  cat "$W/log-${p#*:}"
done
[ "$BAD" = 0 ] || die "see above"

grep -h '^[a-z]*=' "$REPO"/module/features/*[!m].prop 2>/dev/null | grep '["\\]' && die "quotes in a feature file"
printf 'All %s checks passed.\n' "$((PASS + $(cat "$W"/log-* | grep -c '^\[PASS\]')))"
