# Drawbridge 🌉

[![CI](https://github.com/XhinLiang/drawbridge/actions/workflows/ci.yml/badge.svg)](https://github.com/XhinLiang/drawbridge/actions/workflows/ci.yml)
[![Platform](https://img.shields.io/badge/platform-macOS%2013%2B-blue)](#requirements)
[![Swift](https://img.shields.io/badge/swift-5.9-orange)](Package.swift)
[![License: MIT](https://img.shields.io/badge/license-MIT-green)](LICENSE)

**English** | [简体中文](README.zh-CN.md)

An *intranet drawbridge* for macOS: domains and IP ranges on your block list are reachable **only while you're on the intranet/VPN**. Step off the trusted network and they fail fast; everything else is never touched.

- **On the intranet** → drawbridge down → traffic flows (fully transparent, as if the tool weren't installed)
- **Off the intranet** → drawbridge up → listed domains/CIDRs are blocked immediately

Typical use: stop yourself from accidentally hitting the public entrances of internal systems while off VPN, or enforce that certain sites are only used from a controlled network.

## How it works

<p align="center">
  <img src="docs/assets/drawbridge-hero.png" alt="On intranet the drawbridge is lowered and packets flow into the castle; off intranet it is raised and packets bounce back with a TCP RST" width="820">
</p>

One **root LaunchDaemon** plus a **menu-bar app** — no NetworkExtension, no kernel extension, no App Store entitlements. The app is only a control plane, talking to the daemon over XPC; the daemon probes intranet-only endpoints, resolves listed domains into IP prefixes, and owns the interception.

The daemon creates a virtual interface with macOS **raw utun/TUN**, routes *only the to-be-blocked* IP prefixes into it, and answers captured packets from a userspace netstack with TCP RST or DNS NXDOMAIN — so off-VPN connections fail fast instead of hanging. State is driven by actively probing intranet-only endpoints:

- **On intranet**: Drawbridge removes its routes. No traffic enters the TUN; behavior is identical to not having it installed.
- **Off intranet**: accumulated block-list prefixes are routed into the TUN and matching connections fail immediately.

Once armed (see below), design priority is: **fail-closed ≫ false positives / availability**.

## Arming model: the menu-bar icon *is* whether it's blocking

The daemon is **not always-on** anymore. launchd starts it **on demand**: only while the menu-bar app is open does it build the TUN, routes, and intranet probing and actually enforce. When the app quits or crashes, the daemon immediately tears down routes, destroys the TUN, and exits — no root process left running, and no blocking. In short:

- **App open = armed** (the icon is the real state, not a guess about whether something might be blocking in the background)
- **App closed = disarmed** (fully open, same as not installed)
- If the daemon crashes while the app is still open, the app reconnects automatically and re-arms — no manual intervention needed
- By default, **rebooting does NOT re-arm protection** — you need to open the app once; check "Auto-arm at login" in settings (off by default) if you want that to happen automatically

This is a deliberate trade-off: "the icon is always truthful" in exchange for "protection isn't on by default after a reboot." Turn on auto-arm-at-login, or get in the habit of opening the app after boot, if you want continuous protection.

## Install (one command)

```bash
curl -fsSL https://raw.githubusercontent.com/XhinLiang/drawbridge/main/scripts/install.sh | sudo bash
```

This downloads the latest universal (Apple Silicon + Intel) release, verifies its checksum, installs `Drawbridge.app` into `/Applications`, registers the on-demand blocking daemon, and opens the menu-bar app. Root is required because enforcement runs as a LaunchDaemon — but only for install; day-to-day use never needs `sudo` again. Prefer to audit before piping to root? [`scripts/install.sh`](scripts/install.sh) is short and self-contained.

Uninstall just as easily:

```bash
curl -fsSL https://raw.githubusercontent.com/XhinLiang/drawbridge/main/scripts/uninstall.sh | sudo bash
```

## Build from source

### 1. Build

No Xcode needed — the CLI toolchain is enough:

```bash
swift test                  # full test suite
./scripts/build-app.sh      # → build/Drawbridge.app (ad-hoc signed, daemon embedded)
```

### 2. Install the daemon (root, one time)

Interception happens in a root LaunchDaemon; the app is only the control plane. The daemon starts on demand — this step only registers it with launchd, it doesn't run it yet:

```bash
swift build -c release --product drawbridge-daemon
sudo bash scripts/install-daemon.sh
```

Uninstall with `sudo bash scripts/uninstall-daemon.sh`.

### 3. Run the menu-bar app

```bash
open build/Drawbridge.app
```

The moment the app opens, launchd starts the daemon on demand and arming begins — no extra `sudo`/`launchctl kickstart` needed. A lock icon appears in the menu bar (🔒 blocking / 🔓 open / ⚠️ connecting-or-disconnected) with a native menu:

- **Status line**: session/connection state, on/off intranet, number of blocked prefixes, captive-portal hint, pause state
- **Pause 10 minutes / Resume**: temporary bypass (e.g. hotel Wi-Fi login pages)
- **Edit block list / probe endpoints… (⌘,)**: opens the settings window
- **Quit Drawbridge (⌘Q)**: stops blocking immediately; the daemon cleans up and exits

### 4. Configure

The settings window (System Settings style) has two tabs:

- **Config**:
  - *Auto-arm at login* — opens Drawbridge and arms it automatically after login; off by default (see "Arming model" above)
  - *Blocked domains / CIDRs* — one entry per line, two forms:
    - a domain suffix such as `internal.example.com` (resolved IPs accumulate as /24 prefixes)
    - a static IP/CIDR such as `110.242.68.0/24`; a bare IP (`1.2.3.4`) blocks exactly /32, no DNS involved
  - *Intranet probe endpoints* — one `IP:port` per line; must be stable endpoints reachable **only from the intranet**, used to decide whether you're inside
  - Validation errors are shown inline and disable saving; on save (⌘S) the daemon hot-applies the new config
- **Block log**: recent connections that were RST'd

You can also edit `/Library/Application Support/Drawbridge/config.json` directly (takes effect after a daemon restart; in-app saves go through XPC and need no restart). For historical reasons the block-list key in the JSON is still named `whitelist`.

## Requirements

macOS 13+. The personal-use path only needs root/sudo — no App Store review, no NetworkExtension entitlement, no Developer ID. If you want `SMAppService` for a nicer install experience, proper code signing is required.

## Limitations

The current enforcement is IP-layer blocking, not a full transparent proxy:

- Shared-IP/CDN targets may over-block other services on the same IP.
- There's a first-connection window before a newly seen IP is resolved and routed.
- SNI-precision over TUN and full IPv6 responses are future work — see [docs/DESIGN.md](docs/DESIGN.md).

## Development

```bash
swift test                          # unit + integration tests (no root)
sudo bash spike/run-tun-spike.sh    # live GO/NO-GO: can utun capture local traffic?
sudo bash scripts/finish-tun.sh     # live end-to-end acceptance
```

- [docs/DESIGN.md](docs/DESIGN.md) — living design doc
- [docs/adr/](docs/adr/) — why pf `rdr` was abandoned for raw utun

## License

[MIT](LICENSE)
