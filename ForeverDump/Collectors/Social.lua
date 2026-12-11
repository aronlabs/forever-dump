-- social: friends, ignore list, guild roster, party (items 40-42).
local ADDON, FD = ...

local function Friends()
	local list = {}
	if type(C_FriendList) == "table" and C_FriendList.GetNumFriends and C_FriendList.GetFriendInfoByIndex then
		local n = FD.Num(FD.Try(C_FriendList.GetNumFriends)) or 0
		for i = 1, n do
			local f = FD.Try(C_FriendList.GetFriendInfoByIndex, i)
			if type(f) == "table" then
				local e = {}
				FD.Put(e, "name", FD.Str(f.name))
				FD.Put(e, "level", FD.Num(f.level))
				FD.Put(e, "class", FD.Str(f.className))
				FD.Put(e, "zone", FD.Str(f.area))
				if f.connected == true then e.connected = true end
				if next(e) then list[#list + 1] = e end
			end
		end
		return list
	end
	if type(GetNumFriends) == "function" and type(GetFriendInfo) == "function" then
		local n = FD.Num(FD.Try(GetNumFriends)) or 0
		for i = 1, n do
			local name, level, cls, area, connected = FD.Try(GetFriendInfo, i)
			name = FD.Str(name)
			if name then
				local e = { name = name }
				FD.Put(e, "level", FD.Num(level))
				FD.Put(e, "class", FD.Str(cls))
				FD.Put(e, "zone", FD.Str(area))
				if connected == true or connected == 1 then e.connected = true end
				list[#list + 1] = e
			end
		end
	end
	return list
end

local function Ignores()
	local list = {}
	-- Real 16001/retail API: C_FriendList.GetNumIgnores() + C_FriendList.GetIgnoreName(i).
	-- Keep legacy/classic global GetNumIgnores / GetIgnoreName as fallback.
	local getNum = (type(C_FriendList) == "table" and (C_FriendList.GetNumIgnores or C_FriendList.GetNumIgnored))
		or GetNumIgnores or GetNumIgnored
	local getName = (type(C_FriendList) == "table" and C_FriendList.GetIgnoreName)
		or GetIgnoreName
	local getInfo = (type(C_FriendList) == "table" and C_FriendList.GetIgnoredInfo)
		or GetIgnoredInfo

	local n = getNum and FD.Num(FD.Try(getNum)) or 0
	if n == 0 then return list end

	for i = 1, n do
		local name = getName and FD.Str(FD.Try(getName, i)) or nil
		if not name and getInfo then
			local info = FD.Try(getInfo, i)
			if type(info) == "table" then
				name = FD.Str(info.name)
			else
				name = FD.Str(info)
			end
		end
		if name then list[#list + 1] = name end
	end
	return list
end

local function GuildRosterSummary()
	local total = FD.Num(FD.Try(GetNumGuildMembers)) or 0
	if total == 0 then return nil end
	local out = { total = total, online = 0 }
	for i = 1, total do
		-- name, rank, rankIndex, level, class, zone, note, officerNote, isOnline (item 41)
		local name, _, _, level, cls, _, _, _, isOnline = FD.Try(GetGuildRosterInfo, i)
		name = FD.Str(name)
		if not name then break end
		if isOnline == true or isOnline == 1 then out.online = out.online + 1 end
		if not out.sample then
			local sample = { name = name }
			FD.Put(sample, "level", FD.Num(level))
			FD.Put(sample, "class", FD.Str(cls))
			out.sample = sample
		end
	end
	return out
end

local function Party()
	local count = FD.Num(FD.Try(GetNumGroupMembers)) or 0
	if count == 0 then return nil end
	local inRaid = (type(IsInRaid) == "function" and FD.Try(IsInRaid) == true)
	local prefix = inRaid and "raid" or "party"
	local out = { inRaid = inRaid or nil }
	-- In a raid, raid1..raidN includes the player; in a party, GetNumGroupMembers()
	-- includes the player so party tokens only go up to party(count-1) (still allow
	-- party1..count if the client/stub exposes count party members).
	local limit = inRaid and count or math.max(1, count)
	for i = 1, limit do
		local unit = prefix .. i
		local name = FD.Str(FD.Try(UnitName, unit))
		if name then
			local hp = FD.Num(FD.Try(UnitHealth, unit))
			local hpm = FD.Num(FD.Try(UnitHealthMax, unit))
			local pct = (hp and hpm and hpm > 0) and math.floor(hp / hpm * 10000) / 100 or nil
			local _, clsToken = FD.Try(UnitClass, unit)
			out[#out + 1] = {
				name = name,
				level = FD.Num(FD.Try(UnitLevel, unit)),
				class = FD.Str(clsToken),
				hpPct = pct,
			}
		end
	end
	if not inRaid then
		local me = { self = true }
		FD.Put(me, "name", FD.Str(FD.Try(UnitName, "player")))
		FD.Put(me, "level", FD.Num(FD.Try(UnitLevel, "player")))
		local _, myClass = FD.Try(UnitClass, "player")
		FD.Put(me, "class", FD.Str(myClass))
		local hp = FD.Num(FD.Try(UnitHealth, "player"))
		local hpm = FD.Num(FD.Try(UnitHealthMax, "player"))
		if hp and hpm and hpm > 0 then me.hpPct = math.floor(hp / hpm * 10000) / 100 end
		out[#out + 1] = me
	end
	if #out == 0 then return nil end
	return out
end

local function Social()
	local out = {}
	local friends = Friends()
	if #friends > 0 then out.friends = friends end
	local ignores = Ignores()
	if #ignores > 0 then out.ignored = ignores end
	local bn = FD.Num(FD.Try(BNGetNumFriends)) or 0
	if bn > 0 then out.battletnetFriends = bn end
	local guild = GuildRosterSummary()
	if guild then out.guildRosterSummary = guild end
	local party = Party()
	if party then
		out.party = party
		FD.Mark("social.party", "GetNumGroupMembers + IsInRaid prefix")
	end
	FD.Mark("social", "C_FriendList.GetFriendInfoByIndex/GetIgnoreName/BNGetNumFriends")
	return out
end

FD.RegisterCollector("social", Social, { order = 170 })
