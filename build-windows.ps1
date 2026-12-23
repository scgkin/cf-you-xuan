# 在 Windows 上构建 CF优选 Windows 版；GitHub Actions windows runner 直接跑这个脚本。
$ErrorActionPreference = "Stop"
Set-Location $PSScriptRoot

$cfstVersion = "v2.3.5"
$cfstZipSha256 = "67d06a0c68b7fd6998d5e6abea1dbf850cac2c19c5d8c5980aa32fc7aba1ff5f"

Remove-Item -Recurse -Force dist-win, build-tmp-win -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force dist-win, build-tmp-win | Out-Null

Write-Host "==> 下载官方 cfst $cfstVersion (windows amd64) 并校验 SHA256"
Invoke-WebRequest "https://github.com/XIU2/CloudflareSpeedTest/releases/download/$cfstVersion/cfst_windows_amd64.zip" -OutFile build-tmp-win/cfst.zip
$hash = (Get-FileHash build-tmp-win/cfst.zip -Algorithm SHA256).Hash.ToLower()
if ($hash -ne $cfstZipSha256) { throw "cfst zip SHA256 不匹配: $hash" }
Expand-Archive build-tmp-win/cfst.zip -DestinationPath build-tmp-win/cfst-pkg

Write-Host "==> 编译 WPF 壳子 (win-x64 自包含单文件)"
dotnet publish windows/CFYouXuan.csproj -c Release -r win-x64 --self-contained true `
  -p:PublishSingleFile=true -p:IncludeNativeLibrariesForSelfExtract=true -o dist-win/app
if ($LASTEXITCODE -ne 0) { throw "dotnet publish 失败" }

Copy-Item build-tmp-win/cfst-pkg/cfst.exe, build-tmp-win/cfst-pkg/ip.txt dist-win/app/
if (Test-Path LICENSE) { Copy-Item LICENSE dist-win/app/LICENSE-GPL-3.0.txt }

@"
CF优选 Windows 版（64 位）

1. 解压后双击「CF优选.exe」。cfst.exe 和 ip.txt 要和它放在同一文件夹，别单独挪走 exe。
2. 第一次可能弹 SmartScreen「Windows 已保护你的电脑」：点「更多信息」→「仍要运行」。只需一次。
3. 测速前关掉代理/VPN，勾选确认，选档位，点开始优选。
4. 测完一键复制前 5/10 个 IP:443，贴到节点里替换 Server。

三档：快速 / 严选（延迟≤100ms、零丢包、速度≥5MB/s）/ 深度；候选 IP 库可多选，高级参数可改。
结果与历史只存本机 %AppData%\CF优选。
测速核心源仓库：https://github.com/XIU2/CloudflareSpeedTest v2.3.5（GPL-3.0），未修改原样内置。
"@ | Set-Content -Encoding UTF8 dist-win/app/使用说明.txt

Compress-Archive -Path dist-win/app/* -DestinationPath "dist-win/CF优选-Windows版.zip" -Force
Get-ChildItem dist-win
Write-Host "完成: dist-win/CF优选-Windows版.zip"
