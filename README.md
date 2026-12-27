# LiquidTabFix v2 (2.3.0)

`LiquidTabFix` v2 是一款面向 iOS 26/27 Liquid Glass 生态的轻量 Theos 插件（`arm64` / `rootless`），用于优化底部 Tab 栏的液态玻璃样式，去除实心白底堆叠和底部硬边缘模糊，并提供支持「强制深色」的三档深色模式。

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
| **深色模式（实验性）** | `LiquidTabFix.darkMode` | `0`（关闭） | 三档分段控件：`0` 关闭（零 Hook、零开销）、`1` 跟随系统（读取系统外观）、`2` **强制深色**（跳过系统外观检测，无视 `Info.plist` 浅色锁，强制启用深色适配）。自动兼容旧版 `LiquidTabFix.adaptiveDarkMode` 偏好迁移。 |

## v2.3.0 主要更新

- **三档深色模式分段控件**：将原开关升级为 `关闭 / 跟随系统 / 强制深色` 分段控件。
- **新增强制深色（不跟随系统）**：选择「强制深色」时直接跳过 `CFPreferencesCopyAppValue("AppleInterfaceStyle")` 与 `UIScreen.traitCollection` 检测，解决部分 App 沙盒/写死浅色导致无法触发深色的问题。
- **统一判断收口**：所有 `UIWindow`、`UIViewController`、`UIView`、`UILabel`/`UITextView`/`UITextField` 和 `WKWebView` 的深色 Hook 统一通过 `LTFShouldApplyDarkNow()` 判断；关闭状态下依然完全不初始化 `AdaptiveDarkGroup`。
- **兼容旧偏好迁移**：首次读取时若尚未写入 `LiquidTabFix.darkMode`，会自动读取旧版 `LiquidTabFix.adaptiveDarkMode` 进行迁移。

## GitHub Actions 云端编译步骤

1. 将解压后的 `LiquidTabFix-v2/` 内所有文件（包含隐藏目录 `.github/workflows/build.yml`）推送到你的 GitHub 仓库根目录（`main` 或 `master` 分支）。
2. 打开仓库的 **Actions** 页面，选择 **Build LiquidTabFix** 工作流。
3. 工作流会在 `macos-26` runner 上安装 `ldid`、`dpkg`、`make` 与 `Theos`，链接 Xcode 自带的 iOS SDK，并编译产出 **rootless** `.deb` 与 `LiquidTabFix.dylib`。
4. 在本次运行页面的 **Artifacts** 区域下载 `LiquidTabFix-v2-artifacts`。
