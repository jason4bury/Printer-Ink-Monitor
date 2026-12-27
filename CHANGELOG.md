# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), with versions numbered
`<major>.<minor>` and a two-digit minor (v1.00, v1.01 ... v1.10) to match the release folder names.

## [Unreleased]

## [1.03] - 2026-12-27

### Changed
- **Help** has a new look, like Download Queue Board's: buttons along the top for each topic (Getting started, The levels and More), a big title for the page, headings in the app's colour, and lists with bullets and numbers so the steps are easier to follow. The wording is the same, just grouped into pages.

## [1.02] - 2026-12-26

### Changed
- Behind the scenes only: notes in the code now explain each place where the app ignores a problem on purpose (for example when it can't read the Windows light or dark setting, it simply uses the light look). Nothing works differently.
- Easier-to-see scrollbars in the light look: the scrollbar handle is darker, so it stands out from the page. The dark look is unchanged.

## [1.01] - 2026-12-25
### Changed
- **Help** now names every button: Check now.

## [1.00] - 2026-12-15
First release.

### Added
- Ink and toner levels for network printers, asked by IPP (and SNMP for older printers), as bars in each cartridge's colour.
- Low-ink warning at a level you choose (10% to 30%), or when the printer says it's low, with Find it online.
- A guess at how long each cartridge has left, from recent checks.
- Add printer: network printers Windows knows, Look on my network, or type an address. Several printers; the last levels shown when one can't be reached.
- Check when Windows starts, opening only when ink is low.
- Light, Dark or the same as Windows; Help and About.
