#!/bin/bash
# Builds the projector app with the Android SDK's own tools. No Gradle, no downloads.
#
#   ./build.sh                    build build/keystone-lock.apk
#   ./build.sh install <ip>       build, then install on the projector over ADB
#
# Needs: a JDK (17 works), and the Android SDK with build-tools and one platform.
# Set ANDROID_HOME if the SDK is not in one of the usual places.
set -euo pipefail
cd "$(dirname "$0")"

SDK="${ANDROID_HOME:-}"
for candidate in "$SDK" /opt/homebrew/share/android-commandlinetools "$HOME/Library/Android/sdk" "$HOME/Android/Sdk"; do
    if [ -n "$candidate" ] && [ -d "$candidate/build-tools" ]; then SDK="$candidate"; break; fi
done
[ -d "$SDK/build-tools" ] || { echo "Android SDK not found. Set ANDROID_HOME." >&2; exit 1; }

BT="$SDK/build-tools/$(ls "$SDK/build-tools" | sort -V | tail -1)"
JAR="$SDK/platforms/$(ls "$SDK/platforms" | sort -V | tail -1)/android.jar"
ADB="$SDK/platform-tools/adb"
OUT=build

# Android only installs an update signed with the same key as the app it replaces.
KEYSTORE="${KEYSTORE:-$HOME/.android/debug.keystore}"
if [ ! -f "$KEYSTORE" ]; then
    mkdir -p "$(dirname "$KEYSTORE")"
    keytool -genkeypair -keystore "$KEYSTORE" -storepass android -keypass android \
        -alias androiddebugkey -keyalg RSA -keysize 2048 -validity 10000 \
        -dname "CN=Android Debug,O=Android,C=US" >/dev/null
fi

rm -rf "$OUT" && mkdir -p "$OUT/classes" "$OUT/dex"

"$BT/aapt2" compile --dir res -o "$OUT/res.zip"
"$BT/aapt2" link -o "$OUT/unsigned.apk" --manifest AndroidManifest.xml -I "$JAR" "$OUT/res.zip"
javac --release 11 -Xlint:-options -nowarn -cp "$JAR" -d "$OUT/classes" \
    $(find src third_party -name '*.java')
"$BT/d8" --lib "$JAR" --min-api 28 --output "$OUT/dex" $(find "$OUT/classes" -name '*.class')
(cd "$OUT/dex" && zip -q -j ../unsigned.apk classes.dex)
"$BT/zipalign" -f 4 "$OUT/unsigned.apk" "$OUT/aligned.apk"
"$BT/apksigner" sign --ks "$KEYSTORE" --ks-pass pass:android \
    --out "$OUT/keystone-lock.apk" "$OUT/aligned.apk"

ls -l "$OUT/keystone-lock.apk"

if [ "${1:-}" = "install" ]; then
    IP="${2:?usage: ./build.sh install <projector-ip>}"
    "$ADB" devices | grep -q "$IP:5555.*device" || "$ADB" connect "$IP:5555"
    "$ADB" -s "$IP:5555" install -r "$OUT/keystone-lock.apk"
fi
