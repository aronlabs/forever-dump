-- identity: who the character is + quick numeric state.
local ADDON, FD = ...

-- RequestTimePlayed prints two chat lines per reply, so throttle to once per 600s.
local function RequestPlayed()
	local now = FD.Num(FD.Try(GetTime)) or 0
	if not FD.playedReqAt or now - FD.playedReqAt >= 600 then
		FD.playedReqAt = now
		if type(RequestTimePlayed) == "function" then
			FD.playedCache = nil
			FD.Try(RequestTimePlayed)
		end
	end
end

local function Identity()
	local out = {}

	FD.Put(out, "name", FD.Str(FD.Try(UnitName, "player")))
	FD.Put(out, "realm", FD.Str(FD.Try(GetRealmName)))
	FD.Put(out, "normalizedRealm", FD.Str(FD.Try(GetNormalizedRealmName)))
	FD.Put(out, "guid", FD.Str(FD.Try(GetPlayerGUID)) or FD.Str(FD.Try(UnitGUID, "player")))

	-- item 15: UnitClass/UnitRace return (localizedName, TOKEN); faction from UnitFactionGroup
	local classLocal, classToken = FD.Try(UnitClass, "player")
	FD.Put(out, "classLocal", FD.Str(classLocal))
	FD.Put(out, "class", FD.Str(classToken))
	local raceLocal, raceToken = FD.Try(UnitRace, "player")
	FD.Put(out, "raceLocal", FD.Str(raceLocal))
	FD.Put(out, "race", FD.Str(raceToken))
	FD.Put(out, "faction", FD.Str(FD.Try(UnitFactionGroup, "player")))
	FD.Put(out, "sex", FD.Num(FD.Try(UnitSex, "player")))

	local lvl = FD.Num(FD.Try(UnitLevel, "player"))
	FD.Put(out, "level", lvl)
	local xp = FD.Num(FD.Try(UnitXP, "player"))
	local xpMax = FD.Num(FD.Try(UnitXPMax, "player"))
	FD.Put(out, "xp", xp)
	FD.Put(out, "xpMax", xpMax)
	if xp and xpMax and xpMax > 0 then
		out.progressPct = math.floor(xp / xpMax * 10000) / 100
	end

	-- resting state: IsResting() is the boolean API on this client (reviewer item 15)
	local resting = FD.Try(IsResting)
	if resting ~= nil then out.resting = resting == true end
	local restXp = FD.Num(FD.Try(GetXPExhaustion))
	if restXp then out.restXp = restXp end

	FD.Put(out, "money", FD.Num(FD.Try(GetMoney)))
	FD.Put(out, "zone", FD.Str(FD.Try(GetZoneText)))
	FD.Put(out, "subzone", FD.Str(FD.Try(GetSubZoneText)))

	-- map position: try fields then GetXY() method (both shapes seen in the wild)
	local mapId = FD.Num(FD.Try(C_Map and C_Map.GetBestMapForUnit, "player"))
	if mapId then
		out.mapId = mapId
		local pos = FD.Try(C_Map and C_Map.GetPlayerMapPosition, mapId, "player")
		if type(pos) == "table" then
			local x, y = pos.x, pos.y
			if (x == nil or y == nil) and type(pos.GetXY) == "function" then
				x, y = FD.Try(pos.GetXY, pos)
			end
			x, y = FD.Num(x), FD.Num(y)
			if x and y then
				out.x = x
				out.y = y
				FD.Mark("identity.position", "C_Map.GetPlayerMapPosition")
			end
		end
	end

	-- bind location: GetBindLocation is the real API (reviewer item 12)
	FD.Put(out, "hearth", FD.Str(FD.Try(GetBindLocation)))

	-- guild: GetGuildInfo returns name, rankName, rankIndex (reviewer item 13)
	-- GetNumGuildMembers returns (total, numOnlineMaxLevel, numOnlineAndMobile) on modern clients.
	local gname, rankName, rankIndex = FD.Try(GetGuildInfo, "player")
	gname = FD.Str(gname)
	if gname then
		out.guild = { name = gname }
		FD.Put(out.guild, "rank", FD.Str(rankName))
		FD.Put(out.guild, "rankIndex", FD.Num(rankIndex))
		FD.Put(out.guild, "motd", FD.Str(FD.Try(GetGuildRosterMOTD)))
		local total, onlineMax, onlineAll = FD.Try(GetNumGuildMembers)
		FD.Put(out.guild, "members", FD.Num(total))
		FD.Put(out.guild, "online", FD.Num(onlineAll) or FD.Num(onlineMax))
		FD.Mark("identity.guild", "GetGuildInfo/GetGuildRosterMOTD")
	end

	-- played time from TIME_PLAYED_MSG (totalSeconds, secondsThisLevel); cache valid per level
	if type(FD.playedCache) == "table" and FD.playedCache.total then
		if not lvl or FD.playedCache.charLevel == nil or FD.playedCache.charLevel == lvl then
			out.played = { total = FD.playedCache.total, level = FD.playedCache.levelTime }
			FD.Mark("identity.played", "TIME_PLAYED_MSG")
		else
			RequestPlayed()
		end
	else
		RequestPlayed()
	end

	-- completed quests count from the quest section
	local db = FD.CharDB()
	if type(db.quests) == "table" then
		if type(db.quests.completed) == "table" then
			out.completedQuests = #db.quests.completed
		end
		if type(db.quests.log) == "table" then
			out.openQuests = FD.Num(db.quests.logCount) or #db.quests.log
		end
	end
	-- carry the combat aggregates forward so `progress` sees them even pre-Combat
	if type(db.combat) == "table" then
		local deaths = FD.Num(db.combat.deaths)
		if deaths then out.deaths = deaths end
		local kills = FD.Num(db.combat.killsTotal)
		if kills then out.kills = kills end
	end

	-- difficulty: GetInstanceInfo returns (name, instanceType, difficultyID, difficultyName, ...).
	-- Accept numeric 2nd return only as legacy/stub fallback when 3rd is nil.
	local _, instType, instDiff, instDiffName = FD.Try(GetInstanceInfo)
	local diff = FD.Num(instDiff)
		or FD.Num(instType)
		or FD.Num(FD.Try(GetDungeonDifficultyID))
		or FD.Num(FD.Try(GetDifficultyID))
		or FD.Num(FD.Try(GetRaidDifficultyID))
	if diff and diff > 0 then
		out.difficulty = diff
		local label = FD.Str(instDiffName) or FD.Str(FD.Try(GetDifficultyInfo, diff))
		if label then
			out.difficultyName = label
			FD.Mark("identity.difficulty", "GetInstanceInfo + GetDifficultyInfo(id)")
		else
			FD.Mark("identity.difficulty", "GetInstanceInfo")
		end
	end

	-- WTF folder key: UnitFullName("player") returns (name, realm) on real clients.
	if not FD.identityKey then
		local fullName, fullRealm = FD.Try(UnitFullName, "player")
		fullName = FD.Str(fullName)
		fullRealm = FD.Str(fullRealm)
		if fullName then
			if fullName:find("-", 1, true) then
				FD.identityKey = (fullName:gsub("%s+", ""))
			else
				local realm = fullRealm or out.normalizedRealm or out.realm
				FD.identityKey = realm and ((fullName .. "-" .. realm):gsub("%s+", "")) or (fullName:gsub("%s+", ""))
			end
			FD.Mark("identity.key", "UnitFullName")
		elseif out.name then
			local realm = out.normalizedRealm or out.realm or ""
			FD.identityKey = (out.name .. "-" .. realm):gsub("%s+", "")
			FD.Mark("identity.key", "UnitName-GetRealmName")
		end
	end
	FD.Mark("identity", "classic unit APIs")
	return out
end

FD.RegisterCollector("identity", Identity, { order = 10 })
