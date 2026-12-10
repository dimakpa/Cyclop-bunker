# Cyclop Bunker

[Русский](README.md) · [Downloads](https://github.com/dimakpa/Cyclop-bunker/raw/refs/heads/downloads/Cyclop-Bunker-macOS-arm64.zip)

A native SwiftUI and AppKit utility that opens from the MacBook notch. It also works on Macs without a physical notch.

![Cyclop Bunker network panel with sample data](docs/screenshots/network.png)

## What this fork adds

- **Network** shows the observed public IPv4 address, country, VPNs, route stages, and recent checks. The proxy switch controls TUN in an existing Clash Verge Rev and Mihomo installation. Happ can appear as a route stage when the proxy is configured to dial through its local SOCKS port.
- **System monitor** shows CPU history, memory pressure, and grouped processes. Processes can be sorted by CPU or memory and terminated with confirmation.
- **Reminders** brings Apple Reminders into the panel, with editing, completion, and day filters.
- **Clipboard and screenshots** includes duplicate image detection and moves image processing off the main thread.

The app also includes media controls, a file shelf, clipboard history, snippets, Calendar, offline translation, currency conversion, a teleprompter, and a keyboard cleaning utility. The [full screenshot gallery](README.md#скриншоты) uses example data.

**Bunker is experimental.** It requires [Clash Verge Rev](https://github.com/clash-verge-rev/clash-verge-rev/releases), a connected [Happ](https://github.com/Happ-proxy/happ-desktop/releases/) instance and your own HTTP proxy. Clash must dial that proxy through Happ's local SOCKS5 listener. Enter your endpoints in **Settings → Bunker → Connection settings**. Cyclop saves them in a local `bunker.json` and starts Clash TUN when you enable Bunker. [Setup and example profile](README.md#настройка-бункера)

## Run

Requires macOS 15 or newer. The [ZIP archive](https://github.com/dimakpa/Cyclop-bunker/raw/refs/heads/downloads/Cyclop-Bunker-macOS-arm64.zip) is an ad-hoc signed Apple Silicon build. macOS may ask you to approve the app in Privacy & Security. The fork uses the upstream app's bundle identifier. Keep a backup before replacing an existing Cyclop installation. [SHA-256 checksum](https://github.com/dimakpa/Cyclop-bunker/raw/refs/heads/downloads/SHA256SUMS.txt).

To build with a Swift 6 toolchain:

```bash
git clone https://github.com/dimakpa/Cyclop-bunker.git
cd Cyclop-bunker
./Scripts/bundle.sh
open build/Cyclop.app
```

[Security and permissions](SECURITY.md)

## Credits

Based on [Cyclop by akalikbergenov](https://github.com/akalikbergenov/cyclop). We adapted it for our own workflow and published those changes so others can use them. Upstream history and the [MIT license](LICENSE) are retained.
