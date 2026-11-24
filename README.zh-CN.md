<p align="right"><sub><a href="README.md">English</a> · <b>简体中文</b></sub></p>

<div align="center">

<img src=".github/assets/icon.png" width="128" height="128" alt="Ferry">

<h1>Ferry</h1>

<h3>将另一台 Mac 上的单个窗口带到这台 Mac 上，如同本地窗口一样使用。</h3>

<p>原生 Retina 清晰度，直接使用这台 Mac 的指针与键盘操作——指针画面从不串流。</p>

<p><a href="https://github.com/JunJayDev/ferry/releases/latest"><img alt="Release" src="https://img.shields.io/github/v/release/JunJayDev/ferry?style=flat-square&label=release&color=0b6f86"></a> <img alt="macOS 15+ · Apple silicon" src="https://img.shields.io/badge/macOS-15%2B%20%C2%B7%20Apple%20silicon-0b6f86?style=flat-square&logo=apple&logoColor=white"> <a href="LICENSE"><img alt="License: GPL-3.0" src="https://img.shields.io/badge/license-GPL--3.0-0b6f86?style=flat-square"></a></p>

<p><a href="https://github.com/JunJayDev/ferry/releases/latest"><picture><source media="(prefers-color-scheme: dark)" srcset=".github/assets/download-zh-dark.svg"><img src=".github/assets/download-zh-light.svg" alt="下载 Mac 版" height="52"></picture></a></p>

<p><sub>免费且开源 · 需要 macOS 15 或更高版本与 Apple 芯片 · <a href="https://ferry.whyeung.com/zh/">访问官方网站</a></sub></p>

<br>

<picture><source media="(prefers-color-scheme: dark)" srcset=".github/assets/demo-zh-dark.gif"><img src=".github/assets/demo-zh-light.gif" alt="两台 Mac 的演示动画：将另一台 Mac 上的一个窗口带到这台 Mac 上，按住标题栏拖动，再带入第二个窗口，最后将两个窗口一并送回。" width="100%"></picture>

<p><sub>动画中的指针即为您自己的指针，与在 Ferry 中的实际体验一致。</sub></p>

</div>

## 与屏幕共享的区别

<table>
<tr><th width="20%"></th><th width="40%" align="left">屏幕共享</th><th width="40%" align="left">Ferry</th></tr>
<tr><td><b>呈现内容</b></td><td>整个远程桌面，缩放后装进一个窗口。</td><td>仅您挑选的窗口，与本地窗口并排放置。</td></tr>
<tr><td><b>指针</b></td><td>视频画面里绘制的第二个指针，操作总慢半拍。</td><td>这台 Mac 自己的指针，从不串流指针画面。</td></tr>
<tr><td><b>清晰度</b></td><td>为适应窗口而缩放与压缩。</td><td>原生 Retina 清晰度，最高 120 Hz。</td></tr>
<tr><td><b>系统融合</b></td><td>所有内容都局限在单个应用窗口内。</td><td>远程应用的菜单显示在本机菜单栏中，拥有独立程序坞图标，剪贴板双向同步。</td></tr>
</table>

## 功能特性

<table>
<tr>
<td width="33%" valign="top"><img src=".github/assets/icons/sharp.svg" width="40" height="40" alt=""><br><b>原生 Retina 清晰度</b><br>原生分辨率，最高支持 120 Hz，完整保留每个窗口的轮廓与圆角。</td>
<td width="33%" valign="top"><img src=".github/assets/icons/pointer.svg" width="40" height="40" alt=""><br><b>本地指针与手势</b><br>指针不经串流，无指针延迟；触控板手势与滚动惯性完整传递。</td>
<td width="33%" valign="top"><img src=".github/assets/icons/home.svg" width="40" height="40" alt=""><br><b>融入这台 Mac</b><br>菜单显示在本机菜单栏，应用拥有独立程序坞图标，包括 ⌘Q、⌘W 和 ⌘M 在内的所有按键均发送给远程应用。</td>
</tr>
<tr>
<td width="33%" valign="top"><img src=".github/assets/icons/clipboard.svg" width="40" height="40" alt=""><br><b>双向剪贴板</b><br>文本与图像可在两台 Mac 之间双向复制粘贴。</td>
<td width="33%" valign="top"><img src=".github/assets/icons/sound.svg" width="40" height="40" alt=""><br><b>声音与麦克风</b><br>带到这台 Mac 的应用在此播放声音，远程应用也可以使用这台 Mac 的麦克风。</td>
<td width="33%" valign="top"><img src=".github/assets/icons/lock.svg" width="40" height="40" alt=""><br><b>一次配对，全程加密</b><br>确认六位配对码即可完成配对，通信经 TLS 加密，无需账号，也没有我们的服务器。</td>
</tr>
<tr>
<td width="33%" valign="top"><img src=".github/assets/icons/globe.svg" width="40" height="40" alt=""><br><b>跨网络可用</b><br>借助 Tailscale 跨网络使用；外出或回家均无需手动切换。</td>
<td width="33%" valign="top"><img src=".github/assets/icons/back.svg" width="40" height="40" alt=""><br><b>随时送回</b><br>用完后可将窗口送回另一台 Mac 原处，应用保持打开状态。</td>
<td width="33%" valign="top"><img src=".github/assets/icons/update.svg" width="40" height="40" alt=""><br><b>自动更新，双语界面</b><br>通过 Sparkle 自动更新，界面支持英文与中文。</td>
</tr>
</table>

