# CF优选

> **测速核心源仓库：[XIU2/CloudflareSpeedTest](https://github.com/XIU2/CloudflareSpeedTest)（GPL-3.0）**
> 本仓库是我们自己的图形壳子：测速逻辑全部来自源仓库官方二进制，未修改、原样内置，不冒充。
> 三端构建方式借鉴 [sinspired/CloudflareBestIP](https://github.com/sinspired/CloudflareBestIP) 的发布工作流
> （Wails 一套代码出桌面端、同组运行不取消、各平台独立、产物验存在、Release 统一发布），代码为本仓库自写。

在本机网络实测 Cloudflare IP 的延迟、丢包和下载速度，任何地区、任何运营商都能用，结果跟着当地网络走。

## 功能

- 三档：快速 / 严选（延迟≤100ms、零丢包、速度≥5MB/s）/ 深度，高级参数可调
- 候选 IP 库多选（官方网段 + 社区库，逐个标注来源，合并去重后本机实测；第三方只作候选池）
- 两阶段真实进度、结果排序、一键复制前 5/10/全部 `IP:443#地区-速度`、导出 TXT/CSV
- 本机历史（上限 50 条）、未勾选已关代理不能开始、延迟异常低弹疑似走代理警告

## 下载

见仓库 Releases：Mac（Apple Silicon，首次右键打开放行一次）、Windows（首次点「更多信息→仍要运行」）、
Android（arm64，调试签名侧载 APK，官方无安卓核心，用官方源码未修改编译内置）。

## 构建

GitHub Actions 免费 runner 自动编译（`.github/workflows/build.yml`）：桌面端 Wails（Go + 原生窗口），
构建时下载 XIU2 官方 cfst v2.3.5 并校验 SHA256 后内置；Android 用官方源码 android/arm64 编译。

许可证 GPL-3.0。
