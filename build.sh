#!/bin/sh
# Assemble a flashable FlagshipLite-A36 KernelSU module zip from user-supplied
# Samsung APKs, verifying every file against manifest.json before packaging.
#
# manifest.json Schema (schema_version = 2):
#   - apkmirror: map of package -> APKMirror filename/variant metadata
#   - apks (8): user-supplied APKs verified by package, versionCode, size,
#       sha256, and apksigner signing_cert_sha256; written to module_path
#   - mediasearch_libs (4): .so libraries extracted directly from
#       lib/arm64-v8a/ inside the verified MediaSearch APK and checked by
#       size and sha256
#   - generated_xmls (10): XML configs in AOSP formats: 4 from the verified
#       APKs using aapt2/aapt, 6 from lists in the manifest
#   - own: files built from this repo (native/), verified by size and sha256
#
# Dependencies (Linux):
#   - POSIX sh
#   - python3 (3.8+; uses json, hashlib, zipfile with allowZip64=True, xml.etree)
#   - aapt2 or aapt (from Android SDK build-tools / Debian pkg)
#   - apksigner (preferred) or openssl (fallback for JAR v1 certs only)
#
# Usage:
#   ./build.sh --apks <dir> --out <dir> [--firmware <fw>] [--force]
#   ./build.sh --no-apks --out <dir> [--firmware <fw>] [--force]
#
# Output (in --out): FlagshipLite-A36-<version>.zip, plus the optional
# OfflineLanguageModel APK copied unchanged next to it (it is not packed into
# the zip), and SHA256SUMS covering both files.

set -eu

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
MANIFEST="$SCRIPT_DIR/manifest.json"
MODULE_DIR="$SCRIPT_DIR/module"
PATCH_FILE="$SCRIPT_DIR/patch/floating_feature.patch.tsv"
FLAGS_FILE="$SCRIPT_DIR/patch/feature_flags.tsv"

APKS_DIR=""
OUT_DIR=""
FIRMWARE=""
TARGET_FILE=""
FORCE=0
NO_APKS=0

usage() {
  cat <<'EOF'
Usage: ./build.sh --apks <dir> --out <dir> [--firmware <fw>] [--force]
       ./build.sh --no-apks --out <dir> [--firmware <fw>] [--force]

Options:
  --apks <dir>          Directory searched recursively for the 8 Samsung APKs
                        (matched by package name + versionCode via aapt2/aapt).
                        The OfflineLanguageModel APK is optional: if present it
                        is verified and copied unchanged into --out next to the
                        zip (not packed into it); if missing, the zip is still
                        built and a notice is printed.
  --out <dir>           Output directory: module zip, optional separate APK and
                        SHA256SUMS
  --firmware <fw>       Build for one firmware target (targets/<fw>.json).
                        Omit to build the universal zip for all targets.
  --no-apks             Pack no APKs. The module offers a download button for
                        each one and takes them from the Download folder.
                        The zip then holds no Samsung files.
  --force, -f           Overwrite existing output files if present
  --help, -h            Show this help message
EOF
}

die() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --apks)
      [ "$#" -ge 2 ] || die "--apks requires an argument"
      APKS_DIR="$2"
      shift 2
      ;;
    --apks=*)
      APKS_DIR="${1#--apks=}"
      shift
      ;;
    --upstream|--upstream=*)
      printf 'ERROR: --upstream: removed; see README (Supplying External Inputs)\n' >&2
      exit 2
      ;;
    --out)
      [ "$#" -ge 2 ] || die "--out requires an argument"
      OUT_DIR="$2"
      shift 2
      ;;
    --out=*)
      OUT_DIR="${1#--out=}"
      shift
      ;;
    --firmware)
      [ "$#" -ge 2 ] || die "--firmware requires an argument"
      FIRMWARE="$2"
      shift 2
      ;;
    --firmware=*)
      FIRMWARE="${1#--firmware=}"
      shift
      ;;
    --no-apks)
      NO_APKS=1
      shift
      ;;
    --force|-f|--overwrite)
      FORCE=1
      shift
      ;;
    --help|-h)
      usage
      exit 0
      ;;
    *)
      usage >&2
      die "Unknown option: $1"
      ;;
  esac
done

if [ "$NO_APKS" -eq 1 ]; then
  [ -z "$APKS_DIR" ] || die "--apks and --no-apks cannot be used together"
else
  [ -n "$APKS_DIR" ] || { usage >&2; die "Missing --apks <dir>"; }
  [ -d "$APKS_DIR" ] || die "--apks directory does not exist: $APKS_DIR"
fi
[ -n "$OUT_DIR" ] || { usage >&2; die "Missing --out <dir>"; }

[ -f "$MANIFEST" ] || die "Missing manifest.json at: $MANIFEST"
[ -d "$MODULE_DIR" ] || die "Missing module directory at: $MODULE_DIR"
[ -f "$PATCH_FILE" ] || die "Missing patch file at: $PATCH_FILE"
[ -f "$FLAGS_FILE" ] || die "Missing feature flag map at: $FLAGS_FILE"

if [ -n "$FIRMWARE" ]; then
  TARGET_FILE="$SCRIPT_DIR/targets/${FIRMWARE}.json"
  [ -f "$TARGET_FILE" ] || die "Unknown firmware target '$FIRMWARE' (missing $TARGET_FILE)"
fi

command -v python3 >/dev/null 2>&1 || die "Required dependency missing: python3"

AAPT_BIN=""
CERT_TOOL=""
if [ "$NO_APKS" -eq 0 ]; then
if command -v aapt2 >/dev/null 2>&1; then
  AAPT_BIN="aapt2"
elif command -v aapt >/dev/null 2>&1; then
  AAPT_BIN="aapt"
else
  die "Required dependency missing: aapt2 or aapt"
fi

if command -v apksigner >/dev/null 2>&1; then
  CERT_TOOL="apksigner"
elif command -v openssl >/dev/null 2>&1; then
  CERT_TOOL="openssl"
else
  die "Required dependency missing: apksigner (or openssl)"
fi
fi

MOD_VERSION=$(sed -n 's/^version=//p' "$MODULE_DIR/module.prop" | head -n 1 | tr -d '\r')
[ -n "$MOD_VERSION" ] || MOD_VERSION="custom"
FW_TAG=""
if [ -n "$FIRMWARE" ]; then
  FW_TAG="-${FIRMWARE}"
fi
SUFFIX=""
if [ "$NO_APKS" -eq 1 ]; then
  SUFFIX="-code-only"
