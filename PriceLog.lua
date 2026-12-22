-- Price Log: records prices from YOUR OWN auction house scans and searches into SavedVariables.
-- No automation: a full scan starts only from /pricelog scan; browse and commodity results are
-- recorded passively when you search the AH yourself. No network access, no file writing.
local ADDON, ns = ...
local C, Core = ns.Compat, ns.Core
local L = Core.L

local SCHEMA = 1
local SOURCE_FORMAT = 1
local SCAN_COOLDOWN = 15 * 60 -- ReplicateItems is limited to about once per 15 minutes
local DEFAULTS = { maxPoints = 200, keepDays = 90, dedupSeconds = 60, trendBand = 0.10 }
local STALE_SECONDS = 3 * 86400 -- asking prices older than this are flagged, not treated as current
local MIN_SAMPLES = 3 -- fewer observations than this is a thin sample, not a confident market price

local db, settings, realm
local ahOpen, scanToken, market = false, 0, nil
local neutralZones = { ["Booty Bay"] = true, Gadgetzan = true, Everlook = true,
  Tanaris = true, Winterspring = true, ["Stranglethorn Vale"] = true, ["The Cape of Stranglethorn"] = true }
local factionZones = { Stormwind = true, ["Stormwind City"] = true, Ironforge = true, Darnassus = true,
  Orgrimmar = true, ThunderBluff = true, ["Thunder Bluff"] = true, Undercity = true, ["Elwynn Forest"] = true,
  ["Silvermoon City"] = true, Exodar = true, ["The Exodar"] = true, ["Dun Morogh"] = true,
  Durotar = true, Mulgore = true, ["Tirisfal Glades"] = true, Teldrassil = true }
local function locationKey()
  local zone = C.GetZone()
  local subzone = GetSubZoneText and C.Safe(GetSubZoneText())
  if type(zone) ~= "string" then zone = "" end
  if type(subzone) ~= "string" then subzone = "" end
  return zone .. "/" .. subzone, zone, subzone
end
local function detectMarket()
  local key, zone, subzone = locationKey()
  local override = db and db.marketOverrides and db.marketOverrides[key]
  if override == "faction" or override == "neutral" or override == "unknown" then return override end
  if neutralZones[zone] or neutralZones[subzone] then return "neutral" end
  if factionZones[zone] or factionZones[subzone] then return "faction" end
  return "unknown"
end
local PL = {}
KennyPriceLog = PL
-- Public alias for companion addons. Existing KennyPriceLog callers keep working.
if PriceLog == nil then PriceLog = PL end
function PL.CurrentMarket() return ahOpen and market or nil end

local migrations = {} -- schema 1 is the first release; future changes add [2] = function(db) ... end

local function marketKey(kind)
  local key = C.RealmFaction()
  if kind == "neutral" then key = key .. ":neutral" end
  if kind == "unknown" then key = key .. ":unknown" end
  return key
end

local function realmData(kind)
  local key = marketKey(kind)
  local r = db.realms[key]
  if not r then r = { items = {}, latest = {}, lastScan = 0, scans = 0 }; db.realms[key] = r end
  return r
end

function PL.Median(list)
  local n = #list
  if n == 0 then return nil end
  local s = {}
  for i = 1, n do s[i] = list[i] end
  table.sort(s)
  if n % 2 == 1 then return s[(n + 1) / 2] end
  return (s[n / 2] + s[n / 2 + 1]) / 2
end

local function positive(v)
  v = C.SafeNumber(v)
  if v and v > 0 and v < math.huge then return v end
end

