-- Combat safety, public price API, stale/thin-sample guards, and SavedVariables compatibility.
package.path = "tests/?.lua;" .. package.path
local W = require("mock_wow"); W.install()
local check = W.check

-- Existing SavedVariables must load unchanged: schema, markets, watches, overrides, extra keys.
KennyPriceLogDB = {
  schema = 1,
  firstRunDone = "0.4.2",
  settings = { maxPoints = 150 },
  keepMe = "legacy-extra",
  marketOverrides = { ["Elwynn Forest/"] = "faction" },
  watches = { ["TestRealm-Alliance"] = { [2318] = 25 } },
  realms = {
    ["TestRealm-Alliance"] = {
      items = { [2318] = { name = "Light Leather", pts = {
        { t = W.now - 120, min = 20, median = 22, qty = 10, src = "scan", market = "faction" },
        { t = W.now - 60, min = 18, median = 19, qty = 12, src = "scan", market = "faction" },
        { t = W.now - 10, min = 21, median = 21, qty = 8, src = "browse", market = "faction" },
      } } },
      latest = { [2318] = { p = 21, t = W.now - 10, n = 8, market = "faction" } },
      lastScan = W.now - 60, scans = 2,
    },
    ["TestRealm-Alliance:neutral"] = {
      items = { [2318] = { name = "Light Leather", pts = {
        { t = W.now - 30, min = 40, median = 40, qty = 3, src = "browse", market = "neutral" },
      } } },
      latest = { [2318] = { p = 40, t = W.now - 30, n = 3, market = "neutral" } },
      lastScan = 0, scans = 0,
    },
  },
}

local ns = W.loadAddon(".", "PriceLog")
W.prints = {}
W.fire("PLAYER_LOGIN"); W.runTimers()
check(#W.prints == 0, "no login chat after first run")
local PL, db = KennyPriceLog, KennyPriceLogDB
check(PriceLog == PL, "PriceLog alias points at KennyPriceLog")
check(db.schema == 1 and db.keepMe == "legacy-extra" and db.settings.maxPoints == 150, "saved schema, extras and settings kept")
check(db.realms["TestRealm-Alliance"].items[2318].pts[1].min == 20, "saved faction history kept")
check(db.realms["TestRealm-Alliance:neutral"].latest[2318].p == 40, "saved neutral history kept")
check(db.watches["TestRealm-Alliance"][2318] == 25, "saved watch kept")
check(db.marketOverrides["Elwynn Forest/"] == "faction", "saved market override kept")
check(PL.GetLatest(2318).p == 21, "GetLatest still reads saved latest")

local summary = PL.GetPriceSummary(2318, "faction", W.now)
check(summary and summary.min == 18 and summary.median == 20 and summary.latest == 21, "summary min/median/latest")
check(summary.samples == 3 and summary.ageSeconds == 10 and summary.market == "faction", "summary samples, age, market")
check(summary.stale == false and summary.thin == false and summary.confident == true, "three recent samples are confident")
check(PL.GetMarketPrice(2318).median == summary.median, "GetMarketPrice matches GetPriceSummary")
summary.median = 0
check(PL.GetPriceSummary(2318).median == 20, "summary does not mutate saved data")
check(PL.GetPriceSummary(99999) == nil and PL.GetMarketPrice(99999) == nil, "missing item stays unknown")
check(KennyAddonsHub.Ask("price_summary", 2318).samples == 3, "hub exposes the read-only summary")

local thin = PL.GetPriceSummary(2318, "neutral", W.now)
check(thin and thin.samples == 1 and thin.thin == true and thin.confident == false, "single neutral scan is thin, not confident")
check(thin.min == 40 and thin.median == 40, "thin sample still reports the observed price")

PL.Record(555, "Old Herb", 90, 90, 4, "scan", W.now - 4 * 86400, db.realms["TestRealm-Alliance"], "faction")
PL.Record(555, nil, 95, 95, 4, "scan", W.now - 4 * 86400 + 60, db.realms["TestRealm-Alliance"], "faction")
PL.Record(555, nil, 92, 92, 4, "scan", W.now - 4 * 86400 + 120, db.realms["TestRealm-Alliance"], "faction")
local stale = PL.GetPriceSummary(555, "faction", W.now)
check(stale and stale.samples == 3 and stale.stale == true and stale.confident == false, "old sample is stale, not confident")
check(stale.ageSeconds > 3 * 86400, "stale age is reported")

local snap = PL.MarketSnapshot(2318, 7, W.now)
check(snap.confident == true and snap.stale == false and snap.thin == false, "MarketSnapshot carries confidence flags")
check(PL.MarketSnapshot(2318, 7, W.now, "neutral").thin == true, "MarketSnapshot flags a thin isolated market")

-- Combat: no recording, no scan request, no protected windows.
W.zone = "Elwynn Forest"; W.fire("AUCTION_HOUSE_SHOW")
W.combat = true
local before = #db.realms["TestRealm-Alliance"].items[2318].pts
W.browse = { { itemKey = { itemID = 2318 }, minPrice = 11, totalQuantity = 4 } }
W.fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
check(#db.realms["TestRealm-Alliance"].items[2318].pts == before, "browse ignored in combat")
W.commodity[2318] = { { unitPrice = 11, quantity = 4 } }
W.fire("COMMODITY_SEARCH_RESULTS_UPDATED", 2318)
check(#db.realms["TestRealm-Alliance"].items[2318].pts == before, "commodity search ignored in combat")
W.replicateRequested = 0
SlashCmdList.KENNYPRICELOG("scan")
check(W.replicateRequested == 0, "scan refused in combat")
SlashCmdList.KENNYPRICELOG("export")
check(not _G["KennyPriceLogExportWindow"] or not _G["KennyPriceLogExportWindow"].shown, "export window stays closed in combat")
SlashCmdList.KENNYPRICELOG("watch")
check(not _G["KennyPriceLogWatchlistWindow"] or not _G["KennyPriceLogWatchlistWindow"].shown, "watch window stays closed in combat")
SlashCmdList.KENNYPRICELOG("report")
check(not _G["KennyPriceLogReportWindow"] or not _G["KennyPriceLogReportWindow"].shown, "report window stays closed in combat")

local scans = db.realms["TestRealm-Alliance"].scans
W.replicate = { { 2318, 5, 50 } }
W.fire("REPLICATE_ITEM_LIST_UPDATE")
W.runTimers()
check(db.realms["TestRealm-Alliance"].scans == scans, "full scan waits while in combat")
W.combat = false
W.runTimers()
check(db.realms["TestRealm-Alliance"].scans == scans + 1, "full scan resumes after combat")
check(PL.GetLatest(2318).p == 10, "post-combat scan records the new buyout")

W.fire("AUCTION_HOUSE_CLOSED")
W.done("PriceLog API")
