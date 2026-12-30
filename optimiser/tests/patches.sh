#!/bin/sh
# Verifies multi-firmware patch files in optimiser/module/patches/ and Tool.java round-trips.
# Usage: sh optimiser/tests/patches.sh
set -eu
HERE=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
REPO=$(CDPATH= cd -- "$HERE/.." && pwd)

[ ! -f "$HERE/module/patch.txt" ] || { echo "FAIL stale optimiser/module/patch.txt exists"; exit 1; }
echo "ok   no stale top-level patch.txt"

python3 - "$REPO/targets" "$HERE/module/patches" "$HERE/prebuilt" <<'PY'
import glob, hashlib, json, os, re, sys

targets_dir, patches_dir, prebuilt_dir = sys.argv[1], sys.argv[2], sys.argv[3]
hex64 = re.compile(r'^[0-9a-f]{64}$')
hexany = re.compile(r'^[0-9a-f]+$')

expected = []
for path in sorted(glob.glob(os.path.join(targets_dir, '*.json'))):
    base = os.path.basename(path)
    if '-' in base:
        continue
    with open(path) as f:
        fw = json.load(f)['firmware']
    expected.append(fw)
    p = os.path.join(patches_dir, fw + '.txt')
    if not os.path.isfile(p):
        sys.exit(f'FAIL missing patch for {fw}: {p}')
print(f'ok   all {len(expected)} targets have patch files ({", ".join(expected)})')

for p in sorted(glob.glob(os.path.join(patches_dir, '*.txt'))):
    dex_count = 0
    edit_count = 0
    inject_count = 0
    with open(p) as f:
        for ln, raw in enumerate(f, 1):
            parts = raw.strip().split()
            if not parts:
                continue
            if parts[0] == 'inject':
                if len(parts) != 3 or not hex64.match(parts[2]):
                    sys.exit(f'FAIL {p}:{ln} bad inject line')
                extra = os.path.join(prebuilt_dir, parts[1])
                if not os.path.isfile(extra):
                    sys.exit(f'FAIL {p}:{ln} missing prebuilt/{parts[1]}')
                got = hashlib.sha256(open(extra, 'rb').read()).hexdigest()
                if got != parts[2]:
                    sys.exit(f'FAIL {p}:{ln} {parts[1]} sha256 mismatch: {got} != {parts[2]}')
                inject_count += 1
            elif parts[0] == 'dex':
                if len(parts) != 4 or not hex64.match(parts[2]) or not hex64.match(parts[3]):
                    sys.exit(f'FAIL {p}:{ln} bad dex header')
                dex_count += 1
            else:
                if len(parts) != 3 or not parts[0].isdigit() or len(parts[1]) != len(parts[2]) or not hexany.match(parts[1]) or not hexany.match(parts[2]):
                    sys.exit(f'FAIL {p}:{ln} bad edit line')
                edit_count += 1
    if dex_count < 2 or edit_count < 5:
        sys.exit(f'FAIL {p}: expected >=2 dex entries and >=5 edits, got {dex_count}/{edit_count}')
    tag = f", inject={inject_count}" if inject_count else ""
    print(f'ok   {os.path.basename(p)} ({dex_count} dex, {edit_count} edits{tag})')
PY

# Host-side Tool.java round-trip test for both inject and in-place modes
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
mkdir "$WORK/cls"
javac --release 11 -d "$WORK/cls" "$HERE/src/Tool.java"
cp "$HERE/prebuilt/extra.dex" "$WORK/extra.dex"

python3 - "$WORK" "$HERE/prebuilt/extra.dex" <<'PY'
import hashlib, os, struct, subprocess, sys, zipfile

work, extra_path = sys.argv[1], sys.argv[2]
extra_bytes = open(extra_path, 'rb').read()
extra_sha = hashlib.sha256(extra_bytes).hexdigest()

d1_orig = bytearray(b'DEX1' + b'\x11\x22\x33\x44' + b'A' * 120)
d1_new  = bytearray(d1_orig); d1_new[4:8] = b'\xaa\xbb\xcc\xdd'
d2_orig = bytearray(b'DEX2' + b'\x55\x66\x77\x88' + b'B' * 120)
d2_new  = bytearray(d2_orig); d2_new[4:8] = b'\xee\xff\x00\x11'

