-- ForeverDump core: collector registry, time-sliced snapshot runner, event ring buffer,
-- slash commands, logout-safe merge. One collector per OnUpdate tick so there is no hitch.

local ADDON, FD = ...

local MAX_EVENTS = 3000
local EVENT_TRIM_SLACK = 250    -- batch-trim slack for O(1) amortized ring buffer
local MAX_REJECTED = 50         -- bounded: rejected-event names kept in the account DB
local SIZE_LIMIT = 1500000      -- keep the per-character file under ~1.5 MB
-- FD.ApproxSize walks the whole DB, so TrimSize only re-measures it when the ring
-- buffer is big or every APPROX_EVERY-th snapshot (cheap MAX_EVENTS trimming always)
local APPROX_MIN_EVENTS = 1000
local APPROX_EVERY = 5
-- UNIT_INVENTORY_CHANGED fires constantly (bag/ammo churn) and used to be ~50% of
-- the ring buffer: keep at most one recorded entry per this many seconds
local INV_EVENT_GAP = 30
local lastInvEventAt = nil     -- GetTime() of the last recorded UNIT_INVENTORY_CHANGED
-- event-registration rejections; merged into the account DB on ADDON_LOADED
-- (SavedVariables replacement may wipe the DB after this chunk runs)
local REJECTED = {}
-- snapshot reason names per window key (SPEC: tradeskill, not trade)
local REASON_NAMES = { trade = "tradeskill" }

-- Sections whose snapshots are merged field-by-field so a partial read cannot wipe
-- good data (SPEC 9).
local MERGE_SECTIONS = { identity = true, stats = true, quests = true }
-- Core sections protected by degraded/implausibly-empty keep-last-good merge
-- (inspired by WoWState, MIT, Brian Sunter).
local CORE_SECTIONS = {
	equipment = true, bags = true, spells = true, skills = true,
	talents = true, reputation = true, quests = true,
}

---------------------------------------------------------------------------
-- database access
---------------------------------------------------------------------------
function FD.CharDB()
	if type(ForeverDumpCharDB) ~= "table" then ForeverDumpCharDB = {} end
	if type(ForeverDumpCharDB.meta) ~= "table" then ForeverDumpCharDB.meta = {} end
	if type(ForeverDumpCharDB.events) ~= "table" then ForeverDumpCharDB.events = {} end
	return ForeverDumpCharDB
end

local OPTION_DEFAULTS = {
	autoSnapshots = true,
	intervalSnapshots = true,
	intervalMinutes = 5,
	windowSnapshots = true,
	chatSummaries = true,
	verboseChat = false,
	showPanelOnLogin = false,
}

local cachedOptions = nil

function FD.AccountDB()
	-- Fresh session or a replaced SavedVariables table (no/foreign schema):
	-- rebuild metadata tables while preserving user options and character history.
	if type(ForeverDumpDB) ~= "table" or ForeverDumpDB.schema ~= FD.schema then
		local prevOpts = type(ForeverDumpDB) == "table" and type(ForeverDumpDB.options) == "table"
			and ForeverDumpDB.options or {}
		local prevChars = type(ForeverDumpDB) == "table" and type(ForeverDumpDB.characters) == "table"
			and ForeverDumpDB.characters or {}
		ForeverDumpDB = {
			schema = FD.schema,
			collectorErrors = {},
			apiPaths = {},
			rejectedEvents = {},
			characters = prevChars,
			options = prevOpts,
		}
		cachedOptions = nil
	end
	if type(ForeverDumpDB.options) ~= "table" then
		ForeverDumpDB.options = {}
		cachedOptions = nil
	end
	return ForeverDumpDB
end

function FD.Options()
	local ad = FD.AccountDB()
	local opts = ad.options
	if cachedOptions ~= opts then
		for k, v in pairs(OPTION_DEFAULTS) do
			if opts[k] == nil then
				opts[k] = v
			end
		end
		cachedOptions = opts
	end
	local mins = tonumber(opts.intervalMinutes)
	if not mins or mins < 1 or mins > 60 then
		opts.intervalMinutes = OPTION_DEFAULTS.intervalMinutes
	end
	return opts
end

function FD.RefreshAllUI()
	local panelShown = FD.panel and FD.W and FD.W(FD.panel, "IsShown") ~= false
	local optsShown = FD.optionsPanel and FD.W and FD.W(FD.optionsPanel, "IsShown") ~= false
	if not panelShown and not optsShown then return end
	local snap = FD.GetStatusSnapshot()
	if panelShown and FD.RefreshPanel then FD.RefreshPanel(snap) end
	if optsShown and FD.RefreshOptionsPanel then FD.RefreshOptionsPanel(snap) end
end

-- Record which API path a collector actually used (modern C_* vs classic global).
-- Surfaced by /fd probe so the first real run reveals what the client supports.
function FD.Mark(section, path)
	FD.AccountDB().apiPaths[section] = tostring(path)
end

---------------------------------------------------------------------------
-- collector registry (single public API, SPEC section 5)
---------------------------------------------------------------------------
local collectors = {}
local collectorSeq = 0

