# DriverCheck

A **read-only** driver, firmware and software update checker for **ASUS laptops** on **Windows 11**.

DriverCheck looks at what is installed and compares it with the latest versions from ASUS, NVIDIA,
Windows Update, winget and a few other sources. Then it writes one HTML report.
**It never downloads or installs anything, and it doesn't need admin rights.**

> **Status: early prototype.** So far it has only been barely tested. Expect rough edges, and please report anything that looks wrong.

## What it checks

| Source | What you get |
|---|---|
| Windows Update | Pending driver and software updates (search only, nothing is installed) |
| ASUS support site | Latest BIOS and ASUS's official driver list for your model |
| NVIDIA | Latest GeForce Game Ready driver (if you have an NVIDIA GPU) |
| G-Helper (GitHub) | Latest G-Helper release |
| winget | Installed apps with newer versions, with security notes for some apps |
| Intel / SSD baseline | Versions researched by hand and stored in the script |
| Device Manager | Devices that report errors |

The report puts every item in one table, with a status (*Update recommended*, *Check manually*,
*Optional*, *Info*, *Up to date*), a short explanation and a link to the download or release page.

## Usage

1. Download the latest `DriverCheck-*.zip` from the
   [Releases page](https://github.com/TimurKambarov/DriverCheck/releases/latest).
2. Unblock the ZIP before extracting it, because Windows blocks scripts downloaded from the internet:
   right-click the ZIP, choose **Properties**, tick **Unblock**, click **OK**. Then extract it to a folder.
   Or, if you already extracted it, run this in that folder:
   ```powershell
   Get-ChildItem -Path . -Recurse | Unblock-File
   ```
3. Double-click `Run-DriverCheck.cmd`, or run:
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File .\Check-Updates.ps1
   ```

The report `DriverReport_<date>.html` is saved next to the script and opens automatically.

Prefer the source? You can also clone this repo and run the script from there.

### Options

| Switch | Effect |
|---|---|
| `-SkipWindowsUpdate` | Skip the Windows Update search (the slowest step, 1–3 minutes) |
| `-SkipWinget` | Skip the winget app check |
| `-NoOpen` | Don't open the report when finished |
| `-OutDir <path>` | Save the report somewhere else |

## Requirements

- Windows 11 (Windows 10 may work but isn't the target. It went out of support in October 2025.)
- Windows PowerShell 5.1, which comes with Windows
- An internet connection
- winget (optional)

## Safety and privacy

- **Read-only:** DriverCheck only reads system information and queries public web pages and APIs.
  It doesn't install, update or change anything.
- **No admin rights needed.**
- **What it sends:** your laptop's model code to ASUS. It also sends
  standard lookups to NVIDIA and GitHub. It never sends serial numbers, and it has no telemetry.
- The report contains details about your hardware and installed apps. Look it over before you share it.

## Contributing

Testing on other ASUS models helps the most. If DriverCheck gets something wrong on your laptop,
open an issue with:
- your model and BIOS version string,
- what was wrong (wrong status, missing component, error message),
- the relevant part of the report (remove anything personal).

## Credits

This software was developed with the assistance of [Claude](https://claude.com/claude-code),
an AI assistant made by Anthropic, used through Claude Code.

## License

[MIT](LICENSE)
