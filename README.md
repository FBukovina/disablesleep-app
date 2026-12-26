# DisableSleep for macOS

**Close the lid. Keep everything running.**

Website & free download: **https://fbukovina.github.io/disablesleep-app/**

Direct download (Universal — Apple Silicon & Intel, macOS 13+):
- [**Download DisableSleep 1.1.0 (.dmg)**](https://github.com/FBukovina/disablesleep-app/releases/latest/download/DisableSleep-1.1.0.dmg)
- [**Download DisableSleep 1.1.0 (.zip)**](https://github.com/FBukovina/disablesleep-app/releases/latest/download/DisableSleep-1.1.0-macOS.zip)

DisableSleep is a native Swift menu bar app that keeps a MacBook running with the lid closed. It can turn itself on while Claude Code, AGY (Antigravity), Grok, Devin or Cursor agents are working, and off again when they finish.

## Quick Install

1. Download `DisableSleep-1.1.0.dmg` from the [latest release](https://github.com/FBukovina/disablesleep-app/releases/latest) and drag **DisableSleep** to **Applications**.
2. First launch: because the app is distributed directly outside the Mac App Store without Apple notarization, open **System Settings → Privacy & Security** and click **Open Anyway** (or run `xattr -cr /Applications/DisableSleep.app`).
3. Click **Open System Settings…** inside the DisableSleep menu bar popover and toggle on **DisableSleep** under **Allow in the Background**.

## Source

- `Sources/` — the menu bar app and `DisableSleepHelper`, the small privileged helper that runs `pmset disablesleep`
- `Resources/` — `Info.plist` files and the `SMAppService` LaunchDaemon plist
- `scripts/` — build and packaging scripts
- The remaining files in the root are the website.

Agent detection reads process info and the end of local agent session files. The app has no networking code.

## Build it yourself

You need Xcode (or the Command Line Tools) and an Apple code-signing certificate. The app and its helper only talk to each other when both are signed by the same team, so first replace the team ID `C2U9S337H8` with yours in `Sources/HelperProtocol.swift` and `scripts/build.sh`. Then run:

```zsh
./scripts/build.sh            # DisableSleep.app
./scripts/package_release.sh  # .dmg and .zip in dist/
```
