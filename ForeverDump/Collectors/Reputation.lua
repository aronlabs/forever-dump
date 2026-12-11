-- reputation: SPEC entries {factionId, name, standing, standingId, value, min, max,
-- isHeader, atWar}. Scans once first; only expands/rescans/restores collapsed headers
-- when a collapsed header is actually present and out of combat.
local ADDON, FD = ...

local function StandingLabel(id)
	if not id then return nil end
	local label = _G["FACTION_STANDING_LABEL" .. tostring(id)]
	return FD.Str(label)
end

local function PopulateStanding(e, sid, val, minV, maxV)
	if sid then
		e.standingId = sid
		local lbl = StandingLabel(sid)
		if lbl then e.standing = lbl end
	end
	FD.Put(e, "value", val)
	FD.Put(e, "min", minV)
	FD.Put(e, "max", maxV)
end

-- Single pass over the faction list; returns entries + whether any collapsed header was seen.
local function ScanC(n)
	local out, anyCollapsed = {}, false
	for i = 1, n do
		local d = FD.Call(C_Reputation.GetFactionDataByIndex, i)
		if type(d) ~= "table" then break end
		local e = {}
		local fid = FD.Num(d.factionID)
		local sid = FD.Num(d.reaction)
		if d.isHeader then
			e.isHeader = true
			e.factionId = (fid and fid > 0 and fid) or -i
			if d.isCollapsed then anyCollapsed = true end
			if d.isHeaderWithRep and sid then
				PopulateStanding(e, sid, FD.Num(d.currentStanding),
					FD.Num(d.currentReactionThreshold), FD.Num(d.nextReactionThreshold))
			end
		else
			e.factionId = (fid and fid > 0 and fid) or -i
			PopulateStanding(e, sid, FD.Num(d.currentStanding),
				FD.Num(d.currentReactionThreshold), FD.Num(d.nextReactionThreshold))
			if d.atWarWith ~= nil and not FD.IsSecret(d.atWarWith) then
				e.atWar = d.atWarWith == true
			end
		end
		FD.Put(e, "name", FD.Str(d.name))
		out[#out + 1] = e
	end
	return out, anyCollapsed
end

local function FromCReputation()
	if not (type(C_Reputation) == "table" and C_Reputation.GetNumFactions
		and C_Reputation.GetFactionDataByIndex) then
		return nil
	end
	local n = FD.Num(FD.Call(C_Reputation.GetNumFactions))
	if not n or n == 0 then return nil end

	-- Fast single pass when no headers are collapsed (common case).
	local out, anyCollapsed = ScanC(n)
	local canMutate = anyCollapsed
		and C_Reputation.ExpandFactionHeader
		and not (InCombatLockdown and InCombatLockdown())
		and not (UnitAffectingCombat and UnitAffectingCombat("player") == true)

	if canMutate then
		local opened, tried, guard = {}, {}, 0
		while guard < 40 do
			guard = guard + 1
			local expanded = false
			local count = FD.Num(FD.Try(C_Reputation.GetNumFactions)) or 0
			for i = 1, count do
				local d = FD.Try(C_Reputation.GetFactionDataByIndex, i)
				if type(d) == "table" and d.isHeader and d.isCollapsed then
					local nm = FD.Str(d.name)
					local key = nm or tostring(i)
					if not tried[key] then
						tried[key] = true
						FD.Try(C_Reputation.ExpandFactionHeader, i)
						if nm then opened[#opened + 1] = nm end
						expanded = true
						break
					end
				end
			end
			if not expanded then break end
		end
		if #opened > 0 then
			n = FD.Num(FD.Try(C_Reputation.GetNumFactions)) or n
			local okScan, rescanned = pcall(ScanC, n)
			if C_Reputation.CollapseFactionHeader then
				for j = #opened, 1, -1 do
					local want = opened[j]
					local total = FD.Num(FD.Try(C_Reputation.GetNumFactions)) or 0
					for i = total, 1, -1 do
						local d = FD.Try(C_Reputation.GetFactionDataByIndex, i)
						if type(d) == "table" and d.isHeader and d.isCollapsed ~= true
							and d.name == want then
							FD.Try(C_Reputation.CollapseFactionHeader, i)
							break
						end
					end
				end
			end
			if not okScan then error(rescanned, 0) end
			out = rescanned
			if #out == 0 then return nil end
			FD.Mark("reputation", "C_Reputation + ExpandFactionHeader/CollapseFactionHeader")
			return out
		end
	end

	if #out == 0 then return nil end
	FD.Mark("reputation", "C_Reputation.GetFactionDataByIndex")
	return out
end

local function FromGlobals()
	if type(GetNumFactions) ~= "function" or type(GetFactionInfo) ~= "function" then return nil end
	local n = FD.Num(FD.Call(GetNumFactions))
	if not n or n == 0 then return nil end
	local out = {}
	for i = 1, n do
		-- Real classic GetFactionInfo order:
		-- name(1), description(2), standingID(3), barMin(4), barMax(5), barValue(6),
		-- atWarWith(7), canToggleAtWar(8), isHeader(9), isCollapsed(10), hasRep(11),
		-- isWatched(12), isChild(13), factionID(14)
		local name, _, standingID, barMin, barMax, barValue, atWarWith, _, isHeader, _, hasRep, _, _, factionID =
			FD.Try(GetFactionInfo, i)
		name = FD.Str(name)
		if not name then break end
		local fid = FD.Num(factionID)
		local header = (isHeader == true or isHeader == 1)
		local e = {
			factionId = (fid and fid > 0 and fid) or -i,
			name = name,
			isHeader = header,
		}
		if not header then
			e.atWar = (atWarWith == true or atWarWith == 1)
		end
		if not header or hasRep == true or hasRep == 1 then
			PopulateStanding(e, FD.Num(standingID), FD.Num(barValue), FD.Num(barMin), FD.Num(barMax))
		end
		out[#out + 1] = e
	end
	if #out == 0 then return nil end
	FD.Mark("reputation", "classic GetFactionInfo")
	return out
end

local function Reputation()
	return FromCReputation() or FromGlobals()
end

FD.RegisterCollector("reputation", Reputation, { order = 120 })
