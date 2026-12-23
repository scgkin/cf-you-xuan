# CF优选（Mac 原生版）

> **源仓库（测速核心）**：[XIU2/CloudflareSpeedTest](https://github.com/XIU2/CloudflareSpeedTest)（GPL-3.0）
> 本仓库只是它的 macOS 原生图形壳子，测速逻辑全部来自源仓库，未修改、未冒充。

双击打开、选档位、点开始，不用碰命令。

- 三档预置：快速 / 严选（延迟≤100ms、零丢包、速度≥5MB/s）/ 深度
- 实时进度、结果排序、一键复制前 5/10 个 `IP:443#地区-速度`、导出 TXT/CSV、历史记录
- 测速前强制确认已关代理；结果延迟异常低弹警告（疑似走代理）
- 测速核心为官方 cfst v2.3.5 arm64 原样内置（构建时下载并校验 SHA256），未修改

## 构建

GitHub Actions 免费 macOS runner 自动编译（`.github/workflows/build.yml`），产物在 Release `latest`。
本地构建（Apple Silicon Mac）：`bash build.sh`

## 许可

GPL-3.0。测速核心 © XIU2/CloudflareSpeedTest，同为 GPL-3.0。

## 候选 IP 库（可多选）

界面里可勾选多个候选库合并去重后本地实测；第三方列表的地区/运营商/排名可能失效，只作候选池。

| 来源 | 上游 |
|---|---|
| Cloudflare 官方网段（内置，默认） | cloudflare.com/ips-v4 |
| IPDB 最佳 CF | ymyuuu/IPDB |
| SVIP-S 高速优选（陕西移动环境） | svip-s/cloudflare_ip |
| LancelotRar 电信前100 | LancelotRar/best-cf-ips |
| CleanIP 三网聚合 | cleanip.io |
| Hubbylei 精选 | hubbylei/bestcf |
| 阿杭优选 | ahang39/router |
| CFnew ProxyIP 实测库（量大自动抽样） | byJoey/cfnew-ipdb |

未收录 CMliu 中转总包与 OTC/丹峰 TG 频道：未核到可直接拉取的公开原始列表地址，不凑数。

## 三端

- **Mac**：SwiftUI 原生窗口，Apple Silicon，macOS 13+，`build.sh`
- **Windows**：WPF 原生窗口，win-x64 自包含单文件，`build-windows.ps1`
- **Android**：Kotlin 原生 APK（arm64，Android 8+），`build-android.sh`；测速核心由官方源码 v2.3.5 未修改以 android/arm64 编译，APK 为调试签名侧载版

三端功能一致：三档预置、候选 IP 库多选、高级参数可调、防代理误测、进度、结果排序/复制/导出或分享、历史记录；界面浅深色适配（Windows 为浅色）。
