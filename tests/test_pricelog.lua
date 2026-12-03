package.path = "tests/?.lua;" .. package.path
local W = require("mock_wow"); W.install()
local check = W.check
local ns = W.loadAddon(".", "PriceLog")
W.fire("PLAYER_LOGIN"); W.runTimers()
local PL, db = KennyPriceLog, KennyPriceLogDB
check(db.schema == 1 and db.realms["TestRealm-Alliance"], "schema 1, realm-faction key")
local realm = db.realms["TestRealm-Alliance"]

SlashCmdList.KENNYPRICELOG("scan")
check(not W.replicateRequested, "refused with AH closed")
W.fire("AUCTION_HOUSE_SHOW")
SlashCmdList.KENNYPRICELOG("scan")
check(W.replicateRequested == 1, "scan requested")
W.replicate = { { 2318, 20, 400 }, { 2318, 5, 100 }, { 2318, 10, 300 }, { 2447, 10, 200 } }
W.fire("REPLICATE_ITEM_LIST_UPDATE"); W.runTimers()
local p = realm.items[2318].pts[1]
check(p.min == 20 and p.qty == 35 and p.median == 20 and p.src == "scan", "scan min/median/qty")
check(realm.latest[2318].p == 20, "latest updated")
check(realm.items[2318].name == "Light Leather", "name stored")
SlashCmdList.KENNYPRICELOG("scan")
check(W.replicateRequested == 1, "15-minute cooldown respected")

