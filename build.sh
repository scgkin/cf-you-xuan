#!/bin/bash
# 在 macOS（Apple Silicon）上构建 CF优选.app；GitHub Actions 免费 macOS runner 直接跑这个脚本。
set -euo pipefail
cd "$(dirname "$0")"

CFST_VERSION="v2.3.5"
CFST_ZIP_SHA256="0623f6d24c939e3d3716f556f4d39c7b8781cf6600ee838a1b64e6b2fe4609dc"
APP="dist/CF优选.app"

rm -rf dist build-tmp
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" build-tmp

echo "==> 编译 SwiftUI 壳子 (arm64)"
swiftc -O -target arm64-apple-macos13.0 \
  -o "$APP/Contents/MacOS/CFYouXuan" \
  Sources/CFYouXuan/main.swift

echo "==> 下载官方 cfst ${CFST_VERSION} 并校验 SHA256"
curl -fsSL -o build-tmp/cfst.zip \
  "https://github.com/XIU2/CloudflareSpeedTest/releases/download/${CFST_VERSION}/cfst_darwin_arm64.zip"
echo "${CFST_ZIP_SHA256}  build-tmp/cfst.zip" | shasum -a 256 -c -
unzip -o -q build-tmp/cfst.zip -d build-tmp/cfst-pkg
cp build-tmp/cfst-pkg/cfst build-tmp/cfst-pkg/ip.txt "$APP/Contents/Resources/"
chmod +x "$APP/Contents/MacOS/CFYouXuan" "$APP/Contents/Resources/cfst"

echo "==> 图标"
if [ -f AppIcon.icns ]; then cp AppIcon.icns "$APP/Contents/Resources/"; fi

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleName</key><string>CF优选</string>
	<key>CFBundleDisplayName</key><string>CF优选</string>
	<key>CFBundleIdentifier</key><string>local.cfyouxuan.app</string>
	<key>CFBundleVersion</key><string>1.0.0</string>
	<key>CFBundleShortVersionString</key><string>1.0.0</string>
	<key>CFBundlePackageType</key><string>APPL</string>
	<key>CFBundleExecutable</key><string>CFYouXuan</string>
	<key>CFBundleIconFile</key><string>AppIcon</string>
	<key>LSMinimumSystemVersion</key><string>13.0</string>
	<key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
printf 'APPL????' > "$APP/Contents/PkgInfo"
cp LICENSE "$APP/Contents/Resources/LICENSE-GPL-3.0.txt" 2>/dev/null || true

echo "==> ad-hoc 签名（未公证，首次打开需右键放行）"
codesign --force --deep --sign - "$APP"
codesign --verify --deep --strict "$APP" && echo "签名校验通过"

echo "==> 打包"
cat > dist/使用说明.txt <<'TXT'
CF优选 Mac 版（Apple Silicon，macOS 13+，原生窗口）

1. 把「CF优选.app」拖到「应用程序」文件夹。
2. 第一次打开：右键点 App → 打开 → 再点「打开」。
   还被拦：系统设置 → 隐私与安全性 → 点「仍要打开」。只需放行一次。
3. 测速前关掉代理/VPN，勾选确认，选档位，点开始优选。
4. 测完一键复制前 5/10 个 IP:443，贴到节点里替换 Server。

三档：快速 / 四川电信严选（延迟≤100ms、零丢包、速度≥5MB/s，参数待实测校准）/ 深度。
结果与历史只存本机 ~/Library/Application Support/CF优选。
测速核心 XIU2/CloudflareSpeedTest v2.3.5（GPL-3.0），未修改原样内置。
TXT
cd dist && zip -qry "CF优选-Mac原生版.zip" "CF优选.app" "使用说明.txt" && cd ..
ls -lh dist/
echo "完成: dist/CF优选-Mac原生版.zip"