-- point = { t, min (lowest unit buyout, copper), median (unit), qty, src }
function PL.Record(itemID, name, minP, medianP, qty, src, now, target, kind)
  target = target or realm
  if not target then return end
  itemID, minP = positive(itemID), positive(minP)
  if not itemID or itemID ~= math.floor(itemID) or not minP then return end
  now = positive(now or C.Now())
  if not now then return end
  medianP = positive(medianP) or minP
  qty = positive(qty) or 0
  local it = target.items[itemID]
  if not it then it = { pts = {} }; target.items[itemID] = it end
  if name and name ~= "" then it.name = name end
  local last = it.pts[#it.pts]
  if src ~= "scan" and last and last.market == kind and now >= last.t and now - last.t < settings.dedupSeconds then
    if minP < last.min then last.min = minP end
    if (qty or 0) > (last.qty or 0) then last.qty = qty end
  else
    it.pts[#it.pts + 1] = { t = now, min = minP, median = medianP or minP, qty = qty or 0, src = src, market = kind }
  end
  local cutoff = now - settings.keepDays * 86400
  while #it.pts > settings.maxPoints or (#it.pts > 1 and it.pts[1].t < cutoff) do table.remove(it.pts, 1) end
  local l = it.pts[#it.pts]
  local previous = target.latest[itemID]
  if not previous or l.t >= previous.t then
    target.latest[itemID] = { p = l.min, t = l.t, n = l.qty, market = l.market }
  end
end

-- Price-source plugins: getPrice(itemID) -> copper|nil, optional onScan(summary).
local sources = Core.NewRegistry("source", SOURCE_FORMAT, { "getPrice" })
function PL.RegisterSource(spec) return sources.Register(spec) end

-- Summary for the LDB display: items logged, full scans, time of the last full scan (0 = never).
function PL.Stats()
  if not realm then return 0, 0, 0 end
  local n = 0
  for _ in pairs(realm.items) do n = n + 1 end
  return n, realm.scans or 0, realm.lastScan or 0
end

-- Latest own-scan price, falling back to registered sources. Used by MatTooltip and GoldPerSpot.
function PL.GetLatest(itemID)
  if not realm then return nil end
  local l = realm.latest[itemID]
  if l then return { p = l.p, t = l.t, n = l.n, market = l.market or "legacy" } end
  for _, p in ipairs(sources.list) do
    local price = C.SafeNumber(sources.Call(p, "getPrice", itemID))
    if price and price > 0 then return { p = price, t = 0, n = 0, source = p.spec.id } end
  end
  -- Auctionator's own scan data, if installed (read-only public API): one more fallback, never a second scan.
  local api = type(Auctionator) == "table" and Auctionator.API and Auctionator.API.v1
  if api and api.GetAuctionPriceByItemID then
    local ok, price = pcall(api.GetAuctionPriceByItemID, "PriceLog", itemID)
    price = ok and C.SafeNumber(price)
    if price and price > 0 then return { p = price, t = 0, n = 0, source = "Auctionator" } end
  end
  return nil
end

-- Strict consumers can request a classified, recent observation without any fallback.
-- The compatibility API above remains available to older addons.
function PL.GetTrustedPrice(itemID, kind, maxAge, now)
  kind = kind or "faction"
  if kind ~= "faction" and kind ~= "neutral" then return nil end
  itemID, now = positive(itemID), positive(now or C.Now())
  maxAge = positive(maxAge or 3 * 86400)
  if not (db and itemID and now and maxAge) then return nil end
  local target = db.realms[marketKey(kind)]
  local r = target and target.latest[itemID]
  if not r or r.market ~= kind then return nil end
  local p, t = positive(r.p), positive(r.t)
  if not (p and t and t <= now and now - t <= maxAge) then return nil end
  return { p = p, t = t, market = kind, n = r.n, source = "PriceLog", ageSeconds = now - t }
end

-- Watch targets are read-only assessments of asking prices, not automatic purchase or scan requests.
function PL.SetWatch(itemID, target)
  itemID, target = positive(itemID), positive(target)
  if not db or not itemID or itemID ~= math.floor(itemID) or not target or target ~= math.floor(target) then return false end
  db.watches = db.watches or {}
  local key = C.RealmFaction()
  db.watches[key] = db.watches[key] or {}
  local watches = db.watches[key]
  local count = 0
  for _ in pairs(watches) do count = count + 1 end
  if not watches[itemID] and count >= 100 then return false end
  watches[itemID] = target
  return true
end

function PL.WatchRows(now)
  local rows = {}
  local watches = db and db.watches and db.watches[C.RealmFaction()] or {}
  for id, target in pairs(watches) do
    local r = PL.GetTrustedPrice(id, "faction", 3 * 86400, now)
    rows[#rows + 1] = { id = id, target = target, price = r and r.p, reached = r and r.p <= target or false }
  end
  table.sort(rows, function(a, b) if a.reached ~= b.reached then return a.reached end return a.id < b.id end)
  return rows
end

-- How big the log is: items, points and a rough SavedVariables size (about 40 bytes per point).
function PL.Size()
  local items, points = 0, 0
  for _, r in pairs(db and db.realms or {}) do
    for _, it in pairs(r.items) do items = items + 1; points = points + #it.pts end
  end
  return items, points, math.floor(points * 40 / 1024)
end

-- Latest price vs the median of the previous 7 days of points.
function PL.Trend(itemID, now)
  local it = realm and realm.items[itemID]
  if not it or #it.pts < 3 then return "NOT ENOUGH DATA" end
  now = now or C.Now()
  local points, prev = {}, {}
  for _, p in ipairs(it.pts) do
    local t, price = positive(p.t), positive(p.min)
    if t and price and t <= now and now - t <= 7 * 86400 then points[#points + 1] = p end
  end
  table.sort(points, function(a, b) return a.t < b.t end)
  local latest = points[#points]
  if not latest then return "NOT ENOUGH DATA" end
  for i = 1, #points - 1 do prev[#prev + 1] = points[i].min end
  if #prev < 2 then return "NOT ENOUGH DATA" end
  local med = PL.Median(prev)
  local change = (latest.min - med) / med
  local band = settings.trendBand
  return (change > band and "RISING") or (change < -band and "FALLING") or "STABLE", med, change
end

-- Read-only market observations for companion addons. These are asking prices and
-- listed quantities, not completed sales, demand or sell-through probabilities.
-- All observations belong to the active realm/faction. Returned tables are new.
function PL.MarketSnapshot(itemID, days, now, kind)
  if kind ~= nil and kind ~= "faction" and kind ~= "neutral" and kind ~= "unknown" then return nil end
  local target = db and db.realms[marketKey(kind)]
  itemID = C.SafeNumber(itemID)
  if not itemID then return nil end
  local it = target and target.items[itemID]
  if not it then return nil end
  days = math.max(1, math.min(90, C.SafeNumber(days) or 7))
  now = C.SafeNumber(now) or C.Now()
  local cutoff = now - days * 86400
  local prices, first, last, latest, lo, hi = {}, nil, nil, nil, nil, nil
  local legacy = 0
  for _, p in ipairs(it.pts) do
    local t, price = C.SafeNumber(p.t), C.SafeNumber(p.min)
    if t and price and price > 0 and price < math.huge and t >= cutoff and t <= now then
      prices[#prices + 1] = price
      if not p.market then legacy = legacy + 1 end
      first = first and math.min(first, t) or t
      lo = lo and math.min(lo, price) or price
      hi = hi and math.max(hi, price) or price
      if not last or t >= last then last, latest = t, p end
    end
  end
  if #prices == 0 then return nil end
  local med = PL.Median(prices)
  local qty = C.SafeNumber(latest.qty)
  if qty and qty < 0 then qty = nil end
  local age = now - last
  local thin, stale = #prices < MIN_SAMPLES, age > STALE_SECONDS
  return { itemID = itemID, realm = C.RealmFaction(), market = kind or "faction", days = days, observations = #prices, legacyObservations = legacy,
    firstAt = first, latestAt = last, ageSeconds = age, spanSeconds = last - first,
    min = lo, max = hi, median = med, latest = C.SafeNumber(latest.min),
    listedQuantity = qty, source = latest.src, rangeRatio = (hi - lo) / med,
    stale = stale, thin = thin, confident = not stale and not thin }
end

-- Tiny read-only market summary for companion addons. Asking prices only; never a scan request.
-- Returns a new table, or nil when this realm/faction has no observation in the last 7 days.
-- stale/thin/confident tell callers when a single old or isolated scan is not a market price.
function PL.GetPriceSummary(itemID, kind, now)
  if kind ~= nil and kind ~= "faction" and kind ~= "neutral" and kind ~= "unknown" then return nil end
  local snap = PL.MarketSnapshot(itemID, 7, now, kind)
  if not snap then return nil end
  return { itemID = snap.itemID, min = snap.min, median = snap.median, latest = snap.latest,
    samples = snap.observations, ageSeconds = snap.ageSeconds, market = snap.market,
    listedQuantity = snap.listedQuantity, stale = snap.stale, thin = snap.thin,
    confident = snap.confident, source = "PriceLog" }
end

function PL.GetMarketPrice(itemID, kind, now)
  return PL.GetPriceSummary(itemID, kind, now)
end

local function csvField(s)
  s = tostring(s or "")
  if s:find('[,"\n]') then s = '"' .. s:gsub('"', '""') .. '"' end
  return s
end

local CSV_HEADER = "itemID,name,date,min_buyout_copper,median_copper,quantity,source"
local MARKETS = { "faction", "neutral", "unknown" }
local function exportHeader(kind)
  return CSV_HEADER .. (kind == "all" and ",market_bucket,observation_market" or "")
end

-- Deterministic market/item ordering. Never relabel legacy records as verified faction prices.
local function visitCSV(days, onlyItem, now, kind, visit, tick)
  local cutoff = days and (now - days * 86400) or 0
  for _, bucket in ipairs(kind == "all" and MARKETS or { kind or "faction" }) do
    local target = db and db.realms[marketKey(bucket)]
    local ids = {}
    for id in pairs(target and target.items or {}) do
      if not onlyItem or id == onlyItem then ids[#ids + 1] = id end
    end
    table.sort(ids)
    for _, id in ipairs(ids) do
      local it = target.items[id]
      for _, o in ipairs(it.pts) do
        if o.t >= cutoff then
          local line = table.concat({ id, csvField(it.name), date("!%Y-%m-%dT%H:%M:%SZ", o.t),
            o.min, math.floor(o.median or o.min), o.qty or 0, o.src or "" }, ",")
          if kind == "all" then line = line .. "," .. bucket .. "," .. csvField(o.market or "legacy") end
          if visit(line) == false then return false end
        end
        if tick then tick() end
      end
    end
  end
  return true
end

-- Retain the public API and its historical 20,000-row default. UI exports use bounded pages instead.
function PL.BuildCSV(days, onlyItem, now, maxRows, kind)
  local rows = { exportHeader(kind) }
  local complete = visitCSV(days, onlyItem, now or C.Now(), kind, function(line)
    if #rows > (maxRows or 20000) then return false end
    rows[#rows + 1] = line
  end)
  return table.concat(rows, "\n"), #rows - 1, not complete
end

local PAGE_ROWS, PAGE_BYTES = 500, 24000
function PL.BuildExportPages(days, onlyItem, now, kind, tick)
  local header = exportHeader(kind)
  local pages, rows, bytes, total = {}, { header }, #header, 0
  local function flush()
    pages[#pages + 1] = { text = table.concat(rows, "\n"), count = #rows - 1 }
    rows, bytes = { header }, #header
  end
  visitCSV(days, onlyItem, now or C.Now(), kind, function(line)
    if #rows > 1 and (#rows > PAGE_ROWS or bytes + #line + 1 > PAGE_BYTES) then flush() end
    rows[#rows + 1] = line
    bytes, total = bytes + #line + 1, total + 1
  end, tick)
  if #rows > 1 or #pages == 0 then flush() end
  return pages, total
end

local exportState, exportGeneration = nil, 0
local lastExport = "none"
local function refuseCombat()
  if C.InCombat() then Core.Print("not in combat.") return true end
end

local function showExportPage(page)
  if refuseCombat() then return end
  if not exportState then Core.Print("start an export first: /pricelog export all") return end
  local state = exportState
  if page < 1 or page > #state.pages then
    Core.Print(("page must be between 1 and %d."):format(#state.pages)) return
  end
  state.page = page
  local p = state.pages[page]
  Core.ShowText("Export", ("CSV %s: page %d/%d (%d rows). Ctrl+C"):format(state.kind, page, #state.pages, p.count), p.text)
  lastExport = ("%s: %d total; page %d/%d: %d rows"):format(state.kind, state.total, page, #state.pages, p.count)
  Core.Print(("export %s: %d total rows; page %d/%d. Copy each page; /pricelog export next, prev or page N. Keep only the first CSV header."):format(
    state.kind, state.total, page, #state.pages))
  if state.total == 0 then Core.Print("no matching records. Try /pricelog export all and /pricelog stats.") end
end

local function startExport(days, item, kind)
  if refuseCombat() then return end
  exportGeneration = exportGeneration + 1
  local generation = exportGeneration
  exportState = nil
  lastExport = "building " .. (kind or "faction")
  local now, visited = C.Now(), 0
  local worker = coroutine.create(function()
    return PL.BuildExportPages(days, item, now, kind, function()
      visited = visited + 1
      if visited % 500 == 0 then coroutine.yield() end
    end)
  end)
  local function step()
    if generation ~= exportGeneration then return end
    local ok, pages, total = coroutine.resume(worker)
    if not ok then
      lastExport = "failed"
      Core.RecordError("export", pages)
      Core.Print("export failed; /pricelog report for details. Saved data is unchanged.")
    elseif coroutine.status(worker) == "dead" then
      exportState = { pages = pages, total = total, kind = kind or "faction", page = 1 }
      showExportPage(1)
    else
      C_Timer.After(0, step)
    end
  end
  step()
  if not exportState and lastExport ~= "failed" then Core.Print("building CSV pages; keep the game open until the export window appears.") end
end

-- Full scan: each generation owns its callbacks. A newer update cancels the old worker
-- immediately, so a stale callback cannot clear the new worker or block the final update.
local processing, pendingScan
local lastScanStatus = "none"
local function cancelScan()
  scanToken = scanToken + 1
  processing, pendingScan = nil, nil
end
function PL.ProcessReplicate()
  if processing or not ahOpen then return end
  local kind, token = market, scanToken
  local target = realmData(kind)
  local function valid() return ahOpen and token == scanToken and processing == token end
  local n = C.AHNumReplicate()
  if n == 0 then
    lastScanStatus = "empty: received 0"
    Core.Print("full scan returned no auction rows; no scan was recorded. Try again after the AH cooldown.")
    return
  end
  processing = token
  local acc, i, accepted, now = {}, 0, 0, C.Now()
  local function finish()
    local k, summary = 0, {}
    for id, a in pairs(acc) do
      PL.Record(id, a.name, a.min, PL.Median(a.units), a.qty, "scan", now, target, kind)
      summary[id] = a.min
      k = k + 1
    end
    processing = nil
    lastScanStatus = ("received %d; processed %d; skipped %d; stored %d items (%s)"):format(n, accepted, n - accepted, k, kind or "unknown")
    if k == 0 then
      Core.Print("full scan contained no usable buyouts; no scan was recorded. " .. lastScanStatus .. ".")
      return
    end
    target.lastScan, target.scans = now, (target.scans or 0) + 1
    for _, p in ipairs(sources.list) do
      if kind == "faction" and type(p.spec.onScan) == "function" then sources.Call(p, "onScan", summary) end
    end
    Core.Print("logged " .. k .. " items from the full scan. " .. lastScanStatus .. ".")
  end
  local step, run
  step = function()
    if not valid() then return end
    if C.InCombat() then C_Timer.After(1, run) return end
    local stop = math.min(i + 500, n)
    while i < stop do
      local itemID, name, count, buyout = C.AHReplicateRow(i)
      if itemID and positive(itemID) and itemID == math.floor(itemID) and positive(count) and positive(buyout) then
        local unit = math.floor(buyout / count)
        if positive(unit) then
          local a = acc[itemID]
          if not a then a = { min = unit, qty = 0, units = {}, name = name }; acc[itemID] = a end
          if unit < a.min then a.min = unit end
          a.qty = a.qty + count
          a.units[#a.units + 1] = unit
          accepted = accepted + 1
        end
      end
      i = i + 1
    end
    if i < n then C_Timer.After(0, run) else finish() end
  end
  run = function()
    if not valid() then return end
    if not Core.SafeCall("scan", step) and processing == token then
      processing = nil
      lastScanStatus = ("failed: received %d; processed %d; inspected %d"):format(n, accepted, i)
      Core.Print("full scan failed; /pricelog report for details.")
    end
  end
  run()
end

local function marketStats()
  local lines = {}
  for _, kind in ipairs(MARKETS) do
    local r = db.realms[marketKey(kind)]
    local items, points = 0, 0
    for _, it in pairs(r and r.items or {}) do items = items + 1; points = points + #it.pts end
    lines[#lines + 1] = ("%s: %d items, %d points, %d full scans"):format(kind, items, points, r and r.scans or 0)
  end
  return lines
end

local function OnBrowse()
  local target = realmData(market)
  for _, r in ipairs(C.AHBrowse()) do
    PL.Record(r.itemID, C.GetItemName(r.itemID), r.price, nil, r.quantity, "browse", nil, target, market)
  end
end

local function OnCommodity(itemID)
  itemID = C.SafeNumber(itemID)
  if not itemID then return end
  local rows = C.AHCommodity(itemID)
  if #rows == 0 then return end
  local minP, qty, prices = nil, 0, {}
  for _, r in ipairs(rows) do
    if not minP or r.price < minP then minP = r.price end
    qty = qty + r.quantity
    prices[#prices + 1] = r.price
  end
  PL.Record(itemID, C.GetItemName(itemID), minP, PL.Median(prices), qty, "search", nil, realmData(market), market)
end

local f = CreateFrame("Frame")
f:RegisterEvent("ADDON_LOADED")
f:RegisterEvent("PLAYER_LOGIN")
f:RegisterEvent("AUCTION_HOUSE_SHOW")
f:RegisterEvent("AUCTION_HOUSE_CLOSED")
f:RegisterEvent("REPLICATE_ITEM_LIST_UPDATE")
f:RegisterEvent("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
f:RegisterEvent("COMMODITY_SEARCH_RESULTS_UPDATED")
f:SetScript("OnEvent", function(_, event, arg1)
  if event == "ADDON_LOADED" then
    if arg1 ~= ADDON then return end
    db = Core.Migrate(KennyPriceLogDB, migrations, SCHEMA)
    db.realms = db.realms or {}
    KennyPriceLogDB = db
    settings = Core.Settings(db.settings, DEFAULTS)
    realm = realmData()
    return
  end
  if not db then return end
  if event == "PLAYER_LOGIN" then
    realm = realmData() -- realm/faction are reliable from here on
    for key, r in pairs(db.realms) do
      if r ~= realm and next(r.items) == nil then db.realms[key] = nil end
    end
  elseif event == "AUCTION_HOUSE_SHOW" then
    cancelScan(); ahOpen = true; market = detectMarket(); realm = realmData()
    if market == "unknown" then Core.Print("AH market unclassified. Use /pricelog market or /pricelog here faction|neutral; old records stay separate.") end
  elseif event == "AUCTION_HOUSE_CLOSED" then
    if processing or pendingScan then lastScanStatus = "cancelled: AH closed" end
    cancelScan(); ahOpen = false; market = nil
  elseif event == "REPLICATE_ITEM_LIST_UPDATE" then
    -- Fires repeatedly while item info streams in: process once, 2s after the last update.
    -- Also captures a full scan started from MatTooltip, so one scan feeds every addon.
    if not ahOpen then return end
    cancelScan()
    lastScanStatus = "receiving auction results"
    local token = scanToken
    C_Timer.After(2, function() if ahOpen and token == scanToken then PL.ProcessReplicate() end end)
  elseif not ahOpen or C.InCombat() then return
  elseif event == "AUCTION_HOUSE_BROWSE_RESULTS_UPDATED" then Core.SafeCall("browse", OnBrowse)
  elseif event == "COMMODITY_SEARCH_RESULTS_UPDATED" then Core.SafeCall("commodity", OnCommodity, arg1)
  end
end)

-- PriceLog is the shared price store for our other addons (NeutralFlip, MatTooltip, GoldPerSpot, DEB later).
ns.Hub.RegisterPrices(ADDON, function(itemID) return PL.GetLatest(itemID) end)
ns.Hub.Provide("trend", ADDON, function(itemID)
  local label, med, change = PL.Trend(itemID)
  if med then return { label = label, median = med, change = change } end
end)
ns.Hub.Provide("market_snapshot", ADDON, function(itemID) return PL.MarketSnapshot(itemID) end)
ns.Hub.Provide("price_summary", ADDON, function(itemID) return PL.GetPriceSummary(itemID) end)
Core.RegisterTextPanel("Prices", function()
  local n, scans, last = PL.Stats()
  local items, points, kb = PL.Size()
  return ("%s\n%d %s, %d %s, %s %s\n%s: %d %s, %d %s, ~%d KB"):format(C.RealmFaction(), n, L["items"], scans, L["full scans"],
    L["last"], last > 0 and date("%Y-%m-%d %H:%M", last) or L["never"], L["All realms"], items, L["items"], points, L["points"], kb)
end)
Core.Setup({ cmd = "/pricelog",
  required = { "C_AuctionHouse.ReplicateItems", "C_AuctionHouse.GetNumReplicateItems", "C_AuctionHouse.GetReplicateItemInfo",
    "C_AuctionHouse.GetBrowseResults", "C_AuctionHouse.GetNumCommoditySearchResults", "C_AuctionHouse.GetCommoditySearchResultInfo",
    "C_AuctionHouse.IsThrottledMessageSystemReady" },
  optional = { "LibStub", "Auctionator.API.v1.GetAuctionPriceByItemID" },
  db = function() return db end,
  firstRun = { L["Welcome! Prices you see at the AH are logged automatically. /pricelog for commands."] }, -- one line on first install only
  debugLines = function()
    local items, points, kb = PL.Size()
    return { ("%s: %d %s, %d %s, ~%d KB (%s %d, %s %d %s)"):format(L["log size"], items, L["items"], points, L["points"], kb,
      L["cap per item"], settings and settings.maxPoints or 0, L["kept"], settings and settings.keepDays or 0, L["days"]) }
  end })

local function parseArgs(rest)
  local days, item
  for tok in (rest or ""):gmatch("%S+") do
    local lid = tok:match("item:(%d+)")
    if lid then item = tonumber(lid)
    elseif tonumber(tok) then if days == nil then days = tonumber(tok) else item = tonumber(tok) end end
  end
  if days == 0 then days = nil end
  return days, item
end
PL.ParseExportArgs = parseArgs

SLASH_KENNYPRICELOG1 = "/pricelog"
SLASH_KENNYPRICELOG2 = "/kpl"
SlashCmdList.KENNYPRICELOG = function(msg)
  if not (db and realm) then return end
  local cmd, rest = (msg or ""):match("^(%S*)%s*(.-)$")
  cmd = cmd:lower()
  if cmd == "scan" then
    if not ahOpen then Core.Print("open the auction house first.") return end
    if C.InCombat() then Core.Print("not in combat.") return end
    local wait = SCAN_COOLDOWN - (C.Now() - realmData(market).lastScan)
    if wait > 0 then Core.Print(("full scan available in %d min. Your item searches are still logged."):format(math.ceil(wait / 60))) return end
    if not C.AHReady() then Core.Print("AH busy, try again shortly.") return end
    local mine, by, left = ns.Hub.ClaimScan(ADDON)
    if not mine then Core.Print(("%s %s; %s %d min. %s"):format(L["a full scan was already started by"], by or "?", L["next one in"], math.ceil(left / 60), L["Its results are recorded here too."])) return end
    local request = {}
    pendingScan = request
    lastScanStatus = "requested; waiting for auction results"
    if not C.AHReplicate() then
      pendingScan = nil
      lastScanStatus = "replicate API unavailable"
      Core.Print("full scan could not be requested; /pricelog report for details.")
      return
    end
    C_Timer.After(120, function()
      if pendingScan == request then
        pendingScan = nil
        lastScanStatus = "timed out waiting for auction results"
        Core.Print("no full-scan results received after 2 minutes; your saved prices are intact. /pricelog report for details.")
      end
    end)
    Core.Print("full scan requested. Stay at the AH until it reports.")
  elseif cmd == "here" then
    if not ahOpen or C.InCombat() then Core.Print("open the AH out of combat first.") return end
    if rest ~= "faction" and rest ~= "neutral" and rest ~= "unknown" and rest ~= "auto" then Core.Print("usage: /pricelog here faction|neutral|unknown|auto") return end
    db.marketOverrides = db.marketOverrides or {}
    db.marketOverrides[locationKey()] = rest ~= "auto" and rest or nil
    cancelScan(); market = detectMarket()
    Core.Print("future observations here: " .. market .. "; old observations unchanged.")
  elseif cmd == "market" then
    Core.Print("current AH: " .. (PL.CurrentMarket() or "closed") .. "; classification uses location and your overrides.")
  elseif cmd == "export" then
    if refuseCombat() then return end
    local first, remainder = rest:match("^(%S+)%s*(.*)$")
    if first == "next" or first == "prev" then
      showExportPage((exportState and exportState.page or 1) + (first == "next" and 1 or -1))
    elseif first == "page" then
      local page = tonumber(remainder)
      if page and page == math.floor(page) then showExportPage(page)
      else Core.Print("usage: /pricelog export page N") end
    else
      local kind = (first == "all" or first == "faction" or first == "neutral" or first == "unknown") and first or nil
      local days, item = parseArgs(kind and remainder or rest)
      startExport(days, item, kind)
    end
  elseif cmd == "trend" then
    local _, id = parseArgs("0 " .. rest)
    if not id then Core.Print("usage: /pricelog trend <itemID or link>") return end
    local label, med, change = PL.Trend(id)
    local l = realm.latest[id]
    Core.Print(("%d: %s%s"):format(id, label, med and (" (latest %s vs 7-day median %s, %+.0f%%)"):format(
      C.Money(l.p), C.Money(med), change * 100) or ""))
  elseif cmd == "watch" then
    local action, rest2 = rest:match("^(%S*)%s*(.-)$")
    if action == "add" then
      local id, target = rest2:match("^(%d+)%s+(%d+)$")
      if PL.SetWatch(tonumber(id), tonumber(target)) then Core.Print("watch target saved.")
      else Core.Print("usage: /pricelog watch add <itemID> <target copper> (max 100)") end
    elseif action == "remove" then
      local watches = db.watches and db.watches[C.RealmFaction()]
      local id = tonumber(rest2)
      if watches and id then watches[id] = nil; Core.Print("watch removed.") end
    else
      if refuseCombat() then return end
      local rows = PL.WatchRows()
      local lines = {}
      for _, r in ipairs(rows) do
        lines[#lines+1] = ("%s: %s / target %s%s"):format(C.GetItemName(r.id) or tostring(r.id),
          r.price and C.Money(r.price) or "no recent classified price", C.Money(r.target), r.reached and " (target reached)" or "")
      end
      Core.ShowText("Watchlist", "Faction asking prices; no automatic purchases", table.concat(lines, "\n"))
    end
  elseif cmd == "stats" then
    for _, line in ipairs(marketStats()) do Core.Print(line) end
    Core.Print("last scan attempt: " .. lastScanStatus .. "; last export: " .. lastExport)
    local n, o = 0, 0
    for _, it in pairs(realm.items) do n = n + 1; o = o + #it.pts end
    local _, _, kb = PL.Size()
    Core.Print(("%s: %d items, %d points, %d full scans, last %s. Saved data, all realms: ~%d KB."):format(C.RealmFaction(), n, o, realm.scans or 0,
      realm.lastScan > 0 and date("%Y-%m-%d %H:%M", realm.lastScan) or "never", kb))
  elseif cmd == "debug" then Core.PrintDebug()
  elseif cmd == "plugins" then for _, l in ipairs(sources.Describe()) do Core.Print(l) end
  elseif cmd == "report" then
    if refuseCombat() then return end
    local n = 0
    for _ in pairs(realm.items) do n = n + 1 end
    local lines = { "schema " .. tostring(db.schema), "realm " .. C.RealmFaction(), "items " .. n,
      "full scans " .. tostring(realm.scans), "last scan " .. (realm.lastScan > 0 and date("%Y-%m-%d %H:%M", realm.lastScan) or "never"),
      "last scan attempt: " .. lastScanStatus, "last export: " .. lastExport, "sources " .. #sources.list }
    for _, line in ipairs(marketStats()) do lines[#lines + 1] = line end
    Core.ShowReport(lines)
  elseif cmd == "wipe" and rest == "confirm" then
    db.realms[C.RealmFaction()] = nil; realm = realmData(); Core.Print("log wiped for " .. C.RealmFaction() .. ".")
  else
    Core.Print("/pricelog scan | here faction|neutral|unknown|auto | market | export [all|faction|neutral|unknown] [days] [itemID] | export next/prev/page N | trend <itemID> | watch add/remove/list | stats | plugins | debug | report | wipe confirm")
  end
end
