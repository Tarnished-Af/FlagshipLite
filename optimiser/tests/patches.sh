#!/bin/sh
# Verifies multi-firmware patch files in optimiser/module/patches/.
# Usage: sh optimiser/tests/patches.sh
set -eu
HERE=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
REPO=$(CDPATH= cd -- "$HERE/.." && pwd)

[ ! -f "$HERE/module/patch.txt" ] || { echo "FAIL stale optimiser/module/patch.txt exists"; exit 1; }
echo "ok   no stale top-level patch.txt"

python3 - "$REPO/targets" "$HERE/module/patches" <<'PY'
import glob, json, os, re, sys

targets_dir, patches_dir = sys.argv[1], sys.argv[2]
hex64 = re.compile(r'^[0-9a-f]{64}$')
hexany = re.compile(r'^[0-9a-f]+$')

# Every primary target in targets/*.json (excluding *-aod.json overlays) must have a patch file.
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

# Validate syntax of every patch file.
for p in sorted(glob.glob(os.path.join(patches_dir, '*.txt'))):
    dex_count = 0
    edit_count = 0
    with open(p) as f:
        for ln, raw in enumerate(f, 1):
            parts = raw.strip().split()
            if not parts:
                continue
            if parts[0] == 'dex':
                if len(parts) != 4 or not hex64.match(parts[2]) or not hex64.match(parts[3]):
                    sys.exit(f'FAIL {p}:{ln} bad dex header')
                dex_count += 1
            else:
                if len(parts) != 3 or not parts[0].isdigit() or len(parts[1]) != len(parts[2]) or not hexany.match(parts[1]) or not hexany.match(parts[2]):
                    sys.exit(f'FAIL {p}:{ln} bad edit line')
                edit_count += 1
    if dex_count < 2 or edit_count < 5:
        sys.exit(f'FAIL {p}: expected >=2 dex entries and >=5 edits, got {dex_count}/{edit_count}')
    print(f'ok   {os.path.basename(p)} ({dex_count} dex, {edit_count} edits)')
PY
