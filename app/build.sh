#!/bin/bash
# 编译截图相册 APK
#
# 用法：
#   export ANDROID_SDK=/path/to/android-sdk
#   export APP_DIR=/path/to/repo/app
#   export KS=$HOME/.android/shotalbum.keystore   # 可选，缺省自动生成
#   export KS_PASS=change-me                      # 签名口令
#   bash build.sh [输出目录]
set -e

APP=${APP_DIR:-$(cd "$(dirname "$0")" && pwd)}
BT=${ANDROID_SDK:-/opt/android-sdk}/build-tools/34.0.0
ANDROID_JAR=${ANDROID_SDK:-/opt/android-sdk}/platforms/android-34/android.jar
OUT=${1:-$APP/out}

# 有的环境需要在 arm64 上用 qemu 跑 x86_64 的 aapt2 / zipalign
# 原生 x86_64 环境保持为空即可
Q=${QEMU_PREFIX:-}

# 签名密钥：不在仓库内，首次构建自动生成
KS=${KS:-$HOME/.android/shotalbum.keystore}
KS_PASS=${KS_PASS:-change-me}
KS_ALIAS=${KS_ALIAS:-shotalbum}

mkdir -p "$OUT" /tmp/build/dex /tmp/build/classes

echo "1/6 编译资源"
$Q "$BT/aapt2" compile --dir "$APP/res" -o /tmp/build/res.zip

echo "2/6 链接资源"
$Q "$BT/aapt2" link -o /tmp/build/base.apk -I "$ANDROID_JAR" \
  --manifest "$APP/AndroidManifest.xml" /tmp/build/res.zip

echo "3/6 编译 Java"
javac -source 8 -target 8 -nowarn -cp "$ANDROID_JAR" -d /tmp/build/classes \
  $(find "$APP/src" -name '*.java')
cp -r "$APP/src/." /tmp/build/classes/ 2>/dev/null || true

echo "4/6 转 dex"
java -cp "$BT/lib/d8.jar" com.android.tools.r8.D8 --lib "$ANDROID_JAR" --min-api 24 \
  --output /tmp/build/dex $(find /tmp/build/classes -name '*.class')
cd /tmp/build/dex && zip -q /tmp/build/base.apk classes.dex

echo "5/6 对齐"
$Q "$BT/zipalign" -f 4 /tmp/build/base.apk /tmp/build/aligned.apk

echo "6/6 签名"
if [ ! -f "$KS" ]; then
  echo "    未找到密钥，正在生成：$KS"
  mkdir -p "$(dirname "$KS")"
  keytool -genkeypair -keystore "$KS" -alias "$KS_ALIAS" \
    -storepass "$KS_PASS" -keypass "$KS_PASS" \
    -keyalg RSA -keysize 2048 -validity 10000 \
    -dname "CN=ShotAlbum, O=DSH, C=CN" >/dev/null 2>&1
fi
java -jar "$BT/lib/apksigner.jar" sign --ks "$KS" \
  --ks-pass "pass:$KS_PASS" --key-pass "pass:$KS_PASS" \
  --v1-signing-enabled true --v2-signing-enabled true \
  --out "$OUT/ScreenshotAlbum.apk" /tmp/build/aligned.apk

ls -lh "$OUT/ScreenshotAlbum.apk"
