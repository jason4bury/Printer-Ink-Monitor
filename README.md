<p align="center">
  <img src="assets/Printer-Ink-Monitor.png" alt="Printer Ink Monitor icon" width="128">
</p>

# Printer Ink Monitor

See how much ink your printer has left, with a warning when it runs low.

![Version](https://img.shields.io/badge/version-v1.02-blue) ![Platform](https://img.shields.io/badge/platform-Windows-0078D6) ![PowerShell](https://img.shields.io/badge/PowerShell-5.1-5391FE) ![Licence](https://img.shields.io/badge/licence-MIT-green) ![Last commit](https://img.shields.io/github/last-commit/jason4bury/Printer-Ink-Monitor)

## ✨ Features

Printer Ink Monitor is a PowerShell/WPF tool that shows how much ink (or toner) your network printer has left, and warns you when a cartridge runs low, so you can buy more before it runs out halfway through something.

- **Bars for every cartridge**, in the cartridge's own colour (tri-colour cartridges are striped), with the percentage left.
- **Low-ink warning** at the level you choose (10% to 30%), or when the printer itself says it's low, with **Find it online** to search for that cartridge.
- **How long it lasts**: after a couple of weeks of checks it says roughly how many weeks or months each cartridge has left. A new cartridge starts the count again.
- **Asks the printer the standard way**: IPP (as phones and Macs do to print) and SNMP for older printers. Works with most network inkjets and lasers, such as HP Envy, OfficeJet and DeskJet, Canon, Epson and Brother.
- **Add printer...** lists the network printers Windows knows, **Look on my network** finds others, or type the printer's address.
- **Several printers** on one screen; one that's asleep or off shows the last levels it gave.
- **Check when Windows starts**: checks quietly when you sign in and only opens when ink is low.
- **Light or dark**: Light, Dark or the same as Windows.

## 🖼️ Screenshots

![Printer Ink Monitor, light look](docs/screenshots/main-window.png)

![Printer Ink Monitor, dark look](docs/screenshots/dark.png)

![Adding a printer](docs/screenshots/add-printer.png)

## 📋 Requirements

- Windows 10 or 11.
- Windows PowerShell 5.1 (built into Windows) with .NET Framework 4.7.2 or later.
- A printer on your network (Wi-Fi or a cable to the router). Printers plugged in only by USB can't be asked.

## 📦 Installation

1. Download `Printer-Ink-Monitor-v1.02.zip` from the [latest release](../../releases/latest) and unzip it wherever you like to keep it.
2. Double-click **Printer Ink Monitor.cmd** in the unzipped folder. It makes a **Printer Ink Monitor** shortcut there and in the Start menu, and starts the tool. From then on, use the shortcut, the Start menu or a pinned taskbar button.

Nothing is installed and no Windows settings are changed. The shortcut runs the script with PowerShell's execution policy bypassed for that run only.

**From the repo:** clone it and double-click **Start Printer Ink Monitor.cmd**.

### Why no exe

Home tools used to ship as PS2EXE exes, and antivirus programs (ESET among them) kept flagging those exes as generic trojans by mistake. A plain script and a shortcut give the same one-click start without the false alarms, and you can read exactly what runs.

### Build a release

Double-click **Build.cmd** in the repo folder. It reads `build.json`, checks every script for syntax errors and that `$script:AppVersion` matches the newest `CHANGELOG.md` entry (if the version lives in a file of its own, add `"VersionFile": "src\\<file>.ps1"` to `build.json`; that file can call it `$script:<Name>Version`), runs PSScriptAnalyzer if it's installed, copies the release files into `..\Builds\Printer Ink Monitor v<version>\`, zips that folder for the GitHub release, refreshes `..\Builds\Printer Ink Monitor.lnk` (what the Home Launcher starts) and scans the result with ESET's command-line scanner if it's installed.

## 🚀 Usage

1. Start Printer Ink Monitor (the shortcut, the Start menu, or **Printer Ink Monitor.cmd**).
2. Press **Add printer...**, pick your printer (or press **Look on my network**, or type its address, like `192.168.1.40`) and press **Add**.
3. The bars show what's left. A cartridge at or below your warning level shows **low**, with a button to find it online.
4. **Check now** (or **F5**) asks again; **F1** opens Help. **Printer's web page** opens the printer's own page; **Remove** takes a printer off the list.

## ⚙️ Configuration

At the bottom of the window: **Warn me at** (10% to 30%), **Check when Windows starts** (adds a shortcut to your Startup folder; untick it to remove it) and **Look**.

**Where settings live:** `%APPDATA%\Printer Ink Monitor\` holds `settings.json` (the look and warning level), `printers.json` (your printers and their recent levels, for the how-long-it-lasts guess) and a log. Nothing is kept inside the repo or the `Builds\` folder, and nothing is sent anywhere except the question to your own printer.

## 📝 Changelog

See [CHANGELOG.md](CHANGELOG.md).

## 📄 Licence

[MIT](LICENSE). Copyright (c) 2026 Jason Rhodes.

Created by Jason Rhodes, built with Claude (Anthropic).
