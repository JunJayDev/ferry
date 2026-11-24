<p align="right"><sub><b>English</b> · <a href="README.zh-CN.md">简体中文</a></sub></p>

<div align="center">

<img src=".github/assets/icon.png" width="128" height="128" alt="Ferry">

<h1>Ferry</h1>

<h3>One window of another Mac, used on this Mac as if it were its own.</h3>

<p>Native Retina sharpness, controlled with this Mac's own pointer and keyboard—because the pointer is never streamed.</p>

<p><a href="https://github.com/JunJayDev/ferry/releases/latest"><img alt="Release" src="https://img.shields.io/github/v/release/JunJayDev/ferry?style=flat-square&label=release&color=0b6f86"></a> <img alt="macOS 15+ · Apple silicon" src="https://img.shields.io/badge/macOS-15%2B%20%C2%B7%20Apple%20silicon-0b6f86?style=flat-square&logo=apple&logoColor=white"> <a href="LICENSE"><img alt="License: GPL-3.0" src="https://img.shields.io/badge/license-GPL--3.0-0b6f86?style=flat-square"></a></p>

<p><a href="https://github.com/JunJayDev/ferry/releases/latest"><picture><source media="(prefers-color-scheme: dark)" srcset=".github/assets/download-en-dark.svg"><img src=".github/assets/download-en-light.svg" alt="Download for Mac" height="52"></picture></a></p>

<p><sub>Free and open source · Requires macOS 15 or later and Apple silicon · <a href="https://ferry.whyeung.com/">Visit the website</a></sub></p>

<br>

<picture><source media="(prefers-color-scheme: dark)" srcset=".github/assets/demo-en-dark.gif"><img src=".github/assets/demo-en-light.gif" alt="Animation of two Macs: a window is brought from the other Mac to this Mac, dragged by its title bar, joined by a second window, and then both windows are sent back." width="100%"></picture>

<p><sub>The pointer in the animation is your own, just as it is in Ferry.</sub></p>

</div>

## How Ferry differs from screen sharing

<table>
<tr><th width="20%"></th><th width="40%" align="left">Screen sharing</th><th width="40%" align="left">Ferry</th></tr>
<tr><td><b>What you get</b></td><td>The entire remote desktop, scaled down into one window.</td><td>Just the window you pick, beside your own windows.</td></tr>
<tr><td><b>Pointer</b></td><td>A second pointer drawn in the video, always a beat behind.</td><td>This Mac's own pointer, never streamed.</td></tr>
<tr><td><b>Sharpness</b></td><td>Scaled and compressed to fit.</td><td>Native Retina, up to 120 Hz.</td></tr>
<tr><td><b>How it fits into this Mac</b></td><td>One viewer window with everything inside it.</td><td>The app's menus in this Mac's menu bar, its own Dock icon, and a synced clipboard.</td></tr>
</table>

## Features

<table>
<tr>
<td width="33%" valign="top"><img src=".github/assets/icons/sharp.svg" width="40" height="40" alt=""><br><b>Retina-sharp</b><br>Native resolution at up to 120 Hz, keeping each window's exact outline and rounded corners.</td>
<td width="33%" valign="top"><img src=".github/assets/icons/pointer.svg" width="40" height="40" alt=""><br><b>Your own pointer</b><br>The pointer is never streamed, and trackpad gestures and scroll momentum arrive intact.</td>
<td width="33%" valign="top"><img src=".github/assets/icons/home.svg" width="40" height="40" alt=""><br><b>At home on this Mac</b><br>Menus appear in this Mac's menu bar, each app gets its own Dock icon, and every key including ⌘Q, ⌘W, and ⌘M goes to the app.</td>
</tr>
<tr>
<td width="33%" valign="top"><img src=".github/assets/icons/clipboard.svg" width="40" height="40" alt=""><br><b>Clipboard both ways</b><br>Copy and paste text and images between both Macs.</td>
<td width="33%" valign="top"><img src=".github/assets/icons/sound.svg" width="40" height="40" alt=""><br><b>Sound and microphone</b><br>Remote apps with a window here play their sound on this Mac, and remote apps can use this Mac's microphone.</td>
<td width="33%" valign="top"><img src=".github/assets/icons/lock.svg" width="40" height="40" alt=""><br><b>Pair once, encrypted</b><br>Confirm a 6-digit code to pair; all communication is TLS-encrypted, with no account required and no servers of our own.</td>
</tr>
<tr>
<td width="33%" valign="top"><img src=".github/assets/icons/globe.svg" width="40" height="40" alt=""><br><b>Any network</b><br>Connect across networks with Tailscale, with nothing to switch when you leave or come home.</td>
<td width="33%" valign="top"><img src=".github/assets/icons/back.svg" width="40" height="40" alt=""><br><b>Send it back</b><br>Return a window to its place on the other Mac whenever you are done, still open.</td>
<td width="33%" valign="top"><img src=".github/assets/icons/update.svg" width="40" height="40" alt=""><br><b>Up to date, in two languages</b><br>Updates itself via Sparkle, with an interface in English and Chinese.</td>
</tr>
</table>

