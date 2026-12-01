# Sweep

A personal CleanMyMac-style cleaner for macOS: a `sweep` CLI and a SwiftUI app (`Sweep.app`) on one shared core (`SweepCore`).
Not sandboxed, not for the App Store.

## Build / install

```sh
scripts/build-app.sh            # -> build/Sweep.app, build/sweep
scripts/build-app.sh --install  # also copies to ~/Applications and ~/.local/bin
scripts/make-dmg.sh             # -> build/Sweep-<version>.dmg (app + CLI + install notes) for sharing
swift test                      # SweepCore tests (safety guard, sizing, parsing, updater)
```

Requires Xcode (Swift 6 toolchain), macOS 15+. Builds are Apple Silicon (arm64) only.

The DMG is not notarized. Recipients have to clear the quarantine flag once
(`xattr -dr com.apple.quarantine /Applications/Sweep.app`) or use "Open Anyway" in System Settings.
Updates installed by the app itself don't get the quarantine flag.

## Signing and releases

Releases are built on one machine that holds two keys in its login keychain:

| Key | Purpose |
| --- | --- |
| `Sweep Local Signing` (self-signed code signing certificate) | The designated requirement becomes `identifier + certificate hash`, so Full Disk Access survives rebuilds and updates. Ad-hoc builds use the cdhash and lose the grant on every build. |
| `Sweep Update Signing Key` (Ed25519) | Signs each DMG (`Sweep-<version>.dmg.sig`). The app embeds the public key (`Resources/update-public-key.txt`) and installs only updates whose signature matches. |

```sh
scripts/setup-signing.sh                 # once: create both keys, write a backup folder to ~/Desktop
scripts/setup-signing.sh --restore DIR   # on a new Mac: import the same keys from the backup
scripts/setup-signing.sh --status
scripts/release.sh NOTES.md              # build, sign, tag v<VERSION>, push, create the GitHub release
```

Use one set of keys for every release. New keys make installed copies reject updates and lose
Full Disk Access, so `setup-signing.sh` refuses to create keys once the repo has a public key.
Keep the backup in a password manager. The first codesign with the certificate asks for keychain
access; choose "Always Allow".

To release: bump `VERSION` in `scripts/build-app.sh`, commit, then run `scripts/release.sh` with
release notes. With several gh accounts, prefix it with `GH_TOKEN=$(gh auth token -u <owner>)`.

## Features

| Area | What it does |
| --- | --- |
| User caches | `~/Library/Caches/*`. Apple caches and caches of running apps are listed but not pre-selected. |
| User logs | `~/Library/Logs/*` |
| Dev caches | DerivedData, DeviceSupport, simulator caches, npm/yarn/bun/gradle/cargo caches. Archives, pnpm store, Maven, and CocoaPods are opt-in. |
| Simulators | Unavailable simulators via `xcrun simctl delete`. Warns when `xcode-select` points to CommandLineTools. |
| Project artifacts | `node_modules`, `.next`, `.nuxt`, `.turbo`, `target`, `.build`, `Pods`, `.venv`… only when the parent has a marker file (package.json, Cargo.toml…). Ambiguous names (`build`, `dist`, `vendor`…) are skipped if git tracks them. Only projects idle for N days (default 14) are pre-selected. |
| Mail downloads / Trash | Need Full Disk Access; reported as an issue instead of "empty" when missing. |
| Large files | Home folder, excluding `~/Library`, hidden folders, `node_modules`, and packages. Moved to the Trash. |
| Uninstaller | App bundle + leftovers by bundle id (Application Support, Caches, Containers, Group Containers, Preferences, ByHost, HTTPStorages, WebKit, Saved State, Cookies, LaunchAgents). Folders that only match by app name are opt-in. Refuses running or system apps. Also finds system-level leftovers (`/Library` launchd plists, privileged helper tools, support folders) and moves them to the Trash after one password prompt. |
| Startup items | Lists user/global LaunchAgents and LaunchDaemons with loaded/running/disabled state. Disable/enable/remove works for user agents without a password. Global agents and system daemons ask for the administrator password; Apple's own items are never touched. |
| Updates | Checks GitHub `releases/latest` at launch and every 6 hours (can be turned off). Downloads the DMG, verifies the Ed25519 signature, bundle id, version, and code signature, then swaps the app in place and relaunches. Disabled in builds without the public key. |
| Menu bar | Status panel showing Mac health, disk, memory pressure, battery (condition from `system_profiler`, because IOKit's BatteryHealth is unreliable on Apple Silicon), CPU, network throughput, connected Bluetooth devices, and up to two recommendations from the last scan. Samples every 2 s only while the panel is open. Can be turned off in Settings, and launch at login uses `SMAppService`. |

## Safety

Every removal goes through `Safety.check`:

- Only paths inside the home folder can be removed, plus `/Applications/*.app`, which can only be moved to the Trash.
- Top-level folders (`~/Library`, `~/Library/Caches`, `~/Documents`…) are never removed.
- Nothing is removed inside protected trees (Keychains, iCloud Drive, CloudStorage, `.ssh`, `.gnupg`, `.aws`, `.kube`…).
- Items outside the home folder are only touched through `Safety.checkSystem`: direct children of `/Library/{LaunchAgents,LaunchDaemons,PrivilegedHelperTools,Application Support,Caches,Logs,Preferences}`, never Apple's.
- Root-owned items (App Store apps, files created with `sudo`) are moved or removed with the system password prompt; paths are passed as quoted arguments, never spliced into a script.
- Permanent deletion is only allowed for regenerable locations (caches, logs, Developer, package-manager caches, the Trash) and for project artifacts that have a marker file. Everything else goes to the Trash.

Sizes are allocated blocks. Hard-linked files count `blocks / nlink`, so pnpm and other hard-link stores are not double counted.

## CLI

```sh
sweep scan [-d] [--json] [category…]          # categories: caches logs dev simulators projects mail trash
sweep clean [-n] [-a] [-y] [--to-trash] [category…]   # default: all but trash
sweep large [--min 200M] [--older 90] [--root PATH]
sweep rm <path…> [--permanent] [-y]
sweep apps [query] [--sort size|name|used] [--no-size]
sweep uninstall <name|bundle id|path…> [-n] [-a] [-y] [--keep-app]
sweep agents [--all] | sweep agents disable|enable|remove <label>
sweep doctor
```

`--root PATH` (repeatable) and `--days N` set the project roots and the idle threshold.

## Permissions

Full Disk Access is needed for the Trash, Mail, and Safari data. The CLI inherits it from the terminal app, and the app needs its own grant.
TCC ties grants to the designated requirement. Builds signed with the `Sweep Local Signing` certificate keep the grant; ad-hoc builds (no certificate in the keychain) lose it on every rebuild. Run the app from `~/Applications` (`--install`) rather than `build/` so development builds don't replace the copy you use.

## Debug

`build/Sweep.app/Contents/MacOS/Sweep --snapshot <dir>` runs a read-only scan, renders every page in light and dark mode to PNG, and then exits.

## Not included (by design)

System caches under `/Library` and `/private/var/folders` (need a privileged helper), malware scanning, "free up RAM", and stripping language files (it breaks app signatures).

## License

[MIT](LICENSE). This is a personal tool that deletes files: review what it selects before cleaning. It comes with no warranty.
