# Building Drawbridge.app

## Fast path: CLI build (no Xcode)

```
./scripts/build-app.sh           # → build/Drawbridge.app (ad-hoc signed)
```

This compiles the SwiftUI app + daemon with the Swift CLI toolchain, assembles
the `.app` (daemon embedded), and ad-hoc code-signs it. The app runs and manages
the daemon at runtime — **except** `SMAppService` registration, which rejects
ad-hoc signatures.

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

1. Launch `Drawbridge.app`. Call `ServiceManager.register()` (wire it to a
   first-run button or `applicationDidFinishLaunching`).
2. Approve the daemon in **System Settings → General → Login Items**.
3. Open Settings → 配置, set the whitelist suffixes + intranet probe `IP:port`s,
   Save.

## Before trusting it: run the spike

`SMAppService` + signing only gets the daemon running. Its pf interception is
**not validated** until the GO/NO-GO spike passes — see `spike/README.md`
(needs admin). Do that first.

## Known integration TODOs (carried from the plans)

- `CodeSigning.client(_:satisfies:)` in the daemon is permissive in DEBUG; before
  any real use, implement `SecCode` audit-token verification of the app's
  signature (see the comment in `Sources/DrawbridgeDaemon/XPCService.swift`).
- The daemon runs as root, so `user != 0` in the pf rules excludes *all*
  root-owned traffic from interception (not just the daemon's relays). The
  user's own apps run non-root and are still intercepted. Tightening this
  (dedicated relay uid) is optional hardening.
- IPv6 transparent relay in `SNIProxy` is stubbed (`connectTCP` returns nil for
  v6) pending the v6 DIOCNATLOOK path; pf still blocks v6 by IP via the table.
