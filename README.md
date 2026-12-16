<div align="center">

<img src="assets/icon.png" alt="FastTab Icon" width="120" height="120" />

# FastTab

**原生 Swift + AppKit 打造的极速 macOS 窗口与页签切换工具**

*跨桌面 Space 的毫秒级窗口切换 · 浏览器与 JetBrains 无插件页签切换 · 零闪烁极速盲切*

<p>
  <a href="https://github.com/zhfeng1/FastTab/releases/latest">
    <img src="https://img.shields.io/github/v/release/zhfeng1/FastTab?style=flat-square&color=0A84FF&label=Release" alt="Latest Release" />
  </a>
  <img src="https://img.shields.io/badge/macOS-13.0%2B-111111?style=flat-square&logo=apple&logoColor=white" alt="macOS 13+" />
  <img src="https://img.shields.io/badge/Swift-5.10%2B-F05138?style=flat-square&logo=swift&logoColor=white" alt="Swift 5.10+" />
  <img src="https://img.shields.io/badge/Dependencies-Zero-34C759?style=flat-square" alt="Zero Dependencies" />
  <img src="https://img.shields.io/badge/Arch-Apple%20Silicon%20%7C%20Source%20Intel-5856D6?style=flat-square" alt="Architecture" />
</p>

[下载安装](#-下载与安装) · [核心特性](#-核心特性) · [快捷键指南](#-快捷键指南) · [支持应用](#-页签切换支持矩阵) · [权限配置](#-首次权限配置) · [技术架构](#-技术架构) · [常见问题](#-常见问题)

</div>

---

## ✨ 为什么做 FastTab？

macOS 原生的 `⌘ + Tab` 只能按「应用」维度切换，跨桌面 Space 找具体窗口效率偏低；而在浏览器和 IDE 中高频往返于最近两个页签时，又往往需要记忆多套完全不同的快捷键。

**FastTab** 用纯原生 **Swift + AppKit + CGEventTap** 重新梳理了日常高频切换链路：
- 用 **`⌘ + Tab`** 以 **窗口** 为粒度跨所有 Space 按 MRU（最近使用）顺序极速切换；
- 用 **`⌥ + Tab`** 以 **页签** 为粒度在当前窗口内按 MRU 顺序极速切换，非页签应用自动降级为切换同应用其他窗口；
- 轻按即刻松手直接盲切，连浮层都不闪一下。

---

## 🚀 核心特性

- **⚡ 亚 5ms 响应的窗口索引**：后台通过 `AXObserver`、`NSWorkspace` 与增量同步常驻维护全桌面 Space 窗口 MRU 列表，触发热键直接读取内存热缓存，告别卡顿。
- **🗂️ 同窗口页签切换 + 智能降级**：`⌥ + Tab` 原生支持主流 Chromium 浏览器（进程内预编译 AppleScript）、JetBrains 全家桶（无插件 Accessibility 树解析）以及 **所有采用 macOS 原生 `NSWindow` 标签栏的应用**（Ghostty、Finder、Terminal、Safari、Preview、Xcode 等）；遇到普通应用或单页签窗口时自动切换同应用其他窗口。
- **💨 极速盲切（默认 `150 ms`，`0–400 ms` 可调）**：轻按并立即松开修饰键直接切回上一项，零视觉打扰；按住超过阈值或连续按 `Tab` 立即呈现居中毛玻璃 HUD。
- **🎯 防误触的克制交互**：居中毛玻璃浮层支持方向键导航、`W` 原地关闭窗口/页签、`Enter` / `Space` 确认、鼠标**仅点击切换**（不劫持悬停）、`Esc` 或点击外部取消。
- **🪶 纯原生零依赖**：无 Electron、无任何第三方 Swift Package，核心可执行文件约 500 KB，以 `LSUIElement` 轻驻菜单栏，被动观测 `⌘ + W` / `⌘ + Q` 即时清理失效缓存。
- **🩺 内置诊断与可观测性**：菜单栏实时显示辅助功能授权与监听状态，内置「3 秒后诊断前台窗口页签（自动复制报告）」与一键查看 `FastTab.log` 性能日志。

---

## ⌨️ 快捷键指南

### 触发切换（4 种触发方式自由选择）

「切换 App / 跨桌面窗口」与「切换页签 / 同应用窗口」均可在设置面板或菜单栏中从 **`⌘ + Tab`**、**`⌥ + Tab`**、**`双击 ⌘`**、**`双击 ⌥`**、**`关闭`** 自由选择（冲突时自动互换）：

| 功能 | 默认触发 | 说明 |
| :--- | :--- | :--- |
| 切换 App / 跨桌面窗口 | <kbd>⌘</kbd> + <kbd>Tab</kbd>（反向 <kbd>⇧</kbd>） | 跨所有桌面 Space 按 MRU 顺序切换窗口，主标题突出显示 App 名称 |
| 切换页签 / 同应用窗口 | <kbd>⌥</kbd> + <kbd>Tab</kbd>（反向 <kbd>⇧</kbd>） | 切换当前窗口内页签（非页签/单页签窗口自动降级为同应用其他窗口） |
| 双击模式（可选） | <kbd>双击 ⌘</kbd> / <kbd>双击 ⌥</kbd> | 纯修饰键双击（自动过滤 `⌘+C`/`⌘+V` 等组合键）立即弹出常驻浮层，再次双击可关闭 |

### 待办清单

双击 `⌃`（默认快捷键）打开待办清单，按回车保存自动填入的标题，也可以先输入自己的标题。

鼠标悬停或滚动只改变高亮行，不会清空默认标题。按 `↑` / `↓` 选择时会清除自动填入的标题，保留手动输入的文字。点击待办，或在输入框为空时按回车，即可跳转。按 `⌘E` 编辑标题。

按 `⌘D` 完成待办，**10 分钟后自动归档**，期间再按 `⌘D` 可以撤销。面板打开时再次触发待办快捷键（默认双击 `⌃`），或点击「查看归档」，即可在待办与归档列表间切换。归档中按回车打开原位置，按 `⌘D` 恢复到待办。归档只影响 FastTab 清单，不会关闭网页或归档 Codex 中的对话。

同一网页 URL 或同一 Codex 会话只保留一条待办。重复添加会选中已有记录；若已完成或归档，则恢复原记录，保留原有标题。升级时，旧版没有完成时间的已完成项直接进入归档；合并已有重复记录前会在 `~/Library/Application Support/FastTab/` 中备份原清单。

Codex 本地会话按会话 ID 打开，即使多个会话共用一个窗口，或绑定后改了会话名，也能回到对应会话。

FastTab 只用本地 `~/.codex/session_index.jsonl`（支持 `CODEX_HOME`）中的标题和 ID 匹配会话，不读取聊天正文。启动时会为标题唯一匹配的旧待办补全 ID。若显示「未绑定会话」，在目标会话按 `⌘⌥L` 复制深链，再在待办清单选中该项按 `⌘L` 绑定。只有手动绑定时才读取剪贴板。

### HUD 浮层操作

| 快捷键 / 操作 | 行为说明 |
| :--- | :--- |
| 松开 <kbd>⌘</kbd> / <kbd>⌥</kbd> | 按住模式下立即提交并切换到当前选中项 |
| <kbd>Tab</kbd> / <kbd>⇧</kbd> + <kbd>Tab</kbd> / <kbd>↑</kbd> <kbd>↓</kbd> <kbd>←</kbd> <kbd>→</kbd> | 在浮层列表中前后移动选中项（双击常驻浮层可直接按 `Tab` 步进） |
| <kbd>⌘</kbd> + <kbd>`</kbd> | 按住 `⌘` 会话中反向步进 |
| <kbd>W</kbd> | 直接关闭当前选中的窗口或页签，并原地刷新列表 |
| <kbd>Enter</kbd> / <kbd>Space</kbd> / **鼠标点击** | 确认并切换到选中项 |
| <kbd>Esc</kbd> / **点击浮层外部** | 取消本次切换 |
| <kbd>⌘</kbd> + <kbd>,</kbd> | 关闭浮层并打开「FastTab 偏好设置」 |

---

## 🧩 页签切换支持矩阵

| 类型 | 支持的应用 | 实现机制 |
| :--- | :--- | :--- |
| **Chromium 浏览器** | Google Chrome（含 Canary / Beta）、Brave、Microsoft Edge、Vivaldi、ego-lite / ego | 进程内预编译 AppleScript + 后台预热缓存 |
| **JetBrains IDE** | IntelliJ IDEA、WebStorm、PyCharm、GoLand、CLion、Rider 等全部 `com.jetbrains.*` | 无插件 Accessibility (AX) 树智能评分识别 |
| **macOS 原生 `NSWindow` 标签页** | Ghostty、Finder、Terminal、Safari、Preview、TextEdit、Xcode 等所有原生标签栏应用 | 通用浅层 `AXTabGroup` / `AXTabButton` 自动识别（无需插件与自动化权限） |
| **其他所有应用** | VS Code、微信等非原生标签页应用 | 自动降级为同应用多窗口 MRU 切换 |

---

## 📦 下载与安装

### 方式一：直接下载预编译版本（推荐 · Apple Silicon）

1. 前往 [**Releases 页面**](https://github.com/zhfeng1/FastTab/releases/latest) 下载最新版本的 `FastTab-v*-macos-arm64.zip`。
2. 解压后将 `FastTab.app` 拖入 `/Applications`（应用程序）文件夹。
3. 由于发行包使用本地 **ad-hoc 签名**（未经过 Apple 公证），首次从浏览器下载打开前请在终端移除隔离属性：
   ```bash
   xattr -cr /Applications/FastTab.app
   open /Applications/FastTab.app
   ```

### 方式二：从源码本地构建（Apple Silicon & Intel 均适用）

环境要求：**macOS 13.0+**，已安装 Xcode Command Line Tools（Swift 5.10+）。

```bash
git clone https://github.com/zhfeng1/FastTab.git
cd FastTab
chmod +x scripts/build_app.sh
./scripts/build_app.sh
open dist/FastTab.app
```

> 构建产物位于 `dist/FastTab.app`，如需常驻使用，直接拖入 `/Applications` 即可。

---

## 🔐 首次权限配置

首次启动时若尚未授权，系统会弹出原生辅助功能授权提示（不会弹出设置窗口遮挡）：

1. **辅助功能（必需）**
   - 路径：**系统设置 → 隐私与安全性 → 辅助功能** → 勾选 `FastTab`。
   - 授权后 FastTab 会通过定时检测**自动启动热键监听**，无需手动重启应用。
2. **自动化（按需触发）**
   - 首次在 Chrome / Brave / Edge / ego-lite 等浏览器中按下 `⌥ + Tab` 时，系统会自动弹窗请求 Apple Events 权限，点击「**允许**」即可。
3. **屏幕录制（可选）**
   - 仅用于获取跨桌面 Space 中尚未访问窗口的完整标题；不开启也不影响核心切换。

---

## ⚙️ 偏好设置与诊断工具

点击菜单栏图标（`macwindow.on.rectangle`）或在浮层打开时按 <kbd>⌘</kbd> + <kbd>,</kbd> 可进入设置面板：

- **触发方式自由配置**：为「切换 App / 跨桌面窗口」与「切换页签 / 同应用窗口」分别从 `⌘ + Tab`、`⌥ + Tab`、`双击 ⌘`、`双击 ⌥`、`关闭` 中自由选择，默认分别为 `⌘ + Tab` 与 `⌥ + Tab`。
- **极速盲切延迟滑块**：支持 `0 ms`（立即显示浮层）至 `400 ms` 以 `10 ms` 为步进自由微调，默认 `150 ms`。
- **3 秒后诊断前台窗口页签**：点击后切到目标浏览器或 IDE，3 秒后自动输出当前窗口的页签抓取诊断报告并复制到剪贴板。
- **性能日志**：一键打开 `FastTab.log`，记录每次触发延迟、窗口命中数与事件监听状态。

---

## 🏗️ 技术架构

```mermaid
flowchart LR
    Tap["HotkeyManager<br/>CGEventTap (headInsert)"] --> Ctrl["SwitcherController<br/>状态机 · 盲切延迟"]
    Ctrl --> Win["WindowTracker<br/>MRU 索引 · AXObserver"]
    Ctrl --> Tab["TabProviderManager<br/>页签缓存 · 降级调度"]
    Win --> API["PrivateAPIs<br/>SkyLight / SLPS 跨 Space 聚焦"]
    Tab --> Chrome["Chromium Provider<br/>编译态 AppleScript"]
    Tab --> JB["JetBrains Provider<br/>无插件 AX 树解析"]
    Tab --> Native["NativeWindow Provider<br/>通用原生 NSWindow AXTabGroup"]
    Ctrl --> HUD["SwitcherHUD<br/>居中毛玻璃浮层"]
```

<details>
<summary>📂 源码模块一览（<code>Sources/FastTab/</code>）</summary>

| 文件 | 职责 |
| :--- | :--- |
| `main.swift` / `AppDelegate.swift` | 应用入口、菜单栏 UI、权限轮询与偏好持久化 |
| `HotkeyManager.swift` | 零阻塞 `CGEventTap` 热键拦截与外部关闭事件观测 |
| `SwitcherController.swift` | 会话状态机、盲切延迟调度、页签与同应用降级协调 |
| `WindowTracker.swift` | 跨 Space 窗口 MRU 索引、`AXObserver` 与后台增量同步 |
| `TabProviders.swift` | Chromium AppleScript 与 JetBrains AX 页签发现/激活/关闭 |
| `PrivateAPIs.swift` | SkyLight / `SLPSSetFrontProcessWithOptions` 跨空间聚焦封装 |
| `SwitcherHUD.swift` | 原生 AppKit 居中毛玻璃浮层与键盘/点击交互 |
| `SettingsWindowController.swift` | 原生偏好设置窗口与权限状态卡片 |
| `Models.swift` / `FastLog.swift` | 核心领域模型与异步后台性能日志 |

</details>

---

## ❓ 常见问题

<details>
<summary><strong>打开下载的 FastTab.app 提示“已损坏”或“无法验证开发者”？</strong></summary>

FastTab 发行包采用本地 ad-hoc 签名，未购买 Apple Developer 证书公证。运行以下命令清除 macOS 隔离属性后即可正常打开：
```bash
xattr -cr /Applications/FastTab.app
```
如果仍介意签名，也可直接通过上方的「从源码本地构建」在本机编译运行。

</details>

<details>
<summary><strong>更新版本或重新编译后快捷键失效了怎么办？</strong></summary>

由于 ad-hoc 签名每次重新编译都会变更二进制哈希，macOS 辅助功能可能仍绑定旧版签名。只需在 **系统设置 → 隐私与安全性 → 辅助功能** 中先选中 `FastTab` 点减号（`-`）移除，再重新添加即可。

</details>

<details>
<summary><strong>IntelliJ IDEA / JetBrains IDE 的页签切换需要装插件吗？</strong></summary>

不需要。FastTab 通过 macOS Accessibility 树自动定位编辑器标签栏并结合窗口标题与文件后缀打分，零插件即可支持 JetBrains 全系 IDE 的页签切换与关闭。

</details>

---

<div align="center">

<sub>Built with pure Swift & AppKit for speed.</sub>

</div>
