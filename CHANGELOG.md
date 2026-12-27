# Changelog

## 0.4.4
- Supports WoW: Forever 1.60.1 and 1.60.2.

## 0.4.3
- Read-only `GetMarketPrice` / `GetPriceSummary` for companion addons: median, minimum buyout, sample count and age, with `stale`, `thin` and `confident` flags. `KennyPriceLog` remains the saved global; `PriceLog` is an alias when that name is free.
- Asking prices older than 3 days, or with fewer than 3 observations, are flagged instead of being treated as a confident market price. `MarketSnapshot` carries the same flags.
- CSV export, watchlist and bug-report windows stay closed in combat. Browse and commodity recording, and full-scan processing, already wait until combat ends.
- Existing SavedVariables, `GetLatest`, `GetTrustedPrice` and `MarketSnapshot` callers keep working.

## 0.4.2
- KennyShared 2.0.1: settings load safely after going back to an older version of the addon; saved data from a newer version no longer causes a Lua error on login.

## 0.4.1
- Export all three markets with `/pricelog export all`; combined CSV identifies market bucket and observation provenance, including legacy records.
- CSV exports are split into copyable pages with next, previous and direct page navigation, without the previous UI-wide 20,000-row cap. Individual-market CSV columns remain unchanged.
- Full-scan workers restart safely when new auction results arrive. Empty or unusable scans are not counted; requests without results produce a timeout message.
- Additional faction locations and an explicit warning for unknown markets. Stats and bug reports show per-market counts and last scan/export diagnostics.
- Existing SavedVariables, price-source APIs, retention settings and publishing workflow are preserved.

## 0.4.0
- New market observations carry provenance. Legacy observations are retained and explicitly counted as unclassified.
- `/pricelog here faction|neutral|unknown|auto` overrides the location guess for future observations only. `/pricelog market` shows the active classification; `/pricelog export [market] [days] [itemID]` exports the selected market.
- New auction observations are separated into faction, neutral and unidentified markets. Neutral and unidentified observations do not overwrite faction prices.
- Closing the auction house cancels queued scan results. Market detection uses location heuristics; older faction records can contain mixed observations and are retained.
- Adds a read-only MarketSnapshot API and shared-hub provider for companion addons, with observation count, minimum, maximum, median, age and listed quantity.
- Excludes future and out-of-window observations; these are asking prices, not completed sales.
- Legacy history may include neutral-AH observations under the faction key; those records cannot be retrospectively classified.

## 0.3.2
- Quieter: the first-login welcome is one line instead of three.

## 0.3.1
- A full scan that hits an error no longer blocks every later scan until /reload.
- An empty scan result (e.g. the AH closed) no longer counts as a full scan.
- Slash commands typed before the addon finished loading are ignored instead of erroring.

## 0.3.0
- Now the price source for NeutralFlip, MatTooltip and GoldPerSpot: one scan, one price store.
- Uses Auctionator's prices when it has none of its own.
- `/pricelog stats` shows how much the log uses, and the log keeps a fixed size.
- A short guide on first login; one shared display-bar entry.
- `/pricelog debug` checks your setup: client version, every game API the addon needs, and which of Kenny's other addons it is working with.
- A loud chat warning if this client is missing an API the addon needs, instead of failing silently.
- English text now lives in `Locales/enUS.lua`, ready for translations.
- Shared code (KennyShared) is identical in every addon of the family and checked in CI, along with every Blizzard API call (against the Forever UI source) and every DBM/BigWigs/Questie API call (against their source).

## 0.2.0
- LibDataBroker display (Titan Panel, ChocolateBar, Bazooka...): prices logged and time since the last full scan; left-click stats, right-click CSV export.
- Tests now fail CI on any luacheck warning, and the API check also covers LibDataBroker calls.

## 0.1.0 (first public release)
- Added the CurseForge project ID to the TOC for automatic packaging, and an icon for the AddOns list (`media/icon.tga`).
- Logs AH prices from your own full scans and searches, stored separately for each realm and faction.
- `/pricelog trend`, `/pricelog export` (CSV), a plugin API, and a bug-report window.
- Known limitation: a scan at a **neutral** AH is stored under your faction. Use NeutralFlip for neutral prices; a fix is planned.
- Game version: WoW: Forever 1.60.1 (Interface 16001).
