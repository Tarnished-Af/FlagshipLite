#!/bin/sh
# Builds the Notification Highlights RRO overlay for SecSettings (sets bool/config_na_enable=true).
# Usage: BUILD_TOOLS=<dir> ANDROID_JAR=<file> ./build.sh <output.apk>
set -eu
OUT=$(CDPATH= cd -- "$(dirname -- "$1")" && pwd)/$(basename -- "$1")
cd "$(dirname -- "$0")"
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
"$BUILD_TOOLS/aapt2" compile --dir res -o "$W/res.zip"
"$BUILD_TOOLS/aapt2" link -I "$ANDROID_JAR" --manifest AndroidManifest.xml \
    --min-sdk-version 34 --target-sdk-version 35 -o "$W/unaligned.apk" "$W/res.zip"
"$BUILD_TOOLS/zipalign" -f 4 "$W/unaligned.apk" "$W/aligned.apk"
if [ -n "${KEYSTORE:-}" ]; then
    "$BUILD_TOOLS/apksigner" sign --ks "$KEYSTORE" --ks-pass env:KEYSTORE_PASS --out "$OUT" "$W/aligned.apk"
else
    keytool -genkeypair -v -keystore "$W/rro.jks" -storepass android -keypass android \
        -alias rro -keyalg RSA -keysize 2048 -validity 10000 \
        -dname "CN=A36NotiHighlightsOverlay" >/dev/null 2>&1
    "$BUILD_TOOLS/apksigner" sign --ks "$W/rro.jks" --ks-pass pass:android --key-pass pass:android \
        --out "$OUT" "$W/aligned.apk"
fi
rm -f "$OUT.idsig"
