# WinSweep 11

Modern Windows 11 cleanup, system maintenance, and update utility built with PowerShell & WPF — featuring **160 cleanup/audit/debloat tasks**, **32 Windows Update & maintenance commands**, bundled **Google Sans** typography, **64 × 10 pieces progress grids**, **Pure White** & **True Dark** themes, and built-in **Brave Browser protection**.

> **Download the standalone app** from the [Releases](https://github.com/tempv226-wq/winsweep11/releases/latest) page (`WinSweep11.exe`) — no installation or extra runtimes required on Windows 11 / 10 (.NET Framework 4.8).

## Screenshots

### Dashboard — Pieces Progress & Stats (Pure White & Dark Mode)
![Dashboard Light Mode](screenshots/dashboard-light.png)
![Dashboard Dark Mode](screenshots/dashboard-dark.png)

### Live Tasks (Pinned Active Task & Inspector)
![Live Tasks](screenshots/live-tasks.png)

### Terminal UI
![Terminal UI](screenshots/terminal-ui.png)

### Windows Updates & Maintenance (32 Commands · 7 Categories)
![Updates Light Mode](screenshots/updates-light.png)
![Updates Dark Mode](screenshots/updates-dark.png)

## Features

- **Dashboard**: `64 × 10` (`640` rounded square pieces, exact `4` pieces per task) progress grid with live hover tooltips, click-to-select highlighting, and **12 individual stat boxes** (Files Scanned, Files Deleted, File Size Freed, Tasks Done, Total Time, Task Timer, Blocked to Delete, Skipped Tasks, RAM Freed, GPU VRAM Freed, Processes Stopped, Failed Tasks).
- **Live Tasks**: Searchable & filterable table of all **160 tasks across 15 categories**, bordered green progress bar, pinned active task highlighted at row `#1`, and a collapsible path & safety-rule Inspector drawer.
- **Terminal UI**: Windows Terminal-styled view with green progress box, KPI cards, live activity feed, `Auto-scroll`, `All Logged / Completed Only`, `Copy Log`, and `Export TXT`.
- **Updates**: Dedicated full-width panel with **32 commands across 7 categories** (`Windows Update`, `Windows Store Apps`, `Device Drivers`, `Windows Optional Features`, `Windows Security & Defender`, `Windows System Updates & Maintenance`, `Check Windows Version & Build`), `64 × 10` (`640` pieces, exact `20` pieces per command) progress grid, admin badge, copyable log, and an **Allow Auto-Reboot** safety toggle (off by default).
- **Brave Browser Preserved**: Slots `#112` and `#113` (`%LOCALAPPDATA%\BraveSoftware`) are explicitly protected and never deleted.
- **Bundled Google Sans Typography**: Official static `Google Sans` weights (`Regular 400`, `Medium 500`, `Bold 700`) embedded directly inside the executable.
- **Pure White & True Dark Themes**: Crisp `#FFFFFF` Light Mode and neutral `#09090B` Dark Mode toggle in the sidebar.
- **Short Log Reports**: Exported to `Desktop\WinSweep11_Logs\WinSweep11_yyyyMMdd_HHmm.txt`.

## Keyboard Shortcuts

| Shortcut | Action |
|---|---|
| `Space` | Start / Pause / Resume cleanup |
| `S` | Skip current task |
| `R` | Reset session |
| `Ctrl` + `+` / `Ctrl` + `-` / `Ctrl` + `0` | Zoom in / out / reset (`70%` – `180%`) |
| `Ctrl` + Mouse Wheel | Smooth UI zoom |

## Notes

- Run **as Administrator** for system-level cleanup and update commands (`DISM`, `sfc`, `chkdsk`, `pnputil`, `Update-MpSignature`, etc.).
- `Get-WindowsUpdate` and `Install-WindowsUpdate` require the [`PSWindowsUpdate`](https://www.powershellgallery.com/packages/PSWindowsUpdate) module.
- `winget upgrade --all` updates supported installed applications, not every Microsoft Store or Windows component.
- The standalone `WinSweep11.exe` is built with `csc.exe` and embeds the scripts, icon, and fonts directly so it runs as a single portable executable.

## Build from Source

On Windows with .NET Framework 4.8 (`csc.exe`):

```powershell
.\build.ps1
```

This compiles `WinSweep11.exe` with all scripts, icon, and bundled `Google Sans` fonts embedded as manifest resources.

## Verification

- **Release Binary**: `WinSweep11.exe` (`6,621,696` bytes)
- **SHA-256**: `8067760530BCF9DC09D8ADF2D7CBED15C7E0DCED04FCEA2552ADE7CCE73B2C3A`

## Third-Party Credits

- **Google Sans** static font files (`Regular`, `Medium`, `Bold`) from Google Fonts — licensed under the [SIL Open Font License, Version 1.1](https://openfontlicense.org/).
