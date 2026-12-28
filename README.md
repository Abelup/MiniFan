<p align="center">
  <img src="docs/icon.png" width="88" height="88" alt="MiniFan 风扇图标">
</p>

<h1 align="center">MiniFan 2.0</h1>

<p align="center"><strong>在 Mac 菜单栏查看温度和风扇转速，按需调节散热。</strong></p>
<p align="center">Apple 芯片 · macOS 13 及以上 · Swift / AppKit</p>

<p align="center">
  <a href="https://github.com/Abelup/MiniFan/releases/download/v2.0.0/MiniFan-2.0.0-macOS-arm64.zip"><strong>下载应用 ZIP</strong></a>　·　
  <a href="https://github.com/Abelup/MiniFan/releases/download/v2.0.0/MiniFan-2.0.0-macOS-arm64.pkg"><strong>下载完整安装包 PKG</strong></a>　·　
  <a href="https://github.com/Abelup/MiniFan/releases/tag/v2.0.0">版本说明与校验值</a>
</p>

<p align="center"><a href="#机型与系统">我的 Mac 能用吗？</a>　·　<a href="#首次打开被拦截怎么办">首次打开被拦截怎么办？</a></p>

<p align="center">
  <img src="docs/preview.png" width="356" alt="MiniFan 菜单栏面板，包含四组温度、温度与转速趋势图、风扇状态、调速选项和恢复自动按钮">
  <br>
  <sub>面板由应用本身渲染，图中读数为模拟数据。</sub>
</p>

听见风扇突然加速时，点一下菜单栏就能查看 CPU、GPU、SoC 和电池温度，以及风扇每分钟的转数。橙线代表峰值温度，蓝线代表风扇转速在可调范围内的占比。两条线放在一起，方便看出风扇何时开始响应温度变化。

## 机型与系统

