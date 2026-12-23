#!/bin/bash
# 构建 CF优选 Android APK；GitHub Actions ubuntu runner 直接跑这个脚本。
# 测速核心：XIU2/CloudflareSpeedTest 官方源码 v2.3.5 未修改，以 GOOS=android/arm64 编译。
set -euo pipefail
cd "$(dirname "$0")"

CFST_VERSION="v2.3.5"
rm -rf build-tmp-android
mkdir -p build-tmp-android android/app/src/main/jniLibs/arm64-v8a

echo "==> 拉取官方源码 ${CFST_VERSION} 并编译 android/arm64 测速核心"
git clone --depth 1 --branch "$CFST_VERSION" \
  https://github.com/XIU2/CloudflareSpeedTest.git build-tmp-android/cfst-src
cd build-tmp-android/cfst-src
GOOS=android GOARCH=arm64 CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" \
  -o ../../android/app/src/main/jniLibs/arm64-v8a/libcfst.so .
cd ../..
ls -lh android/app/src/main/jniLibs/arm64-v8a/

echo "==> 准备调试签名 keystore（侧载用）"
mkdir -p "$HOME/.android"
if [ ! -f "$HOME/.android/debug.keystore" ]; then
  keytool -genkeypair -v -keystore "$HOME/.android/debug.keystore" \
    -storepass android -alias androiddebugkey -keypass android \
    -keyalg RSA -keysize 2048 -validity 10000 \
    -dname "CN=Android Debug,O=Android,C=US"
fi

echo "==> 构建 APK"
cd android
gradle assembleRelease --no-daemon
cd ..
mkdir -p dist-android
cp android/app/build/outputs/apk/release/app-release.apk "dist-android/CF优选-Android版.apk"
cat > dist-android/使用说明.txt <<'TXT'
CF优选 Android 版（arm64，Android 8+）

1. 安装 APK（侧载，系统提示时允许「安装未知应用」）。
2. 测速前关掉代理/VPN，勾选确认，选档位，点开始优选。
3. 测完一键复制前 5/10 个 IP:443，贴到节点里替换 Server；点任意一行复制单个。

三档：快速 / 严选（延迟≤100ms、零丢包、速度≥5MB/s）/ 深度；候选 IP 库可多选，高级参数可改。
结果与历史只存本机 App 私有目录。
测速核心源仓库：https://github.com/XIU2/CloudflareSpeedTest v2.3.5（GPL-3.0），
官方源码未修改以 android/arm64 编译内置。本 APK 为调试签名侧载版。
TXT
ls -lh dist-android/
echo "完成: dist-android/CF优选-Android版.apk"
