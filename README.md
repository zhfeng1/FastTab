<div align="center">

<img src="assets/icon.png" alt="FastTab Icon" width="120" height="120" />

# FastTab

**macOS 原生窗口、页签与待办切换工具**

*跨桌面切换窗口 · 无插件切换页签与 AI 会话 · 从待办一键回到工作现场*

<p>
  <a href="https://github.com/zhfeng1/FastTab/releases/latest">
    <img src="https://img.shields.io/github/v/release/zhfeng1/FastTab?style=flat-square&color=0A84FF&label=Release" alt="Latest Release" />
  </a>
  <img src="https://img.shields.io/badge/macOS-13.0%2B-111111?style=flat-square&logo=apple&logoColor=white" alt="macOS 13+" />
  <img src="https://img.shields.io/badge/Swift-AppKit-F05138?style=flat-square&logo=swift&logoColor=white" alt="Swift + AppKit" />
  <img src="https://img.shields.io/badge/Dependencies-Zero-34C759?style=flat-square" alt="Zero Dependencies" />
  <img src="https://img.shields.io/badge/Arch-Apple%20Silicon%20%7C%20Source%20Intel-5856D6?style=flat-square" alt="Architecture" />
</p>

[界面预览](#-界面预览) · [下载安装](#-下载与安装) · [待办清单](#待办清单) · [快捷键指南](#-快捷键指南) · [支持应用](#-页签切换支持矩阵) · [权限配置](#-首次权限配置) · [技术架构](#-技术架构) · [常见问题](#-常见问题)

</div>

---

## 📸 界面预览

<div align="center">
  <a href="assets/screenshots/window-switcher.png">
    <img src="assets/screenshots/window-switcher.png" alt="FastTab 跨桌面窗口切换" width="100%" />
  </a>
  <p><strong>跨桌面窗口切换</strong> — <sub>全桌面 Space 窗口 MRU 索引，亚 5ms 呈现毛玻璃浮层</sub></p>
</div>

<table>
  <tr>
    <td width="50%" align="center">
      <a href="assets/screenshots/tab-switcher.png">
        <img src="assets/screenshots/tab-switcher.png" alt="FastTab 同窗口页签切换" width="100%" />
      </a>
      <br />
      <strong>同窗口页签切换</strong>
      <br />
      <sub>支持 Chromium、JetBrains 与 macOS 原生标签栏应用</sub>
    </td>
    <td width="50%" align="center">
      <a href="assets/screenshots/agent-switcher.png">
        <img src="assets/screenshots/agent-switcher.png" alt="FastTab AI 应用会话切换" width="100%" />
      </a>
      <br />
      <strong>AI 应用会话切换</strong>
      <br />
      <sub>免插件识别应用内页签与侧栏会话，按最近使用排序</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" align="center">
      <a href="assets/screenshots/todo-hud.png">
        <img src="assets/screenshots/todo-hud.png" alt="FastTab 跨应用上下文待办" width="100%" />
      </a>
      <br />
      <strong>跨应用上下文待办</strong>
      <br />
      <sub>自动绑定网页、IDE 页签或 AI 会话，10 分钟自动归档</sub>
    </td>
    <td width="50%" align="center">
      <a href="assets/screenshots/quick-launch.png">
        <img src="assets/screenshots/quick-launch.png" alt="FastTab 极速应用启动器" width="100%" />
      </a>
      <br />
      <strong>极速应用启动器</strong>
      <br />
      <sub>按 <code>A–Z</code> / <code>0–9</code> 一键直达应用，绿点标示运行状态</sub>
    </td>
  </tr>
</table>

---

## ✨ [v0.4.0](https://github.com/zhfeng1/FastTab/releases/tag/v0.4.0) 新增：从待办回到工作现场

在浏览器里看 GitHub Issue 时，双击 `⌃`，按回车保存。切到 AI 对话，再记一条。下次打开[待办清单](#待办清单)，点击其中一条，就能回到对应的网页或会话。网页关了可以重新打开；同一窗口里有多个会话，也能按会话 ID 找回。

用 `⌘D` 标记完成，10 分钟后自动归档。面板打开时再双击 `⌃`，即可查看和恢复已归档的待办。

---

## 🚀 核心特性

- **⚡ 亚 5ms 响应的窗口索引**：后台通过 `AXObserver`、`NSWorkspace` 与增量同步常驻维护全桌面 Space 窗口 MRU 列表，触发热键直接读取内存热缓存，告别卡顿。
- **🗂️ 同窗口页签切换 + 智能降级**：`⌥ + Tab` 原生支持主流 Chromium 浏览器（进程内预编译 AppleScript）、JetBrains 全家桶（无插件 Accessibility 树解析）以及 **所有采用 macOS 原生 `NSWindow` 标签栏的应用**（Ghostty、Finder、Terminal、Safari、Preview、Xcode 等）；遇到普通应用或单页签窗口时自动切换同应用其他窗口。
- **💨 极速盲切（默认 `150 ms`，`0–400 ms` 可调）**：轻按并立即松开修饰键直接切回上一项，零视觉打扰；按住超过阈值或连续按 `Tab` 立即呈现居中毛玻璃 HUD。
- **🎯 防误触的克制交互**：居中毛玻璃浮层支持方向键导航、`W` 原地关闭窗口/页签、`Enter` / `Space` 确认、鼠标**仅点击切换**（不劫持悬停）、`Esc` 或点击外部取消。
- **📌 跨应用待办**：自动填入当前标题，同一网页或 AI 会话不重复创建。清单保存在本机，重启后仍可使用。
- **🪶 纯原生零依赖**：使用 Swift 和 AppKit 开发，无第三方 Swift Package，常驻菜单栏。
- **🩺 内置诊断与可观测性**：菜单栏实时显示辅助功能授权与监听状态，内置「3 秒后诊断前台窗口页签（自动复制报告）」与一键查看 `FastTab.log` 性能日志。

---

## ⌨️ 快捷键指南

### 默认快捷键

可从菜单栏调整每项功能的触发方式。双击指连续按下并松开两次同一个修饰键，不需要同时按其他键。

| 功能 | 默认触发 | 说明 |
| :--- | :--- | :--- |
| 切换 App / 跨桌面窗口 | <kbd>⌘</kbd> + <kbd>Tab</kbd>（反向 <kbd>⇧</kbd>） | 跨所有桌面 Space 按 MRU 顺序切换窗口，主标题突出显示 App 名称 |
| 切换页签 / 同应用窗口 | <kbd>⌥</kbd> + <kbd>Tab</kbd>（反向 <kbd>⇧</kbd>） | 切换当前窗口内页签（非页签/单页签窗口自动降级为同应用其他窗口） |
| 快速启动 | 双击 <kbd>⌥</kbd> | 按 `A–Z` 或 `0–9` 启动或切换到已绑定的应用 |
| 待办清单 | 双击 <kbd>⌃</kbd> | 打开待办，再次触发在待办和归档之间切换，`Esc` 关闭 |

### 待办清单

| 操作 | 效果 |
| :--- | :--- |
| `Enter` | 输入框有标题时保存待办；为空时打开高亮项。自动填入的标题默认全选，直接输入即可替换。 |
| 鼠标悬停 / 滚动 | 高亮指针下的待办，保留输入框内容。点击才打开关联位置。 |
| `↑` / `↓` 或 `Tab` / `⇧ Tab` | 切换高亮项，清除自动填入的标题，保留手动输入的文字。 |
| `⌘E` | 编辑高亮项的标题，`Enter` 保存，`Esc` 取消。 |
| `⌘D` | 标记完成，**10 分钟后归档**。在此期间再次按下可撤销。 |
| 再次双击 `⌃` 或点击「查看归档」 | 切换到归档列表。按 `Enter` 打开原位置，`⌘D` 恢复到待办。 |

**返回原位置**：Chromium 浏览器和 Safari 按 URL 查找已打开的页签，找不到时在原浏览器重新打开。JetBrains 和原生标签栏应用尝试定位仍打开的页签。主流 AI 桌面应用按会话 ID 或对话链接返回对应会话。其他应用按窗口定位。

**绑定本地会话（Codex）**：FastTab 从 `~/.codex/session_index.jsonl`（支持 `CODEX_HOME`）读取会话标题和 ID，不读取聊天正文。标题唯一时自动绑定，绑定后改名不影响跳转。若显示「未绑定会话」，在目标对话中按 `⌘⌥L` 复制深链，再在待办清单选中对应项按 `⌘L` 绑定。只有手动绑定时才读取剪贴板。

**去重与存储**：重复添加同一网页 URL 或 AI 会话时，FastTab 会选中原记录；若已完成或归档，则恢复原记录并保留原标题。清单保存在 `~/Library/Application Support/FastTab/todos.json`。归档不会关闭网页，也不会改变原应用的会话状态。

### 窗口与页签浮层操作

| 快捷键 / 操作 | 行为说明 |
| :--- | :--- |
| 松开 <kbd>⌘</kbd> / <kbd>⌥</kbd> | 按住模式下立即提交并切换到当前选中项 |
| <kbd>Tab</kbd> / <kbd>⇧</kbd> + <kbd>Tab</kbd> / <kbd>↑</kbd> <kbd>↓</kbd> <kbd>←</kbd> <kbd>→</kbd> | 在浮层列表中前后移动选中项（双击常驻浮层可直接按 `Tab` 步进） |
| <kbd>⌘</kbd> + <kbd>`</kbd> | 按住 `⌘` 会话中反向步进 |
| <kbd>W</kbd> | 关闭当前选中的窗口或页签，并原地刷新列表。AI 应用会话列表仅支持切换，不会关闭或归档会话。 |
| <kbd>Enter</kbd> / <kbd>Space</kbd> / **鼠标点击** | 确认并切换到选中项 |
| <kbd>Esc</kbd> / **点击浮层外部** | 取消本次切换 |
| <kbd>⌘</kbd> + <kbd>,</kbd> | 关闭浮层并打开「FastTab 偏好设置」 |

---

## 🧩 页签切换支持矩阵

| 类型 | 支持的应用 | 实现机制 |
| :--- | :--- | :--- |
| **Chromium 浏览器** | Google Chrome（含 Canary / Beta）、Brave、Microsoft Edge、Vivaldi、ego-lite / ego | 进程内预编译 AppleScript + 后台预热缓存 |
| **JetBrains IDE** | IntelliJ IDEA、WebStorm、PyCharm、GoLand、CLion、Rider 等全部 `com.jetbrains.*` | 无插件 Accessibility (AX) 树智能评分识别 |
| **AI 桌面应用** | 主流 AI 桌面客户端（持续扩展中） | 通过辅助功能识别应用内标签栏与侧栏会话，无需安装插件 |
| **macOS 原生 `NSWindow` 标签页** | Ghostty、Finder、Terminal、Safari、Preview、TextEdit、Xcode 等所有原生标签栏应用 | 通用浅层 `AXTabGroup` / `AXTabButton` 自动识别（无需插件与自动化权限） |
| **其他所有应用** | VS Code、微信等非原生标签页应用 | 自动降级为同应用多窗口 MRU 切换 |

### AI 桌面应用会话切换

使用现有的「切换页签」快捷键（默认 `⌥ + Tab`）。有多个可识别的应用内页签时，优先切换页签；否则列出侧栏已加载的会话，按最近使用顺序切换。可用方向键选择、回车确认，或点击列表中的目标。此功能不需要事先添加待办。

如果找不到某个会话，请展开应用侧栏和对应的项目分组。FastTab 不会扫描全部历史对话，也不会把新建、项目分组或归档按钮当成会话。仍无法识别时，可用菜单栏的「3 秒后诊断前台窗口页签」查看识别数量。

---

## 📦 下载与安装

### 方式一：直接下载预编译版本（推荐 · Apple Silicon）

1. 从 [**GitHub Releases**](https://github.com/zhfeng1/FastTab/releases/latest) 下载 `FastTab-v*-macos-arm64.zip` 和同名 `.sha256` 文件。在下载目录中校验（以 v0.4.0 为例）：
   ```bash
   shasum -a 256 -c FastTab-v0.4.0-macos-arm64.zip.sha256
   ```
2. 确认输出为 `OK` 后，退出旧版 FastTab，解压并将 `FastTab.app` 拖入 `/Applications`（应用程序）文件夹。
3. 发行包使用 **ad-hoc 签名**，未经过 Apple 公证。如 macOS 阻止打开，请先确认下载来源和校验结果，再执行：
   ```bash
   xattr -cr /Applications/FastTab.app
   open /Applications/FastTab.app
   ```

### 方式二：从源码本地构建（Apple Silicon & Intel 均适用）

运行要求为 **macOS 13.0+**。编译源码需要 **macOS 26 SDK**（Xcode 26 或对应的 Command Line Tools），以支持新版玻璃浮层；旧版系统使用毛玻璃效果。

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
   - 在 Chrome、Brave、Edge、ego-lite 等浏览器中切换页签，或在支持的浏览器（含 Safari）中使用网页待办时，系统可能请求 Apple Events 权限，点击「**允许**」即可。
3. **屏幕录制（可选）**
   - 仅用于获取跨桌面 Space 中尚未访问窗口的完整标题；不开启也不影响核心切换。

---

## ⚙️ 偏好设置与诊断工具

点击菜单栏图标（`macwindow.on.rectangle`）或在浮层打开时按 <kbd>⌘</kbd> + <kbd>,</kbd> 可进入设置面板：

- **触发方式**：窗口和页签支持 `⌘ + Tab`、`⌥ + Tab` 或双击修饰键。快速启动和待办清单支持双击 `⌘`、`⌥`、`⌃` 或 `⇧`。如默认键已被占用，请在菜单栏中查看实际分配。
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
    Tab --> Agent["AgentAXTabProvider<br/>AI 桌面应用页签与会话"]
    Tab --> Native["NativeWindow Provider<br/>通用原生 NSWindow AXTabGroup"]
    Ctrl --> HUD["SwitcherHUD<br/>居中毛玻璃浮层"]
    Ctrl --> Todo["TodoController<br/>待办与归档"]
    Todo --> Store["TodoStore<br/>本地存储与去重"]
    Todo --> Nav["TodoNavigator<br/>捕获和恢复关联位置"]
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
| `AgentAXTabProvider.swift` | AI 桌面应用的页签、侧栏会话识别与激活 |
| `PrivateAPIs.swift` | SkyLight / `SLPSSetFrontProcessWithOptions` 跨空间聚焦封装 |
| `HUDPanel.swift` / `SwitcherHUD.swift` / `QuickLaunchHUD.swift` | 共用圆角浮层、窗口与页签切换、快速启动 |
| `TodoController.swift` / `TodoHUD.swift` / `TodoStore.swift` | 待办交互、定时归档、去重与本地存储 |
| `TodoNavigator.swift` / `CodexThreadIndex.swift` | 记录关联位置，按网页 URL、会话 ID 或窗口与页签信息跳转 |
| `SettingsWindowController.swift` | 原生偏好设置窗口与权限状态卡片 |
| `Models.swift` / `FastLog.swift` | 核心领域模型与异步后台性能日志 |

</details>

---

## ❓ 常见问题

<details>
<summary><strong>升级后，之前的待办在哪里？</strong></summary>

如果你使用过带待办功能的开发版，旧清单中的未完成项仍在原列表，没有完成时间的已完成项会直接进入归档。若检测到同一网页或会话的重复记录，FastTab 会先在 `~/Library/Application Support/FastTab/` 备份原清单为 `todos-before-dedup-*.json`，再合并重复项，优先保留未完成的记录。

</details>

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
