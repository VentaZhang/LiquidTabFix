# LiquidTabFix

通用型 Theos iOS 插件：移除 `UITabBar` 底部不透明纯白背景条（解决 iOS 26/27 Liquid Glass 悬浮胶囊与旧版实底栏重叠的问题），同时尽量保留凸起按钮（如「乘公交地铁」）、小红点角标以及 Liquid Glass 材质本身。

## 使用步骤（无需 Mac）

1. **上传到 GitHub**
   解压 `LiquidTabFix-v1.zip`，新建一个 GitHub 仓库，把里面的全部文件（包括隐藏目录 `.github/workflows/build.yml`）上传或推送到 `main` 分支。

2. **运行 Actions 编译**
   打开仓库顶部的 **Actions** 页面，选中 **Build LiquidTabFix**，点击 **Run workflow**（push 到 `main` 也会自动触发）。工作流会在 `macos-26` Runner 上使用 Xcode 26 / iOS 26 SDK + Theos 自动编译。

3. **下载并注入**
   编译完成后，在工作流页面的 **Artifacts** 里下载 `LiquidTabFix-artifacts`，里面包含：
   - `LiquidTabFix.dylib`：用于 Sideloadly / TrollFools / Feather 等工具直接注入到 `杭州公共交通`、`金华行`、`超星学习通`。
   - `com.user.liquidtabfix_*.deb`：rootless `.deb` 安装包。

## 说明与已知边界

- 该插件已自动跳过 `com.apple.*` 系统进程与 `.appex` 扩展，并只清理 `UITabBar` 及其 `_UIBarBackground` 子树下的实心非玻璃背景层。
- 如果测试后发现底部那条纯白底板仍然存在，通常说明该 App 把自定义白色背景视图放在了 `UITabBar` **外部/父容器**中（而非 `UITabBar` 内部）；届时把测试截图发回来，我们再在 v2 中补上针对父容器的安全清理。