fi
ZIP_PREFIX="FlagshipLite"
if [ -n "$TARGET_FILE" ]; then
  _tp=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1], encoding="utf-8")).get("zip_prefix",""))' "$TARGET_FILE") || die "Cannot read $TARGET_FILE"
  [ -n "$_tp" ] && ZIP_PREFIX="$_tp"
fi
OUT_ZIP="$OUT_DIR/${ZIP_PREFIX}${FW_TAG}-${MOD_VERSION}${SUFFIX}.zip"

if [ -e "$OUT_ZIP" ] && [ "$FORCE" -ne 1 ]; then
  die "Output file already exists (pass --force to overwrite): $OUT_ZIP"
fi

mkdir -p "$OUT_DIR" || die "Cannot create output directory: $OUT_DIR"

exec python3 - "$SCRIPT_DIR" "$MANIFEST" "$APKS_DIR" "$OUT_ZIP" "$FORCE" "$AAPT_BIN" "$CERT_TOOL" "$TARGET_FILE" <<'PY'
import hashlib
import json
import os
import re
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET
from xml.sax.saxutils import escape as xml_escape
import zipfile

(
    repo_dir,
    manifest_path,
    apks_dir,
    out_zip_path,
    force_str,
    aapt_bin,
    cert_tool,
    target_path,
) = sys.argv[1:9]
force = force_str == "1"

if os.path.exists(out_zip_path) and not force:
    sys.stderr.write(f"ERROR: Output file already exists (pass --force to overwrite): {out_zip_path}\n")
    sys.exit(1)
out_dir_path = os.path.dirname(out_zip_path)
sums_path = os.path.join(out_dir_path, "SHA256SUMS")

with open(manifest_path, "r", encoding="utf-8") as f:
    manifest = json.load(f)

apks_spec = manifest.get("apks", [])
ms_libs_spec = manifest.get("mediasearch_libs", [])
gen_xmls_spec = manifest.get("generated_xmls", [])
own_spec = manifest.get("own", [])
no_apks = not apks_dir

target = None
stock_flag_overrides = {}
patch_flag_overrides = {}
omit_features = set()
feature_umount = {}
whiteouts = []
extra_flags = []
if target_path:
    with open(target_path, "r", encoding="utf-8") as tf:
        target = json.load(tf)
    target_fw = target.get("firmware", "")
    if not target_fw:
        sys.stderr.write(f"ERROR: {target_path} missing 'firmware'\n")
        sys.exit(1)
    own_by_path = {e["path"]: e for e in own_spec}
    for path_key, ov in target.get("own", {}).items():
        if path_key not in own_by_path:
            sys.stderr.write(f"ERROR: {target_path}: unknown own entry '{path_key}'\n")
            sys.exit(1)
        own_by_path[path_key].update(ov)
    apk_by_pkg = {e["package"]: e for e in apks_spec}
    for pkg_key, ov in target.get("apks", {}).items():
        if pkg_key not in apk_by_pkg:
            sys.stderr.write(f"ERROR: {target_path}: unknown apk package '{pkg_key}'\n")
            sys.exit(1)
        apk_by_pkg[pkg_key].update({k: v for k, v in ov.items() if k != "apkmirror_filename"})
    if target.get("extra_apks"):
        apks_spec = list(apks_spec) + list(target["extra_apks"])
    if target.get("extra_generated_xmls"):
        gen_xmls_spec = list(gen_xmls_spec) + list(target["extra_generated_xmls"])
    stock_flag_overrides = target.get("stock_flags", {})
    patch_flag_overrides = target.get("patch_flags", {})
    omit_features = set(target.get("omit_features", []))
    feature_umount = target.get("feature_umount", {})
    whiteouts = target.get("whiteouts", [])
    extra_flags = target.get("extra_flags", [])
    print(f"[OK] Loaded firmware target {target_fw} ({target.get('model', 'unknown')})")

if not apks_spec:
    sys.stderr.write("ERROR: manifest.json contains no 'apks' entries\n")
    sys.exit(1)
if os.path.exists(sums_path) and not force:
    sys.stderr.write(f"ERROR: Output file already exists (pass --force to overwrite): {sums_path}\n")
    sys.exit(1)
for _e in apks_spec:
    if _e.get("optional") and not no_apks:
        _name = _e.get("output_name") or os.path.basename(_e.get("module_path") or _e["path"])
        _p = os.path.join(out_dir_path, _name)
        if os.path.exists(_p) and not force:
            sys.stderr.write(f"ERROR: Output file already exists (pass --force to overwrite): {_p}\n")
            sys.exit(1)
# Every packed file and every patched flag must belong to a known feature.
features_dir = os.path.join(repo_dir, "module", "features")
known_features = {
    n[: -len(".prop")]
    for n in os.listdir(features_dir)
    if n.endswith(".prop") and not n.endswith(".system.prop")
}
for _of in sorted(omit_features):
    if _of not in known_features:
        sys.stderr.write(f"ERROR: {target_path}: unknown omit_features entry '{_of}'\n")
        sys.exit(1)
for _uf in sorted(feature_umount):
    if _uf not in known_features:
        sys.stderr.write(f"ERROR: {target_path}: unknown feature_umount entry '{_uf}'\n")
        sys.exit(1)
for _wpath, _wfeat in whiteouts:
    if not _wpath.startswith("system/") or _wfeat not in known_features:
        sys.stderr.write(f"ERROR: {target_path}: invalid whiteout ({_wpath}, {_wfeat})\n")
        sys.exit(1)
for _ef in extra_flags:
    if len(_ef) != 6 or _ef[1] not in known_features or _ef[2] not in ("set", "remove") or _ef[4] not in ("set", "remove"):
        sys.stderr.write(f"ERROR: {target_path}: invalid extra_flags entry {_ef}\n")
        sys.exit(1)
for _e in apks_spec + ms_libs_spec + gen_xmls_spec + own_spec:
    _p = _e.get("module_path") or _e["path"]
    if _e.get("feature") not in known_features:
        sys.stderr.write(f"ERROR: manifest.json: {_p} has no known feature: {_e.get('feature')}\n")
        sys.exit(1)
if omit_features:
    apks_spec = [e for e in apks_spec if e.get("feature") not in omit_features]
    ms_libs_spec = [e for e in ms_libs_spec if e.get("feature") not in omit_features]
    gen_xmls_spec = [e for e in gen_xmls_spec if e.get("feature") not in omit_features]
    own_spec = [e for e in own_spec if e.get("feature") not in omit_features]
