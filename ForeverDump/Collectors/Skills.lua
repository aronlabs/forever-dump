-- skills: SPEC section `skills` = flat array of {name, category, rank, maxRank,
-- modifier, isProfession}. C_SkillInfo is the Forever API; classic globals as guarded
-- fallback.
local ADDON, FD = ...

local function ProfessionInfo()
	-- { [name] = modifier } for each profession line.
	-- Capture all 6 slots explicitly (never `{ GetProfessions() }` with `#`, which
	-- breaks in Lua 5.1 when any primary/secondary slot is nil!).
	local mods = {}
	if type(GetProfessions) ~= "function" or type(GetProfessionInfo) ~= "function" then
		return mods
	end
	local p1, p2, p3, p4, p5, p6 = FD.Try(GetProfessions)
	local slots = { p1, p2, p3, p4, p5, p6 }
	for i = 1, 6 do
		local idx = FD.Num(slots[i])
		if idx then
			-- name, icon, rank, maxRank, numAbilities, spelloffset, skillLine, skillModifier
			local pname, _, _, _, _, _, _, modifier = FD.Try(GetProfessionInfo, idx)
			pname = FD.Str(pname)
			if pname then
				mods[pname] = FD.Num(modifier) or 0
			end
		end
	end
	return mods
end

local function ScanSkillLines(lines, mods)
	local out, anyCollapsed, category = {}, false, nil
	for i = 1, lines do
		local d = FD.Call(C_SkillInfo.GetSkillLineInfo, i)
		if type(d) ~= "table" then break end
		local name = FD.Str(d.name)
		if name then
			if d.isHeader then
				category = name
				out[#out + 1] = { name = name, isHeader = true, category = category }
			else
				local entry = { name = name }
				if category then entry.category = category end
				FD.Put(entry, "rank", FD.Num(d.rank))
				FD.Put(entry, "maxRank", FD.Num(d.maxRank))
				local mod = mods[name]
				if mod ~= nil then
					entry.modifier = mod
					entry.isProfession = true
				end
				out[#out + 1] = entry
			end
			if d.isCollapsed then anyCollapsed = true end
		end
	end
	return out, anyCollapsed
end

local function FromCSkillInfo(mods)
	if not (type(C_SkillInfo) == "table" and C_SkillInfo.GetNumSkillLines
		and C_SkillInfo.GetSkillLineInfo) then
		return nil
	end
	local n = FD.Num(FD.Call(C_SkillInfo.GetNumSkillLines))
	if not n or n == 0 then return nil end

	local out, anyCollapsed = ScanSkillLines(n, mods)
	local canMutate = anyCollapsed
		and C_SkillInfo.ExpandSkillHeader
		and not (InCombatLockdown and InCombatLockdown())
		and not (UnitAffectingCombat and UnitAffectingCombat("player") == true)

	if canMutate then
		-- back to front: expanding adds lines and shifts later indices (Questie pattern)
		local opened = {}
		for i = n, 1, -1 do
			local d = FD.Try(C_SkillInfo.GetSkillLineInfo, i)
			if type(d) == "table" and d.isHeader and d.isCollapsed then
				FD.Try(C_SkillInfo.ExpandSkillHeader, i)
				opened[#opened + 1] = { index = i, name = FD.Str(d.name) }
			end
		end
		if #opened > 0 then
			local nNow = FD.Num(FD.Try(C_SkillInfo.GetNumSkillLines))
			if nNow and nNow > n then n = nNow end
			local okScan, rescanned = pcall(ScanSkillLines, n, mods)
			local collapse = C_SkillInfo.CollapseSkillHeader or CollapseSkillHeader
			if collapse then
				for j = #opened, 1, -1 do
					FD.Try(collapse, opened[j].index)
				end
				FD.Mark("skills", "C_SkillInfo + ExpandSkillHeader(index)/CollapseSkillHeader")
			elseif FD.AddError then
				FD.Mark("skills", "C_SkillInfo (no CollapseSkillHeader)")
				FD.AddError("skills", "skillsHeadersLeftExpanded")
			else
				FD.Mark("skills", "C_SkillInfo + ExpandSkillHeader(index)")
			end
			if not okScan then error(rescanned, 0) end
			out = rescanned
		else
			FD.Mark("skills", "C_SkillInfo")
		end
	else
		FD.Mark("skills", "C_SkillInfo")
	end
	if #out == 0 then return nil end
	return out
end

local function FromGlobals(mods)
	if type(GetNumSkillLines) ~= "function" or type(GetSkillLineInfo) ~= "function" then return nil end
	local n = FD.Num(FD.Call(GetNumSkillLines))
	if not n or n == 0 then return nil end
	local out, category = {}, nil
	for i = 1, n do
		-- name(1), isHeader(2), isExpanded(3), skillRank(4), numTempPoints(5), skillModifier(6), skillMaxRank(7)
		local name, isHeader, _, rank, _, skillMod, maxRank = FD.Try(GetSkillLineInfo, i)
		name = FD.Str(name)
		if not name then break end
		if isHeader == true or isHeader == 1 then
			category = name
			out[#out + 1] = { name = name, isHeader = true, category = category }
		else
			local entry = { name = name }
			if category then entry.category = category end
			FD.Put(entry, "rank", FD.Num(rank))
			FD.Put(entry, "maxRank", FD.Num(maxRank))
			local mod = mods[name]
			if mod ~= nil then
				entry.modifier = mod
				entry.isProfession = true
			else
				local sm = FD.Num(skillMod)
				if sm and sm ~= 0 then entry.modifier = sm end
			end
			out[#out + 1] = entry
		end
	end
	if #out == 0 then return nil end
	FD.Mark("skills", "classic GetSkillLineInfo")
	return out
end

local function Skills()
	local mods = ProfessionInfo()
	return FromCSkillInfo(mods) or FromGlobals(mods)
end

FD.RegisterCollector("skills", Skills, { order = 100 })