stock_apk = os.path.join(work, 'stock.apk')
with zipfile.ZipFile(stock_apk, 'w') as zf:
    zf.writestr(zipfile.ZipInfo('classes.dex'), bytes(d1_orig), compress_type=zipfile.ZIP_STORED)
    zf.writestr(zipfile.ZipInfo('classes2.dex'), bytes(d2_orig), compress_type=zipfile.ZIP_STORED)
    zf.writestr(zipfile.ZipInfo('resources.arsc'), b'ARSC' * 16, compress_type=zipfile.ZIP_STORED)
    zf.writestr(zipfile.ZipInfo('lib/arm64-v8a/libfoo.so'), b'\x7fELF' + b'\0' * 60, compress_type=zipfile.ZIP_STORED)
    zf.writestr(zipfile.ZipInfo('AndroidManifest.xml'), b'<manifest/>' * 30, compress_type=zipfile.ZIP_DEFLATED)

def sha(b): return hashlib.sha256(b).hexdigest()

# 1. Inject mode round-trip
inj_patch = os.path.join(work, 'inject.txt')
with open(inj_patch, 'w') as f:
    f.write(f'inject extra.dex {extra_sha}\n')
    f.write(f'dex classes.dex {sha(d1_orig)} {sha(d1_new)}\n')
    f.write('4 11223344 aabbccdd\n')
    f.write(f'dex classes2.dex {sha(d2_orig)} {sha(d2_new)}\n')
    f.write('4 55667788 eeff0011\n')

def run_tool(*args):
    return subprocess.run(['java', '-cp', os.path.join(work, 'cls'), 'Tool', *args],
                          capture_output=True, text=True)

r = run_tool('which', stock_apk, inj_patch)
assert r.returncode == 0 and r.stdout.strip() == 'stock', r
out_inj = os.path.join(work, 'injected.apk')
r = run_tool('patch', stock_apk, out_inj, inj_patch)
assert r.returncode == 0 and r.stdout.strip() == 'patched', r
r = run_tool('which', out_inj, inj_patch)
assert r.returncode == 0 and r.stdout.strip() == 'changed', r
r = run_tool('patch', out_inj, os.path.join(work, 'again.apk'), inj_patch)
assert r.returncode != 0 and 'not stock' in r.stdout, r

with zipfile.ZipFile(out_inj, 'r') as zf:
    assert zf.testzip() is None
    assert zf.read('classes.dex') == extra_bytes
    assert zf.read('classes2.dex') == bytes(d1_new)
    assert zf.read('classes3.dex') == bytes(d2_new)
    assert zf.read('AndroidManifest.xml') == b'<manifest/>' * 30
    raw = open(out_inj, 'rb').read()
    for info in zf.infolist():
        if info.compress_type == zipfile.ZIP_STORED:
            lh = info.header_offset
            nlen, elen = struct.unpack_from('<HH', raw, lh + 26)
            data_off = lh + 30 + nlen + elen
            align = 4096 if info.filename.endswith('.so') else 4
            assert data_off % align == 0, f'{info.filename} data_off={data_off} not {align}-aligned'
print('ok   Tool.java inject round-trip + alignment verified')

# 2. In-place mode round-trip (regression check)
inp_patch = os.path.join(work, 'inplace.txt')
with open(inp_patch, 'w') as f:
    f.write(f'dex classes.dex {sha(d1_orig)} {sha(d1_new)}\n')
    f.write('4 11223344 aabbccdd\n')
    f.write(f'dex classes2.dex {sha(d2_orig)} {sha(d2_new)}\n')
    f.write('4 55667788 eeff0011\n')

out_inp = os.path.join(work, 'inplace.apk')
r = run_tool('which', stock_apk, inp_patch)
assert r.returncode == 0 and r.stdout.strip() == 'stock', r
r = run_tool('patch', stock_apk, out_inp, inp_patch)
assert r.returncode == 0 and r.stdout.strip() == 'patched', r
r = run_tool('which', out_inp, inp_patch)
assert r.returncode == 0 and r.stdout.strip() == 'changed', r
assert os.path.getsize(out_inp) == os.path.getsize(stock_apk), 'in-place changed size'
print('ok   Tool.java in-place round-trip verified')
PY
