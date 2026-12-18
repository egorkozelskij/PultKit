<p align="center">
  <img src="Assets/spaceboard-icon.png" width="104" height="104" alt="Spaceboard 应用图标">
</p>

# Spaceboard

[English](README.md) · [Русский](README.ru.md) · **简体中文**

**一张网格，管理所有显示器上的空间。**

[构建与安装](#安装) · [键盘与触控板](#使用面板) · [支持项目](#设置和支持)

Spaceboard 将 macOS 桌面和全屏窗口放在同一张二维网格里。所有显示器共用同一份布局。当 macOS 把某个空间移到另一台显示器时，它在网格中的位置保持不变。你可以通过键盘、鼠标或 BetterTouchTool 配置的触控板手势打开面板。

![Spaceboard 网格，显示来自内置和外接显示器的示例空间](docs/images/board.png)

*演示布局使用 macOS 应用图标和虚构的显示器名称。*

## 功能

- 在同一张网格上查看所有已连接显示器的空间。可在设置中开启卡片上的显示器名称。
- 在本地保存布局。拖动卡片即可调整位置，也可以交换两个已占用的单元格。暂不可用的空间会保留原来的位置。
- 从菜单栏、`⌥⇧⌘M` 或本地链接 `spaceboard://show` 打开可搜索的面板。
- 可选接管 `⌘Tab`。短按可返回最近使用的应用或空间。按住 Command 后反复按 Tab，会按从左到右、从上到下的顺序移动。长按 Tab 可连续移动，也可用方向键选中卡片，松开 Command 后确认切换。
- 在**设置 → 快捷键**中启用 `⌃Tab`，可直接返回上一个应用，无需打开面板。两个快捷键都会记住窗口。如果上次使用的窗口已经显示在另一台显示器上，优先选择当前显示器上最近使用的同一应用窗口。
- 每个空间都可以录入自己的全局快捷键，例如 `⌘1`。可以自行避开其他应用已使用的组合键。
- 支持英语、俄语和简体中文。应用免费、开源，在本机运行，无需账户，也没有广告或遥测。GitHub 和捐助页面仅在点击链接时打开。

调整卡片位置会更新 Spaceboard 的布局，macOS 调度中心中的原生空间顺序保持不变。

## 安装

从源码构建需要 Swift 6 和 Xcode 16 或更新版本附带的 macOS SDK。最低部署目标为 macOS 15。初版的主要操作已在连接两台显示器的 Apple 芯片 Mac 上验证，系统版本为 macOS 27.2。不同 macOS 版本的调度中心行为会有差异，建议先验证再替换现有切换工具。

### 从磁盘映像安装

1. 如果 [GitHub Releases](https://github.com/egorkozelskij/egorkozelskij-mac-spaceboard/releases) 提供 `Spaceboard-<版本>-macos-universal.dmg`，请下载该文件。一个映像适用于运行 macOS 15 或更新版本的 Apple 芯片和 Intel Mac。
2. 打开 DMG，将 Spaceboard 拖到「应用程序」快捷方式上。如果是更新，请先退出正在运行的旧版本。
3. 推出磁盘映像，再从「应用程序」打开 Spaceboard。

只有源码归档的版本请按下文在本机编译。

### 从源码构建

```sh
git clone https://github.com/egorkozelskij/egorkozelskij-mac-spaceboard.git
cd egorkozelskij-mac-spaceboard
./build.sh
ditto build/Spaceboard.app /Applications/Spaceboard.app
open /Applications/Spaceboard.app
```

脚本会为当前 Mac 生成 `build/Spaceboard.app`。将应用复制到 `/Applications`，然后打开安装后的副本并设置权限。替换应用前请先退出旧版本。构建过程无需第三方包管理器。

### 首次启动

1. 从「应用程序」打开 Spaceboard。首次启动时会打开设置，菜单栏中也会出现网格图标。
2. 在**设置 → 通用**中查看**控制这台 Mac**的授权状态，在**系统设置 → 隐私与安全性**中的**辅助功能**或**设备控制与数据访问**中授予权限。系统如在启用全局快捷键时另行要求输入监控权限，请按提示授权。
3. 在**设置 → 快捷键**中开启**使用 ⌘Tab 切换空间**。如果该组合键已由其他切换工具处理，请先停用其绑定或退出该工具。
4. Spaceboard 会在首次启动时注册为登录项。macOS 可能会要求确认。你也可以在**设置 → 通用**中关闭登录时启动。

重新构建时，本地临时签名可能使旧授权失效。如果系统设置里显示已授权，而应用仍要求授权，请删除旧记录，再添加当前安装的副本。

可在**系统设置 → 通用 → 语言与地区 → 应用程序**中为 Spaceboard 选择语言，随后重新打开应用。

## 使用面板

| 操作 | 控制方式 |
| --- | --- |
| 打开面板 | 从菜单栏选择**打开面板**，按 `⌥⇧⌘M`，或打开 `spaceboard://show` |
| 搜索空间 | 输入空间名称或显示器名称的一部分，然后按 Return |
| 移动选中位置 | 使用方向键、Tab 或 Shift+Tab |
| 切换空间 | 点击卡片或按 Return |
| 关闭面板 | 按 Esc 或点击面板外部 |
| 调整卡片位置 | 点击滑块图标进入编辑模式，拖动卡片，或选择**移动**后点击目标单元格 |
| 设置快捷键 | 在编辑模式下点击卡片，按下包含 Command、Option 或 Control 的组合键 |
| 移除快捷键 | 在编辑模式下选择卡片，再点**移除快捷键** |

### 四指上滑打开面板

在**设置 → 触控板**中允许通过 BetterTouchTool 手势打开面板，并复制 Spaceboard 的地址。在 [BetterTouchTool](https://folivora.ai/) 中，为 **Four Finger Swipe Up** 指定 **Open URL** 操作，地址填写 `spaceboard://show`。如果调度中心也同时打开，请在**系统设置 → 触控板 → 更多手势**中关闭调度中心的四指上滑。macOS 的横向切换手势仍可照常使用。

### 使用多台显示器

卡片在同一份布局里各自保存位置，如需查看空间当前所在的显示器，请在**设置 → 通用**中开启**在卡片上显示显示器名称**。当某个应用只有一个全屏窗口时，Spaceboard 会尝试在该窗口重建后恢复卡片位置。如果同一应用重建了多个全屏窗口，可能需要重新排列卡片。为使 macOS 在多台显示器上的切换行为更可预测，请在调度中心设置中开启**显示器具有单独的空间**。

使用快捷键时，Spaceboard 会激活目标全屏应用，或使用 macOS 的 Control 加方向键切换空间。如果快捷键无法直接切换，Spaceboard 会选中目标卡片。点击该卡片可以通过调度中心切换。Spaceboard 通过只读的 SkyLight 接口获取空间列表，并通过系统输入或辅助功能切换空间。macOS 更新可能改变这些接口。

## 设置和支持

可通过菜单栏中的网格图标、面板中的齿轮图标，或从「应用程序」打开 Spaceboard 来进入**设置**。在左侧栏选择设置页面。在**通用**中管理权限、登录时启动以及默认隐藏的显示器名称。在**快捷键**中录入打开面板的全局快捷键，并单独开关 ⌘Tab 和各空间的快捷键。在**触控板**中管理 BetterTouchTool 手势。快捷键和手势可以同时使用。在**支持**中可以前往 GitHub 加星，或通过 Lava.top 自愿捐助。

<!-- support-links:start -->
[★ 在 GitHub 上为 Spaceboard 加星](https://github.com/egorkozelskij/egorkozelskij-mac-spaceboard) · [♡ 通过 Lava.top 捐助](https://app.lava.top/egorkozelskij)
<!-- support-links:end -->

![Spaceboard 设置中的支持页面](docs/images/support.png)

布局文件位于 `~/Library/Application Support/Spaceboard/board.json`。首次启动时，如果本机已有 MacGrid 布局，Spaceboard 可读取该布局作为初始布局，原始设置会保留。日常运行无需 MacGrid。

## 发布包

运行 `./package.sh --dmg --local` 可生成采用临时签名的通用 DMG，供本机验证。文件名以 `-universal-local.dmg` 结尾。运行 `./package.sh --local` 可生成供本机验证的 ZIP。

公开发布前，请将 **Developer ID Application** 证书及其私钥安装到钥匙串。首次运行 `xcrun notarytool store-credentials spaceboard-notary`，按提示保存公证凭据。[Apple 的签名与公证说明](https://developer.apple.com/documentation/xcode/packaging-mac-software-for-distribution)

```sh
SPACEBOARD_SIGNING_IDENTITY="Developer ID Application: Example (TEAMID)" \
SPACEBOARD_NOTARY_PROFILE="spaceboard-notary" \
./package.sh --dmg
```

脚本会构建适用于 Apple 芯片和 Intel 的通用版本，对应用和磁盘映像进行签名，然后附加并验证 Apple 的公证票据。完成后，将 `dist/` 中的 `Spaceboard-<版本>-macos-universal.dmg` 和对应的 `.sha256` 文件上传到相应的 GitHub Release。如果要发布 ZIP，省略 `--dmg` 即可。请将签名凭据保存在本机钥匙串或发布环境中。如需更换 Lava.top 的公开捐助链接，请设置 `SPACEBOARD_SUPPORT_URL`。

可以用以下命令重新生成文档配图：

```sh
build/Spaceboard.app/Contents/MacOS/Spaceboard --render-demo docs/images/board.png
build/Spaceboard.app/Contents/MacOS/Spaceboard --render-demo docs/images/support.png --support -AppleLanguages '(en)'
```

## 许可证

[MIT](LICENSE)
