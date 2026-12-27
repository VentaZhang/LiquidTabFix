# LiquidTabFix v2 (2.0.2)

`LiquidTabFix` v2 是一款面向 iOS 26/27 Liquid Glass 生态的轻量 Theos 插件（`arm64` / `rootless`），在保持 **杭州公共交通** 透明穿透底栏稳定效果的同时，针对 **铁路 12306** 等复杂大型 App 完成了防闪退加固，并修复了实验性自适应深色模式的系统外观检测死锁。

## 手势呼出设置面板

- 在任意普通 App 窗口内，用 **三指长按屏幕 0.7 秒** 即可弹出原生风格的 **LiquidTabFix** 设置面板（支持浅色 / 深色与 Liquid Glass 外观）。
- 所有开关按 App 独立保存在 `NSUserDefaults.standardUserDefaults` 中（热路径使用静态内存缓存，零额外开销）。
- 切换开关后立即触发刷新；面板内提供 **恢复默认设置** 按钮。
- 提示：**切换「自适应深色模式（实验性）」后重开 App 效果最完整**。

## 功能开关与默认值

| 开关名称 | Preferences Key | 默认值 | 说明 |
| --- | --- | --- | --- |
| **透明穿透底栏** | `LiquidTabFix.clearTabBarBackground` | `YES` | 移除 `UITabBar` / `_UIBarBackground` 实心白底条，启用透明 `UITabBarAppearance` 与底部内容延伸（`UIRectEdgeBottom`），保护凸起中间按钮、小红点徽标和 Liquid Glass 胶囊视图。 |
| **移除底部边缘模糊带** | `LiquidTabFix.hideBottomEdgeEffect` | `YES` | 通过签名校验 + `@try/@catch` 安全隐藏 iOS 26/27 底部 `UIScrollEdgeEffect` / `bottomEdgeEffect` / 底部 `_UIScrollPocket` 模糊带，**绝不触碰顶部边缘效果** 或浮动胶囊本身。 |
| **自适应深色模式（实验性）** | `LiquidTabFix.adaptiveDarkMode` | `NO` | 默认关闭时 **完全不初始化** `AdaptiveDarkGroup`（对 `UIView`/`UILabel`/`UITextView`/`UITextField`/`WKWebView` 零 Hook、零开销）。开启后直接读取系统全局 `AppleInterfaceStyle`（不受 `Info.plist` 锁定 Light 影响），在系统深色下将窗口设为 `UIUserInterfaceStyleDark`，并柔化纯白/浅灰背景（如 `#F5F6F8` / `#F2F2F7`）与黑字，自动跳过图片、地图、徽标、按钮和 Glass 胶囊。 |

## v2.0.2 主要更新

- **静态内存缓存**：`gClearTabBar` / `gHideBottomEdge` / `gAdaptiveDark` 首次按需懒加载缓存，彻底移除热路径 `NSUserDefaults` 读取，`%ctor` 不再访问 `NSUserDefaults`。
- **双 `%group` 拆分**：`CoreGroup` 与 `AdaptiveDarkGroup` 分离，默认关闭深色模式时对 `UIView`、`UILabel`、`UITextView`、`UITextField`、`WKWebView` 零侵入。
- **复杂 App 防闪退加固**：主线程检查、`NSMethodSignature` 返回类型校验（防 `bottomEdgeEffect` 非对象返回导致 `SIGSEGV`）、`[scrollView.subviews copy]` 安全遍历、`@try/@catch` 保护。
- **私有窗口过滤**：自动跳过键盘、状态栏、TextEffects、Alert/Dimming 及 `_` 开头的私有窗口。
- **深色模式死锁修复**：改为读取 `CFPreferencesCopyAppValue(CFSTR("AppleInterfaceStyle"), kCFPreferencesAnyApplication)` 并设置 `UIUserInterfaceStyleDark`（让状态栏、系统动态色及 Liquid Glass 胶囊底栏原生进入深色材质）。

## GitHub Actions 云端编译步骤

1. 将解压后的 `LiquidTabFix-v2/` 内所有文件（包含隐藏目录 `.github/workflows/build.yml`）推送到你的 GitHub 仓库根目录（`main` 或 `master` 分支）。
2. 打开仓库的 **Actions** 页面，选择 **Build LiquidTabFix** 工作流。
3. 工作流会在 `macos-26` runner 上安装 `ldid`、`dpkg`、`make` 与 `Theos`，链接 Xcode 自带的 iOS SDK，并编译产出 **rootless** `.deb` 与 `LiquidTabFix.dylib`。
4. 在本次运行页面的 **Artifacts** 区域下载 `LiquidTabFix-v2-artifacts`。
