-- api probe: which client APIs exist; runs ONCE per session (item 9).
local ADDON, FD = ...

local NAMESPACES = {
	"C_Item", "C_Container", "C_Bank", "C_QuestLog", "C_SpellBook", "C_Spell",
	"C_SkillInfo", "C_TradeSkillUI", "C_Reputation", "C_CurrencyInfo",
	"C_ActionBar", "C_UnitAuras", "C_Map", "C_TaxiMap", "C_MountJournal",
	"C_PetJournal", "C_ToyBox", "C_AchievementInfo", "C_AddOns", "C_FriendList",
	"C_BattleNet", "C_PlayerInfo", "C_UnitPowers", "C_PartyInfo", "C_VersionCheck",
}

local GLOBALS = {
	"UnitName", "UnitLevel", "UnitXP", "UnitXPMax", "UnitHealth", "UnitHealthMax",
	"UnitPower", "UnitPowerMax", "UnitPowerType", "UnitAffectingCombat", "UnitStat",
	"UnitArmor", "UnitAttackPower", "GetCritChance", "GetRangedCritChance",
	"GetSpellCritChance", "GetHaste", "GetCombatRating", "GetAverageItemLevel",
	"GetMoney", "GetZoneText", "GetSubZoneText", "GetBindLocation", "IsResting",
	"GetXPExhaustion", "GetGuildInfo", "GetGuildRosterMOTD", "GetGuildRosterInfo",
	"GetNumGuildMembers", "RequestTimePlayed", "GetNumQuestLogEntries",
	"GetQuestLogRewardMoney", "GetQuestLogRewardXP", "GetInboxNumItems",
	"GetInboxHeaderInfo", "GetInboxItem", "GetInboxItemLink", "GetNumMacros",
	"GetMacroInfo", "GetActionInfo", "GetActionText", "GetActionCooldown",
	"GetNumSavedInstances", "GetSavedInstanceInfo", "RequestRaidInfo",
	"GetNumTaxiNodes", "GetTaxiNodeName", "GetTaxiNodeStatus", "TaxiNodeGetType",
	"GetNumSkillLines", "GetSkillLineInfo", "GetProfessions", "GetProfessionInfo",
	"GetNumTitles", "GetTitleName", "IsTitleKnown", "GetNumAchievements",
	"GetAchievementInfo", "GetItemInfo", "GetItemBonus", "GetInventoryItemLink",
	"GetInventoryItemDurability", "GetInventoryItemCount", "GetCoinTexture",
	"GetContainerItemInfo", "GetContainerItemLink", "GetContainerNumSlots",
	"GetKeyRingSize", "GetNumFactions", "GetFactionInfo", "GetServerTime",
	"GetBuildInfo", "GetRealmName", "GetTime", "GetNumGroupMembers", "IsInRaid",
	"GetNumBindings", "GetBinding", "GetBindingKey", "issecretvalue", "GetClassInfo",
}

local ENUMS = {
	"BagIndex", "BankType", "SpellBookSpellBank", "SpellBookItemType",
	"AddOnEnableState",
}

local PATTERNS = { "talent", "spec", "trait", "glyph", "rune", "perk", "mastery",
	"hero", "build", "loadout", "ascension", "forever" }
local PROBE_CAP = 600

local function MatchesPattern(lower)
	for i = 1, #PATTERNS do
		if string.find(lower, PATTERNS[i], 1, true) then return true end
	end
	return false
end

local done = false

local function ApiProbe()
	local ad = FD.AccountDB()
	local version, build, date, toc = FD.Call(GetBuildInfo)
	local curBuild = FD.Num(build)
	-- Skip re-scanning _G if already probed for this client build (survives /reload).
	if (done or (type(ad.apiProbe) == "table" and type(ad.apiProbe.client) == "table"
		and curBuild and ad.apiProbe.client.build == curBuild
		and type(ad.apiProbe.namespaceNames) == "table"))
		and type(ad.apiProbe) == "table" then
		done = true
		return ad.apiProbe
	end

	local out = { namespaces = {}, globals = {}, enums = {} }
	for _, ns in ipairs(NAMESPACES) do
		local t = _G[ns]
		if type(t) == "table" then
			local members = {}
			for k, v in pairs(t) do
				if type(v) == "function" or type(v) == "number" or type(v) == "string" then
					members[#members + 1] = tostring(k)
				end
			end
			table.sort(members)
			out.namespaces[ns] = members
		end
	end
	for _, g in ipairs(GLOBALS) do
		local v = _G[g]
		if v ~= nil then
			out.globals[g] = type(v)
		end
	end
	if type(Enum) == "table" then
		for _, e in ipairs(ENUMS) do
			local t = Enum[e]
			if type(t) == "table" then
				local members = {}
				for k in pairs(t) do members[#members + 1] = tostring(k) end
				table.sort(members)
				out.enums[e] = members
			end
		end
	end

	-- build info is part of the probe so Finalize can reuse it.
	if version then
		out.client = {
			version = tostring(version),
			build = curBuild,
			date = date and tostring(date) or nil,
			toc = toc and tostring(toc) or nil,
		}
	end
	out.hasIsSecretValue = (type(issecretvalue) == "function") or nil
	out.locale = FD.Str(FD.Try(GetLocale)) or nil

	-- Single pass over _G collects both talent-ish names and C_* namespaces.
	local talentish, nFound = {}, 0
	local nsNames = {}
	for name, v in pairs(_G) do
		if type(name) == "string" then
			local t = type(v)
			if t == "table" and name:sub(1, 2) == "C_" then
				nsNames[#nsNames + 1] = name
			end
			if (t == "function" or t == "table") and nFound < PROBE_CAP and MatchesPattern(name:lower()) then
				nFound = nFound + 1
				talentish[name] = t
			end
		end
	end
	out.talentish = talentish

	table.sort(nsNames)
	local nsCounts, nsMembers = {}, {}
	for i = 1, math.min(#nsNames, PROBE_CAP) do
		local ns = nsNames[i]
		local tbl = _G[ns]
		local count = 0
		for _ in pairs(tbl) do count = count + 1 end
		nsCounts[ns] = count
		if MatchesPattern(ns:lower()) then
			local list = {}
			for k in pairs(tbl) do list[#list + 1] = tostring(k) end
			table.sort(list)
			nsMembers[ns] = list
		end
	end
	out.namespaceNames = nsCounts      -- {C_Item = 37, ...} sorted by the serializer
	out.namespaceMembers = nsMembers   -- full member list for keyword-matched namespaces

	done = true
	FD.Mark("apiProbe", "namespaced existence scan")
	return out
end

FD.RegisterCollector("apiProbe", ApiProbe, { order = 250, account = true })
