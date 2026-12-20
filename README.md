<p align="center">
  <img src="Cutlo/Assets.xcassets/AppIcon.appiconset/icon_128x128@2x.png" width="112" height="112" alt="Cutlo Icon" />
</p>

<h1 align="center">Cutlo</h1>

<p align="center">
  <b>极简、原生、防 AI 还原的 macOS 截图与自动脱敏工具</b><br/>
  <sub>Minimal, Zero-Network Native macOS Screenshot &amp; Anti-AI Redaction Utility</sub>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/macOS-14.0%2B-0A7AFF?style=flat-square" alt="macOS 14.0+" />
  <img src="https://img.shields.io/badge/Swift-5.10-F05138?style=flat-square" alt="Swift 5.10" />
  <img src="https://img.shields.io/badge/App_Sandbox-Zero_Network-16A34A?style=flat-square" alt="Zero Network Sandbox" />
  <img src="https://img.shields.io/badge/Size-480_KB-64748B?style=flat-square" alt="480 KB" />
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-blue?style=flat-square" alt="MIT License" /></a>
</p>

---

## 为什么做 Cutlo？ / Why Cutlo?

传统的马赛克（像素化降采样）和高斯模糊本质上只是对原图像素做线性卷积——最新的多模态大模型与去卷积算法已经能够高概率猜出或还原打码下的手机号、密码、API Key 与文本内容；与此同时，许多截图工具塞满了用不上的录屏、云上传和多级设置页。

**Cutlo** 只把一件事做到极致：**按下快捷键 → 框选或智能贴合窗口区域 → 圈选 / 标记 / 划线 / 物理零信息量打码（支持端侧离线一键识别敏感信息）→ `Enter` 复制或点击 `保存` 输出 1:1 最高原生分辨率无损图像**。

Traditional pixelation and Gaussian blur merely average underlying pixels—modern multimodal models can reconstruct redacted text, phone numbers, and keys with alarming accuracy. **Cutlo** is an ultra-light (`480 KB` DMG / `~840 KB` Universal `.app`) native macOS utility with **zero third-party dependencies** and a **kernel-enforced zero-network App Sandbox**, combining instant screenshot capture with mathematically irreversible (`I(X_interior; Y_output) = 0`) redaction and offline on-device sensitive-text detection.

---

## 核心特性 / Key Features

- **无感起手，移动即智能选区（Undimmed Start & Smart Snapping）**
  - 按下全局快捷键（默认 `F1`，可随时自定义）瞬间保持 100% 原始屏幕亮度，无突兀的全屏黑罩，可直接拖拽自由框选。
  - 移动光标后自动高亮识别当前窗口或界面子面板（单击直接锁定选区，右键重选或退出）。
- **克制直观的四项标注栏（4 Focused Tools, Auto Light / Dark）**
  - **圈选**（矩形 / 椭圆）、**标记**（箭头 / 荧光笔）、**划线**（直线 / 画笔）、**打码**（防破马赛克 / 纯色遮挡），自动跟随系统浅色与深色外观，零多级设置迷宫。
- **端侧离线自动识别敏感信息（On-Device Offline Auto-Redact）**
  - 点开「打码 → **✨ 自动识别敏感信息**」，基于 macOS 本地 `Vision` 文字识别与规则引擎，完全离线检出并遮盖：**手机号、18 位身份证号、银行卡号、邮箱、IPv4 地址、常见 API Key / Bearer Token（`sk-*`、`ghp_*`、`github_pat_*`、`AIza*`、`AKIA*` 等）以及「密码 / 验证码 / 微信号 / 账号 / 卡号」后的敏感值**。
- **物理零信息量防 AI 还原（Zero-Information CSPRNG Redaction）**
  - **内部像素内存硬清零（`I(X_interior; Y_output) = 0`）**：在生成防破马赛克前，先将打码框内部所有像素在采样缓冲区中物理覆写为 `0`，仅采样框外 `4pt` 边缘背景色，并由系统内核密码学随机数生成器（`SecRandomCopyBytes`）独立合成不可逆色块（或强制 `alpha = 1.0` 的纯色块），从信息论根源上杜绝任何大模型还原。
  - **反宽度与边缘侧信道（Anti-Side-Channel Padding）**：自动向上下扩展吞没字体抗锯齿残影，并对左右边界施加非对称密码学随机宽度扩展，防止通过色块像素宽度反推字符位数。
- **默认 1:1 最高原生分辨率输出（Lossless Native Resolution）**
  - 按 **`Enter`**（或点击 **`✓ 完成`** / 双击选区）直接写入系统剪贴板，任意位置 `⌘V` 即贴；点击工具栏 **`保存`**（或 `⌘S`）直接导出显示器最高物理/Retina 像素分辨率无损 PNG。
- **物理级零联网沙盒（Verifiable Zero-Network Sandbox）**
  - 启用 macOS `App Sandbox` 且不包含 `com.apple.security.network.client` 权限，由操作系统内核级阻断一切网络套接字。

---

## 安装与使用 / Installation

### 方式一：下载预编译 DMG（macOS 14.0+，Apple Silicon & Intel 通用）