-- name = section key in the produced DB; fn returns the section value;
-- opts = { order = n, account = bool }  (account = write into ForeverDumpDB instead).
function FD.RegisterCollector(name, fn, opts)
	if type(fn) ~= "function" then return end
	opts = opts or {}
	collectorSeq = collectorSeq + 1
	local entry = {
		name = name, fn = fn,
		order = tonumber(opts.order) or (collectorSeq),
		seq = collectorSeq,
		account = opts.account == true,
	}
	local replaced = false
	for i = 1, #collectors do
		if collectors[i].name == name then
			collectors[i] = entry
			replaced = true
			break
		end
	end
	if not replaced then
		collectors[#collectors + 1] = entry
	end
	table.sort(collectors, function(a, b)
		if a.order ~= b.order then return a.order < b.order end
		return a.seq < b.seq
	end)
end

---------------------------------------------------------------------------
-- window state (bank / mail / tradeskill / auction / taxi), driven by events
---------------------------------------------------------------------------
FD.win = { bank = false, mail = false, trade = false, auction = false, taxi = false, trainer = false }
-- during *_CLOSED drains the frame is already hidden but was open for this
-- snapshot; the override keeps the flags truthful (round-2 item 34)
local WIN_OVERRIDE = nil

local function FrameShown(...)
	for i = 1, select("#", ...) do
		local name = select(i, ...)
		local f = _G[name]
		if f and f.IsShown then
			local ok, shown = pcall(f.IsShown, f)
			if ok and shown ~= nil then return shown == true end
		end
	end
	return nil
end

function FD.RefreshWindowState()
	local function flag(name, ...)
		if WIN_OVERRIDE and WIN_OVERRIDE[name] ~= nil then
			FD.win[name] = (WIN_OVERRIDE[name] == true)
			return
		end
		local s = FrameShown(...)
		if s ~= nil then FD.win[name] = s end
	end
	flag("bank", "BankFrame", "BankContainer1")
	flag("mail", "MailFrame", "MailFrameExtended")
	flag("trade", "ProfessionsFrame", "TradeSkillFrame")
	flag("auction", "AuctionFrame", "AuctionHouseFrame")
	flag("taxi", "TaxiFrame")
	-- trainer is deliberately NOT refreshed here: this client exposes no trainer
	-- frame name we can IsShown() reliably, so the event pair TRAINER_SHOW /
	-- TRAINER_CLOSED owns the flag (1.1.1).
end

---------------------------------------------------------------------------
-- snapshot runner (time-sliced: one collector per tick)
---------------------------------------------------------------------------
local queue, snapReason, timings, errors = nil, nil, nil, nil
local snapLive, snapLiveMax, snapDegraded, keptSections = nil, nil, false, nil
local lastSummaryAt = 0
local loginFollowUp, intervalAcc, debounceLeft, debounceReason = nil, 0, 0, nil
local openFollowUp, openFollowReason = nil, nil

local function CountEntries(t)
	if type(t) ~= "table" then return 0 end
	local n = #t
	if n > 0 then return n end
	for _ in pairs(t) do n = n + 1 end
	return n
end

local function SectionSize(name, v)
	if type(v) ~= "table" then return 0 end
	if name == "quests" then
		return CountEntries(v.log) + CountEntries(v.completed)
	end
	if name == "talents" then
		if v.unavailable then return 0 end
		return CountEntries(v.trees) + CountEntries(v.selected)
	end
	if name == "bags" then
		local total = 0
		for i = 1, #v do
			local b = v[i]
			if type(b) == "table" then
				total = total + 1 + CountEntries(b.items)
			end
		end
		return total
	end
	return CountEntries(v)
end

local function LiveSignals()
	local score = 0
	if FD.Str(FD.Try(UnitName, "player")) then score = score + 1 end
	local lvl = FD.Num(FD.Try(UnitLevel, "player"))
	if lvl and lvl > 0 then score = score + 1 end
	local hp = FD.Num(FD.Try(UnitHealthMax, "player"))
	if hp and hp > 0 then score = score + 1 end
	if FD.Str(FD.Try(GetZoneText)) then score = score + 1 end
	local bagSlots = nil
	if type(C_Container) == "table" and type(C_Container.GetContainerNumSlots) == "function" then
		bagSlots = FD.Num(FD.Try(C_Container.GetContainerNumSlots, 0))
	elseif type(GetContainerNumSlots) == "function" then
		bagSlots = FD.Num(FD.Try(GetContainerNumSlots, 0))
	end
	if bagSlots and bagSlots > 0 then score = score + 1 end
	if FD.Str(FD.Try(GetInventoryItemLink, "player", 16))
		or FD.Str(FD.Try(GetInventoryItemLink, "player", 1)) then
		score = score + 1
	end
	return score, 6
end

local function MarkKept(name)
	keptSections = keptSections or {}
	for i = 1, #keptSections do
		if keptSections[i] == name then return end
	end
	keptSections[#keptSections + 1] = name
end

local function AddError(section, err)
	errors = errors or {}
	errors[#errors + 1] = { section = section, err = tostring(err) }
	FD.AccountDB().collectorErrors[section] = tostring(err)
end
FD.AddError = AddError

local function DropOldestEvents(ev, dropCount)
	local len = #ev
	if dropCount <= 0 or len == 0 then return end
	if dropCount >= len then
		for i = 1, len do ev[i] = nil end
		return
	end
	local keep = len - dropCount
	for i = 1, keep do
		ev[i] = ev[i + dropCount]
	end
	for i = keep + 1, len do
		ev[i] = nil
	end
end

local function TrimSize()
	local db = FD.CharDB()
	local ev = db.events
	-- the ring cap is cheap and always enforced in O(N) single pass
	if ev and #ev > MAX_EVENTS then
		DropOldestEvents(ev, #ev - MAX_EVENTS)
	end
	-- the size walk is not: only run it when the ring is big or on every 5th
	-- snapshot (FD.snapshotN is incremented by Finalize before this runs)
	local n = ev and #ev or 0
	if not (n > APPROX_MIN_EVENTS or (FD.snapshotN or 0) % APPROX_EVERY == 0 or FD.lastApproxSize == nil) then return end
	local size = FD.ApproxSize(db)
	if size > SIZE_LIMIT and ev and #ev > 0 then
		local excess = math.ceil((size - SIZE_LIMIT) / 200)
		local drop = math.min(#ev, excess)
		DropOldestEvents(ev, drop)
		size = math.max(0, size - drop * 200)
	end
	FD.lastApproxSize = size
end

local function PrintSummary()
	local now = FD.Call(GetTime) or 0
	local opts = FD.Options()
	if not opts.chatSummaries then return end
	local interactive = (snapReason == "manual" or snapReason == "reload")
	-- chat is only touched for interactive snapshots unless verboseChat is enabled
	if not interactive and not opts.verboseChat then return end
	if now - lastSummaryAt < 1 then return end
	lastSummaryAt = now
	local db = FD.CharDB()
	local nErr = errors and #errors or 0
	print(("|cff66ccffForeverDump|r %s snapshot: %d sections, %d events, %d errors")
		:format(tostring(snapReason), #collectors, db.events and #db.events or 0, nErr))
end

local function Finalize()
	local db = FD.CharDB()
	FD.snapshotN = (FD.snapshotN or 0) + 1
	FD.pendingCount = 0
	FD.Put(db, "schema", FD.schema)
	local meta = db.meta
	FD.Put(meta, "addon", "ForeverDump")
	FD.Put(meta, "version", FD.version)
	local now = FD.Call(GetServerTime) or FD.Call(GetTime)
	local prevTakenAt = FD.Num(meta.takenAt)
	local prevDataAt = FD.Num(meta.dataAt)
	FD.Put(meta, "takenAt", now)
	FD.Put(meta, "reason", snapReason)
	local kept = keptSections or {}
	if snapLive ~= nil then
		FD.Put(meta, "liveSignals", snapLive)
		FD.Put(meta, "liveSignalsMax", snapLiveMax)
	end
	meta.degraded = snapDegraded and true or false
	meta.keptFromPrevious = kept
	if #kept > 0 then
		FD.Put(meta, "dataAt", prevDataAt or prevTakenAt or now)
	else
		FD.Put(meta, "dataAt", now)
	end
	local remaining = queue and #queue or 0
	FD.Put(meta, "partial", (remaining > 0 or #kept > 0) and true or false)
	if remaining == 0 then queue = nil end
	if timings and next(timings) then meta.timingsMs = timings end
	if errors and #errors > 0 then meta.errors = errors else meta.errors = {} end
	local ad = FD.AccountDB()
	FD.Put(ad, "schema", FD.schema)
	-- meta.build from the ApiProbe section; call GetBuildInfo directly as a fallback
	local build
	if type(ad.apiProbe) == "table" and type(ad.apiProbe.client) == "table" then
		build = ad.apiProbe.client
	else
		local version, buildNum, date, toc = FD.Call(GetBuildInfo)
		if version then
			build = {
				version = tostring(version),
				build = FD.Num(buildNum),
				date = date and tostring(date) or nil,
				toc = toc and tostring(toc) or nil,
			}
		end
	end
	if build then meta.build = build end
	-- account-wide last-seen marker
	local key = FD.identityKey
	if key then
		if type(ad.characters) ~= "table" then ad.characters = {} end
		local ident = db.identity
		if type(ad.characters[key]) ~= "table" then ad.characters[key] = {} end
		local c = ad.characters[key]
		FD.Put(c, "lastSeen", now)
		if type(ident) == "table" then
			FD.Put(c, "class", ident.class)
			FD.Put(c, "level", ident.level)
		end
	end
	TrimSize()
	PrintSummary()
	FD.RefreshAllUI()
end

local function RunCollector(c)
	FD.pendingCount = #queue
	local t0 = FD.Call(debugprofilestop) or 0
	local ok, res = pcall(c.fn)
	local t1 = FD.Call(debugprofilestop) or 0
	local ms = (t1 and t0) and (t1 - t0) or nil
	if ms and ms >= 0 then
		timings = timings or {}
		timings[c.name] = ms
	end
	if ok then
		if res ~= nil then
			if c.account then
				FD.AccountDB()[c.name] = res
			else
				local db = FD.CharDB()
				local existing = db[c.name]
				if MERGE_SECTIONS[c.name] and type(existing) == "table" and type(res) == "table" then
					-- merge field-by-field; during degraded reads never overwrite
					-- populated numbers/tables with 0 or empty tables
					if c.name == "quests" and (
						(snapDegraded and SectionSize("quests", res) == 0 and SectionSize("quests", existing) > 0)
						or (SectionSize("quests", res) == 0 and SectionSize("quests", existing) >= 3)
					) then
						MarkKept(c.name)
					else
						local keptAny = false
						for k, v in pairs(res) do
							if v ~= nil then
								local old = existing[k]
								local blockNum = snapDegraded and type(v) == "number" and v == 0
									and type(old) == "number" and old > 0
								local blockTbl = snapDegraded and type(v) == "table" and CountEntries(v) == 0
									and type(old) == "table" and CountEntries(old) > 0
								if blockNum or blockTbl then
									keptAny = true
								else
									existing[k] = v
								end
							end
						end
						if keptAny then MarkKept(c.name) end
					end
				elseif CORE_SECTIONS[c.name] and type(existing) == "table" then
					local oldSz = SectionSize(c.name, existing)
					local newSz = SectionSize(c.name, res)
					local keepDegraded = snapDegraded and (
						(newSz == 0 and oldSz > 0)
						or (oldSz >= 4 and newSz < oldSz * 0.5)
					)
					local keepEmpty = (not snapDegraded)
						and not (type(res) == "table" and res.unavailable)
						and (newSz == 0 and oldSz >= 3)
					if keepDegraded or keepEmpty then
						MarkKept(c.name)
					else
						db[c.name] = res
					end
				else
					db[c.name] = res
				end
			end
		elseif not c.account and CORE_SECTIONS[c.name] then
			local existing = FD.CharDB()[c.name]
			if type(existing) == "table" and SectionSize(c.name, existing) > 0 then
				MarkKept(c.name)
			end
		end
		-- successful run clears any stale error for this section
		FD.AccountDB().collectorErrors[c.name] = nil
	else
		AddError(c.name, res)
	end
end

local function RunNextCollector()
	RunCollector(table.remove(queue, 1))
end

function FD.TakeSnapshot(reason)
	FD.RefreshWindowState()
	snapLive, snapLiveMax = LiveSignals()
	snapDegraded = (snapLive < 4)
	keptSections = {}
	queue = {}
	for i = 1, #collectors do queue[i] = collectors[i] end
	snapReason = reason or "manual"
	timings, errors = {}, {}
	FD.RefreshAllUI()
end

-- trigger skipped by the combat gate; flushed on PLAYER_REGEN_ENABLED (item 4)
local deferredReason = nil

local function SnapshotIfIdle(reason)
	if queue and #queue > 0 then return end
	if reason ~= "manual" and reason ~= "reload" and not FD.Options().autoSnapshots then
		return
	end
	-- UI-mutating collectors run out of combat only (Main rule a)
	if FD.Call(UnitAffectingCombat, "player") == true then
		deferredReason = reason
		FD.RefreshAllUI()
		return
	end
	deferredReason = nil
	FD.TakeSnapshot(reason)
end

-- window-dependent sections: scanned in the close frame while the window is up;
-- the remaining collectors stay on the one-per-tick queue (item 8).
-- trainerCosts is here because its APIs only answer while the trainer window is
-- open (it returns the stored capture untouched when FD.win.trainer is false).
local PRIORITY_ORDER = { "bank", "mail", "recipes", "trainerCosts" }

-- Run the window-critical collectors right now (used for close events: scan
-- while the window is still up), leave the rest to the normal queue.
local function DrainNow(reason)
	SnapshotIfIdle(reason)
	if not queue then return end
	for k = 1, #PRIORITY_ORDER do
		local name = PRIORITY_ORDER[k]
		for i = 1, #queue do
			if queue[i].name == name then
				RunCollector(table.remove(queue, i))
				break
			end
		end
	end
	if #queue == 0 then Finalize() end
end

-- Finish the current snapshot in this frame (used by /fd reload and by the
-- panel's Snapshot button, so the SavedVariables save is complete right away).
local function RunQueueToCompletion()
	local guard = 0
	while queue and #queue > 0 and guard < 500 do
		RunNextCollector()
		guard = guard + 1
	end
	if queue and #queue == 0 then Finalize() end
end

---------------------------------------------------------------------------
-- logout: cheap re-save only, merge semantics (SPEC 9)
---------------------------------------------------------------------------
local function MergeNum(db, section, key, v)
	if v == nil then return end
	local s = db[section]
	if type(s) ~= "table" then return end
	local old = s[key]
	if old ~= nil and (v == 0 or v == 0.0) then return end  -- never zero a good value
	FD.Put(s, key, v)
end

local function DoLogout()
	local db = FD.CharDB()
	local meta = db.meta
	local now = FD.Call(GetServerTime) or FD.Call(GetTime)
	FD.Put(meta, "takenAt", now)
	FD.Put(meta, "reason", "logout")
	-- a few still-valid cheap reads; merge keeps previous data when the client
	-- already tore values down (nil / 0 responses are not trusted over good data)
	local lvl = FD.Call(UnitLevel, "player")
	MergeNum(db, "identity", "level", FD.Num(lvl))
	local money = FD.Call(GetMoney)
	MergeNum(db, "identity", "money", FD.Num(money))
	local xp = FD.Call(UnitXP, "player")
	MergeNum(db, "identity", "xp", FD.Num(xp))
	if type(db.identity) == "table" then
		local zone = FD.Call(GetZoneText)
		if type(zone) == "string" and zone ~= "" then
			FD.Put(db.identity, "zone", zone)
		end
	end
	local ad = FD.AccountDB()
	if FD.identityKey and type(ad.characters) == "table" and type(ad.characters[FD.identityKey]) == "table" then
		FD.Put(ad.characters[FD.identityKey], "lastSeen", now)
	end
	if db.events and #db.events > MAX_EVENTS then
		DropOldestEvents(db.events, #db.events - MAX_EVENTS)
	end
end

---------------------------------------------------------------------------
-- event ring buffer (monotonic sequence so aggregates survive trimming)
---------------------------------------------------------------------------
function FD.RecordEvent(name, data)
	local db = FD.CharDB()
	local ev = db.events
	db.eventSeq = (tonumber(db.eventSeq) or 0) + 1
	ev[#ev + 1] = { t = FD.Call(GetServerTime) or FD.Call(GetTime), e = name, d = data, n = db.eventSeq }
	if #ev > MAX_EVENTS + EVENT_TRIM_SLACK then
		DropOldestEvents(ev, #ev - MAX_EVENTS)
	end
end

---------------------------------------------------------------------------
-- OnUpdate: one collector per tick while active; 0.25s throttled timers when idle
---------------------------------------------------------------------------
local frame = CreateFrame("Frame")
local timerAcc = 0

local function Tick(_, dt)
	dt = tonumber(dt) or 0
	if queue and #queue > 0 then
		RunNextCollector()
		if queue and #queue == 0 then Finalize() end
		return
	end
	timerAcc = timerAcc + dt
	if timerAcc < 0.25 then return end
	local step = timerAcc
	timerAcc = 0
	if loginFollowUp then
		loginFollowUp = loginFollowUp - step
		if loginFollowUp <= 0 then
			loginFollowUp = nil
			SnapshotIfIdle("login")
		end
	end
	if openFollowUp then
		openFollowUp = openFollowUp - step
		if openFollowUp <= 0 then
			local reason = openFollowReason
			openFollowUp, openFollowReason = nil, nil
			SnapshotIfIdle(reason)
		end
	end
	if debounceLeft > 0 then
		debounceLeft = debounceLeft - step
		if debounceLeft <= 0 then
			debounceLeft = 0
			SnapshotIfIdle(debounceReason)
		end
	end
	local inCombat = UnitAffectingCombat and UnitAffectingCombat("player") == true
	local opts = FD.Options()
	if not inCombat and opts.autoSnapshots and opts.intervalSnapshots then
		intervalAcc = intervalAcc + step
		local period = (tonumber(opts.intervalMinutes) or 5) * 60
		if intervalAcc >= period then
			intervalAcc = 0
			SnapshotIfIdle("interval")
		end
	end
end

frame:SetScript("OnUpdate", Tick)

---------------------------------------------------------------------------
-- events (names verified against installed addons on the Forever client)
---------------------------------------------------------------------------
local DEBOUNCED = { QUEST_FINISHED = "quest", QUEST_LOG_UPDATE = "quest" }
local WINDOW_CLOSED = {
	BANKFRAME_CLOSED = "bank",
	MAIL_CLOSED = "mail",
	TRADE_SKILL_CLOSE = "trade",
	AUCTION_HOUSE_CLOSED = "auction",
	TAXIMAP_CLOSED = "taxi",
}
local WINDOW_OPEN = {
	BANKFRAME_OPENED = "bank",
	MAIL_SHOW = "mail",
	TRADE_SKILL_SHOW = "trade",
	AUCTION_HOUSE_SHOW = "auction",
	TAXIMAP_OPENED = "taxi",
}

local trainerTimersPending = false

local function OnEvent(_, event, arg1, arg2)
	if event == "ADDON_LOADED" then
		if arg1 == ADDON then
			if frame.UnregisterEvent then pcall(frame.UnregisterEvent, frame, "ADDON_LOADED") end
			FD.CharDB(); FD.AccountDB()
			-- SavedVariables replacement may have wiped the file-scope rejects;
			-- re-merge the load-time list (round-2 item 18), skipping entries the
			-- DB already holds and bounding the list
			local a = FD.AccountDB()
			if type(a.rejectedEvents) ~= "table" then a.rejectedEvents = {} end
			local seen = {}
			for i = 1, #a.rejectedEvents do seen[a.rejectedEvents[i]] = true end
			for i = 1, #REJECTED do
				local r = REJECTED[i]
				if not seen[r] then
					seen[r] = true
					a.rejectedEvents[#a.rejectedEvents + 1] = r
				end
			end
			while #a.rejectedEvents > MAX_REJECTED do table.remove(a.rejectedEvents, 1) end
			FD.Options()
			if FD.SetupOptionsPanel then FD.SetupOptionsPanel() end
		end
		return
	end
	if event == "PLAYER_LOGIN" then
		local opts = FD.Options()
		if opts.showPanelOnLogin then
			FD.BuildPanel()
		end
		if opts.autoSnapshots then
			SnapshotIfIdle("login")
			loginFollowUp = 5
		end
		FD.RefreshAllUI()
		return
	end
	if event == "PLAYER_LOGOUT" then
		DoLogout()
		return
	end
	if event == "PLAYER_LEVEL_UP" then
		SnapshotIfIdle("levelup")
		return
	end
	if event == "TIME_PLAYED_MSG" then
		-- args: totalSeconds, secondsThisLevel (EllesmereUI shape)
		FD.playedCache = {
			total = FD.Num(arg1),
			levelTime = FD.Num(arg2),
			charLevel = FD.Num(FD.Call(UnitLevel, "player")),
		}
		return
	end
	if event == "TRAINER_CLOSED" then
		FD.win.trainer = false
		trainerTimersPending = false
		return
	end
	if event == "TRAINER_SHOW" or event == "TRAINER_UPDATE" then
		-- Ignore re-entrant TRAINER_UPDATE events triggered by Trainer.lua toggling
		-- filters/categorization during its own scan.
		if FD.scanningTrainer then return end
		FD.win.trainer = true
		if not (FD.Options().autoSnapshots and FD.Options().windowSnapshots) then return end
		DrainNow("trainer")
		if not trainerTimersPending then
			if type(C_Timer) == "table" and type(C_Timer.After) == "function" then
				trainerTimersPending = true
				pcall(C_Timer.After, 0.3, function()
					if FD.win.trainer and not FD.scanningTrainer then DrainNow("trainer") end
				end)
				pcall(C_Timer.After, 1.0, function()
					trainerTimersPending = false
					if FD.win.trainer and not FD.scanningTrainer then DrainNow("trainer") end
				end)
			else
				openFollowUp, openFollowReason = 0.3, "trainer"
			end
		end
		return
	end
	if WINDOW_CLOSED[event] then
		local key = WINDOW_CLOSED[event]
		if FD.Options().autoSnapshots and FD.Options().windowSnapshots then
			-- scan FIRST while the flag still says the window is open, then clear;
			-- the override keeps the flag true through the drain (round-2 item 34)
			WIN_OVERRIDE = { [key] = true }
			DrainNow(REASON_NAMES[key] or key)
			WIN_OVERRIDE = nil
		end
		FD.win[key] = false
		return
	end
	if event == "MAIL_SHOW" then
		-- follow-up only when the inbox already reports items (item 7);
		-- MAIL_INBOX_UPDATE covers the late-data case
		FD.win.mail = true
		if FD.Options().autoSnapshots and FD.Options().windowSnapshots then
			if (FD.Num(FD.Call(GetInboxNumItems)) or 0) > 0 then
				openFollowUp, openFollowReason = 0.5, "mail"
			end
		end
		return
	end
	if event == "MAIL_INBOX_UPDATE" then
		FD.win.mail = true
		if FD.Options().autoSnapshots and FD.Options().windowSnapshots then
			openFollowUp, openFollowReason = 0.5, "mail"
		end
		return
	end
	if WINDOW_OPEN[event] then
		local key = WINDOW_OPEN[event]
		FD.win[key] = true
		if FD.Options().autoSnapshots and FD.Options().windowSnapshots then
			-- short-delay snapshot while the window is still open (reviewer item 3)
			openFollowUp, openFollowReason = 0.5, REASON_NAMES[key] or key
		end
		return
	end
	if DEBOUNCED[event] then
		debounceLeft, debounceReason = 1.5, DEBOUNCED[event]
		return
	end
	if event == "PLAYER_REGEN_ENABLED" then
		-- leave combat: flush the trigger the gate deferred (item 4)
		if deferredReason then
			local r = deferredReason
			deferredReason = nil
			SnapshotIfIdle(r)
		end
	end
	if event == "PLAYER_ENTERING_WORLD" then
		-- kick the async raid-info fetch early; the reply lands via
		-- UPDATE_INSTANCE_INFO (round 7)
		if type(RequestRaidInfo) == "function" then pcall(RequestRaidInfo) end
	end
	if event == "UPDATE_INSTANCE_INFO" then
		-- fresh lockout data just arrived: only schedule a follow-up if no window
		-- snapshot is already pending and autoSnapshots is enabled (round 7)
		if FD.Options().autoSnapshots and not openFollowUp then
			openFollowUp, openFollowReason = 0.5, "instance"
		end
		return
	end
	if event == "UNIT_INVENTORY_CHANGED" then
		-- coalesce: keep the event registered (the context entry stays useful) but
		-- record at most one per INV_EVENT_GAP seconds — recording every fire made
		-- it ~50% of the ring buffer for no information
		local now = FD.Call(GetTime) or 0
		if lastInvEventAt and (now - lastInvEventAt) < INV_EVENT_GAP then return end
		lastInvEventAt = now
	end
	-- plain recording for the rest of the tracked set; skip secret chat args
	if type(arg1) == "string" and not FD.IsSecret(arg1) then
		FD.RecordEvent(event, { text = arg1 })
	else
		FD.RecordEvent(event)
	end
end

-- { name } or { name, unit } (unit → RegisterUnitEvent)
local EVENTS = {
	{ "ADDON_LOADED" },
	{ "PLAYER_LOGIN" }, { "PLAYER_LOGOUT" }, { "PLAYER_LEVEL_UP" },
	{ "PLAYER_ENTERING_WORLD" }, { "PLAYER_DEAD" },
	{ "UPDATE_INSTANCE_INFO" },
	{ "UNIT_INVENTORY_CHANGED", "player" },
	{ "PLAYER_EQUIPMENT_CHANGED" },
	{ "QUEST_ACCEPTED" }, { "QUEST_FINISHED" }, { "QUEST_LOG_UPDATE" },
	{ "QUEST_REMOVED" },
	{ "CHAT_MSG_LOOT" }, { "CHAT_MSG_MONEY" }, { "CHAT_MSG_COMBAT_XP_GAIN" },
	{ "CHAT_MSG_SKILL" }, { "CHAT_MSG_COMBAT_FACTION_CHANGE" },
	{ "CHAT_MSG_COMBAT_HONOR_GAIN" },
	{ "SPELLS_CHANGED" },
	{ "PLAYER_TALENT_UPDATE" },
	{ "ZONE_CHANGED_NEW_AREA" }, { "ZONE_CHANGED" },
	{ "BANKFRAME_OPENED" }, { "BANKFRAME_CLOSED" },
	{ "MAIL_SHOW" }, { "MAIL_CLOSED" }, { "MAIL_INBOX_UPDATE" },
	{ "TRADE_SKILL_SHOW" }, { "TRADE_SKILL_CLOSE" },
	{ "AUCTION_HOUSE_SHOW" }, { "AUCTION_HOUSE_CLOSED" },
	{ "TAXIMAP_OPENED" }, { "TAXIMAP_CLOSED" },
	{ "TIME_PLAYED_MSG" },
	{ "TRAINER_SHOW" }, { "TRAINER_UPDATE" }, { "TRAINER_CLOSED" },
	{ "PLAYER_REGEN_DISABLED" }, { "PLAYER_REGEN_ENABLED" },
	{ "ITEM_PUSH" }, { "LOOT_OPENED" },
}

-- An unknown event name is a hard error on this client: pcall every registration and
-- record the rejected names so a typo never aborts the chunk (reviewer item 1).
-- REJECTED is declared near the top so OnEvent (defined earlier) captures it.
for i = 1, #EVENTS do
	local ev = EVENTS[i]
	local ok, err
	if ev[2] then
		ok, err = pcall(frame.RegisterUnitEvent, frame, ev[1], ev[2])
	else
		ok, err = pcall(frame.RegisterEvent, frame, ev[1])
	end
	if not ok then
		REJECTED[#REJECTED + 1] = tostring(ev[1]) .. ": " .. tostring(err)
	end
end
frame:SetScript("OnEvent", OnEvent)

---------------------------------------------------------------------------
-- on-screen status HUD (FD.TogglePanel, /fd ui) + shared UI helpers
-- One fixed grid: a right-padded label column and a value column, so no row can
-- overlap another. Every value is read straight out of the two SavedVariables
-- tables; Finalize() refreshes both the HUD and the AddOns Settings panel.
---------------------------------------------------------------------------
local PANEL_WIDTH = 360
local PANEL_ROWS = 11          -- 6 status rows + 3 error detail rows + size + client
local DETAIL_FIRST, DETAIL_ROWS = 7, 3
local ROW_H, TITLE_H, GAP, BTN_H, PAD, LABEL_W = 14, 16, 4, 22, 10, 86
local PANEL_HEIGHT = PAD + TITLE_H + GAP + PANEL_ROWS * ROW_H + GAP + BTN_H + PAD
local panel, panelRows, titleFS = nil, nil, nil
local snapBtn, reloadBtn, optsBtn, closeBtn = nil, nil, nil, nil

-- This client is template-driven: a method only exists on frames created with the
-- template that provides it (a plain "Frame" has no SetBackdrop). Call every widget
-- method through W() so a missing one cannot abort the chunk (same idea as FD.Call).
local function W(obj, name, ...)
	if not obj then return nil end
	local fn = obj[name]
	if type(fn) ~= "function" then return nil end
	local ok, res = pcall(fn, obj, ...)
	if ok then return res end
	return nil
end
FD.W = W

local function Trunc(s, n)
	s = tostring(s)
	if #s <= n then return s end
	return s:sub(1, n - 1) .. "..."
end
FD.Trunc = Trunc

-- HH:MM:SS (UTC) from an epoch value; "never" when nothing was written yet.
local function FormatClock(t)
	t = tonumber(t)
	if not t then return "never" end
	t = math.floor(t)
	local sec = t % 86400
	return ("%02d:%02d:%02d"):format(math.floor(sec / 3600), math.floor((sec % 3600) / 60), sec % 60)
end
FD.FormatClock = FormatClock

-- Live snapshot summary shared by both the floating HUD and the AddOns Settings panel.
function FD.GetStatusSnapshot()
	local db = FD.CharDB()
	local ad = FD.AccountDB()
	local opts = FD.Options()
	local meta = db.meta or {}
	local ident = db.identity or {}
	local now = tonumber(FD.Call(GetServerTime)) or tonumber(FD.Call(GetTime)) or 0
	local takenAt = tonumber(meta.takenAt)

	local who = tostring(ident.name or FD.identityKey or "?")
	if ident.class then who = who .. " · " .. tostring(ident.class) end
	if ident.level then who = who .. " · lvl " .. tostring(ident.level) end
	if type(ident.zone) == "string" and ident.zone ~= "" then who = who .. " · " .. Trunc(ident.zone, 20) end

	local lastSnapText = "never"
	if takenAt then
		local age = (now >= takenAt) and (" (" .. math.floor(now - takenAt) .. "s ago)") or ""
		lastSnapText = FormatClock(takenAt) .. " · " .. tostring(meta.reason or "-") .. age
	end

	local state = "idle"
	if queue and #queue > 0 then
		state = "collecting, " .. #queue .. " left"
	elseif deferredReason then
		state = "queued: " .. tostring(deferredReason)
	elseif not opts.autoSnapshots then
		state = "idle (auto paused)"
	end

	local slow, slowMs = nil, -1
	if type(meta.timingsMs) == "table" then
		for name, ms in pairs(meta.timingsMs) do
			local n = tonumber(ms) or 0
			if n > slowMs then slow, slowMs = name, n end
		end
	end

	local nErr, details = 0, {}
	local errKeys = {}
	for section in pairs(ad.collectorErrors or {}) do
		errKeys[#errKeys + 1] = section
	end
	table.sort(errKeys)
	for i = 1, #errKeys do
		local section = errKeys[i]
		nErr = nErr + 1
		details[#details + 1] = Trunc(section, 12) .. ": " .. Trunc(ad.collectorErrors[section], 28)
	end

	local size = tonumber(FD.lastApproxSize)
	if size == nil then
		size = tonumber(FD.ApproxSize(db)) or 0
		FD.lastApproxSize = size
	end
	local sizeKB = math.floor(size / 1024 + 0.5)
	local nRej = #(ad.rejectedEvents or {})
	local buildText = nil
	if type(meta.build) == "table" and meta.build.version then
		local extra = (nRej > 0) and (" · " .. nRej .. " rejected events") or ""
		buildText = tostring(meta.build.version) .. " (" .. tostring(meta.build.build) .. ")" .. extra
	end

	return {
		who = Trunc(who, 44),
		lastSnapText = lastSnapText,
		collectorText = tostring(#collectors) .. " · " .. state,
		collectorCount = #collectors,
		state = state,
		slowestName = slow,
		slowestMs = slowMs,
		slowestText = slow and (Trunc(slow, 20) .. " · " .. ("%.1f ms"):format(slowMs)) or nil,
		eventsText = tostring(db.events and #db.events or 0) .. " / " .. MAX_EVENTS,
		errorCount = nErr,
		errorsText = (nErr == 0) and "none" or (tostring(nErr) .. " recorded"),
		errorDetails = details,
		sizeText = tostring(sizeKB) .. " KB est.",
		buildText = buildText,
		rejectedCount = nRej,
	}
end

function FD.ClearErrors()
	local ad = FD.AccountDB()
	ad.collectorErrors = {}
	local db = FD.CharDB()
	if type(db.meta) == "table" then
		db.meta.errors = {}
	end
	FD.RefreshAllUI()
end

function FD.SnapshotAndReload()
	SnapshotIfIdle("reload")
	RunQueueToCompletion()
	FD.Call(ReloadUI)
end

local function ApplyPanelPosition()
	if not panel then return end
	W(panel, "ClearAllPoints")
	local pos = FD.Options().panelPos
	if type(pos) == "table" and type(pos.point) == "string" and tonumber(pos.x) and tonumber(pos.y) then
		W(panel, "SetPoint", pos.point, UIParent, pos.relPoint or pos.point, tonumber(pos.x), tonumber(pos.y))
	else
		W(panel, "SetPoint", "TOPLEFT", 12, -12)
	end
end

function FD.ResetPanelPosition()
	FD.Options().panelPos = nil
	ApplyPanelPosition()
end

local function PanelSet(row, label, value, rCol, gCol, bCol)
	local r = panelRows and panelRows[row]
	if not r then return end
	if label then W(r.label, "SetText", label) end
	W(r.value, "SetText", tostring(value))
	if rCol and gCol and bCol then
		W(r.value, "SetTextColor", rCol, gCol, bCol)
	else
		W(r.value, "SetTextColor", 1, 1, 1)
	end
	W(r.label, "Show")
	W(r.value, "Show")
end

local function PanelHide(row)
	local r = panelRows and panelRows[row]
	if not r then return end
	W(r.label, "SetText", "")
	W(r.value, "SetText", "")
	W(r.label, "Hide")
	W(r.value, "Hide")
end

function FD.RefreshPanel(snap)
	if not panel then return end
	if W(panel, "IsShown") == false then return end
	local s = snap or FD.GetStatusSnapshot()

	PanelSet(1, "Character", s.who)
	PanelSet(2, "Last snapshot", s.lastSnapText)
	if s.state:sub(1, 10) == "collecting" then
		PanelSet(3, "Collectors", s.collectorText, 1, 0.82, 0.2)
	elseif s.state:find("paused", 1, true) then
		PanelSet(3, "Collectors", s.collectorText, 1, 0.65, 0.3)
	else
		PanelSet(3, "Collectors", s.collectorText)
	end

	if s.slowestText then
		PanelSet(4, "Slowest", s.slowestText)
	else
		PanelHide(4)
	end

	PanelSet(5, "Events", s.eventsText)

	if s.errorCount == 0 then
		PanelSet(6, "Errors", s.errorsText, 0.35, 0.95, 0.45)
	else
		PanelSet(6, "Errors", s.errorsText, 1, 0.35, 0.35)
	end
	for i = 1, DETAIL_ROWS do
		if s.errorDetails[i] then
			PanelSet(DETAIL_FIRST + i - 1, nil, s.errorDetails[i], 1, 0.55, 0.55)
		else
			PanelHide(DETAIL_FIRST + i - 1)
		end
	end

	PanelSet(PANEL_ROWS - 1, "SavedVariables", s.sizeText)

	if s.buildText then
		PanelSet(PANEL_ROWS, "Client", s.buildText)
	else
		PanelHide(PANEL_ROWS)
	end
end

-- Idempotent: each part is only created once, so a partial build finishes on the
-- next call instead of leaving a half-drawn frame behind.
function FD.BuildPanel()
	if not panel then
		panel = CreateFrame("Frame", "ForeverDumpPanel", UIParent, "BackdropTemplate")
		W(panel, "SetFrameStrata", "MEDIUM")
		W(panel, "SetBackdrop", {
			bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background-Dark",
			edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
			edgeSize = 6,
			insets = { left = 4, right = 4, top = 4, bottom = 4 },
		})
		W(panel, "SetWidth", PANEL_WIDTH)
		W(panel, "SetHeight", PANEL_HEIGHT)
		W(panel, "SetClampedToScreen", true)
		W(panel, "SetMovable", true)
		W(panel, "EnableMouse", true)
		W(panel, "RegisterForDrag", "LeftButton")
		W(panel, "SetScript", "OnDragStart", function(self) W(self, "StartMoving") end)
		W(panel, "SetScript", "OnDragStop", function(self)
			W(self, "StopMovingOrSizing")
			if type(self.GetPoint) == "function" then
				local ok, point, _, relPoint, x, y = pcall(self.GetPoint, self, 1)
				if ok and type(point) == "string" and tonumber(x) and tonumber(y) then
					FD.Options().panelPos = {
						point = point,
						relPoint = type(relPoint) == "string" and relPoint or point,
						x = math.floor(x + 0.5),
						y = math.floor(y + 0.5),
					}
				end
			end
		end)
		ApplyPanelPosition()
		FD.panel = panel
	end
	local rowsTop = PAD + TITLE_H + GAP

	if not titleFS then
		titleFS = W(panel, "CreateFontString", nil, "OVERLAY", "GameFontNormal")
		W(titleFS, "SetPoint", "TOPLEFT", panel, "TOPLEFT", PAD, -(PAD - 2))
		W(titleFS, "SetWidth", PANEL_WIDTH - 2 * PAD)
		W(titleFS, "SetJustifyH", "LEFT")
		W(titleFS, "SetText", "|cff66ccffForeverDump|r  v" .. tostring(FD.version))
	end

	if not panelRows then
		panelRows = {}
		for i = 1, PANEL_ROWS do
			local y = -(rowsTop + (i - 1) * ROW_H)
			local label = W(panel, "CreateFontString", nil, "OVERLAY", "GameFontNormalSmall")
			W(label, "SetPoint", "TOPLEFT", panel, "TOPLEFT", PAD, y)
			W(label, "SetWidth", LABEL_W)
			W(label, "SetJustifyH", "LEFT")
			local value = W(panel, "CreateFontString", nil, "OVERLAY", "GameFontHighlightSmall")
			W(value, "SetPoint", "TOPLEFT", panel, "TOPLEFT", PAD + LABEL_W, y)
			W(value, "SetWidth", PANEL_WIDTH - 2 * PAD - LABEL_W)
			W(value, "SetJustifyH", "LEFT")
			W(value, "SetNonSpaceWrap", false)
			if label or value then panelRows[i] = { label = label, value = value } end
		end
		FD.panelRows = panelRows
	end

	local btnY = -(rowsTop + PANEL_ROWS * ROW_H + GAP)
	if not snapBtn then
		snapBtn = CreateFrame("Button", "ForeverDumpSnapButton", panel, "UIPanelButtonTemplate")
		W(snapBtn, "SetSize", 84, BTN_H)
		W(snapBtn, "SetPoint", "TOPLEFT", panel, "TOPLEFT", PAD, btnY)
		W(snapBtn, "SetText", "Snapshot")
		W(snapBtn, "SetScript", "OnClick", function() FD.TakeSnapshotFromPanel() end)
	end
	if not reloadBtn then
		reloadBtn = CreateFrame("Button", "ForeverDumpReloadButton", panel, "UIPanelButtonTemplate")
		W(reloadBtn, "SetSize", 74, BTN_H)
		if snapBtn then
			W(reloadBtn, "SetPoint", "LEFT", snapBtn, "RIGHT", 6, 0)
		else
			W(reloadBtn, "SetPoint", "TOPLEFT", panel, "TOPLEFT", PAD + 90, btnY)
		end
		W(reloadBtn, "SetText", "Reload")
		W(reloadBtn, "SetScript", "OnClick", function() FD.SnapshotAndReload() end)
	end
	if not optsBtn then
		optsBtn = CreateFrame("Button", "ForeverDumpOptionsButton", panel, "UIPanelButtonTemplate")
		W(optsBtn, "SetSize", 74, BTN_H)
		if reloadBtn then
			W(optsBtn, "SetPoint", "LEFT", reloadBtn, "RIGHT", 6, 0)
		else
			W(optsBtn, "SetPoint", "TOPLEFT", panel, "TOPLEFT", PAD + 170, btnY)
		end
		W(optsBtn, "SetText", "Options")
		W(optsBtn, "SetScript", "OnClick", function()
			if FD.OpenOptions then FD.OpenOptions() end
		end)
	end
	if not closeBtn then
		closeBtn = CreateFrame("Button", "ForeverDumpCloseButton", panel, "UIPanelButtonTemplate")
		W(closeBtn, "SetSize", 68, BTN_H)
		if optsBtn then
			W(closeBtn, "SetPoint", "LEFT", optsBtn, "RIGHT", 6, 0)
		else
			W(closeBtn, "SetPoint", "TOPLEFT", panel, "TOPLEFT", PAD + 250, btnY)
		end
		W(closeBtn, "SetText", "Close")
		W(closeBtn, "SetScript", "OnClick", function() W(panel, "Hide") end)
	end

	W(panel, "Show")
	FD.RefreshPanel()
end

function FD.TogglePanel()
	if not panel then
		FD.BuildPanel()
		return
	end
	-- a frame is visible unless IsShown says otherwise, so nil counts as shown
	if W(panel, "IsShown") == false then
		W(panel, "Show")
		FD.RefreshPanel()
	else
		W(panel, "Hide")
	end
end

-- The panel's Snapshot button: finish a full snapshot in this frame, then redraw.
function FD.TakeSnapshotFromPanel()
	SnapshotIfIdle("manual")
	RunQueueToCompletion()
	FD.RefreshAllUI()
end

---------------------------------------------------------------------------
-- slash commands (/fd and /foreverdump)
---------------------------------------------------------------------------
local function BoolText(v)
	return v and "|cff55ff55ON|r" or "|cffff6666OFF|r"
end

local function PrintStatus()
	local db = FD.CharDB()
	local meta = db.meta or {}
	local opts = FD.Options()
	print(("|cff66ccffForeverDump|r v%s last=%s reason=%s events=%d auto=%s interval=%sm%s")
		:format(tostring(FD.version), tostring(meta.takenAt), tostring(meta.reason),
			db.events and #db.events or 0,
			opts.autoSnapshots and "on" or "off",
			opts.intervalSnapshots and tostring(opts.intervalMinutes) or "off",
			(queue and #queue > 0) and (" collecting (" .. #queue .. " left)") or ""))
end

local function PrintHelp()
	print("|cff66ccffForeverDump|r commands (/fd or /foreverdump):")
	print("  /fd [status]         - One-line status summary")
	print("  /fd options          - Open the Blizzard AddOns Settings panel")
	print("  /fd ui               - Toggle the draggable floating status HUD")
	print("  /fd snap             - Take a time-sliced snapshot now")
	print("  /fd reload           - Snapshot immediately and ReloadUI")
	print("  /fd auto             - Toggle automatic snapshots")
	print("  /fd interval <m|off> - Set periodic snapshot interval (1-60 min, or off)")
	print("  /fd errors           - Print recorded collector errors")
	print("  /fd clearerrors      - Clear recorded collector errors")
	print("  /fd probe            - Print API-probe summary")
	print("  /fd events [n]       - Print last n ring-buffer events (default 10)")
	print("  /fd resetpos         - Reset floating HUD position to top-left")
end

local function PrintErrors()
	local a = FD.AccountDB()
	local n = 0
	for section, err in pairs(a.collectorErrors or {}) do
		n = n + 1
		print(("|cff66ccffForeverDump|r %s: %s"):format(section, err))
	end
	if n == 0 then print("|cff66ccffForeverDump|r no collector errors") end
	for i = 1, #(a.rejectedEvents or {}) do
		print(("|cff66ccffForeverDump|r rejected event: %s"):format(a.rejectedEvents[i]))
	end
end

-- One line per collector with the API path it used, plus the probe summary.
local function PrintProbe()
	local a = FD.AccountDB()
	local probe = a.apiProbe
	if type(probe) == "table" then
		local nNs = 0
		for _ in pairs(probe.namespaces or {}) do nNs = nNs + 1 end
		local function count(t)
			local n = 0
			if type(t) == "table" then for _ in pairs(t) do n = n + 1 end end
			return n
		end
		print(("|cff66ccffForeverDump|r probe: %d C_* namespaces, %d globals, %d enums")
			:format(nNs, count(probe.globals), count(probe.enums)))
	else
		print("|cff66ccffForeverDump|r probe not run yet (do /fd snap)")
	end
	local paths = a.apiPaths or {}
	for i = 1, #collectors do
		local name = collectors[i].name
		if paths[name] then
			print(("|cff66ccffForeverDump|r %s: %s"):format(name, paths[name]))
		end
	end
	local rej = a.rejectedEvents or {}
	for i = 1, #rej do
		print(("|cff66ccffForeverDump|r rejected: %s"):format(rej[i]))
	end
end

local function PrintEvents(n)
	local db = FD.CharDB()
	local ev = db.events or {}
	n = tonumber(n) or 10
	local start = math.max(1, #ev - n + 1)
	for i = start, #ev do
		local e = ev[i]
		print(("|cff66ccffForeverDump|r #%s [%s] %s"):format(tostring(e.n), tostring(e.e),
			type(e.d) == "table" and e.d.text or ""))
	end
end

local function HandleSlash(msg)
	local raw = (msg or ""):gsub("^%s+", ""):gsub("%s+$", "")
	local cmd, arg = raw:match("^(%S+)%s*(.-)$")
	cmd = cmd and cmd:lower() or ""
	arg = arg and arg:lower() or ""

	if cmd == "" or cmd == "status" then
		PrintStatus()
	elseif cmd == "snap" or cmd == "snapshot" then
		SnapshotIfIdle("manual")
	elseif cmd == "errors" then
		PrintErrors()
	elseif cmd == "clearerrors" then
		FD.ClearErrors()
		print("|cff66ccffForeverDump|r collector errors cleared.")
	elseif cmd == "probe" then
		PrintProbe()
	elseif cmd == "events" then
		PrintEvents(arg ~= "" and arg or nil)
	elseif cmd == "reload" then
		FD.SnapshotAndReload()
	elseif cmd == "ui" or cmd == "panel" or cmd == "hud" then
		FD.TogglePanel()
	elseif cmd == "options" or cmd == "config" or cmd == "settings" then
		if not (FD.OpenOptions and FD.OpenOptions()) then
			print("|cff66ccffForeverDump|r settings panel unavailable; use /fd help or /fd ui.")
		end
	elseif cmd == "auto" then
		local opts = FD.Options()
		if arg == "on" then opts.autoSnapshots = true
		elseif arg == "off" then opts.autoSnapshots = false
		else opts.autoSnapshots = not opts.autoSnapshots end
		FD.RefreshAllUI()
		print("|cff66ccffForeverDump|r automatic snapshots: " .. BoolText(opts.autoSnapshots))
	elseif cmd == "interval" then
		local opts = FD.Options()
		if arg == "off" or arg == "0" then
			opts.intervalSnapshots = false
			FD.RefreshAllUI()
			print("|cff66ccffForeverDump|r periodic snapshots: " .. BoolText(false))
		else
			local mins = tonumber(arg)
			if mins and mins >= 1 and mins <= 60 and math.floor(mins) == mins then
				opts.intervalSnapshots = true
				opts.intervalMinutes = mins
				intervalAcc = 0
				FD.RefreshAllUI()
				print(("|cff66ccffForeverDump|r periodic snapshots: %s (every %d min)"):format(BoolText(true), mins))
			else
				print("|cff66ccffForeverDump|r usage: /fd interval <1-60|off>")
			end
		end
	elseif cmd == "resetpos" then
		FD.ResetPanelPosition()
		print("|cff66ccffForeverDump|r floating HUD position reset.")
	elseif cmd == "help" or cmd == "?" then
		PrintHelp()
	else
		print("|cff66ccffForeverDump|r /fd |cffddddddstatus|r  /fd options  /fd ui  /fd snap  /fd reload  /fd auto  /fd interval  /fd errors  /fd probe  /fd events [n]  /fd help")
	end
end

SLASH_FOREVER_DUMP1 = "/fd"
SLASH_FOREVER_DUMP2 = "/foreverdump"
SlashCmdList.FOREVER_DUMP = HandleSlash

-- Expose namespace for diagnostics / automated testing
_G.ForeverDump = FD
