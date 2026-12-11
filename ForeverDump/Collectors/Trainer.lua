-- trainer window: real costs observed live from the open trainer (rounds 11/12).
-- The window only exists while open, so the snapshot runs at TRAINER_UPDATE
-- (plus ~0.3s / ~1s debounced rescans, the categorised frame fills in late).
local ADDON, FD = ...

local MAX_KEYS = 40        -- bounded: class/npc keys kept in trainerCosts
local MAX_SERVICES = 120   -- bounded: service rows per trainer
local MAX_DIAG = 12        -- bounded: trainerDiag entries

-- Probe() walks every _G name (~25 ms): run it at most once per session.
local probed = false

local function G(name)
	local v = _G[name]
	if type(v) == "function" then return v end
	return nil
end

-- spell id from a spell link. Real Forever links arrive as
-- "|cff71d5ff|Hspell:20243|h[Meditation]|h|r" — no leading "spell:" — while the
-- older captures used "spell:17:Rank 1"; accept both shapes.
local function SpellId(link)
	if type(link) ~= "string" then return nil end
	return tonumber(link:match("^spell:(%d+)")) or tonumber(link:match("|Hspell:(%d+)"))
end

-- rank tail of a spell link ("Rank 1" / "Rank 2"), both link shapes
local function SpellRank(link)
	if type(link) ~= "string" then return nil end
	return link:match("^spell:%d+:(.+)$") or link:match("|Hspell:%d+:(.-)|h")
end

-- npc entry id from a unit GUID; two shapes are in use:
--   "2-9454-0000d335-0-1"               -> 2nd field (older Forever build)
--   "Creature-0-3049-0-0-9454-0000d335" -> 6th dash field (retail style)
local function GuidNpcId(guid)
	if type(guid) ~= "string" then return nil end
	if guid:match("^Creature%-") then
		return tonumber(guid:match("^Creature%-[^-]+%-[^-]+%-[^-]+%-[^-]+%-([%d]+)"))
	end
	return tonumber(guid:match("^%d+%-([%d%x]+)"))
end

-- npc name/id; the trainer frame may answer for "npc", the target, the quest
-- giver or the moused-over unit only
local NPC_UNITS = { "npc", "target", "questnpc", "mouseover" }

local function NpcInfo()
	local name, npcId
	for i = 1, #NPC_UNITS do
		local unit = NPC_UNITS[i]
		if name == nil then
			local n = FD.Str(FD.Try(UnitName, unit))
			if n then name = n end
		end
		if npcId == nil then npcId = GuidNpcId(FD.Str(FD.Try(UnitGUID, unit))) end
		if name ~= nil and npcId ~= nil then break end
	end
	return name, npcId
end

-- GetTrainerServiceInfo shapes seen in the wild (round-12 evidence):
--   classic:     name, icon, isMissable(bool), numLines, cost, isTaxi, hasUnlearn
--   categorized: name, rank?, category  ("available"/"unavailable"/"used"/"header")
local CATEGORY_WORDS = {
	available = true, unavailable = true, used = true,
	header = true, purchased = true, subcategory = true,
}

-- one service row -> {name, rank?, cost?, reqLevel?, skillReq?, available?,
-- spellId?, category?}; returns nil for header rows / empty names
local function RowFrom(i)
	local name, r2, r3, r4, r5, r6, r7 = FD.Try(GetTrainerServiceInfo, i)
	name = FD.Str(name)
	if not name then return nil end
	local s = { name = name }
	local category, rank, missable, shape
	local vals = { r2, r3, r4, r5, r6, r7 }
	-- Numeric loop (1..6) so nil holes (e.g. rankless spells with r2 == nil)
	-- never stop inspection before r3..r7.
	for j = 1, 6 do
		local v = vals[j]
		if type(v) == "string" and not FD.IsSecret(v) then
			local lv = v:lower()
			if CATEGORY_WORDS[lv] then
				if not category then category = lv end
			elseif not rank and (v:match("^[Rr]ank%s?%d*") ~= nil or v:match("^%d+$")) then
				rank = v
			end
		elseif type(v) == "boolean" then
			if missable == nil then missable = v end
		end
		if v ~= nil then shape = (shape or "") .. tostring(type(v)):sub(1, 1) end
	end
	if category == "header" or category == "subcategory" then return nil end
	if category then s.category = category end
	if rank then s.rank = rank end
	local cost = FD.Num(FD.Try(GetTrainerServiceCost, i))
	if cost == nil then
		-- classic shape carries the cost as the 5th return
		cost = FD.Num(r5) or FD.Num(r4)
	end
	if cost ~= nil then s.cost = cost end
	local lvlReq = FD.Num(FD.Try(GetTrainerServiceLevel, i))
		or FD.Num(FD.Try(GetTrainerServiceLevelReq, i))
	if lvlReq ~= nil then s.reqLevel = lvlReq end
	local skillReq = FD.Num(FD.Try(GetTrainerServiceSkillReq, i))
	if skillReq ~= nil then s.skillReq = skillReq end
	local link = FD.Str(FD.Try(GetTrainerServiceItemLink, i))
	local sid = SpellId(link)
	if sid then s.spellId = sid end
	if not rank and link then
		rank = SpellRank(link)
		if rank then s.rank = rank end
	end
	if missable ~= nil then s.available = (missable ~= true) end
	if type(category) == "string" then
		s.available = (category == "available")
	end
	return s, shape