1. 前往 [Releases](https://github.com/Kianuni/Cutlo/releases) 下载最新 `Cutlo-1.0.1.dmg`，将 **`Cutlo.app`** 拖入 `/Applications`（应用程序）。
2. 由于开源版本采用无个人开发者追踪信息的脱敏 Ad-hoc 签名，首次打开前在终端执行一次：
   ```bash
   xattr -cr /Applications/Cutlo.app && open /Applications/Cutlo.app
   ```
3. 首次按 `F1` 截图时，按系统提示在「系统设置 → 隐私与安全性 → 屏幕与系统音频录制」中勾选 **Cutlo** 即可（如需细化到窗口内部子区域智能识别，可同时在「辅助功能」中勾选 Cutlo）。

### 方式二：从源码编译（10 秒完成，零外部依赖）

```bash
git clone https://github.com/Kianuni/Cutlo.git
cd Cutlo

# 运行单元测试（校验零内部像素泄漏、反侧信道扩展、最高分辨率渲染与敏感文本识别）
xcodebuild -project Cutlo.xcodeproj -scheme CutloTests -configuration Debug -destination 'platform=macOS' -derivedDataPath build-test CODE_SIGNING_ALLOWED=NO build-for-testing
(cd /tmp && xcrun xctest "$OLDPWD/build-test/Build/Products/Debug/CutloTests.xctest")

# 编译 Release 应用
xcodebuild -project Cutlo.xcodeproj -scheme Cutlo -configuration Release -destination 'platform=macOS' -derivedDataPath build-rel CODE_SIGN_IDENTITY="" CODE_SIGNING_REQUIRED=NO CODE_SIGNING_ALLOWED=NO build
codesign --force --options runtime --sign - --entitlements Cutlo/Cutlo.entitlements build-rel/Build/Products/Release/Cutlo.app
cp -R build-rel/Build/Products/Release/Cutlo.app /Applications/
```

---

## 快捷键速查 / Shortcuts

| 操作 / Action | 快捷方式 / Trigger |
| :--- | :--- |
| 开始截图 / Start Capture | `F1`（可在状态栏菜单「设置快捷键…」改为任意功能键或组合键） |
| 锁定窗口或子区域 / Snap Window or UI Region | 移动光标高亮后 **单击** |
| 自由框选区域 / Custom Region | 直接按住左键 **拖拽** |
| 复制到剪贴板并完成 / Copy & Finish | `Enter` / `⌘C` / 双击选区 / 点击 `✓ 完成` |
| 保存最高分辨率 PNG 到本地 / Save PNG | 点击工具栏 `保存` / `⌘S` |
| 快捷切换四项工具 / Quick Tool Toggle | `1` 圈选 · `2` 标记 · `3` 划线 · `4` 打码 |
| 撤销上一步（含整批自动打码）/ Undo | `⌘Z` / 点击撤销图标 |
| 重新框选 / 退出截图 / Re-select or Cancel | 右键（已选区时重选，未选区时退出）/ `Esc` |

---

## 零联网沙盒核验 / Sandbox Verification

任何人都可以在本地直接核验 `Cutlo.app` 的系统沙盒权限清单（确认启用 `app-sandbox` 且无任何 `network` 权限）：

```bash
codesign -d --entitlements - /Applications/Cutlo.app
```

---

## 🔗 同作者苹果生态与离线隐私矩阵 / More by Kianuni

| 项目 / Project | 平台 / Platform | 定位与简介 / Overview |
| :--- | :--- | :--- |
| **[Lokey](https://lokeyink.com/)** | `iOS / iPadOS` | 1:1 原生手感的物理零联网中文输入法，支持 26 键全拼与一笔滑行、原生双行九宫格 9 键及四大双拼，只读 `mmap` 挂载离线语法增强大词库（[App Store](https://apps.apple.com/app/lokey/id6837653938) · [`Lokey-Audit`](https://github.com/Kianuni/Lokey-Audit) · [`lokey-frost-pack`](https://github.com/Kianuni/lokey-frost-pack) · [Pack Studio](https://studio.lokeyink.com/)） |
| **[Lovox](https://lovoxapp.com/)** | `iPhone` | 独立纯端侧离线语音输入与智能文字整理，搭载专属 0.6B 端侧本地模型与操作按钮免跳转速记（[App Store](https://apps.apple.com/app/id6846698382)） |
| **[AppleLens](https://github.com/Kianuni/AppleLens)** | `macOS 14.0+` | 零 MitM、纯只读的 macOS 原生 Apple 智能三态雷达、USB 真机排障台、分流探针与透明报告解读套件 |
| **[AppleFlow](https://github.com/Kianuni/AppleFlow)** | `Surge / Mihomo / Loon / Stash / Sing-box / QX` | 零 MitM 的 Apple 智能、PCC 相册消除与中文 Siri 极简分流规则集及在线配置体检台 |
| **[Erosion-CN](https://github.com/Kianuni/Erosion-CN)** | `iOS / iPadOS` | 防白苹果安全加固版 `MobileGestalt` 与系统配置工具箱（中英双语，支持双金库一键还原） |
| **[WQGuard](https://github.com/Kianuni/WQGuard)** | `iOS / macOS CLI` | 100% 只读开源沙盒越权检测、侧载 IPA 静态审查与固件 CVE 防护工具 |
| **[Enkard](https://github.com/Kianuni/Enkard)** | `iOS` | 纯离线、零云同步、绑定 Apple Secure Enclave 硬件安全芯片的 iPhone 私人卡包 |
| **[Camlo · 开幕](https://github.com/Kianuni/Camlo)** | `iOS / iPadOS 26–27` | 免电脑、免越狱一键应用上滑解锁变身、裸眼 3D 与动态锁屏壁纸 |

---

## 开源协议 / License

本项目基于 [MIT License](LICENSE) 开源。
