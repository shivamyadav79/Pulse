# Pulse

<p align="center">
  <strong>A native, Raycast-style macOS system monitor, hardware vitals dashboard, and disk cleaner.</strong>
</p>

Pulse is a lightweight (~1 MB) native Swift/AppKit utility engineered for macOS 15 (specifically tuned for the 15" 2018 MacBook Pro — `MacBookPro15,1`, Intel Core i7-8850H, 16 GB DDR4, Radeon Pro 560X). It uses ~50 MB of RAM when open and virtually zero CPU when closed.

---

## Screenshots

| System Vitals | Command Palette |
|---|---|
| ![Pulse System Vitals](docs/vitals.jpg) | ![Pulse Command Palette](docs/commands.jpg) |

### Developer Junk & Caches
![Pulse Developer Junk & Caches](docs/caches.jpg)

---

## Opening Pulse

- **`⌃⌥P`** (Control+Option+P) from anywhere — no permissions required.
- **Menu Bar** — Displays live CPU temperature and load (e.g., `79° 22%`) with quick readings for fans, memory, battery, and disk.
- **Finder / Spotlight / Raycast** — Launch `Pulse.app` directly.

---

## Features & Modules

| Module | Description |
|---|---|
| **System Vitals** | Real-time dashboard: per-thread CPU usage & 90-second history, load, macOS CPU speed limit (thermal throttling), SMC temperatures (CPU, 6 cores, Radeon GPU, palm rest, SSD), dual fan RPM vs. min/max, whole-system wattage, memory pressure & swap, Radeon/Intel GPU usage, battery health & cycles, SSD free space & I/O, network, and uptime. |
| **Processes** | Memory and CPU usage grouped by application (e.g., Chrome helpers aggregated under one app), sortable by memory or CPU, with quit and force-quit actions. |
| **Unused Files & Folders** | Scans your home directory for items unused for 7 days to 1 year, organized into tabs: Folders, Projects, Documents, Images, Videos, Audio, Archives, Installers, Apps, Code, and Other. |
| **Large Files** | Identifies the largest files, projects, and app bundles above configurable thresholds (50 MB to 1 GB). |
| **Developer Junk & Caches** | Detects Docker images/build cache, npm, pip, Yarn, pnpm, Gradle, CocoaPods, Homebrew, Xcode `DerivedData`/Archives/`DeviceSupport`, simulators, `~/.cache`, logs, app caches, and stale `node_modules` (30+ days untouched). |
| **Trash** | Inspects Trash contents sorted by size, with permanent single-item deletion or full empty. |
| **Startup & Background Items** | Lists LaunchAgents, LaunchDaemons, and Homebrew services (MongoDB, Redis, Postgres) with `Running` and `At login` status; start, stop, enable, or disable items. |
| **Speed Tips for This Mac** | Hardware-specific recommendations generated from live sensor readings (e.g., right-hand port charging to avoid left-side CPU heat, T2 SMC reset steps, external display dGPU lock, scaled display GPU cost, Low Power Mode, battery wear). Press `↵` to apply a fix. |
| **Quick Actions** | Free inactive memory (`purge`), Empty Trash, and Restart. |

---

## Keyboard Shortcuts

| Shortcut | Action |
|---|---|
| *Type* | Filter the current list |
| `↑` / `↓` or `⌘↑` / `⌘↓` | Move selection / jump to first or last |
| `↵` | Execute primary action (shown bottom-right) |
| `⌘K` | Open all actions for the selected item |
| `Tab` / `⇧Tab` | Switch to next / previous tab |
| `Space` | Select or deselect row for bulk actions |
| `⌘A` | Select all in current tab (press again to clear) |
| `⌘⌫` | Move selected items to Trash or clean them |
| `⌘Z` | Put back items just moved to Trash |
| `⌘D` | Change time period or size threshold |
| `⌘O` | Open item or reveal in Finder |
| `⌘R` | Rescan or refresh |
| `⇧⌘P` | Pin window open when clicking away |
| `Esc` | Clear search, go back, then close |

---

## Safety & Permissions

- **Non-Destructive by Default:** Unused, Large, and Junk items are **moved to the Trash** (restorable via `⌘Z` or Finder's Put Back). Only the Trash view deletes permanently.
- **Confirmation Prompts:** Every delete, clean, quit, or service change requires confirmation and previews the space to be freed.
- **Native Admin Auth:** Privileged commands (`purge`, `pmset`, `tmutil`, system daemons) use macOS's native password dialog—Pulse never handles or stores passwords.
- **Full Disk Access (Recommended):** Grant under **System Settings → Privacy & Security → Full Disk Access** so Pulse can scan protected folders and list the Trash without repeated prompts.

---

## Hardware & Build Details

- **SMC Keys:** `TCXC` (CPU), `TC1C`–`TC6C` (cores), `TGDD`/`TG0P` (Radeon), `Ts0P` (palm rest), `TH0a` (SSD), `F0Ac`/`F1Ac` (fans), `PSTR` (system watts).
- **Concurrency:** Scanning and size measurement run across 6 parallel workers (one per physical core). Sensors poll every 1 s on Vitals, or every 3 s for the menu bar.
- **Build:**
  ```bash
  ./build.sh && cp -R build/Pulse.app /Applications/
  ```
  For testing individual screens directly:
  ```bash
  PULSE_SCREEN=vitals|procs|unused|large|junk|trash|startup|tips build/Pulse.app/Contents/MacOS/Pulse
  ```