end

-- Classic-style service scan; returns list of rows or nil.
local function ScanClassic(diag)
	local n = FD.Num(FD.Try(GetNumTrainerServices)) or 0
	diag.numServices = n
	if n <= 0 then return nil end
	local list, shapeSeen = {}, nil
	for i = 1, math.min(n, MAX_SERVICES) do
		local s, shape = RowFrom(i)
		if s then
			list[#list + 1] = s
			if not shapeSeen and shape then shapeSeen = shape end
		end
	end
	diag.rowsKept = #list
	diag.infoShape = shapeSeen
	if #list == 0 then return nil end
	return list
end

-- Modern client variant: C_TrainerUI for the frame meta, classic globals for rows.
local function ScanModern(diag)
	if type(C_TrainerUI) ~= "table" then return nil, nil, false end
	local title = FD.Str(FD.Try(C_TrainerUI.GetClassTitle))
	local n
	if type(C_TrainerUI.GetNumTrainerServices) == "function" then
		n = FD.Num(FD.Try(C_TrainerUI.GetNumTrainerServices))
	end
	if n == nil or n <= 0 then return nil, nil, false end
	diag.modernNum = n
	return ScanClassic(diag), title, true
end

-- the categorised frame hides rows behind headers; unfilter + un-categorise,
-- restore afterwards so other addons see what they set (round 12)
local FILTERS = { "available", "unavailable", "used" }

local function Prepare(diag)
	local getF, setF = G("GetTrainerServiceTypeFilter"), G("SetTrainerServiceTypeFilter")
	local saved
	if getF then
		saved = {}
		for _, k in ipairs(FILTERS) do
			saved[k] = FD.Num(FD.Try(getF, k))
			diag["filter_" .. k] = saved[k]
		end
	end
	if setF then
		for _, k in ipairs(FILTERS) do
			if not saved or saved[k] ~= 1 then
				pcall(setF, k, 1)
			end
		end
	end
	local catRestore
	if type(C_Trainer) == "table" then
		local cat = FD.Try(C_Trainer.GetCategorizeTrainerUI)
		diag.categorized = (cat == true) and true or false
		if cat == true and type(C_Trainer.SetCategorizeTrainerUI) == "function" then
			pcall(C_Trainer.SetCategorizeTrainerUI, false)
			catRestore = true
		end
	end
	local expand = G("ExpandTrainerSkillLine")
	if expand then pcall(expand, 0) end
	return saved, setF, catRestore
end

local function Cleanup(saved, setF, catRestore)
	if saved and setF then
		for _, k in ipairs(FILTERS) do
			if saved[k] ~= nil and saved[k] ~= 1 then pcall(setF, k, saved[k]) end
		end
	end
	if catRestore and type(C_Trainer) == "table" then
		pcall(C_Trainer.SetCategorizeTrainerUI, true)
	end
end

-- trainer-ish globals/namespaces for the next-run probe
local function Probe(ad)
	if type(ad.apiProbe) ~= "table" then return end
	local trainerish, nsMembers, n = {}, {}, 0
	for name, v in pairs(_G) do
		if type(name) == "string" then
			local t = type(v)
			if (t == "function" or t == "table")
					and string.find(name:lower(), "trainer", 1, true) then
				n = n + 1
				if n <= 600 then trainerish[name] = t end
				if t == "table" and name:sub(1, 2) == "C_" then
					local list = {}
					for k in pairs(v) do list[#list + 1] = tostring(k) end
					table.sort(list)
					nsMembers[name] = list
				end
			end
		end
	end
	ad.apiProbe.trainerish = trainerish
	ad.apiProbe.trainerNamespaceMembers = nsMembers
end

local function Trainer()
	local ad = FD.AccountDB()
	if type(ad.trainerCosts) ~= "table" then ad.trainerCosts = {} end
	-- Nothing to read while the window is closed: the service APIs answer for the
	-- open frame only, and Probe()/Prepare() would cost ~25 ms and flip the real
	-- frame's filters for nothing. Return the stored capture untouched; the
	-- TRAINER_SHOW/TRAINER_UPDATE handler drains this collector via DrainNow while
	-- FD.win.trainer is true (it is in PRIORITY_ORDER).
	if FD.win.trainer ~= true then return ad.trainerCosts end
	if type(ad.trainerDiag) ~= "table" then ad.trainerDiag = {} end

	if not probed then
		probed = true
		Probe(ad)
	end

	local diag = {}
	local services, title, path = nil, nil, nil
	-- Guard against re-entrant TRAINER_UPDATE events triggered by filter/category toggles.
	FD.scanningTrainer = true
	local saved, setF, catRestore = Prepare(diag)
	local okScan, scanErr = pcall(function()
		local modernList, modernTitle, scanned = ScanModern(diag)
		if modernList then
			services, title, path = modernList, modernTitle, "C_TrainerUI+classic"
		elseif not scanned then
			services = ScanClassic(diag)
			if services then path = "classic" end
		end
	end)
	Cleanup(saved, setF, catRestore)
	FD.scanningTrainer = false
	if not okScan then error(scanErr, 0) end

	FD.Mark("trainer", string.format("%s (n=%s kept=%s shape=%s cat=%s)",
		path or "none", tostring(diag.numServices), tostring(diag.rowsKept or 0),
		tostring(diag.infoShape or "-"), tostring(diag.categorized)))

	if not services then return ad.trainerCosts end

	local ident = FD.CharDB().identity
	local cls = (type(ident) == "table" and ident.class) or "?"
	local npcName, npcId = NpcInfo()
	local key = tostring(cls) .. "#" .. tostring(npcName or npcId or "npc")
	local now = FD.Call(GetServerTime) or FD.Call(GetTime)

	local merged = 0
	for k in pairs(ad.trainerCosts) do merged = merged + 1 end

	-- diag: latest scan per key, bounded
	local dn = 0
	for _ in pairs(ad.trainerDiag) do dn = dn + 1 end
	if ad.trainerDiag[key] ~= nil or dn < MAX_DIAG then
		ad.trainerDiag[key] = {
			at = now, path = path or "none",
			numServices = diag.numServices, rowsKept = diag.rowsKept or 0,
			infoShape = diag.infoShape, categorized = diag.categorized,
			filter_available = diag.filter_available,
			filter_unavailable = diag.filter_unavailable,
			filter_used = diag.filter_used,
		}
	end

	-- merge: never replace a bigger earlier capture with a smaller one
	local old = ad.trainerCosts[key]
	local oldCount = 0
	if type(old) == "table" and type(old.services) == "table" then
		for _ in pairs(old.services) do oldCount = oldCount + 1 end
	end
	if old == nil or #services >= oldCount then
		local entry = {
			npc = npcName, npcId = npcId, class = cls, seenAt = now,
			services = services,
		}
		if title then entry.title = tostring(title) end
		ad.trainerCosts[key] = entry
	else
		old.seenAt = now
		if title then old.title = tostring(title) end
		if old.npcId == nil and npcId ~= nil then old.npcId = npcId end
		if old.npc == nil and npcName ~= nil then old.npc = npcName end
	end
	-- bounded: keep at most MAX_KEYS entries (the loop below re-counts, so a
	-- replaced key is not trimmed away)
	if merged >= MAX_KEYS then
		-- bounded: drop the oldest by seenAt until within the cap
		while true do
			local n, oldest, oldestAt = 0, nil, nil
			for k, v in pairs(ad.trainerCosts) do
				n = n + 1
				local at = (type(v) == "table" and FD.Num(v.seenAt)) or 0
				if oldestAt == nil or at < oldestAt then oldest, oldestAt = k, at end
			end
			if n <= MAX_KEYS or oldest == nil then break end
			ad.trainerCosts[oldest] = nil
		end
	end
	return ad.trainerCosts
end

FD.RegisterCollector("trainerCosts", Trainer, { order = 255, account = true })
