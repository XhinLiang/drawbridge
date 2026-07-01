# Building Drawbridge.app

## Fast path: CLI build (no Xcode)

```
./scripts/build-app.sh           # → build/Drawbridge.app (ad-hoc signed)
```

This compiles the SwiftUI app + daemon with the Swift CLI toolchain, assembles
the `.app` (daemon embedded), and ad-hoc code-signs it. The app can run and talk
to an already-installed daemon over XPC. `SMAppService` registration rejects
ad-hoc signatures, so the personal-use install path is the plain LaunchDaemon
script in `scripts/install-daemon.sh`.

To enable daemon registration: edit `scripts/build-app.sh` and replace `-s -`
with your Developer ID identity (e.g. `-s "Developer ID Application: NAME (TEAMID)"`),
re-run, and move `Drawbridge.app` to `/Applications`.

## Alternative: Xcode project

A `.xcodeproj` gives a nicer signing/notarization workflow. All app source lives
in `app/Drawbridge/`.

### One-time Xcode project setup

1. **Create** a macOS App target named `Drawbridge` (SwiftUI lifecycle, macOS 13).
   Bundle id `io.drawbridge.app`. Set `Info.plist` and `Drawbridge.entitlements`
   to the files in `app/Drawbridge/`.
2. **Add the SwiftPM package** (this repo root) as a local package dependency.
   Link the app target against `DrawbridgeCore` and `DrawbridgeIPC`.
3. **Add the app sources** in `app/Drawbridge/` (and `Views/`) to the target.
4. **Embed the daemon**:
   - Build `drawbridge-daemon` (from the package) and copy it to
     `Contents/MacOS/drawbridge-daemon` via a Copy Files phase.
   - Copy `Resources/io.drawbridge.daemon.plist` to
     `Contents/Library/LaunchDaemons/io.drawbridge.daemon.plist`.
5. **Signing**: select a Developer ID (or a self-signed cert for personal use)
   and a stable Team ID. The daemon binary must be signed too.

## Run

For personal use:

```bash
swift build -c release --product drawbridge-daemon
sudo bash scripts/install-daemon.sh
./scripts/build-app.sh
open build/Drawbridge.app
```

Then open Settings → 配置, set the whitelist suffixes + intranet probe
`IP:port`s, and Save.

## Before trusting it: run the TUN acceptance

The current implementation uses raw utun/TUN, not pf `rdr`. Validate the
root-only interception path on the target machine:

```bash
sudo bash spike/run-tun-spike.sh
sudo bash scripts/finish-tun.sh
```

The older `spike/run-spike.sh` pf check is retained only as the historical
NO-GO that motivated the pivot.

## Known integration TODOs

- `CodeSigning.client(_:satisfies:)` in the daemon is permissive in DEBUG; before
  any real use, implement `SecCode` audit-token verification of the app's
  signature (see the comment in `Sources/DrawbridgeDaemon/XPCService.swift`).
- `SMAppService` remains optional. Use it only if you want a signed first-run
  install UX instead of the `sudo` LaunchDaemon script.
- The verified enforcement path is IP-layer blocking via accumulated prefixes.
  SNI-precision over TUN is a future enhancement, not part of the current app
  runtime.
