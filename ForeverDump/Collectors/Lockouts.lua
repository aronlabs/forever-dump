-- lockouts: saved instances + world bosses, always written with diag counts.
-- RequestRaidInfo is async; PLAYER_ENTERING_WORLD already kicks it on zone load,
-- so Lockouts only re-requests at most once per 300s to avoid cascading double-snapshots.
local ADDON, FD = ...

local RAID_REQ_INTERVAL = 300
local LAST_RAID_REQ = nil

local function Lockouts()
	local inCombat = (UnitAffectingCombat and UnitAffectingCombat("player") == true)
	local now = FD.Num(FD.Try(GetTime)) or 0
	if type(RequestRaidInfo) == "function" and not inCombat
		and (not LAST_RAID_REQ or (now - LAST_RAID_REQ) >= RAID_REQ_INTERVAL) then
		FD.Try(RequestRaidInfo)
		LAST_RAID_REQ = now
	end

	local out = {}
	local diag = {}
	local hasInstances, hasWorldBosses = false, false

	-- primary: GetNumSavedInstances / GetSavedInstanceInfo(i)
	if type(GetNumSavedInstances) == "function" and type(GetSavedInstanceInfo) == "function" then
		local n = FD.Num(FD.Call(GetNumSavedInstances)) or 0
		diag.numSaved = n
		for i = 1, n do
			-- Real return order: name, id, reset, difficulty, locked, extended,
			-- instanceIDMostSig, isRaid, maxPlayers, difficultyName, numEncounters, encounterProgress
			local name, id, reset, _, locked, extended, _, _, _, _, numEnc, prog =
				FD.Try(GetSavedInstanceInfo, i)
			name = FD.Str(name)
			if not name then break end
			local e = { name = name, type = "instance" }
			FD.Put(e, "id", FD.Num(id))
			FD.Put(e, "remaining", FD.Num(reset))
			if locked ~= nil and not FD.IsSecret(locked) then e.locked = (locked == true or locked == 1) end
			if extended ~= nil and not FD.IsSecret(extended) then e.extended = (extended == true or extended == 1) end
			local totalBosses = FD.Num(numEnc)
			if totalBosses and totalBosses > 0 then
				e.bosses = { total = totalBosses, done = FD.Num(prog) or 0 }
			end
			out[#out + 1] = e
			hasInstances = true
		end
	end

	-- world bosses: GetSavedWorldBossInfo(i) returns (name, worldBossID, reset) on real clients
	-- (accepts 2-return fallback (name, reset) gracefully).
	if type(GetNumSavedWorldBosses) == "function" and type(GetSavedWorldBossInfo) == "function" then
		local m = FD.Num(FD.Call(GetNumSavedWorldBosses)) or 0
		diag.numWorldBosses = m
		for i = 1, m do
			local name, r2, r3 = FD.Try(GetSavedWorldBossInfo, i)
			name = FD.Str(name)
			if not name then break end
			local e = { name = name, type = "worldboss" }
			if r3 ~= nil then
				FD.Put(e, "id", FD.Num(r2))
				FD.Put(e, "remaining", FD.Num(r3))
			else
				FD.Put(e, "remaining", FD.Num(r2))
			end
			out[#out + 1] = e
			hasWorldBosses = true
		end
	end

	if hasInstances and hasWorldBosses then
		FD.Mark("lockouts", "GetNumSavedInstances/GetSavedInstanceInfo + world bosses")
	elseif hasInstances then
		FD.Mark("lockouts", "GetNumSavedInstances/GetSavedInstanceInfo")
	elseif hasWorldBosses then
		FD.Mark("lockouts", "GetNumSavedWorldBosses/GetSavedWorldBossInfo")
	else
		FD.Mark("lockouts", "none saved")
	end
	return { list = out, diag = diag }
end

FD.RegisterCollector("lockouts", Lockouts, { order = 180 })
