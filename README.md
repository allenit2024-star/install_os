# ALlenit 跨平台系统安装器 (macOS + Windows)

[![Release](https://img.shields.io/badge/release-v1.0.0-06b6d4.svg)](https://github.com/allenit2024-star/install_os)
[![macOS](https://img.shields.io/badge/macOS-14%20Sonoma%20%E2%86%92%2027%2B%20(%E6%9C%AA%E6%9D%A5%E8%87%AA%E5%8A%A8%E8%AF%86%E5%88%AB)-10b981.svg)](#一核心功能全景)
[![Windows](https://img.shields.io/badge/Windows-Win7%20%E2%86%92%20Win11%2F12%2B%20(x64%20%7C%20ARM64)-3b82f6.svg)](#一核心功能全景)
[![Zero Dependency](https://img.shields.io/badge/deps-Zero%20Third--Party%20Deps-a855f7.svg)](#二技术架构)

**ALlenit 跨平台系统安装器** 包含两款原生零依赖桌面安装工具：**`ALlenit_macos安装器`**（Swift + SwiftUI 原生 macOS 应用）与 **`ALlenit_windows安装器`**（Go 原生编译，支持 x64 & ARM64 双架构单文件 `.exe`），面向系统重装、多机维护与启动 U 盘制作场景，开箱即用。

---

## 一、核心功能全景

### 1. ALlenit_macos安装器（macOS 14 起步 → 最新版 → 未来 2027/2028+ 自动识别）
- **双引擎未来版本自动识别**：
  - **引擎 1（Apple 官方 SUCatalog 动态前向探测）**：按当前年份动态向上探测 `swscan.apple.com` 合并目录（至 `当前年份 + 4`，至少 `macOS 30`），无最高版本硬编码上限；自动覆盖 **macOS 14 Sonoma**、**macOS 15 Sequoia**、**macOS 26 Tahoe**、**macOS 27 Golden Gate** 及未来新系统。
  - **引擎 2（原生 `softwareupdate --list-full-installers` 后台融合）**：两阶段无阻塞加载，官方目录秒开，后台静默融合系统更新结果；内置 `.dist` 元数据本地缓存，二次刷新 ~1 秒完成。
  - 支持正式版 / 公测版 / 开发者版频道切换及自定义 HTTPS Catalog URL。
- **双模式下载与解包**：支持 Apple CDN 直链下载 `InstallAssistant.pkg`（实时进度/速度/剩余时间/HTTP 200 校验）并一键提取到 `/Applications`，同时支持原生 `softwareupdate --fetch-full-installer`。
- **可启动 U 盘制作（防误删系统盘）**：自动监听 USB 插拔，兼容传统格式与 **APFS 外部 U 盘**，严格隔离系统盘与虚拟 `.dmg` 磁盘镜像，调用 Apple 官方 `createinstallmedia` 制作启动盘并实时展示进度与日志。
- **本地安装器管理**：自动扫描 `/Applications` 与下载目录中的 `Install macOS *.app`，一键启动本机升级或安装到其它 APFS 卷宗。

### 2. ALlenit_windows安装器（Windows 7 起步 → Windows 11/12+ · 支持 x64 & ARM64）
- **全版本与 ARM64 架构覆盖**：内置 **Windows 7 SP1 (x64/x86)**、**Windows 8.1**、**Windows 10 (22H2 x64 / ARM64 / LTSC)**、**Windows 11 (24H2 / 25H2 x64 & ARM64)**，支持大版本 + 处理器架构（`x64` / `ARM64` / `x86`）双维度筛选。
- **未来版本云端扩展**：自动拉取云端动态目录（默认 `https://allenit.top/win-catalog.json`，可在设置中自定义 HTTPS 目录），日后微软发布 Windows 11 26H2 / **Windows 12** 时无需更新客户端即可识别。
- **UEFI 启动 U 盘制作**：自动屏蔽系统盘（`Disk 0` / `IsSystem` / `IsBoot`），仅允许外部 USB 磁盘；采用 GPT + FAT32，并在检测到 `install.wim > 4GB` 时自动调用 `DISM /Split-Image` 拆分以完美兼容 UEFI 启动。
- **本机镜像一键安装**：自动扫描下载目录 `.iso` 文件，一键挂载并拉起 `setup.exe` 进行本机升级或安装。

### 3. 统一体验与安全加固
- 顶部直连 `https://allenit.top/app-ad.html` 专属广告落地页（仓库内附静态模板 [web/app-ad.html](web/app-ad.html)）。
- 侧边栏「关于」位于「目录与设置」下方，底部常驻版权栏与官网超链接。
- 严格安全防护：强制 HTTPS 协议校验（拒绝 `file://` / 第三方明文 HTTP）、特权路径控制字符过滤、`0600` 临时日志与本地记录权限、外部物理磁盘二次安全校验。

---

## 二、技术架构

```mermaid
flowchart LR
    subgraph macOS["ALlenit_macos安装器 (Swift 5.10 + SwiftUI)"]
        M_CAT["双引擎目录探测\nSUCatalog (动态前向探测) + softwareupdate"]
        M_DL["下载与解包引擎\nApple CDN .pkg / fetch-full-installer"]
        M_USB["启动盘引擎\ndiskutil + createinstallmedia"]
    end

    subgraph Windows["ALlenit_windows安装器 (Go 1.23 零依赖)"]
        W_CAT["双引擎目录探测\nWin7-11 内置目录 + 云端动态 JSON"]
        W_DL["流式下载引擎\nISO 直链下载 / 微软官方镜像页"]
        W_USB["启动盘与挂载引擎\nPowerShell + Robocopy + DISM Split"]
    end

    M_CAT --> M_DL --> M_USB
    W_CAT --> W_DL --> W_USB
```

---

## 三、开箱即用安装包（GitHub Releases）

请前往 [GitHub Releases](https://github.com/allenit2024-star/install_os/releases) 分别下载对应平台安装包：

| 平台 | Release 版本 | 安装包文件 | 说明 |
| :--- | :--- | :--- | :--- |
| **macOS (Apple Silicon / macOS 14+)** | [`macos-v1.0.0`](https://github.com/allenit2024-star/install_os/releases/tag/macos-v1.0.0) | `ALlenit_macos安装器_v1.0.0.dmg` | 双击打开 `.dmg`，将 `ALlenit_macos安装器.app` 拖入 `Applications` 即可使用 |
| **Windows x64 / ARM64 (Win 7 → Win 11/12+)** | [`windows-v1.0.0`](https://github.com/allenit2024-star/install_os/releases/tag/windows-v1.0.0) | `ALlenit_windows安装器_x64.exe` / `ALlenit_windows安装器_arm64.exe` | 绿色单文件原生 GUI 程序，双击即用 |

---

## 四、从源码自行构建

### 构建 macOS 版（`.app` + `.dmg`）
```zsh
./scripts/build_app.sh
```
运行全部 11 项 Swift Testing 单元与安全测试，编译 Release 二进制，生成 10 档 Retina `.icns` 图标并输出 `build/ALlenit_macos安装器_v1.0.0.dmg`。

### 构建 Windows 版（`x64` + `ARM64` `.exe`）
```zsh
./windows/build_windows.sh
```
运行全部 Go 单元测试，生成 6 档分辨率 `.ico` 及 PE `.syso` 图标资源，交叉编译输出 `windows/build/ALlenit_windows安装器_x64.exe` 与 `windows/build/ALlenit_windows安装器_arm64.exe`。

---
请我喝杯咖啡，感谢支持。。</br>
<img width="300" height="300" alt="支付宝收款码" src="Sources/MacOSInstaller/Resources/alipay_qr.png" />


版权所有 [Allenit信息小站](https://allenit.top)