feature_of = {}
for _e in apks_spec + ms_libs_spec + gen_xmls_spec + own_spec:
    _p = _e.get("module_path") or _e["path"]
    if not _e.get("optional"):
        feature_of[_p] = _e["feature"]


def read_tsv(name):
    with open(os.path.join(repo_dir, "patch", name), encoding="utf-8") as fh:
        return [line.rstrip("\n").split("\t") for line in fh][1:]


def download_page(entry):
    url = entry.get("apkmirror_url", "").strip()
    if url:
        if not url.startswith("https://www.apkmirror.com/"):
            raise RuntimeError(f"Invalid apkmirror_url for {entry.get('package')}: {url}")
        return url
    return (
        "https://www.apkmirror.com/?post_type=app_release&searchtype=apk&s="
        + entry["package"] + "+" + entry["versionName"]
    )


# Apps that go to /data: feature, package, versionCode, name, file, size, sha256, page.
app_rows = []
for _e in apks_spec:
    _p = _e.get("module_path") or _e["path"]
    if not _p.startswith("system/"):
        _file = os.path.basename(_p)
        _name = f"{_file.split('_')[0]} {_e['versionName']}"
        app_rows.append([_e["feature"], _e["package"], str(_e["versionCode"]), _name, _file, str(_e["size"]), _e["sha256"].lower(), download_page(_e)])

for _e in own_spec:
    if "package" in _e:
        app_rows.append([_e["feature"], _e["package"], str(_e["versionCode"]), f"{_e['name']} {_e['versionName']}", os.path.basename(_e["path"]), str(_e["size"]), _e["sha256"].lower(), ""])

# Files the module can take from the phone's Download folder if the zip lacks them.
need_rows = []
apk_path_of = {_e["package"]: _e.get("module_path") or _e["path"] for _e in apks_spec}
for _e in apks_spec:
    _p = apk_path_of[_e["package"]]
    if _p.startswith("system/"):
        _name = os.path.basename(_p)[: -len(".apk")] + " " + _e["versionName"]
        _row = [_p, _e["feature"], str(_e["size"]), _e["sha256"].lower(), _name, "apk", download_page(_e)]
        _alt = " ".join(f"{int(a['size'])}:{a['sha256'].lower()}" for a in _e.get("alt", []))
        if _alt:
            _row.append(_alt)
        need_rows.append(_row)
for _e in ms_libs_spec:  # after the APKs, because they are taken out of one
    need_rows.append([_e["path"], _e["feature"], str(_e["size"]), _e["sha256"].lower(), os.path.basename(_e["path"]), "inside", apk_path_of[_e["apk_package"]] + ":" + _e["apk_entry"]])

flag_rows = read_tsv("feature_flags.tsv")
if [r[0] for r in flag_rows] != [r[0] for r in read_tsv("floating_feature.patch.tsv")]:
    sys.stderr.write("ERROR: feature_flags.tsv and floating_feature.patch.tsv list different keys\n")
    sys.exit(1)
known_flag_keys = {r[0] for r in flag_rows}
for _k, _ov in stock_flag_overrides.items():
    if _k not in known_flag_keys:
        sys.stderr.write(f"ERROR: {target_path}: unknown stock_flags key: {_k}\n")
        sys.exit(1)
    if not isinstance(_ov, list) or len(_ov) != 2 or _ov[0] not in ("set", "remove"):
        sys.stderr.write(f"ERROR: {target_path}: invalid stock_flags entry for {_k}\n")
        sys.exit(1)
for _r in flag_rows:
    if _r[1] not in known_features:
        sys.stderr.write(f"ERROR: feature_flags.tsv: {_r[0]} has no known feature: {_r[1]}\n")
        sys.exit(1)

PKG_RE = re.compile(r"package:\s+name='([^']+)'\s+versionCode='([0-9]+)'")
PERM_RE = re.compile(r"^uses-permission(?:-sdk-23)?:\s+name='([^']+)'")
CERT_RE = re.compile(r"Signer #1 certificate SHA-256 digest:\s*([0-9a-fA-F:]+)")

# Standard AOSP runtime permissions (protectionLevel="dangerous").
AOSP_DANGEROUS_PERMISSIONS = frozenset({
    "android.permission.ACCEPT_HANDOVER",
    "android.permission.ACCESS_BACKGROUND_LOCATION",
    "android.permission.ACCESS_COARSE_LOCATION",
    "android.permission.ACCESS_FINE_LOCATION",
    "android.permission.ACCESS_MEDIA_LOCATION",
    "android.permission.ACTIVITY_RECOGNITION",
    "android.permission.ADD_VOICEMAIL",
    "android.permission.ANSWER_PHONE_CALLS",
    "android.permission.BLUETOOTH_ADVERTISE",
    "android.permission.BLUETOOTH_CONNECT",
    "android.permission.BLUETOOTH_SCAN",
    "android.permission.BODY_SENSORS",
    "android.permission.BODY_SENSORS_BACKGROUND",
    "android.permission.CALL_PHONE",
    "android.permission.CAMERA",
    "android.permission.GET_ACCOUNTS",
    "android.permission.NEARBY_WIFI_DEVICES",
    "android.permission.POST_NOTIFICATIONS",
    "android.permission.PROCESS_OUTGOING_CALLS",
    "android.permission.RANGING",
    "android.permission.READ_CALENDAR",
    "android.permission.READ_CALL_LOG",
    "android.permission.READ_CONTACTS",
    "android.permission.READ_EXTERNAL_STORAGE",
    "android.permission.READ_MEDIA_AUDIO",
    "android.permission.READ_MEDIA_IMAGES",
    "android.permission.READ_MEDIA_VIDEO",
    "android.permission.READ_MEDIA_VISUAL_USER_SELECTED",
    "android.permission.READ_PHONE_NUMBERS",
    "android.permission.READ_PHONE_STATE",
    "android.permission.READ_SMS",
    "android.permission.RECEIVE_MMS",
    "android.permission.RECEIVE_SMS",
    "android.permission.RECEIVE_WAP_PUSH",
    "android.permission.RECORD_AUDIO",
    "android.permission.SEND_SMS",
    "android.permission.USE_SIP",
    "android.permission.UWB_RANGING",
    "android.permission.WRITE_CALENDAR",
    "android.permission.WRITE_CALL_LOG",
    "android.permission.WRITE_CONTACTS",
    "android.permission.WRITE_EXTERNAL_STORAGE",
})


def sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as fh:
        while True:
            chunk = fh.read(4 * 1024 * 1024)
            if not chunk:
                break
            h.update(chunk)
    return h.hexdigest()