## How it works

<p align="center"><picture><source media="(prefers-color-scheme: dark)" srcset=".github/assets/how-en-dark.svg"><img src=".github/assets/how-en-light.svg" alt="Diagram showing the other Mac running Ferry Host with a virtual display sending HEVC video, window outlines, sound, and menus over a TLS-encrypted local network or Tailscale connection to this Mac running Ferry, which sends back pointer positions and clicks, scrolling and gestures, and keys and microphone audio." width="100%"></picture></p>

When you bring over the first window, Ferry Host creates a virtual display on the other Mac matching the usable area of this Mac's screen and moves the window there. Only the area around the windows is sent as HEVC video—along with window outlines, sound, menus, and pointer shapes—while only input and active microphone audio go back. The video bit rate follows the network, so the picture softens on a slow connection rather than falling behind.

## Get started

<table>
<tr>
<td width="40%" valign="middle"><h3>1&ensp;Install Ferry Host</h3>Install Ferry Host on the Mac that has the windows. On first launch, its setup window asks you to grant the two required permissions.</td>
<td width="60%" align="center"><picture><source media="(prefers-color-scheme: dark)" srcset=".github/assets/setup-en-dark.png"><img src=".github/assets/setup-en-light.png" alt="Ferry Host&#x27;s setup window requesting the two macOS permissions" width="440"></picture></td>
</tr>
<tr>
<td width="40%" valign="middle"><h3>2&ensp;Open Ferry</h3>Open Ferry on the Mac you sit at and select the other Mac from the list of nearby Macs, or enter its host name or IP address.</td>
<td width="60%" align="center"><picture><source media="(prefers-color-scheme: dark)" srcset=".github/assets/choose-en-dark.png"><img src=".github/assets/choose-en-light.png" alt="Ferry displaying nearby Macs running Ferry Host" width="440"></picture></td>
</tr>
<tr>
<td width="40%" valign="middle"><h3>3&ensp;Pair and pick a window</h3>Check that both Macs show the same six-digit code and click Allow on the other Mac. Then click any window in the list to bring it over.</td>
<td width="60%" align="center"><picture><source media="(prefers-color-scheme: dark)" srcset=".github/assets/pair-en-dark.png"><img src=".github/assets/pair-en-light.png" alt="The six-digit pairing code shown on both Macs" width="440"></picture></td>
</tr>
</table>

<p><a href="https://github.com/JunJayDev/ferry/releases/latest"><b>Download for Mac</b></a> · To connect across different networks, install <a href="https://tailscale.com">Tailscale</a> on both Macs and sign in to the same account.</p>

## iPhone and iPad

<table>
<tr>
<td valign="middle">A separate Ferry app for iPhone and iPad is coming to the App Store. It pairs with Ferry Host the same way, and instead of shrinking your Mac screen to fit the phone, your Mac reshapes each window to match the device so text stays about as large as on the Mac. One finger operates the app, two fingers adjust the view, and windows support Picture in Picture. It will be a paid, closed-source app (no price or release date yet).<br><br><img alt="Coming to the App Store" src="https://img.shields.io/badge/Coming%20to%20the%20App%20Store-0b6f86?style=flat-square&logo=apple&logoColor=white"></td>
<td width="190" align="center"><picture><source media="(prefers-color-scheme: dark)" srcset=".github/assets/iphone-en-dark.png"><img src=".github/assets/iphone-en-light.png" alt="iPhone and iPad" width="180"></picture></td>
</tr>
</table>

## FAQ

<details>
<summary><b>Which permissions does Ferry Host need, and why?</b></summary>
<br>

Ferry Host requests two permissions in System Settings: Screen &amp; System Audio Recording, to capture the windows and their apps' sound; and Accessibility, to move those windows and pass clicks, scrolling, and keys to their apps.