## 工作原理

<p align="center"><picture><source media="(prefers-color-scheme: dark)" srcset=".github/assets/how-zh-dark.svg"><img src=".github/assets/how-zh-light.svg" alt="工作原理示意图：另一台 Mac 运行 Ferry Host 并创建虚拟显示器，通过经 TLS 加密的局域网或 Tailscale 连接，向运行 Ferry 的这台 Mac 发送 HEVC 视频、窗口轮廓、声音与菜单；这台 Mac 向另一台 Mac 回传指针位置与点击、滚动与手势以及按键与麦克风音频。" width="100%"></picture></p>

当您带入第一个窗口时，Ferry Host 会在另一台 Mac 上创建一个与这台 Mac 屏幕可用区域大小一致的虚拟显示器，并将窗口移至其中。另一台 Mac 仅将窗口所在区域编码为 HEVC 视频，连同窗口轮廓、声音、菜单和指针形状一并传回；这台 Mac 仅回传输入操作以及远程应用录音时的麦克风音频。视频码率会随网络状况动态调节，网络较慢时画面会略微变柔和，而不会落后滞后。

## 快速开始

<table>
<tr>
<td width="40%" valign="middle"><h3>1&ensp;安装 Ferry Host</h3>在存放窗口的 Mac 上安装 Ferry Host。首次运行时，设置窗口会引导您授予所需的两项权限。</td>
<td width="60%" align="center"><picture><source media="(prefers-color-scheme: dark)" srcset=".github/assets/setup-zh-dark.png"><img src=".github/assets/setup-zh-light.png" alt="Ferry Host 的首次设置窗口，用于请求两项 macOS 权限" width="440"></picture></td>
</tr>
<tr>
<td width="40%" valign="middle"><h3>2&ensp;打开 Ferry</h3>在您面前的 Mac 上打开 Ferry，从附近的 Mac 列表中选择另一台 Mac，或手动输入其主机名或 IP 地址。</td>
<td width="60%" align="center"><picture><source media="(prefers-color-scheme: dark)" srcset=".github/assets/choose-zh-dark.png"><img src=".github/assets/choose-zh-light.png" alt="Ferry 显示附近运行 Ferry Host 的 Mac 列表" width="440"></picture></td>
</tr>
<tr>
<td width="40%" valign="middle"><h3>3&ensp;配对并选择窗口</h3>核对两台 Mac 上显示的六位配对码一致后，在另一台 Mac 上点击「允许」。随后点击列表中的任意窗口即可将其带过来。</td>
<td width="60%" align="center"><picture><source media="(prefers-color-scheme: dark)" srcset=".github/assets/pair-zh-dark.png"><img src=".github/assets/pair-zh-light.png" alt="两台 Mac 上显示的六位配对码" width="440"></picture></td>
</tr>
</table>

<p><a href="https://github.com/JunJayDev/ferry/releases/latest"><b>下载 Mac 版</b></a> · 若两台 Mac 处于不同网络，请在两台 Mac 上安装 <a href="https://tailscale.com">Tailscale</a> 并登录同一账号。</p>

## iPhone 与 iPad 版

<table>
<tr>
<td valign="middle">独立的 Ferry iPhone 与 iPad 应用即将登陆 App Store。它采用同样的方式与 Ferry Host 配对；在手机上不会显示缩小后的整个 Mac 屏幕，而是由 Mac 按设备尺寸重新调整窗口，使文字保持与在 Mac 上相近的大小。单指即可操作应用，双指用于调整视图，并支持画中画。该版本为付费闭源应用，售价与发布日期尚未确定。<br><br><img alt="即将登陆 App Store" src="https://img.shields.io/badge/%E5%8D%B3%E5%B0%86%E7%99%BB%E9%99%86%20App%20Store-0b6f86?style=flat-square&logo=apple&logoColor=white"></td>
<td width="190" align="center"><picture><source media="(prefers-color-scheme: dark)" srcset=".github/assets/iphone-zh-dark.png"><img src=".github/assets/iphone-zh-light.png" alt="iPhone 与 iPad 版" width="180"></picture></td>
</tr>
</table>

## 常见问题

<details>
<summary><b>Ferry Host 需要哪些权限，原因是什么？</b></summary>
<br>

Ferry Host 需要在「系统设置」中获取两项权限：「屏幕与系统录音」用于采集窗口画面及其应用的音频；「辅助功能」用于移动这些窗口，并将点击、滚动和按键操作传递给对应应用。

</details>

<details>
<summary><b>Ferry 会收集哪些信息？有哪些数据会离开我的 Mac？</b></summary>
<br>

