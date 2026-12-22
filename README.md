<p align="center"><img src="media/logo.png" alt="PriceLog logo" width="200"></p>

# Price Log (WoW: Forever) v0.4.3

Use `/pricelog market` to inspect market classification and `/pricelog here faction|neutral|unknown|auto` to correct it. `/pricelog export neutral` or `export unknown` exports isolated history. Legacy observations remain saved and may mix markets.

[![MasterRed](https://img.shields.io/badge/MasterRed-Play%20smarter%20%7C%20Know%20more-DB353A?labelColor=141416)](https://github.com/masterred92) ![Independent developer](https://img.shields.io/badge/Independent-Developer-E7E7EA?labelColor=141416)

**Build a history of auction house prices from your own scans and searches.**

[Explore the MasterRed addon collection](https://github.com/masterred92)


[![Tests](https://github.com/masterred92/PriceLog/actions/workflows/tests.yml/badge.svg)](https://github.com/masterred92/PriceLog/actions/workflows/tests.yml) [![WoW: Forever](https://img.shields.io/badge/WoW%3A%20Forever-Interface%2016001-c8a165)](https://github.com/masterred92/PriceLog/blob/main/PriceLog.toc) [![Release](https://img.shields.io/github/v/release/masterred92/PriceLog?label=release)](https://github.com/masterred92/PriceLog/releases) [![License: MIT](https://img.shields.io/github/license/masterred92/PriceLog)](https://github.com/masterred92/PriceLog/blob/main/LICENSE) [![CurseForge](https://img.shields.io/badge/CurseForge-PriceLog-f16436)](https://www.curseforge.com/wow/addons/pricelog)

Records auction house prices **from your own scans and searches** into SavedVariables, kept separately for each realm and faction:
- **Full scan:** `/pricelog scan` at an open AH. This is Blizzard's full-AH replicate, limited to about once per 15 minutes; the addon tells you how long is left. For every item it stores the lowest unit buyout, the median unit buyout and the total quantity.
- **Your searches:** when you browse or search the AH yourself, the shown lowest price and quantity are recorded too, at most one point per item per minute.
- A full scan started from MatTooltip is captured as well, so one scan feeds every addon.
- Up to 200 points per item, kept for 90 days.

**Trend:** `/pricelog trend <item>` compares the latest price to the median of the previous 7 days. It shows **RISING** (more than 10% above), **FALLING** (more than 10% below) or **STABLE**, and NOT ENOUGH DATA with fewer than 3 points.

**Works with:** NeutralFlip, MatTooltip and GoldPerSpot all read its prices, so you only scan once; MatTooltip shows its 7-day trend. Falls back to Auctionator's prices if you have Auctionator. Works fully on its own.

## Export
WoW addons can't write files, so there are two ways to get the data out:
1. `/pricelog export [all|faction|neutral|unknown] [days] [itemID or link]` opens a CSV page with text selected. Ctrl+C copies it into a spreadsheet. The default is faction; `export all` includes all three markets for the current realm/faction and adds `market_bucket,observation_market` columns (older unclassified records are marked `legacy`). Individual-market columns are `itemID,name,date,min_buyout_copper,median_copper,quantity,source`, with UTC ISO dates. Large exports are built in chunks and split into pages of up to 500 rows (also bounded by text size); `/pricelog export next`, `prev` or `page N` navigates the cached export. Append pages to your spreadsheet, keeping only the first header. Start a new export to refresh the data. For very large logs use the offline path below.
2. **Offline path:** after you log out or `/reload`, everything is in `World of Warcraft\_forever_\WTF\Account\<ACCOUNT>\SavedVariables\PriceLog.lua` (the `KennyPriceLogDB` table), which a Python script can read next to auctionhouse.fyi data.

**Extras**
- **LDB display:** with Titan Panel, ChocolateBar, Bazooka or another LibDataBroker display, Price Log shows how many prices are logged and when your last full scan was. Left-click prints stats, right-click opens the CSV export.

**Market observations:** compatible companions can query the read-only `KennyPriceLog.GetMarketPrice(itemID)` / `GetPriceSummary(itemID)` API (also available as `PriceLog`). Each call returns a new table with `min`, `median`, `latest`, `samples`, `ageSeconds`, `market`, and the flags `stale`, `thin` and `confident`. A price older than 3 days is `stale`; fewer than 3 observations is `thin`. Callers should treat `confident == false` as incomplete data, not as a market price. `MarketSnapshot` remains available and now carries the same flags. Observations are asking prices, not sales. New neutral and unidentified AH observations are isolated from faction history; older records may still contain mixed-market observations.

## Download
- **CurseForge:** https://www.curseforge.com/wow/addons/pricelog. Author: [MasterRed92](https://www.curseforge.com/members/masterred/projects).
- **GitHub:** [Releases](https://github.com/masterred92/PriceLog/releases) · [Issues](https://github.com/masterred92/PriceLog/issues)
- **Companion addons** (optional, they share AH scans): [NeutralFlip](https://github.com/masterred92/NeutralFlip) · [MatTooltip](https://github.com/masterred92/MatTooltip) · [GoldPerSpot](https://github.com/masterred92/GoldPerSpot) · [Dwarf Explorer's Bible](https://www.curseforge.com/wow/addons/dwarf-explorers-bible)

## Commands
`/pricelog scan` · `export [all|faction|neutral|unknown] [days] [item]` · `export next/prev/page N` · `trend <item>` · `stats` · `plugins` · `report` · `wipe confirm` (this realm/faction only) · alias `/kpl`

## Install
1. Download the addon zip (see Download above) or clone this repo into a folder named `PriceLog`.
2. Put the addon folder (`PriceLog`) in `World of Warcraft\_forever_\Interface\AddOns\`. That folder sits next to `_retail_`; the exact name may differ.
3. Restart the game, or type `/reload`. Check it is ticked in the AddOns list on the character screen.

## In-game test checklist (launch day)
1. PriceLog loads; `/pricelog stats` shows your realm-faction and "never".
2. At a faction AH, `/pricelog scan`: within a minute or two, "logged N items". A second `scan` right away says how many minutes until the next one.
3. Search Light Leather in the AH yourself, then run `/pricelog trend Light Leather` (shift-click the link): it reports a point count or trend, with no errors.
4. `/pricelog export all`: the window opens with the text selected; Ctrl+C, paste into a spreadsheet, and the columns line up. On a large log, copy the next page using `/pricelog export next`. `/pricelog stats` and `/pricelog report` show separate market and scan/export counts.
5. `/reload`, then open `WTF\...\SavedVariables\PriceLog.lua`: the data is there.
6. Scan with MatTooltip's `/mattip scan` instead: PriceLog also logs it.
7. No lag spike or "script ran too long" error during the scan, even on a full AH. If there is one, report it with `/pricelog report`.
8. On a second character of the other faction, the data is kept separate.
9. In the AddOns list (character select or Esc > AddOns), PriceLog shows its icon. If it shows a blank or green square, report it; the addon still works.
10. With Titan Panel or ChocolateBar: the Price Log display shows '<n> prices, scan <time>'; left-click prints stats, right-click opens the export.

## Licence
MIT. Written from scratch; no code copied from other addons.

## Development
`tests/run.sh [path-to-wow-ui-source-forever]` runs `luac -p`, luacheck, the mock-client tests and (with a path) the API check against Blizzard's UI source. GitHub Actions runs the same on every push. Stable version bumps on `main` are packaged by [BigWigsMods/packager](https://github.com/BigWigsMods/packager) after successful Tests; manual `v*` tags also work.

## More from MasterRed

- [Mat Tooltip](https://github.com/masterred92/MatTooltip)
- [Dwarf Explorer's Bible](https://github.com/masterred92/DwarfExplorersBible)
