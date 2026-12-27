# LiquidTabFix v2

`LiquidTabFix` v2 是一款面向 iOS 26/27 Liquid Glass 生态的轻量 Theos 插件（`arm64` / `rootless`），在保留 v1 **透明穿透底栏** 稳定表现的基础上，新增了 **移除底部边缘模糊带**、**实验性自适应深色模式** 和 **三指长按 App 内设置面板**。

## 手势呼出设置面板

- 在任意 App 内，用 **三指长按屏幕 0.7 秒** 即可弹出原生风格的 **LiquidTabFix** 设置面板（支持浅色 / 深色与 Liquid Glass 外观）。
- 所有开关按 App 独立保存在 `NSUserDefaults.standardUserDefaults` 中，互不干扰。
- 切换开关后立即触发实时刷新；面板内提供 **恢复默认设置** 按钮。
- 提示：**部分改动切换后重开 App 效果最完整**。

## 功能开关与默认值

| 开关名称 | Preferences Key | 默认值 | 说明 |
| --- | --- | --- | --- |
| **透明穿透底栏** | `LiquidTabFix.clearTabBarBackground` | `YES` | 移除 `UITabBar` / `_UIBarBackground` 实心白底条，启用透明 `UITabBarAppearance` 与底部内容延伸（`UIRectEdgeBottom`），同时保护凸起中间按钮、小红点徽标和 Liquid Glass 胶囊视图。 |
| **移除底部边缘模糊带** | `LiquidTabFix.hideBottomEdgeEffect` | `YES` | 通过安全的 selector 检测隐藏 iOS 26/27 自动生成的底部 `UIScrollEdgeEffect` / `bottomEdgeEffect` / 底部 `_UIScrollPocket` 模糊带，**绝不触碰顶部边缘效果** 或浮动 Liquid Glass 胶囊本身。 |
| **自适应深色模式（实验性）** | `LiquidTabFix.adaptiveDarkMode` | `NO` | 默认关闭（100% 保持 App 原样）。开启后自动跟随系统外观：浅色模式保持原样；深色模式下解除 `UIUserInterfaceStyleLight` 锁定，柔化硬编码纯白/近白不透明背景为深灰（`#121212` / `#1C1C1E`），将硬编码纯黑/近黑文字反转为浅色（`#F2F2F7`），并为 `WKWebView` 注入轻量非破坏性深色 CSS。自动跳过 `UIImageView`、`UIVisualEffectView`、Glass/Platter/Capsule、微小徽标及低透明度视图。切换回浅色或关闭开关时自动恢复原始颜色。 |

## 项目结构

```text
LiquidTabFix-v2/
├── .github/
│   └── workflows/
│       └── build.yml          # GitHub Actions (macos-26 + iOS 26 SDK + Theos)
├── LiquidTabFix.plist         # 过滤器（com.apple.UIKit）
├── Makefile                   # arm64 / rootless / ARC / UIKit + WebKit
├── README.md                  # 使用与构建说明
├── Tweak.xm                   # 核心 Logos 实现
└── control                    # Debian 包信息（v2.0.0）
```

## GitHub Actions 云端编译步骤

1. 将解压后的 `LiquidTabFix-v2/` 内所有文件（包含隐藏目录 `.github/workflows/build.yml`）推送到你的 GitHub 仓库根目录（`main` 或 `master` 分支）。
2. 打开仓库的 **Actions** 页面，选择 **Build LiquidTabFix** 工作流（推送代码会自动触发，也可点击 **Run workflow** 手动触发）。
3. 工作流会在 `macos-26` runner 上自动安装 `ldid`、`dpkg`、`make` 与 `Theos`，链接 Xcode 自带的 iOS SDK，并编译生成 **rootless** `.deb` 与 `LiquidTabFix.dylib`。
4. 编译完成后，在本次运行页面的 **Artifacts** 区域下载 `LiquidTabFix-v2-artifacts`（包含 `.deb` 和 `.dylib`）。