不会向我们发送任何信息。Ferry 无需账号，没有我们的服务器，也不包含任何统计分析或追踪。所有流量仅在您的两台 Mac 之间通过局域网或 Tailscale 传输。

</details>

<details>
<summary><b>连接如何保障安全？</b></summary>
<br>

首次连接时，两台 Mac 会显示相同的六位配对码，需在存放窗口的 Mac 上点击「允许」。此后两台 Mac 使用共同协商的密钥连接，密钥本身不会在网络中传输，仅保存在当前用户账户可读的本地文件中。画面、声音、点击、按键、剪贴板和麦克风等全部流量均经 TLS 加密。已配对的 Mac 会列在 Ferry Host 菜单中，随时可以移除。

</details>

<details>
<summary><b>两台 Mac 位于不同网络时如何使用？</b></summary>
<br>

Ferry 借助 <a href="https://tailscale.com">Tailscale</a> 实现跨网络连接。在两台 Mac 上安装 Tailscale 并登录同一账号后，Tailscale 网络中运行 Ferry Host 的 Mac 会显示在单独分组中，在家配对过的 Mac 也会沿用同一配对记录自动识别。出门或回家均无需切换，Ferry 会自动使用能够连通的地址。另一台 Mac 需保持唤醒状态；若两台 Mac 无法直接连通，Tailscale 会通过中继转发流量，此时画面会变柔和，延迟也会有所增加。

</details>

<details>
<summary><b>为什么 Ferry 没有上架 Mac App Store？</b></summary>
<br>

Ferry Host 使用了少量 macOS 私有接口，主要用于创建虚拟显示器。使用私有接口的应用无法上架 Mac App Store，且未来的 macOS 更新可能会使其失效。

</details>

<details>
<summary><b>另一台 Mac 上的应用如何使用这台 Mac 的麦克风？</b></summary>
<br>

在另一台 Mac 上安装免费的虚拟音频设备 <a href="https://existential.audio/blackhole/">BlackHole 2ch</a>，并将其设为该 Mac 的默认输入设备；Ferry Host 的菜单会显示是否已配置完成。配置好后，另一台 Mac 上的应用即可使用这台 Mac 的麦克风进行听写、语音聊天和通话。Ferry 仅在远程应用正在录音时开启本机麦克风。

</details>

<details>
<summary><b>应用如何更新？</b></summary>
<br>

两款应用均通过 Sparkle 自动更新。Ferry 大约每天检查一次，并在安装前征求您的确认；Ferry Host 同样大约每天检查一次，发现更新后会自动下载，并在没有设备连接时立即安装。

</details>

<details>
<summary><b>界面提供哪些语言？</b></summary>
<br>

界面提供中文与英文。当 Mac 的首选语言中中文排在英文之前时，界面显示中文；其余情况显示英文。

</details>

<details>
<summary><b>Ferry 收费吗？</b></summary>
<br>

Mac 版的 Ferry 与 Ferry Host 均免费且开源，采用 GPL-3.0 协议。即将推出的 iPhone 与 iPad 版 Ferry 将在 App Store 付费发售，售价与发布日期尚未确定。

</details>

<details>
<summary><b>目前有哪些已知限制？</b></summary>
<br>

- 操作远程窗口时，Ferry 会使用另一台 Mac 唯一的指针，因此坐在那台 Mac 前的人无法同时操作（结束后指针会回到原位）。
- 带入第一个窗口时需要创建虚拟显示器，大约耗时两秒。
- 暂不支持在两台 Mac 之间拖放或复制粘贴文件。
- 远程应用的声音在这台 Mac 播放的同时，仍会在另一台 Mac 自身的扬声器中播放。
- 另一台 Mac 同一时间仅服务一台设备，新的连接会接管当前会话。
- 在 macOS 27 上，系统的「正在共享」胶囊会遮挡被采集窗口的红、黄、绿按钮；请改用「送回」、⌘W 和 ⌘M。

</details>

## 隐私

Ferry 无需账号，在您的 Mac 之间不经过我们的任何服务器，也不包含任何分析或追踪。两台 Mac 之间的所有通信均经 TLS 加密，配对密钥仅保存在您的 Mac 上，且仅您的用户账户可读。 [阅读完整隐私政策 →](https://ferry.whyeung.com/zh/privacy/)

## 开发者

Ferry 使用 Swift 构建；从源码编译的方法、项目结构与测试说明请参阅独立文档。

```sh
swift build          # compile everything
swift test           # run the unit tests
Scripts/build.sh     # build and sign the apps into build/
```

[从源码构建](BUILDING.md) · [贡献指南](CONTRIBUTING.md)

## 许可证

Ferry 是采用 [GNU General Public License](LICENSE) 第 3 版许可协议的自由软件。Copyright © 2026 JunJayDev。

<sub>Mac、macOS、iPhone、iPad 和 App Store 是 Apple Inc. 的商标；Tailscale 和 BlackHole 归其各自所有者所有；Ferry 与上述各方均无关联。</sub>
