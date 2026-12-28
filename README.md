# LiquidTabFix v2 (2.4.0)

`LiquidTabFix` v2 是一款面向 iOS 26/27 Liquid Glass 生态的轻量 Theos 插件（`arm64` / `rootless`），用于优化底部 Tab 栏的液态玻璃样式，去除实心白底堆叠和底部硬边缘模糊，并提供支持「按时间」与「强制深色」的三档深色模式。

## 手势呼出设置面板

- 在任意普通 App 窗口内，用 **三指长按屏幕 0.7 秒** 即可弹出原生风格的 **LiquidTabFix** 设置面板（支持浅色 / 深色与 Liquid Glass 外观）。
- 所有设置按 App 独立保存在 `NSUserDefaults.standardUserDefaults` 中（热路径使用静态内存缓存，零额外开销）。
- 切换开关或深色模式后立即触发刷新；面板内提供 **恢复默认设置** 按钮。
- 提示：**切换「深色模式（实验性）」后重开 App 效果最完整**。

## 功能与默认值

| 设置项 | Preferences Key | 默认值 | 说明 |
| --- | --- | --- | --- |
| **透明穿透底栏** | `LiquidTabFix.clearTabBarBackground` | `YES` | 移除 `UITabBar` / `_UIBarBackground` 实心白底条，启用透明 `UITabBarAppearance` 与底部内容延伸（`UIRectEdgeBottom`），保护凸起中间按钮、小红点徽标和 Liquid Glass 胶囊视图。 |
| **移除底部边缘模糊带** | `LiquidTabFix.hideBottomEdgeEffect` | `YES` | 通过签名校验 + `@try/@catch` 安全隐藏 iOS 26/27 底部 `UIScrollEdgeEffect` / `bottomEdgeEffect` / 底部 `_UIScrollPocket` 模糊带，**绝不触碰顶部边缘效果** 或浮动胶囊本身。 |
| **深色模式（实验性）** | `LiquidTabFix.darkMode` | `0`（关闭） | 三档分段控件：`0` 关闭（零 Hook、零开销）、`1` **按时间**（默认 `06:00` 浅色、`17:30` 深色，可在面板内用时间选择器自定义）、`2` **强制深色**（始终强制启用深色适配）。 |
| **浅色开始时间** | `LiquidTabFix.lightStartMinutes` | `360`（`06:00`） | 仅在「按时间」模式下展开显示，支持 24 小时制自定义。 |
| **深色开始时间** | `LiquidTabFix.darkStartMinutes` | `1050`（`17:30`） | 仅在「按时间」模式下展开显示，支持 24 小时制自定义。 |

## v2.4.0 主要更新

- **移除「跟随系统」，改为「按时间」**：彻底移除在沙盒/锁定浅色 App 中失效的 `AppleInterfaceStyle` 与 `traitCollection` 检测逻辑，分段控件保持清爽 3 档：`关闭 / 按时间 / 强制深色`。
- **可自定义时间段**：默认 **06:00 浅色、17:30 深色**，选中「按时间」时自动展开两行原生 `UIDatePicker`（24 小时制 `HH:mm`），兼容常规和跨午夜反向区间。
- **低开销自动切换**：启动与切回前台时检查时间，并使用单次精准 `NSTimer` 对齐下一个切换点自动刷新，零每秒轮询。
- **兼容旧版偏好**：保留旧版 `LiquidTabFix.adaptiveDarkMode` 自动迁移（原开启迁移至「按时间」）。

## GitHub Actions 云端编译步骤

1. 将解压后的 `LiquidTabFix-v2/` 内所有文件（包含隐藏目录 `.github/workflows/build.yml`）推送到你的 GitHub 仓库根目录（`main` 或 `master` 分支）。
2. 打开仓库的 **Actions** 页面，选择 **Build LiquidTabFix** 工作流。
3. 工作流会在 `macos-26` runner 上安装 `ldid`、`dpkg`、`make` 与 `Theos`，链接 Xcode 自带的 iOS SDK，并编译产出 **rootless** `.deb` 与 `LiquidTabFix.dylib`。
4. 在本次运行页面的 **Artifacts** 区域下载 `LiquidTabFix-v2-artifacts`。

