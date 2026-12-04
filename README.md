# FastTab

原生 Swift + AppKit 打造的极速 macOS 窗口与页签切换工具。

## 功能特性
- **`⌘ + Tab` / `⌘ + ⇧ + Tab`**：跨所有桌面 Space 按 MRU 顺序极速切换窗口（后台常驻索引，打开延迟 <5ms）。
- **`⌥ + Tab` / `⌥ + ⇧ + Tab`**：切换当前窗口内页签，支持 **Chrome、ego-lite、IntelliJ IDEA（无插件 AX）** 及其他 Chromium / JetBrains 应用；非目标应用或单页签窗口自动降级为切换**同应用其他窗口**。
- **80ms 极速盲切**：轻按即刻松手直接切到上一项，不闪浮层；按住超过 80ms 或连续按 Tab 弹出居中毛玻璃 HUD（应用图标 + 文字样式）。
- **浮层快捷操作**：`↑↓` / 鼠标悬停选择、`W` 关闭选中窗口/页签、`Esc` 取消、`Enter` / 鼠标点击确认。

## 构建与运行
```bash
chmod +x scripts/build_app.sh
./scripts/build_app.sh
open dist/FastTab.app
```

## 首次权限配置
1. **辅助功能**（必需）：系统设置 → 隐私与安全性 → 辅助功能 → 勾选 `FastTab`。授权后软件会自动启动监听，无需重启。
2. **自动化**（Chrome / ego-lite 首次按 `⌥ + Tab` 时系统自动弹窗）：点击「允许」即可。
3. **屏幕录制**（可选）：若跨桌面 Space 的未访问窗口需要显示标题，可按需开启。