-- browse + commodity searches recorded passively, deduped within 60s
W.now = W.now + 3600
W.browse = { { itemKey = { itemID = 2447 }, minPrice = 25, totalQuantity = 40 } }
W.fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
W.commodity[2447] = { { unitPrice = 22, quantity = 5 }, { unitPrice = 30, quantity = 10 }, { unitPrice = 40, quantity = 1 } }
W.now = W.now + 10
W.fire("COMMODITY_SEARCH_RESULTS_UPDATED", 2447)
local pts = realm.items[2447].pts
check(#pts == 2 and pts[2].min == 22 and pts[2].src == "browse", "dedup merged search into browse point")
W.combat = true; W.now = W.now + 120
W.fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
check(#realm.items[2447].pts == 2, "nothing recorded in combat")
W.combat = false
W.secret[25] = true; W.fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED"); W.secret[25] = nil
check(#realm.items[2447].pts == 2, "secret price ignored")

-- trend vs 7-day median
for i, price in ipairs({ 100, 100, 100, 130 }) do PL.Record(249399, "Frilled Lichen", price, nil, 1, "scan", W.now + i * 3600) end
check(PL.Trend(249399, W.now + 5 * 3600) == "RISING", "rising")
PL.Record(249399, nil, 80, nil, 1, "scan", W.now + 6 * 3600)
check(PL.Trend(249399, W.now + 6 * 3600) == "FALLING", "falling")
PL.Record(249399, nil, 101, nil, 1, "scan", W.now + 7 * 3600)
check(PL.Trend(249399, W.now + 7 * 3600) == "STABLE", "stable")
check(PL.Trend(249427) == "NOT ENOUGH DATA", "no data")
check(PL.Median({ 3, 1, 2, 10 }) == 2.5, "median even")

-- CSV
PL.Record(1, 'Odd, "Name"', 5, nil, 1, "scan", W.now)
local csv, rows = PL.BuildCSV(nil, nil, W.now + 10 * 3600)
check(csv:match("^itemID,name,date,min_buyout_copper,median_copper,quantity,source\n"), "csv header")
check(csv:find('1,"Odd, ""Name""",', 1, true), "csv quoting")
check(csv:find("2318,Light Leather,%d%d%d%d%-%d%d%-%d%dT") ~= nil, "iso date")
check(rows == #csv:gsub("[^\n]", "") , "row count")
local only = select(2, PL.BuildCSV(nil, 2447, W.now + 10 * 3600))
check(only == 2, "item filter")
local d, it = PL.ParseExportArgs("7 |cff|Hitem:2447::|h[Peacebloom]|h|r")
check(d == 7 and it == 2447, "export args with link")
SlashCmdList.KENNYPRICELOG("export 0")
check(_G["KennyPriceLogExportWindow"] and _G["KennyPriceLogExportWindow"].shown, "export window")

-- price-source plugins
check(PL.GetLatest(249427) == nil, "no price without scan")
local scanned
check(PL.RegisterSource({ id = "src", format = 1, getPrice = function(id) return id == 249427 and 777 or nil end,
  onScan = function(sum) scanned = sum end }), "source registered")
PL.RegisterSource({ id = "broken", format = 1, priority = 1, getPrice = function() error("bad source") end })
check(PL.GetLatest(249427).p == 777, "source fallback, broken source contained")
check(PL.GetLatest(2318).p == 20, "own scan wins over sources")
W.now = W.now + 3600; SlashCmdList.KENNYPRICELOG("scan"); W.fire("REPLICATE_ITEM_LIST_UPDATE"); W.runTimers()
check(scanned and scanned[2318] == 20, "onScan notified")

-- report <= 2000 chars, with errors
for i = 1, 12 do ns.Core.RecordError("t" .. i, string.rep("x", 300)) end
check(#ns.Core.errors == 5, "ring buffer capped at 5")
local rep = ns.Core.BuildReport({ "state" })
check(#rep <= 2000 and rep:find("1.60.1 (70374)", 1, true), "report capped and has build")

-- settings proxy
local store = {}
local s = ns.Core.Settings(store, { a = 1 })
s.a = 2; check(store.a == 2, "non-default stored"); s.a = 1; check(store.a == nil and s.a == 1, "default stores nil")
-- schema newer than supported is left alone and reported
local _, ok = ns.Core.Migrate({ schema = 9 }, {}, 1)
check(ok == false, "future schema not migrated")
-- 0.3.0: Auctionator fallback, size readout, shared price service
Auctionator = { API = { v1 = { GetAuctionPriceByItemID = function(caller, id) if caller == "PriceLog" and id == 424242 then return 777 end end } } }
local rec = KennyPriceLog.GetLatest(424242)
check(rec and rec.p == 777 and rec.source == "Auctionator", "Auctionator used as a fallback")
Auctionator = nil
check(KennyPriceLog.GetLatest(424242) == nil, "no Auctionator: no price, no error")
local items, points, kb = KennyPriceLog.Size()
check(items > 0 and points >= items and kb >= 0, "size readout")
check(KennyAddonsHub.prices.PriceLog ~= nil, "registered as the shared price store")
-- Read-only observation summary; no inferred sales, no stale/future points.
local stamp = W.now + 20 * 86400
PL.Record(98765, "Test market", 999, nil, 1, "scan", stamp - 8 * 86400)
PL.Record(98765, nil, 100, nil, 5, "scan", stamp - 2 * 86400)
PL.Record(98765, nil, 120, nil, 8, "scan", stamp - 86400)
PL.Record(98765, nil, 80, nil, 12, "scan", stamp - 60)
PL.Record(98765, nil, 500, nil, 90, "scan", stamp + 60)
local market = PL.MarketSnapshot(98765, 7, stamp)
check(market.observations == 3 and market.min == 80 and market.max == 120 and market.median == 100, "market summary excludes old and future observations")
check(market.latest == 80 and market.ageSeconds == 60 and market.listedQuantity == 12 and market.realm == "TestRealm-Alliance", "latest observation and provenance")
check(market.spanSeconds == 2 * 86400 - 60 and market.rangeRatio == 0.4, "span and observed range")
market.latest = 0
check(PL.MarketSnapshot(98765, 7, stamp).latest == 80, "snapshot does not mutate saved data")
check(PL.MarketSnapshot(123456, 7, stamp) == nil, "missing data remains unknown")
check(PL.MarketSnapshot(98765, 7, stamp + 100 * 86400) == nil, "expired observations not used")
local shared = KennyAddonsHub.Ask("market_snapshot", 2318)
check(shared and shared.itemID == 2318, "market snapshot available to companion addons")
-- Market separation: shared faction prices stay unchanged while visiting neutral or unknown AHs.
W.fire("AUCTION_HOUSE_CLOSED")
W.zone = "Tanaris"; W.fire("AUCTION_HOUSE_SHOW")
W.now = W.now + 3600
W.browse = { { itemKey = { itemID = 2318 }, minPrice = 999, totalQuantity = 2 } }
W.fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
check(PL.GetLatest(2318).p == 20, "neutral price never replaces faction price")
local neutral = PL.MarketSnapshot(2318, 7, W.now, "neutral")
check(neutral and neutral.latest == 999 and neutral.market == "neutral", "neutral observations isolated")
W.fire("AUCTION_HOUSE_CLOSED")
W.fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
check(PL.MarketSnapshot(2318, 7, W.now, "neutral").observations == 1, "closed AH ignored")
W.zone = "Unclassified"; W.fire("AUCTION_HOUSE_SHOW")
W.fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
check(PL.MarketSnapshot(2318, 7, W.now, "unknown").latest == 999, "unknown market isolated")
check(PL.GetLatest(2318).p == 20, "unknown never contaminates faction price")
W.fire("AUCTION_HOUSE_CLOSED"); W.zone = "Elwynn Forest"; W.fire("AUCTION_HOUSE_SHOW")
W.fire("REPLICATE_ITEM_LIST_UPDATE"); W.fire("AUCTION_HOUSE_CLOSED"); W.runTimers()
check(PL.GetLatest(2318).p == 20, "delayed scan after close ignored")
-- Provenance is explicit, legacy records are retained, and exports are market-scoped.
check(PL.GetLatest(2318).market == "faction", "new faction record has provenance")
check(PL.MarketSnapshot(98765, 7, stamp).legacyObservations == 3, "unclassified old observations labelled")
local ncsv, nrows = PL.BuildCSV(nil, 2318, W.now, nil, "neutral")
check(nrows == 1 and ncsv:find(",999,", 1, true), "neutral export")
W.zone = "Custom market"; W.fire("AUCTION_HOUSE_SHOW")
check(PL.CurrentMarket() == "unknown", "unknown location is not guessed")
SlashCmdList.KENNYPRICELOG("here faction")
check(PL.CurrentMarket() == "faction", "manual override active")
W.fire("AUCTION_HOUSE_CLOSED"); W.fire("AUCTION_HOUSE_SHOW")
check(PL.CurrentMarket() == "faction", "manual override persists")
SlashCmdList.KENNYPRICELOG("here auto")
check(PL.CurrentMarket() == "unknown", "manual override removed without moving records")
W.fire("AUCTION_HOUSE_CLOSED")
check(PL.GetTrustedPrice(2318, "neutral", 86400, W.now).p == 999, "strict neutral read")
check(PL.GetTrustedPrice(98765, "faction", 86400, stamp) == nil, "legacy or future observation not trusted")
check(PL.GetTrustedPrice(249427) == nil, "strict API never falls back to undated source")
check(PL.SetWatch(2318, 25), "save watch target")
check(PL.WatchRows(W.now)[1].reached == true, "recent classified price reaches target")
check(not PL.WatchRows(W.now + 10 * 86400)[1].reached, "expired price never reaches watch target")
check(not PL.SetWatch(1, math.huge), "infinite target refused")
PL.Record(11111, "Invalid", math.huge, nil, 1, "scan", W.now)
check(PL.GetLatest(11111) == nil, "infinite price refused")

-- 0.4.1: Combined exports retain legacy provenance, all markets, and every row.
local all, allRows = PL.BuildCSV(nil, 2318, W.now, nil, "all")
local _, factionRows = PL.BuildCSV(nil, 2318, W.now)
check(allRows == factionRows + 2 and all:find("market_bucket,observation_market", 1, true), "combined export includes all market buckets")
check(all:find(",neutral,neutral", 1, true) and all:find(",unknown,unknown", 1, true), "combined export identifies isolated markets")
local legacyCSV = PL.BuildCSV(nil, 98765, stamp, nil, "all")
check(legacyCSV:find(",faction,legacy", 1, true), "legacy provenance not relabelled")
local _, limited, truncated = PL.BuildCSV(nil, nil, W.now, 1, "all")
check(limited == 1 and truncated, "public CSV cap retained")
for id = 100000, 107999 do
  PL.Record(id, "Large export row " .. id, 12345, nil, 2, "scan", W.now)
end
local pages, total = PL.BuildExportPages(nil, nil, W.now, "all")
local counted = 0
for _, page in ipairs(pages) do
  counted = counted + page.count
  check(#page.text <= 24000 and page.count <= 500, "bounded page")
  check(page.text:match("^itemID,name,date"), "header repeated")
end
local _, expected = PL.BuildCSV(nil, nil, W.now, 20000, "all")
check(counted == total and total == expected and total > 7225, "all rows beyond reported 7225 preserved")
SlashCmdList.KENNYPRICELOG("export all"); W.runTimers()
local window = _G["KennyPriceLogExportWindow"]
check(window.title.text_:find("page 1/", 1, true), "first page displayed")
local firstPage = window.edit.text_
SlashCmdList.KENNYPRICELOG("export next")
check(window.title.text_:find("page 2/", 1, true) and window.edit.text_ ~= firstPage, "next page")
SlashCmdList.KENNYPRICELOG("export prev")
check(window.edit.text_ == firstPage, "previous page unchanged")
SlashCmdList.KENNYPRICELOG("export page " .. #pages)
check(window.title.text_:find("page " .. #pages .. "/", 1, true), "last page accessible")
-- Empty and unusable scans do not increment counts.
W.zone = "Elwynn Forest"; W.fire("AUCTION_HOUSE_SHOW")
local previousScans = realm.scans
W.replicate = {}; W.fire("REPLICATE_ITEM_LIST_UPDATE"); W.runTimers()
check(realm.scans == previousScans, "empty scan not counted")
W.replicate = { {2318, 1, 0} }; W.fire("REPLICATE_ITEM_LIST_UPDATE"); W.runTimers()
check(realm.scans == previousScans, "unusable scan not counted")
-- A late event supersedes a chunked worker; even if the new debounce runs first,
-- the stale callback cannot cancel the replacement or double-store observations.
W.replicate = {}
for i = 1, 1001 do W.replicate[i] = {2318, 1, 20} end
W.fire("REPLICATE_ITEM_LIST_UPDATE")
table.remove(W.timers, 1)()
local stale = table.remove(W.timers, 1)
W.fire("REPLICATE_ITEM_LIST_UPDATE")
table.remove(W.timers, 1)()
stale()
W.runTimers()
check(realm.scans == previousScans + 1 and realm.items[2318].pts[#realm.items[2318].pts].qty == 1001, "replacement scan succeeds once")
-- Closing the AH invalidates an active worker without storing partial data.
W.fire("REPLICATE_ITEM_LIST_UPDATE")
table.remove(W.timers, 1)()
W.fire("AUCTION_HOUSE_CLOSED"); W.runTimers()
check(realm.scans == previousScans + 1, "active scan cancelled on close")
W.zone = "Dun Morogh"; W.fire("AUCTION_HOUSE_SHOW")
check(PL.CurrentMarket() == "faction", "additional faction zone recognized")
W.fire("AUCTION_HOUSE_CLOSED")
SlashCmdList.KENNYPRICELOG("report")
local report = _G["KennyPriceLogReportWindow"].edit.text_
check(report:find("last scan attempt:", 1, true) and report:find("last export:", 1, true), "report includes scan and export diagnostics")

W.done("PriceLog")
