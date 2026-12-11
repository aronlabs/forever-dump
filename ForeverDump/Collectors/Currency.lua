-- currency: ALWAYS writes { list = [...], diag = { listSize, backpackCount,
-- probed = {id->quantity}, legacy = {...} } so an empty list is distinguishable
-- from "collector never ran" (round 7). Caches valid probed IDs after the initial
-- 1..LOOP_MAX sweep so subsequent snapshots only re-query real IDs.
local ADDON, FD = ...

local PROBE_IDS = { 390, 395, 396, 1602, 1900, 1901 }
local LOOP_MAX = 400

local sweptProbeIds = false
local knownProbeIds = nil

local function CurrencyId(index)
	local link
	if type(C_CurrencyInfo) == "table" and C_CurrencyInfo.GetCurrencyListLink then
		link = FD.Str(FD.Try(C_CurrencyInfo.GetCurrencyListLink, index))
	end
	if link then
		local idFromLink = (type(C_CurrencyInfo) == "table" and C_CurrencyInfo.GetCurrencyIDFromLink)
			or GetCurrencyIDFromLink
		if idFromLink then
			local id = FD.Num(FD.Try(idFromLink, link))
			if id then return id end
		end
		local id = FD.Num(link:match("currency:(%d+)"))
		if id then return id end
	end
	return nil
end

local function AddEntry(list, seenId, e)
	if e.id then
		local prev = seenId[e.id]
		if prev then
			prev.count = e.count or prev.count
			prev.max = e.max or prev.max
			return
		end
		seenId[e.id] = e
	end
	list[#list + 1] = e
end

local function ScanCurrencyList(list, seenId, lines)
	for index = 1, lines do
		local info = FD.Try(C_CurrencyInfo.GetCurrencyListInfo, index)
		if type(info) ~= "table" then break end
		if info.isHeader then
			AddEntry(list, seenId, { header = true, name = FD.Str(info.name) })
		else
			local e = { index = index }
			FD.Put(e, "name", FD.Str(info.name))
			FD.Put(e, "count", FD.Num(info.quantity))
			FD.Put(e, "max", FD.Num(info.maxQuantity))
			if info.isLockedForProgression ~= nil then
				e.lockedForProgression = info.isLockedForProgression == true
			end
			if info.discovered == false then e.discovered = false end
			local id = FD.Num(info.currencyID) or CurrencyId(index)
			if id then e.id = id end
			AddEntry(list, seenId, e)
		end
	end
end

local function Currency()
	local list, diag = {}, {}
	local seenId = {}
	local path = nil

	if type(C_CurrencyInfo) == "table" and C_CurrencyInfo.GetCurrencyListSize
		and C_CurrencyInfo.GetCurrencyListInfo then
		local n = FD.Num(FD.Call(C_CurrencyInfo.GetCurrencyListSize))
		diag.listSize = n
		if n and n > 0 then
			local toCollapse = {}
			local canMutate = C_CurrencyInfo.ExpandCurrencyList
				and not (InCombatLockdown and InCombatLockdown())
				and not (UnitAffectingCombat and UnitAffectingCombat("player") == true)

			-- Expand all collapsed headers first, then perform a single O(N) scan.
			if canMutate then
				local guard, tried = 0, {}
				while guard < 40 do
					guard = guard + 1
					local size = FD.Num(FD.Try(C_CurrencyInfo.GetCurrencyListSize)) or 0
					local expanded = false
					for i = 1, size do
						if not tried[i] then
							local info = FD.Try(C_CurrencyInfo.GetCurrencyListInfo, i)
							if type(info) == "table" and info.isHeader and info.isHeaderExpanded == false then
								tried[i] = true
								FD.Try(C_CurrencyInfo.ExpandCurrencyList, i, true)
								toCollapse[#toCollapse + 1] = i
								expanded = true
								break
							end
						end
					end
					if not expanded then break end
				end
				n = FD.Num(FD.Try(C_CurrencyInfo.GetCurrencyListSize)) or n
			end

			local okScan, scanErr = pcall(ScanCurrencyList, list, seenId, n)
			if #toCollapse > 0 then
				for j = #toCollapse, 1, -1 do
					FD.Try(C_CurrencyInfo.ExpandCurrencyList, toCollapse[j], false)
				end
				path = "C_CurrencyInfo + ExpandCurrencyList"
			else
				path = "C_CurrencyInfo"
			end
			if not okScan then error(scanErr, 0) end
			diag.listSize = n
		end
	end

	-- backpack currencies (table return on newer clients, tuple on classic)
	if type(C_CurrencyInfo) == "table" and C_CurrencyInfo.GetBackpackCurrencyInfo then
		local bp = 0
		for i = 1, 12 do
			local name, qty, cid = FD.Try(C_CurrencyInfo.GetBackpackCurrencyInfo, i)
			if type(name) == "table" then
				cid = FD.Num(name.currencyTypesID) or FD.Num(name.currencyID)
				qty = name.quantity or name.count
				name = name.name
			end
			name = FD.Str(name)
			if not name then break end
			bp = bp + 1
			local entry = { name = name, count = FD.Num(qty) or 0 }
			if cid then entry.id = cid end
			AddEntry(list, seenId, entry)
		end
		diag.backpackCount = bp
		path = path and (path .. " + GetBackpackCurrencyInfo") or "GetBackpackCurrencyInfo"
	end

	-- Bounded ID probes: full 1..LOOP_MAX discovery once per session; subsequent snapshots
	-- only re-query PROBE_IDS + IDs that actually existed on this client.
	local probed = {}
	local getInfo = type(C_CurrencyInfo) == "table" and C_CurrencyInfo.GetCurrencyInfo or nil
	local getBasic = type(C_CurrencyInfo) == "table" and C_CurrencyInfo.GetBasicCurrencyInfo or nil
	if getInfo or getBasic then
		local function ProbeOne(id)
			if probed[id] ~= nil then return end
			local info = getInfo and FD.Try(getInfo, id) or nil
			if type(info) ~= "table" and getBasic then
				info = FD.Try(getBasic, id)
			end
			if type(info) ~= "table" then return end
			local qty = FD.Num(info.quantity) or FD.Num(info.count) or 0
			probed[id] = qty
			if knownProbeIds then knownProbeIds[id] = true end
			local nm = FD.Str(info.name)
			if nm and not seenId[id] and (info.discovered ~= false or qty > 0) then
				AddEntry(list, seenId, {
					id = id,
					name = nm,
					count = qty,
					max = FD.Num(info.maxQuantity),
				})
			end
		end

		if not sweptProbeIds then
			knownProbeIds = {}
			for i = 1, #PROBE_IDS do ProbeOne(PROBE_IDS[i]) end
			for id = 1, LOOP_MAX do ProbeOne(id) end
			sweptProbeIds = true
		else
			for i = 1, #PROBE_IDS do ProbeOne(PROBE_IDS[i]) end
			if knownProbeIds then
				for id in pairs(knownProbeIds) do ProbeOne(id) end
			end
		end
	end
	if next(probed) then diag.probed = probed end

	-- legacy globals as pseudo-currencies (negative ids keep them collision-free)
	local legacy = {}
	local legacyDefs = {
		{ "Honor", GetHonorCurrency, -1 },
		{ "Arena Points", GetArenaCurrency, -2 },
		{ "Honorable Kills", GetHonorableKills, -3 },
	}
	for i = 1, #legacyDefs do
		local l = legacyDefs[i]
		if type(l[2]) == "function" then
			local v = FD.Num(FD.Try(l[2]))
			if v ~= nil then
				legacy[l[1]] = v
				AddEntry(list, seenId, { id = l[3], name = l[1], count = v })
			end
		end
	end
	if next(legacy) then diag.legacy = legacy end

	FD.Mark("currency", path or "none")
	return { list = list, diag = diag }
end

FD.RegisterCollector("currency", Currency, { order = 130 })