def normalize_cert_hex(raw):
    hx = raw.replace(":", "").strip().upper()
    return ":".join(hx[i : i + 2] for i in range(0, len(hx), 2))


def inspect_apk_badging(apk_path):
    res = subprocess.run(
        [aapt_bin, "dump", "badging", apk_path],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    if res.returncode != 0:
        return None
    m = PKG_RE.search(res.stdout)
    if not m:
        return None
    return m.group(1), int(m.group(2))


def verify_apk_cert(apk_path, expected_cert):
    if cert_tool == "apksigner":
        res = subprocess.run(
            ["apksigner", "verify", "--print-certs", apk_path],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        if res.returncode != 0:
            raise RuntimeError(
                f"apksigner verification failed for {apk_path}: {res.stderr.strip() or res.stdout.strip()}"
            )
        m = CERT_RE.search(res.stdout)
        if not m:
            raise RuntimeError(f"Could not parse Signer #1 SHA-256 digest from apksigner output for {apk_path}")
        actual = normalize_cert_hex(m.group(1))
    else:
        with zipfile.ZipFile(apk_path, "r") as zf:
            rsa_names = [
                n
                for n in zf.namelist()
                if n.startswith("META-INF/") and n.upper().endswith((".RSA", ".DSA", ".EC"))
            ]
            if not rsa_names:
                raise RuntimeError(
                    f"openssl fallback cannot verify v2/v3-only APK without META-INF signature block ({apk_path}); install apksigner"
                )
            cert_bytes = zf.read(rsa_names[0])
        p1 = subprocess.run(
            ["openssl", "pkcs7", "-inform", "DER", "-print_certs"],
            input=cert_bytes,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        )
        if p1.returncode != 0:
            raise RuntimeError(f"openssl pkcs7 failed for {apk_path}: {p1.stderr.decode(errors='replace')}")
        p2 = subprocess.run(
            ["openssl", "x509", "-noout", "-fingerprint", "-sha256"],
            input=p1.stdout,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        )
        if p2.returncode != 0:
            raise RuntimeError(f"openssl x509 failed for {apk_path}: {p2.stderr.decode(errors='replace')}")
        out = p2.stdout.decode(errors="replace").strip()
        if "=" not in out:
            raise RuntimeError(f"Unexpected openssl fingerprint output for {apk_path}: {out}")
        actual = normalize_cert_hex(out.split("=", 1)[1])

    exp_norm = normalize_cert_hex(expected_cert)
    if actual != exp_norm:
        raise RuntimeError(
            f"Signing certificate mismatch for {apk_path}: got {actual}, expected {exp_norm}"
        )


def generate_default_permissions_xml(apk_path, expected_pkg):
    badging = inspect_apk_badging(apk_path)
    if badging is None or badging[0] != expected_pkg:
        raise RuntimeError(f"Package mismatch when generating default-permissions XML from {apk_path}")
    res = subprocess.run(
        [aapt_bin, "dump", "permissions", apk_path],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    if res.returncode != 0:
        raise RuntimeError(
            f"{aapt_bin} dump permissions failed for {apk_path}: {res.stderr.strip() or res.stdout.strip()}"
        )
    perms = []
    seen = set()
    for line in res.stdout.splitlines():
        m = PERM_RE.match(line.strip())
        if not m:
            continue
        pname = m.group(1)
        if pname in AOSP_DANGEROUS_PERMISSIONS and pname not in seen:
            seen.add(pname)
            perms.append(pname)
    if not perms:
        raise RuntimeError(f"No AOSP dangerous permissions found via {aapt_bin} in {apk_path}")
    return default_permissions_xml(expected_pkg, perms)


def default_permissions_xml(expected_pkg, perms):
    pkg_attr = xml_escape(expected_pkg, {'"': "&quot;"})
    lines = [
        "<?xml version='1.0' encoding='utf-8' standalone='yes' ?>",
        "<exceptions>",
        "",
        f'  <exception package="{pkg_attr}">',
    ]
    for pname in perms:
        p_attr = xml_escape(pname, {'"': "&quot;"})
        lines.append(f'    <permission name="{p_attr}" fixed="false"/>')
    lines.extend(["  </exception>", "", "</exceptions>", ""])
    xml_text = "\n".join(lines)
    ET.fromstring(xml_text)
    return xml_text.encode("utf-8")


def generate_preinstalled_packages_xml(apk_path, expected_pkg):
    badging = inspect_apk_badging(apk_path)
    if badging is None or badging[0] != expected_pkg:
        raise RuntimeError(f"Package mismatch when generating preinstalled-packages XML from {apk_path}")
    return preinstalled_packages_xml(badging[0])


def feature_xml(features):
    q = {'"': "&quot;"}
    xml_text = (
        '<?xml version="1.0" encoding="utf-8"?>\n'
        "<permissions>\n"
        + "".join(f'    <feature name="{xml_escape(f, q)}" />\n' for f in features)
        + "</permissions>\n"
    )
    ET.fromstring(xml_text)
    return xml_text.encode("utf-8")


def permission_list_xml(kind, pkg, perms):
    if kind not in ("privapp-permissions", "signature-permissions"):
        raise RuntimeError(f"Unknown permission list '{kind}' for {pkg}")
    q = {'"': "&quot;"}
    xml_text = (
        '<?xml version="1.0" encoding="utf-8"?>\n'
        "<permissions>\n"
        f'    <{kind} package="{xml_escape(pkg, q)}">\n'
        + "".join(f'        <permission name="{xml_escape(p, q)}" />\n' for p in perms)
        + f"    </{kind}>\n"
        "</permissions>\n"
    )
    ET.fromstring(xml_text)
    return xml_text.encode("utf-8")


def preinstalled_packages_xml(pkg, allow=()):
    pkg_attr = xml_escape(pkg, {'"': "&quot;"})
    xml_text = (
        '<?xml version="1.0" encoding="utf-8"?>\n'
        "<config>\n"
        f'    <install-in-user-type package="{pkg_attr}">\n'
        '        <install-in user-type="FULL" />\n'
        '        <install-in user-type="PROFILE" />\n'
        "    </install-in-user-type>\n"
        + "".join(f'    <{tag} package="{pkg_attr}" />\n' for tag in allow)
        + "</config>\n"
    )
    ET.fromstring(xml_text)
    return xml_text.encode("utf-8")


# 0. Verify the files built from this repo
own_blobs = []
for entry in own_spec:
    with open(os.path.join(repo_dir, entry["file"]), "rb") as fh:
        raw = fh.read()
    if len(raw) != int(entry["size"]) or hashlib.sha256(raw).hexdigest() != entry["sha256"].lower():
        sys.stderr.write(f"ERROR: {entry['file']} does not match manifest.json\n")
        sys.exit(1)
    own_blobs.append((entry["path"], raw))
print(f"[OK] Verified {len(own_blobs)} file(s) built from this repo")

# 2. Index all APKs in --apks recursively by (package, versionCode)
if no_apks:
    apks_spec, ms_libs_spec = [], []
    print("[NOTICE] --no-apks: the module will offer a download button for each APK.")
apk_candidates = {}
all_apk_infos = []
for root, dirs, files in os.walk(apks_dir, followlinks=True):
    dirs.sort()
    for name in sorted(files):
        if not name.lower().endswith(".apk"):
            continue
        full_path = os.path.join(root, name)
        info = inspect_apk_badging(full_path)
        if info is None:
            all_apk_infos.append((full_path, None))
            continue
        apk_candidates.setdefault(info, []).append(full_path)
        all_apk_infos.append((full_path, info))

resolved_apks = []
separate_apks = []
resolved_by_pkg = {}
resolved_src_paths = set()
for entry in apks_spec:
    pkg = entry["package"]
    vcode = int(entry["versionCode"])
    exp_size = int(entry["size"])
    exp_sha = entry["sha256"].lower()
    exp_cert = entry["signing_cert_sha256"]
    dest_path = entry.get("module_path") or entry["path"]

    is_optional = bool(entry.get("optional"))
    out_name = entry.get("output_name") or os.path.basename(dest_path)

    variants = [(vcode, exp_size, exp_sha)]
    for _a in entry.get("alt", []):
        variants.append((int(_a.get("versionCode", vcode)), int(_a["size"]), _a["sha256"].lower()))
    cands = []
    for _vc in dict.fromkeys(v[0] for v in variants):
        for _cp in apk_candidates.get((pkg, _vc), []):
            cands.append((_vc, _cp))
    if not cands and is_optional:
        print(
            f"[NOTICE] Optional APK not found in {apks_dir}: package={pkg} versionCode={vcode}. "
            f"Building the module zip without it; {out_name} will not be written. "
            "It is only needed for offline Interpreter translation."
        )
        continue
    if not cands:
        unused = []
        for p, info in all_apk_infos:
            if p in resolved_src_paths:
                continue
            if info is None:
                unused.append(f"{p} (unreadable via {aapt_bin})")
            else:
                unused.append(f"{p} (package={info[0]} versionCode={info[1]})")
        extra = f"; unused/other APK(s) in {apks_dir}: {', '.join(unused)}" if unused else ""
        sys.stderr.write(
            f"ERROR: Required APK not found in {apks_dir}: package={pkg} versionCode={vcode} (target={dest_path}){extra}\n"
        )
        sys.exit(1)

    matched_path = None
    matched_vc = vcode
    matched_sha = exp_sha
    last_err = None
    for cand_vc, cand in cands:
        actual_size = os.path.getsize(cand)
        size_ok = [v for v in variants if v[0] == cand_vc and v[1] == actual_size]
        if not size_ok:
            last_err = f"Size mismatch for {cand} ({pkg} {cand_vc}): got {actual_size}, expected {exp_size}"
            continue
        actual_sha = sha256_file(cand)
        sha_ok = [v for v in size_ok if v[2] == actual_sha]
        if not sha_ok:
            last_err = f"SHA-256 mismatch for {cand} ({pkg} {cand_vc}): got {actual_sha}, expected {exp_sha}"
            continue
        try:
            verify_apk_cert(cand, exp_cert)
        except RuntimeError as exc:
            last_err = str(exc)
            continue
        matched_path = cand
        matched_vc = cand_vc
        matched_sha = actual_sha
        break

    if matched_path is None:
        sys.stderr.write(f"ERROR: {last_err}\n")
        sys.exit(1)

    if is_optional:
        print(f"[OK] APK {pkg} ({matched_vc}) <- {matched_path} -> separate file {out_name} (not packed into the zip)")
        separate_apks.append((matched_path, out_name, matched_sha))
    else:
        print(f"[OK] APK {pkg} ({matched_vc}) <- {matched_path} -> {dest_path}")
        resolved_apks.append((matched_path, dest_path))
    resolved_by_pkg[pkg] = matched_path
    resolved_src_paths.add(matched_path)

# 3. Extract and verify MediaSearch .so libraries directly from MediaSearch APK
extracted_ms_libs = []
try:
    ms_by_apk = {}
    for entry in ms_libs_spec:
        ms_by_apk.setdefault(entry["apk_package"], []).append(entry)
    for apk_pkg, entries in ms_by_apk.items():
        apk_path = resolved_by_pkg.get(apk_pkg)
        if not apk_path:
            raise RuntimeError(f"Cannot extract mediasearch_libs: missing resolved APK for {apk_pkg}")
        with zipfile.ZipFile(apk_path, "r") as azf:
            azf_names = set(azf.namelist())
            for entry in entries:
                apk_entry = entry["apk_entry"]
                dest_path = entry["path"]
                exp_size = int(entry["size"])
                exp_sha = entry["sha256"].lower()
                if apk_entry not in azf_names:
                    raise RuntimeError(f"Missing {apk_entry} inside APK {apk_path} (for {dest_path})")
                raw = azf.read(apk_entry)
                if len(raw) != exp_size:
                    raise RuntimeError(
                        f"Size mismatch extracting {apk_entry} from {apk_path} for {dest_path}: got {len(raw)}, expected {exp_size}"
                    )
                actual_sha = hashlib.sha256(raw).hexdigest()
                if actual_sha != exp_sha:
                    raise RuntimeError(
                        f"SHA-256 mismatch extracting {apk_entry} from {apk_path} for {dest_path}: got {actual_sha}, expected {exp_sha}"
                    )
                extracted_ms_libs.append((dest_path, raw))
    print(f"[OK] Extracted and verified {len(extracted_ms_libs)} MediaSearch libraries from APK")
except Exception as exc:
    sys.stderr.write(f"ERROR: {exc}\n")
    sys.exit(1)

# 4. Generate the 10 XMLs: 4 from the verified APKs using aapt2/aapt, 6 from lists in the manifest
generated_xml_blobs = []
try:
    for entry in gen_xmls_spec:
        dest_path = entry["path"]
        gen_kind = entry["generator"]
        apk_pkg = entry["apk_package"]
        if gen_kind == "permission_list":
            generated_xml_blobs.append((dest_path, permission_list_xml(entry["list"], apk_pkg, entry["permissions"])))
            continue
        if gen_kind == "feature_xml":
            generated_xml_blobs.append((dest_path, feature_xml(entry["features"])))
            continue
        if no_apks or entry.get("allow"):
            if gen_kind == "aapt2_dangerous_permissions":
                raw = default_permissions_xml(apk_pkg, entry["permissions"])
            else:
                raw = preinstalled_packages_xml(apk_pkg, entry.get("allow", ()))
            generated_xml_blobs.append((dest_path, raw))
            continue
        apk_path = resolved_by_pkg.get(apk_pkg)
        if not apk_path:
            raise RuntimeError(f"Cannot generate {dest_path}: missing resolved APK for {apk_pkg}")
        if gen_kind == "aapt2_dangerous_permissions":
            raw = generate_default_permissions_xml(apk_path, apk_pkg)
        elif gen_kind == "preinstalled_packages_template":
            raw = generate_preinstalled_packages_xml(apk_path, apk_pkg)
        else:
            raise RuntimeError(f"Unknown XML generator '{gen_kind}' for {dest_path}")
        generated_xml_blobs.append((dest_path, raw))
    print(f"[OK] Generated {len(generated_xml_blobs)} XML files")
except Exception as exc:
    sys.stderr.write(f"ERROR: {exc}\n")
    sys.exit(1)

# 5. Build output zip from verified inputs
module_dir = os.path.join(repo_dir, "module")

module_files = []
for root, dirs, files in os.walk(module_dir):
    dirs.sort()
    for name in sorted(files):
        full = os.path.join(root, name)
        rel = os.path.relpath(full, module_dir)
        if rel == "bin/dex4e1-ctl.sh":
            continue
        module_files.append((full, rel))
if not module_files:
    sys.stderr.write(f"ERROR: No files found in {module_dir}\n")
    sys.exit(1)

pending_tmp = []
tmp_fd, tmp_zip_path = tempfile.mkstemp(prefix=".FlagshipLite-build.", suffix=".zip", dir=os.path.dirname(out_zip_path))
os.close(tmp_fd)

try:
    with zipfile.ZipFile(tmp_zip_path, "w", compression=zipfile.ZIP_DEFLATED, allowZip64=True) as ozf:
        # Write module/** at zip root
        for src_path, arc_name in module_files:
            if omit_features and arc_name.startswith("features/"):
                _fname = arc_name[len("features/"):]
                if any(_fname in (f"{_of}.prop", f"{_of}.system.prop") for _of in omit_features):
                    continue
            zi = zipfile.ZipInfo(arc_name)
            mode = 0o755 if arc_name.endswith(".sh") or arc_name == "bin/a36ff" else 0o644
            zi.external_attr = (0o100000 | mode) << 16
            with open(src_path, "rb") as fh:
                raw_mod = fh.read()
            if target:
                if arc_name == "features/live_blur.prop":
                    text = raw_mod.decode("utf-8")
                    if "A366EXXUCDZIF" in text:
                        raw_mod = text.replace("A366EXXUCDZIF", target["firmware"]).encode("utf-8")
                if arc_name == "module.prop":
                    text = raw_mod.decode("utf-8")
                    if target.get("name"):
                        text, n_sub = re.subn(
                            r"(?m)^name=.*$",
                            "name=" + target["name"],
                            text,
                            count=1,
                        )
                        if n_sub != 1:
                            raise RuntimeError("Expected name= line in module.prop")
                    if target.get("description"):
                        text, n_sub = re.subn(
                            r"(?m)^description=.*$",
                            "description=" + target["description"],
                            text,
                            count=1,
                        )
                        if n_sub != 1:
                            raise RuntimeError("Expected description= line in module.prop")
                    raw_mod = text.encode("utf-8")
                elif target.get("name") and arc_name in ("customize.sh", "action.sh", "bin/a36ff", "webroot/index.html"):
                    text = raw_mod.decode("utf-8")
                    if "FlagshipLite A36" in text:
                        raw_mod = text.replace("FlagshipLite A36", target["name"]).encode("utf-8")
                if arc_name.startswith("features/") and arc_name.endswith(".prop") and not arc_name.endswith(".system.prop"):
                    _feat_key = arc_name[len("features/") : -len(".prop")]
                    if _feat_key in feature_umount:
                        text = raw_mod.decode("utf-8")
                        extra_u = feature_umount[_feat_key].strip()
                        if re.search(r"(?m)^umount=", text):
                            text = re.sub(r"(?m)^(umount=.*)$", r"\1 " + extra_u, text, count=1)
                        else:
                            if not text.endswith("\n"):
                                text += "\n"
                            text += "umount=" + extra_u + "\n"
                        raw_mod = text.encode("utf-8")
            ozf.writestr(zi, raw_mod, compress_type=zipfile.ZIP_DEFLATED)

        # Write patch/*.tsv
        for name in ("floating_feature.patch.tsv", "feature_flags.tsv"):
            zi_patch = zipfile.ZipInfo("patch/" + name)
            zi_patch.external_attr = (0o100000 | 0o644) << 16
            with open(os.path.join(repo_dir, "patch", name), "rb") as fh:
                raw_patch = fh.read()
            if name == "feature_flags.tsv" and (stock_flag_overrides or extra_flags):
                lines = raw_patch.decode("utf-8").splitlines()
                out_lines = [lines[0]]
                for line in lines[1:]:
                    cols = line.split("\t")
                    if cols[0] in stock_flag_overrides:
                        act, val = stock_flag_overrides[cols[0]]
                        cols = [cols[0], cols[1], act, val]
                    out_lines.append("\t".join(cols))
                for _k, _f, _pa, _pv, _sa, _sv in extra_flags:
                    out_lines.append(f"{_k}\t{_f}\t{_sa}\t{_sv}")
                raw_patch = ("\n".join(out_lines) + "\n").encode("utf-8")
            elif name == "floating_feature.patch.tsv" and (patch_flag_overrides or extra_flags):
                lines = raw_patch.decode("utf-8").splitlines()
                out_lines = [lines[0]]
                for line in lines[1:]:
                    cols = line.split("\t")
                    if cols[0] in patch_flag_overrides:
                        act, val = patch_flag_overrides[cols[0]]
                        cols = [cols[0], act, val]
                    out_lines.append("\t".join(cols))
                for _k, _f, _pa, _pv, _sa, _sv in extra_flags:
                    out_lines.append(f"{_k}\t{_pa}\t{_pv}")
                raw_patch = ("\n".join(out_lines) + "\n").encode("utf-8")
            ozf.writestr(zi_patch, raw_patch, compress_type=zipfile.ZIP_DEFLATED)

        # Write the file-to-feature map that a36ff builds system/ from
        zi_map = zipfile.ZipInfo("features/files.tsv")
        zi_map.external_attr = (0o100000 | 0o644) << 16
        ozf.writestr(
            zi_map,
            "".join(f"{p}\t{feature_of[p]}\n" for p in sorted(feature_of)),
            compress_type=zipfile.ZIP_DEFLATED,
        )

        zi_apps = zipfile.ZipInfo("features/apps.tsv")
        zi_apps.external_attr = (0o100000 | 0o644) << 16
        ozf.writestr(zi_apps, "".join("\t".join(r) + "\n" for r in app_rows), compress_type=zipfile.ZIP_DEFLATED)

        zi_needs = zipfile.ZipInfo("features/needs.tsv")
        zi_needs.external_attr = (0o100000 | 0o644) << 16
        ozf.writestr(zi_needs, "".join("\t".join(r) + "\n" for r in need_rows), compress_type=zipfile.ZIP_DEFLATED)

        if whiteouts:
            zi_wo = zipfile.ZipInfo("features/whiteouts.tsv")
            zi_wo.external_attr = (0o100000 | 0o644) << 16
            ozf.writestr(
                zi_wo,
                "".join(f"{p}\t{f}\n" for p, f in whiteouts if f not in omit_features),
                compress_type=zipfile.ZIP_DEFLATED,
            )

        # system/ files go under payload/; a36ff links the enabled ones into system/
        def packed(rel_path):
            return "payload/" + rel_path if rel_path.startswith("system/") else rel_path

        # Write our own files and the extracted MediaSearch libs (4 .so)
        for rel_path, raw in own_blobs + extracted_ms_libs:
            zi = zipfile.ZipInfo(packed(rel_path))
            zi.external_attr = (0o100000 | 0o644) << 16
            ozf.writestr(zi, raw, compress_type=zipfile.ZIP_DEFLATED)

        # Write generated XMLs (10 XMLs)
        for rel_path, raw in generated_xml_blobs:
            zi = zipfile.ZipInfo(packed(rel_path))
            zi.external_attr = (0o100000 | 0o644) << 16
            ozf.writestr(zi, raw, compress_type=zipfile.ZIP_DEFLATED)

        # Write verified APKs (ZIP_STORED since APKs are already zip archives)
        for src_path, dest_path in resolved_apks:
            ozf.write(src_path, arcname=packed(dest_path), compress_type=zipfile.ZIP_STORED)

        # Write per-firmware target profiles (universal mode packs all main targets;
        # single-target mode packs that one target so customize.sh uses one path).
        def write_zip_bytes(arc_name, data):
            zi_t = zipfile.ZipInfo(arc_name)
            zi_t.external_attr = (0o100000 | 0o644) << 16
            ozf.writestr(zi_t, data, compress_type=zipfile.ZIP_DEFLATED)

        targets_dir = os.path.join(repo_dir, "targets")
        target_list = []
        if target:
            target_list = [target]
        elif os.path.isdir(targets_dir):
            for fname in sorted(os.listdir(targets_dir)):
                if not fname.endswith(".json"):
                    continue
                with open(os.path.join(targets_dir, fname), "r", encoding="utf-8") as tfh:
                    tdata = json.load(tfh)
                if tdata.get("firmware") == fname[: -len(".json")]:
                    target_list.append(tdata)

        base_flags_raw = open(os.path.join(repo_dir, "patch", "feature_flags.tsv"), "r", encoding="utf-8").read()
        base_patch_raw = open(os.path.join(repo_dir, "patch", "floating_feature.patch.tsv"), "r", encoding="utf-8").read()
        base_apks = manifest.get("apks", [])
        base_ms_libs = manifest.get("mediasearch_libs", [])
        base_gen_xmls = manifest.get("generated_xmls", [])
        base_own = manifest.get("own", [])

        for tdata in target_list:
            tfw = tdata["firmware"]
            tprefix = f"targets/{tfw}/"
            t_omit = set(tdata.get("omit_features", []))
            t_stock_ov = tdata.get("stock_flags", {})
            t_patch_ov = tdata.get("patch_flags", {})
            t_extra_flags = tdata.get("extra_flags", [])
            t_umount = tdata.get("feature_umount", {})
            t_whiteouts = tdata.get("whiteouts", [])

            t_apks = [dict(e) for e in base_apks]
            t_apk_by_pkg = {e["package"]: e for e in t_apks}
            for pkg_key, ov in tdata.get("apks", {}).items():
                t_apk_by_pkg[pkg_key].update({k: v for k, v in ov.items() if k != "apkmirror_filename"})
            if tdata.get("extra_apks"):
                t_apks.extend(tdata["extra_apks"])
            t_extra_xmls = list(tdata.get("extra_generated_xmls", []))
            t_gen_xmls = list(base_gen_xmls) + t_extra_xmls
            t_ms_libs = list(base_ms_libs)
            t_own = list(base_own)
            if t_omit:
                t_apks = [e for e in t_apks if e.get("feature") not in t_omit]
                t_ms_libs = [e for e in t_ms_libs if e.get("feature") not in t_omit]
                t_gen_xmls = [e for e in t_gen_xmls if e.get("feature") not in t_omit]
                t_extra_xmls = [e for e in t_extra_xmls if e.get("feature") not in t_omit]
                t_own = [e for e in t_own if e.get("feature") not in t_omit]

            t_feat_of = {}
            for _e in t_apks + t_ms_libs + t_gen_xmls + t_own:
                _p = _e.get("module_path") or _e["path"]
                if not _e.get("optional"):
                    t_feat_of[_p] = _e["feature"]

            t_app_rows = []
            for _e in t_apks:
                _p = _e.get("module_path") or _e["path"]
                if not _p.startswith("system/"):
                    _file = os.path.basename(_p)
                    _name = f"{_file.split('_')[0]} {_e['versionName']}"
                    t_app_rows.append([_e["feature"], _e["package"], str(_e["versionCode"]), _name, _file, str(_e["size"]), _e["sha256"].lower(), download_page(_e)])
            for _e in t_own:
                if "package" in _e:
                    t_app_rows.append([_e["feature"], _e["package"], str(_e["versionCode"]), f"{_e['name']} {_e['versionName']}", os.path.basename(_e["path"]), str(_e["size"]), _e["sha256"].lower(), ""])

            t_need_rows = []
            t_apk_path_of = {_e["package"]: _e.get("module_path") or _e["path"] for _e in t_apks}
            for _e in t_apks:
                _p = t_apk_path_of[_e["package"]]
                if _p.startswith("system/"):
                    _name = os.path.basename(_p)[: -len(".apk")] + " " + _e["versionName"]
                    _row = [_p, _e["feature"], str(_e["size"]), _e["sha256"].lower(), _name, "apk", download_page(_e)]
                    _alt = " ".join(f"{int(a['size'])}:{a['sha256'].lower()}" for a in _e.get("alt", []))
                    if _alt:
                        _row.append(_alt)
                    t_need_rows.append(_row)
            for _e in t_ms_libs:
                t_need_rows.append([_e["path"], _e["feature"], str(_e["size"]), _e["sha256"].lower(), os.path.basename(_e["path"]), "inside", t_apk_path_of[_e["apk_package"]] + ":" + _e["apk_entry"]])

            # meta.prop
            meta_lines = [
                f"firmware={tfw}",
                f"model={tdata.get('model', '')}",
                f"description={tdata.get('description', '')}",
                f"omit_features={' '.join(sorted(t_omit))}",
            ]
            write_zip_bytes(tprefix + "meta.prop", ("\n".join(meta_lines) + "\n").encode("utf-8"))
            if t_umount:
                write_zip_bytes(
                    tprefix + "umount.tsv",
                    "".join(f"{k}\t{v.strip()}\n" for k, v in sorted(t_umount.items())).encode("utf-8"),
                )

            # patch/*.tsv
            flines = base_flags_raw.splitlines()
            out_f = [flines[0]]
            for line in flines[1:]:
                cols = line.split("\t")
                if cols[0] in t_stock_ov:
                    act, val = t_stock_ov[cols[0]]
                    cols = [cols[0], cols[1], act, val]
                out_f.append("\t".join(cols))
            for _k, _f, _pa, _pv, _sa, _sv in t_extra_flags:
                out_f.append(f"{_k}\t{_f}\t{_sa}\t{_sv}")
            write_zip_bytes(tprefix + "patch/feature_flags.tsv", ("\n".join(out_f) + "\n").encode("utf-8"))

            plines = base_patch_raw.splitlines()
            out_p = [plines[0]]
            for line in plines[1:]:
                cols = line.split("\t")
                if cols[0] in t_patch_ov:
                    act, val = t_patch_ov[cols[0]]
                    cols = [cols[0], act, val]
                out_p.append("\t".join(cols))
            for _k, _f, _pa, _pv, _sa, _sv in t_extra_flags:
                out_p.append(f"{_k}\t{_pa}\t{_pv}")
            write_zip_bytes(tprefix + "patch/floating_feature.patch.tsv", ("\n".join(out_p) + "\n").encode("utf-8"))

            # features/*.tsv
            write_zip_bytes(
                tprefix + "features/files.tsv",
                "".join(f"{p}\t{t_feat_of[p]}\n" for p in sorted(t_feat_of)).encode("utf-8"),
            )
            write_zip_bytes(
                tprefix + "features/apps.tsv",
                "".join("\t".join(r) + "\n" for r in t_app_rows).encode("utf-8"),
            )
            write_zip_bytes(
                tprefix + "features/needs.tsv",
                "".join("\t".join(r) + "\n" for r in t_need_rows).encode("utf-8"),
            )
            if t_whiteouts:
                write_zip_bytes(
                    tprefix + "features/whiteouts.tsv",
                    "".join(f"{p}\t{f}\n" for p, f in t_whiteouts if f not in t_omit).encode("utf-8"),
                )

            # Target-only generated XMLs (universal mode only; single-target already wrote them)
            if not target:
                for entry in t_extra_xmls:
                    gen_kind = entry["generator"]
                    apk_pkg = entry["apk_package"]
                    if gen_kind == "permission_list":
                        raw_x = permission_list_xml(entry["list"], apk_pkg, entry["permissions"])
                    elif gen_kind == "feature_xml":
                        raw_x = feature_xml(entry["features"])
                    elif gen_kind == "preinstalled_packages_template":
                        raw_x = preinstalled_packages_xml(apk_pkg, entry.get("allow", ()))
                    elif gen_kind == "aapt2_dangerous_permissions":
                        raw_x = default_permissions_xml(apk_pkg, entry["permissions"])
                    else:
                        raise RuntimeError(f"Unknown XML generator '{gen_kind}' in {tfw}")
                    write_zip_bytes(tprefix + packed(entry["path"]), raw_x)

        if target_list:
            print(f"[OK] Packed {len(target_list)} firmware target profile(s): {', '.join(t['firmware'] for t in target_list)}")

    if os.path.exists(out_zip_path) and not force:
        raise RuntimeError(f"Output file already exists (pass --force to overwrite): {out_zip_path}")
    os.replace(tmp_zip_path, out_zip_path)
    print(f"[OK] Built module zip: {out_zip_path} ({os.path.getsize(out_zip_path)} bytes)")

    sums = [(sha256_file(out_zip_path), os.path.basename(out_zip_path))]
    for src_path, out_name, exp_sha in separate_apks:
        dest = os.path.join(out_dir_path, out_name)
        tmp_dest = dest + ".tmp"
        pending_tmp.append(tmp_dest)
        h = hashlib.sha256()
        with open(src_path, "rb") as src_fh, open(tmp_dest, "wb") as dst_fh:
            for chunk in iter(lambda: src_fh.read(4 * 1024 * 1024), b""):
                h.update(chunk)
                dst_fh.write(chunk)
        if h.hexdigest() != exp_sha:
            raise RuntimeError(f"Copy of {src_path} does not match the manifest sha256 (source changed during the build?)")
        os.replace(tmp_dest, dest)
        pending_tmp.remove(tmp_dest)
        print(f"[OK] Copied {out_name} unchanged ({os.path.getsize(dest)} bytes) next to the zip")
        sums.append((exp_sha, out_name))
    with open(sums_path, "w", encoding="utf-8") as sf:
        for sha, name in sums:
            sf.write(f"{sha}  {name}\n")
    print(f"[OK] Wrote {sums_path} ({len(sums)} file(s))")
except Exception as exc:
    for _t in [tmp_zip_path] + pending_tmp:
        try:
            if os.path.exists(_t):
                os.remove(_t)
        except OSError:
            pass
    sys.stderr.write(f"ERROR: {exc}\n")
    sys.exit(1)
PY
