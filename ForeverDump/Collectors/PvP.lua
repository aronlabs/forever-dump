-- pvp: lifetime/session/yesterday HKs & DKs, classic PvP rank + progress,
-- honor level, and rated bracket records. Inspired by WoWState (MIT, Brian
-- Sunter, https://github.com/briansunter/wow-state).
local ADDON, FD = ...

local PVP_BRACKET_IDS = { 1, 2, 3, 4, 7, 9 }
local PVP_BRACKET_NAMES = {
	[1] = "2v2",
	[2] = "3v3",
	[3] = "5v5",
	[4] = "RBG",
	[7] = "Solo Shuffle",
	[9] = "Battleground Blitz",
}

local function PvP()
	local out = {}

	local hk, dk, highRank = FD.Try(GetPVPLifetimeStats)
	FD.Put(out, "honorableKills", FD.Num(hk))
	FD.Put(out, "dishonorableKills", FD.Num(dk))
	FD.Put(out, "highestRank", FD.Num(highRank))

	local sHK, sDK = FD.Try(GetPVPSessionStats)
	FD.Put(out, "sessionHK", FD.Num(sHK))
	FD.Put(out, "sessionDK", FD.Num(sDK))

	local yHK, yDK, yContrib = FD.Try(GetPVPYesterdayStats)
	FD.Put(out, "yesterdayHK", FD.Num(yHK))
	FD.Put(out, "yesterdayDK", FD.Num(yDK))
	FD.Put(out, "yesterdayContribution", FD.Num(yContrib))

	local rank = FD.Num(FD.Try(UnitPVPRank, "player"))
	if rank and rank > 0 then
		local rName, rNum = FD.Try(GetPVPRankInfo, rank)
		FD.Put(out, "rankName", FD.Str(rName))
		FD.Put(out, "rankNumber", FD.Num(rNum))
	end

	FD.Put(out, "rankProgress", FD.Num(FD.Try(GetPVPRankProgress)))
	FD.Put(out, "honorLevel", FD.Num(FD.Try(UnitHonorLevel, "player")))
	FD.Put(out, "honor", FD.Num(FD.Try(UnitHonor, "player")))
	FD.Put(out, "honorMax", FD.Num(FD.Try(UnitHonorMax, "player")))

	if type(GetPersonalRatedInfo) == "function" then
		local brackets = {}
		for i = 1, #PVP_BRACKET_IDS do
			local bracket = PVP_BRACKET_IDS[i]
			local rating, seasonBest, weeklyBest, seasonPlayed, seasonWon, weeklyPlayed, weeklyWon =
				FD.Try(GetPersonalRatedInfo, bracket)
			local rNum, spNum = FD.Num(rating), FD.Num(seasonPlayed)
			if (rNum and rNum > 0) or (spNum and spNum > 0) then
				local entry = {
					bracket = bracket,
					bracketName = PVP_BRACKET_NAMES[bracket],
				}
				FD.Put(entry, "rating", rNum)
				FD.Put(entry, "seasonBest", FD.Num(seasonBest))
				FD.Put(entry, "weeklyBest", FD.Num(weeklyBest))
				FD.Put(entry, "seasonPlayed", spNum)
				FD.Put(entry, "seasonWon", FD.Num(seasonWon))
				FD.Put(entry, "weeklyPlayed", FD.Num(weeklyPlayed))
				FD.Put(entry, "weeklyWon", FD.Num(weeklyWon))
				brackets[#brackets + 1] = entry
			end
		end
		if #brackets > 0 then out.ratedBrackets = brackets end
	end

	if next(out) == nil then return nil end
	FD.Mark("pvp", "GetPVP*Stats + UnitPVPRank")
	return out
end

FD.RegisterCollector("pvp", PvP, { order = 22 })