</details>

<details>
<summary><b>What does Ferry know about me, and what leaves my Macs?</b></summary>
<br>

Nothing is sent to us. Ferry has no accounts, no servers of ours in between, and no analytics or tracking. All traffic travels only between your Macs over your local network or Tailscale.

</details>

<details>
<summary><b>How is the connection secured?</b></summary>
<br>

The first time you connect, both Macs display the same six-digit code and you click Allow on the Mac with the windows. The two Macs then establish a shared key that never crosses the network and stays on each Mac in files only your user account can read. All traffic—picture, sound, clicks, keys, clipboard, and microphone—is encrypted with TLS. Paired Macs are listed in Ferry Host's menu and can be removed at any time.

</details>

<details>
<summary><b>How do I use Ferry when my Macs are on different networks?</b></summary>
<br>

Ferry relies on <a href="https://tailscale.com">Tailscale</a> to reach across networks. Install Tailscale on both Macs and sign in to the same account; Macs running Ferry Host on your Tailscale network appear in their own section, and a Mac paired at home is recognized by the same pairing. There is nothing to switch when leaving or coming home—Ferry uses whichever address responds. The other Mac must remain awake, and if the Macs cannot reach each other directly, Tailscale relays the traffic, making the picture softer and slightly later.

</details>

<details>
<summary><b>Why is Ferry not on the Mac App Store?</b></summary>
<br>

Ferry Host uses a few private macOS interfaces, mainly the one that creates the virtual display. Apps that use private interfaces cannot be distributed on the Mac App Store, and a future macOS update can break them.

</details>

<details>
<summary><b>How can apps on the other Mac use this Mac's microphone?</b></summary>
<br>

Install <a href="https://existential.audio/blackhole/">BlackHole 2ch</a>—a free virtual audio device—on the other Mac and set it as its default audio input; Ferry Host's menu shows whether it is set up. Once configured, apps on the other Mac can use this Mac's microphone for dictation, voice chat, and calls. Ferry opens the microphone only while a remote app is recording.

</details>

<details>
<summary><b>How do updates work?</b></summary>
<br>

Both apps update themselves using Sparkle. Ferry checks about once a day and asks before installing. Ferry Host also checks about once a day, downloads any update it finds, and installs it as soon as no device is connected.

</details>

<details>
<summary><b>Which languages is the interface available in?</b></summary>
<br>

The interface is available in English and Chinese. It displays in Chinese when a Chinese language appears before English in your Mac's preferred languages, and in English otherwise.

</details>

<details>
<summary><b>What does Ferry cost?</b></summary>
<br>

The Mac apps (Ferry and Ferry Host) are free and open source under the GPL-3.0 license. The upcoming Ferry app for iPhone and iPad will be a paid app on the App Store (no price or release date yet).

</details>

<details>
<summary><b>What are the current known limitations?</b></summary>
<br>

- While you work in a remote window, Ferry uses the other Mac's single pointer, so someone sitting at that Mac cannot use it at the same time (it returns to where it was afterward).
- The first window takes about two seconds to appear while the virtual display is created.
- Files cannot be dragged or pasted between the two Macs.
- Sound from remote apps continues to play on the other Mac's own speakers as well.
- The other Mac serves one device at a time; a newer connection takes over.
- On macOS 27, a system "being shared" capsule covers a captured window's red, yellow, and green buttons; use Send Back, ⌘W, and ⌘M instead.

</details>

## Privacy

Ferry requires no accounts, puts no servers of ours between your Macs, and includes no analytics or tracking. All traffic between your Macs is encrypted with TLS, and pairing keys stay on your Mac in files readable only by your user account. [Read the full privacy policy →](https://ferry.whyeung.com/privacy/)

## Developers

Ferry is built with Swift; instructions on building from source, the project layout, and running the tests are in a separate document.

```sh
swift build          # compile everything
swift test           # run the unit tests
Scripts/build.sh     # build and sign the apps into build/
```

[Building from source](BUILDING.md) · [Contributing guide](CONTRIBUTING.md)

## License

Ferry is free software under the [GNU General Public License, version 3](LICENSE). Copyright © 2026 JunJayDev.

<sub>Mac, macOS, iPhone, iPad, and App Store are trademarks of Apple Inc. Tailscale and BlackHole belong to their respective owners. Ferry is not affiliated with them.</sub>