点 ** → 关于本机**，查看「芯片」和 macOS 版本。此版本为 **arm64**，需要 **Apple 芯片和 macOS 13 或更高版本**。[如何识别 Apple 芯片 Mac](https://support.apple.com/zh-cn/116943)

| 机型 | 温度与转速 | 风扇调速 |
| --- | --- | --- |
| Apple 芯片 MacBook Pro、Mac mini、iMac、Mac Studio、Mac Pro | 先用 ZIP 查看可读取的传感器和转速 | 仅限能识别风扇、读取有效转速范围并允许写入的设备，需安装 PKG |
| 无风扇机型，如 Apple 芯片 MacBook Air | 可尝试查看温度，没有风扇转速 | 不支持，无需安装 PKG |
| Intel Mac、macOS 12 及更早系统 | 不支持 | 不支持 |

以上按硬件和构建条件划分，尚未逐款实测。不同代际和系统版本开放的传感器可能不同。出现 `--` 表示缺少该项读数，`MiniFan !` 表示读取失败。读数异常时请保留系统自动温控。

## 下载安装

选一个版本即可，无需安装开发工具。仅支持 Apple 芯片 Mac，最低系统版本为 macOS 13。

| 我想做什么 | 下载哪个 | 怎么用 |
| --- | --- | --- |
| 查看温度、风扇转速和趋势 | [应用 ZIP](https://github.com/Abelup/MiniFan/releases/download/v2.0.0/MiniFan-2.0.0-macOS-arm64.zip) | 解压，将 MiniFan 拖到「应用程序」并打开。在顶部菜单栏点击温度数字。 |
| 在支持的机型上调节风扇 | [完整安装包 PKG](https://github.com/Abelup/MiniFan/releases/download/v2.0.0/MiniFan-2.0.0-macOS-arm64.pkg) | 先退出 MiniFan 和其他调速程序。双击安装包，按提示授权安装应用和后台服务，再从「应用程序」打开 MiniFan。 |

没有主窗口是正常的。打开后请看屏幕顶部的菜单栏。若原先装过不同标识的 MiniFan，请先用原版卸载脚本移除旧服务。

## 首次打开被拦截怎么办

**本版没有 Apple Developer ID 签名，也没有经过 Apple 公证。** 仅在确认信任来源、文件与[发布页](https://github.com/Abelup/MiniFan/releases/tag/v2.0.0)的 `SHA256SUMS.txt` 一致后继续。

1. 双击 MiniFan.app 或 PKG。若仅提示无法验证开发者或无法检查软件，点「完成」或「取消」。
2. 在一小时内进入 ** → 系统设置 → 隐私与安全性**，向下滚动到「安全性」。核对拦截的是 MiniFan，点 **「仍要打开」**。
3. 再次确认文件名，按提示验证并点「打开」。若没看到按钮，重新双击一次文件再查看。受管理的 Mac 可能需联系管理员。

> 如提示文件已损坏、将损坏电脑、含恶意软件或校验失败，请停止安装。无需关闭系统安全保护。[Apple 官方说明](https://support.apple.com/zh-cn/102445) · [按钮显示时间](https://support.apple.com/zh-cn/guide/mac-help/mh40616/mac) · [离线安装指南](INSTALL.txt)

<details>
<summary>如何核对下载的文件？</summary>

在「终端」输入 `shasum -a 256` 并加一个空格，把下载的 ZIP 或 PKG 拖入终端，按回车。对照发布页的 `SHA256SUMS.txt`，同名文件的 64 位校验值应完全相同。校验只能验证文件是否一致，无法代替开发者身份验证。

</details>

## 从源码构建（可选）

<details>
<summary>展开编译、调试与打包步骤</summary>

准备一台配备 Apple 芯片的 Mac，并安装带 Swift 编译器的 Xcode 命令行工具。在 GitHub 点击 **Code → Download ZIP**，解压后在项目根目录打开终端。

### 1. 编译并查看温度

```bash
chmod +x build.sh install.sh package.sh uninstall.sh
./build.sh
open ./build/MiniFan.app
```

编译脚本会重建项目内的 `build/` 文件夹并使用本机临时签名。启动后，在屏幕顶部菜单栏点击温度数字打开面板。比如 `62° · 3.2k` 表示峰值温度约为 62°C，第一只风扇约为 3,200 RPM。

- 未安装后台服务时，面板会显示「只读模式」。要在终端查看原始读数，可运行 `./build/minifan-helper --read`。
- 无风扇机型无法调速。不同机型开放的传感器和控制功能有所不同，缺失的温度会显示为 `--`。
- 如果显示 `MiniFan !`，说明应用未能读取传感器。请先检查机型与系统兼容性，保留系统自动控制。

### 2. 启用风扇调速（可选）

先确认温度和转速读数正常，退出预览应用及其他风扇控制工具。检查 [安装脚本](install.sh) 后，在同一目录运行以下命令。

```bash
sudo ./install.sh
open /Applications/MiniFan.app
```

安装需要管理员权限，会替换同名应用并注册系统级后台服务。面板显示「Helper 已连接」后即可调速。首次使用建议保留「自动」模式。

执行 `bash ./package.sh` 可重新构建应用和完整安装包，文件与校验值会输出到 `build/` 目录。

</details>

## 选择模式

「自动」适合日常使用。没有连接后台服务时只显示读数。无风扇机型不能调速，部分传感器也可能因硬件差异显示为 `--`。

| 操作 | 风扇如何响应 |
| --- | --- |
| 自动 | 由 macOS 管理。点击「恢复自动」也可以随时交还控制权。 |
| 安静 | 将目标转速设在可调范围的 15% 处。 |
| 均衡 | 将目标转速设在可调范围的 45% 处。 |
| 曲线 | 根据峰值温度调整目标转速，温度升高时及时提速，小幅降温时延后降速。 |
| 满速 | 请求设备允许的最高转速。 |
| 手动 | 拖动滑块设置目标 RPM，松开后生效。 |

占比从风扇的最低可调转速算起。比如可调范围是 1,600 到 6,000 RPM，均衡模式的目标约为 3,580 RPM。多风扇机型以第一只风扇的范围计算目标，再按各自硬件范围限制转速。

## 工作方式

```mermaid
flowchart TD
    S["Mac 温度与转速传感器"] --> A["菜单栏应用读取数据"]
    A --> V["显示读数和趋势"]
    A --> Q{"已安装服务并启用调速？"}
    Q -->|否| M["macOS 自动温控"]
    Q -->|是| H["后台服务检查转速范围"]
    H --> F["向风扇发送调速请求"]
    H -->|心跳超时或检测到过热| M
```

应用展开时约每秒采样一次，收起时约每 4 秒采样一次。调速期间，应用约每 10 秒发送一次心跳。默认 30 秒内没有续期时，后台服务会尝试恢复自动温控。

应用检测到系统热状态达到严重级别，或连续两次采样达到 97°C 时，会请求恢复自动温控。后台服务也会独立检查 98°C 阈值。这些是程序中的保护条件，不能保证所有设备都能成功写入风扇设置。遇到异常请点击「恢复自动」并核对状态。

## 卸载

用 ZIP 安装且没有后台服务时，退出并删除应用即可。用 PKG 或安装脚本安装后，请先点击「恢复自动」并退出。然后在本页点击 **Code → Download ZIP** 下载源码，解压并在含有 `uninstall.sh` 的目录中打开终端。

```bash
sudo /bin/bash ./uninstall.sh
```

[卸载脚本](uninstall.sh) 会尝试恢复自动温控并移除本版本的应用和后台服务。若要清空偏好设置，可在访达的「前往文件夹」中输入 `~/Library/Preferences/`，找到并移除 `local.minifan.v2.json`。

## 源码导览

| 目录 | 内容 |
| --- | --- |
| [菜单栏应用](Sources/App) | 面板、温控曲线、冲突提示与后台通信 |
| [后台服务](Sources/Helper) | 调速请求、心跳检查与恢复自动控制 |
| [共享代码](Sources/Shared) | AppleSMC 读写、消息格式和本地偏好设置 |
