#!/bin/bash
# Build the S21 Linux Helper APK with the prebuilt tools of the ROM tree
# (no Gradle / Android Studio). The APK is signed with a local key in
# helper-app/keys (created on first run); the ROM build signs its own copy
# with the platform key instead.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
ROM=${ROM:-$HOME/rom}
JDK=$ROM/prebuilts/jdk/jdk21/linux-x86/bin
TOOLS=$ROM/prebuilts/sdk/tools/linux
ANDROID_JAR=$ROM/prebuilts/sdk/36/public/android.jar
ZIPALIGN=$ROM/prebuilts/build-tools/linux-x86/bin/zipalign
OUT=$HERE/out
APK=$HERE/S21LinuxHelper.apk

for f in "$JDK/javac" "$TOOLS/bin/aapt2" "$TOOLS/lib/d8.jar" "$TOOLS/lib/apksigner.jar" "$ANDROID_JAR" "$ZIPALIGN"; do
	[ -e "$f" ] || { echo "missing $f" >&2; exit 1; }
done

rm -rf "$OUT"; mkdir -p "$OUT/res" "$OUT/gen" "$OUT/classes" "$OUT/assets"
cp "$HERE/helper/o1s-linux-helper" "$OUT/assets/"

"$TOOLS/bin/aapt2" compile --dir "$HERE/app/res" -o "$OUT/res.zip"
"$TOOLS/bin/aapt2" link -o "$OUT/base.apk" -I "$ANDROID_JAR" \
	--manifest "$HERE/app/AndroidManifest.xml" --java "$OUT/gen" \
	-A "$OUT/assets" "$OUT/res.zip"

"$JDK/javac" -Xlint:-options -Xlint:-deprecation --release 17 -encoding UTF-8 \
	-cp "$ANDROID_JAR" -d "$OUT/classes" \
	$(find "$HERE/app/src" "$OUT/gen" -name '*.java')
"$JDK/java" -cp "$TOOLS/lib/d8.jar" com.android.tools.r8.D8 --release --min-api 31 \
	--lib "$ANDROID_JAR" --output "$OUT" $(find "$OUT/classes" -name '*.class')

cp "$OUT/base.apk" "$OUT/unaligned.apk"
python3 -I -c 'import sys, zipfile; zipfile.ZipFile(sys.argv[1], "a", zipfile.ZIP_DEFLATED).write(sys.argv[2], "classes.dex")' "$OUT/unaligned.apk" "$OUT/classes.dex"
"$ZIPALIGN" -f -p 4 "$OUT/unaligned.apk" "$OUT/aligned.apk"

KS=$HERE/keys/helper.p12
if [ ! -f "$KS" ]; then
	mkdir -p "$HERE/keys"
	"$JDK/keytool" -genkeypair -keystore "$KS" -storetype PKCS12 -storepass helper-local \
		-alias helper -keyalg RSA -keysize 3072 -validity 10000 \
		-dname "CN=S21 Linux Helper (local build)" >/dev/null 2>&1
fi
"$JDK/java" -jar "$TOOLS/lib/apksigner.jar" sign --ks "$KS" --ks-pass pass:helper-local \
	--out "$APK" "$OUT/aligned.apk"
"$JDK/java" -jar "$TOOLS/lib/apksigner.jar" verify "$APK"
echo "== $APK ($(stat -c %s "$APK") bytes)"
