-- quests: SPEC section `quests = {log, completed, completedCount, logCount, logMax, partial}`.
-- Never mutates the quest log UI (no ExpandAllHeaders/CollapseAllHeaders); `numQuests`
-- (2nd return of GetNumQuestLogEntries) is ground truth and flags `partial = true` when
-- collapsed headers hide quests.
local ADDON, FD = ...

local FREQUENCY_NAMES = { [1] = "Daily", [2] = "Weekly" }

local function RewardMoney(questID)
	if C_QuestLog and C_QuestLog.GetQuestLogRewardMoney then
		return FD.Num(FD.Try(C_QuestLog.GetQuestLogRewardMoney, questID))
	end
	return FD.Num(FD.Try(GetQuestLogRewardMoney, questID))
end

local function RewardXP(questID)
	if C_QuestLog and C_QuestLog.GetQuestLogRewardXP then
		return FD.Num(FD.Try(C_QuestLog.GetQuestLogRewardXP, questID))
	end
	return FD.Num(FD.Try(GetQuestLogRewardXP, questID))
end

local function Objectives(questID)
	local objs = nil
	if C_QuestLog and C_QuestLog.GetQuestObjectives then
		objs = FD.Try(C_QuestLog.GetQuestObjectives, questID)
	end
	if type(objs) ~= "table" then return nil end
	local out = {}
	for i = 1, #objs do
		local obj = objs[i]
		if type(obj) == "table" then
			local e = {}
			FD.Put(e, "text", FD.Str(obj.text) or FD.Str(obj.objectiveText))
			FD.Put(e, "have", FD.Num(obj.numFulfilled or obj.numComplete))
			FD.Put(e, "need", FD.Num(obj.numRequired))
			if obj.finished ~= nil and not FD.IsSecret(obj.finished) then
				e.done = (obj.finished == true or obj.finished == 1)
			end
			if next(e) then out[#out + 1] = e end
		end
	end
	return #out > 0 and out or nil
end

local function QuestTag(questID, info)
	-- Prefer the human-readable tagName; non-default frequency (> 0) as fallback.
	-- Enum.QuestFrequency.Default == 0 is normal and must NOT emit tag = "0".
	if C_QuestLog and C_QuestLog.GetQuestTagInfo then
		local tag = FD.Try(C_QuestLog.GetQuestTagInfo, questID)
		if type(tag) == "table" then
			local tn = FD.Str(tag.tagName)
			if tn then return tn end
			local tid = FD.Num(tag.tagID)
			if tid and tid > 0 then return tostring(tid) end
		end
	end
	local freq = info and FD.Num(info.frequency)
	if freq and freq > 0 then
		return FREQUENCY_NAMES[freq] or tostring(freq)
	end
	return nil
end

local function EntryFromRow(info)
	local questID = FD.Num(info.questID) or FD.Num(info.questId)
	if not questID then return nil end
	local entry = { questId = questID }
	FD.Put(entry, "title", FD.Str(info.title))
	FD.Put(entry, "level", FD.Num(info.level))
	FD.Put(entry, "zone", FD.Str(info.area))
	FD.Put(entry, "suggestedGroup", FD.Num(info.suggestedGroup))

	if C_QuestLog and C_QuestLog.IsComplete then
		local c = FD.Try(C_QuestLog.IsComplete, questID)
		if c ~= nil and not FD.IsSecret(c) then entry.isComplete = (c == true or c == 1) end
	end
	if C_QuestLog and C_QuestLog.IsFailed then
		local f = FD.Try(C_QuestLog.IsFailed, questID)
		if f ~= nil and not FD.IsSecret(f) then entry.isFailed = (f == true or f == 1) end
	end

	entry.objectives = Objectives(questID)
	entry.tag = QuestTag(questID, info)

	local money = RewardMoney(questID)
	if money then entry.rewardMoney = money end
	local xp = RewardXP(questID)
	if xp then entry.rewardXp = xp end
	return entry
end

-- one pass over the visible rows; returns log table + count of quest rows
local function Scan(n)
	local log, questRows, lastHeader = {}, 0, nil
	if not (C_QuestLog and C_QuestLog.GetInfo) then
		return log, 0
	end
	for i = 1, n do
		local info = FD.Call(C_QuestLog.GetInfo, i)
		if type(info) ~= "table" then break end
		if info.isHeader then
			local title = FD.Str(info.title)
			lastHeader = title
			local collapsed = not FD.IsSecret(info.isCollapsed)
				and (info.isCollapsed == true or info.isCollapsed == 1)
			log[#log + 1] = { isHeader = true, title = title, isCollapsed = collapsed or nil }
		else
			local entry = EntryFromRow(info)
			if entry then
				-- zone fallback: most recent header title (GetInfo has no `area`)
				if not entry.zone and lastHeader then entry.zone = lastHeader end
				log[#log + 1] = entry
				questRows = questRows + 1
			end
		end
	end
	return log, questRows
end

local function Quests()
	local n, n2 = nil, nil
	if C_QuestLog and C_QuestLog.GetNumQuestLogEntries then
		n, n2 = FD.Call(C_QuestLog.GetNumQuestLogEntries)
		n, n2 = FD.Num(n), FD.Num(n2)
	end
	if not n and GetNumQuestLogEntries then
		n, n2 = FD.Call(GetNumQuestLogEntries)
		n, n2 = FD.Num(n), FD.Num(n2)
	end

	local db = FD.CharDB()
	local previous = type(db) == "table" and db.quests or nil

	local out = { log = {}, logCount = 0, partial = false }

	-- completed list: only overwrite from a successful API call (item 2)
	local completed = nil
	if C_QuestLog and C_QuestLog.GetAllCompletedQuestIDs then
		local done = FD.Try(C_QuestLog.GetAllCompletedQuestIDs)
		if type(done) == "table" then
			completed = {}
			for i = 1, #done do
				local qid = FD.Num(done[i])
				if qid then completed[#completed + 1] = qid end
			end
		end
	end
	if not completed and type(previous) == "table" and type(previous.completed) == "table" then
		completed = previous.completed
	end
	if completed then
		out.completed = completed
		out.completedCount = #completed
	end

	FD.Mark("quests", "C_QuestLog (questID, IsComplete, finished, frequency)")

	if not n or n == 0 then
		if type(previous) == "table" then
			if FD.Num(previous.logMax) then out.logMax = previous.logMax end
		end
		return out
	end

	local log, questRows = Scan(n)

	out.log = log
	out.logCount = n2 or questRows
	out.partial = (n2 ~= nil and questRows < n2) and true or false

	local maxQ = FD.Num(FD.Try(C_QuestLog and C_QuestLog.GetMaxNumQuestsCanAccept))
		or FD.Num(FD.Try(GetMaxQuestLogEntries))
	if maxQ then out.logMax = maxQ end

	return out
end

FD.RegisterCollector("quests", Quests, { order = 70 })
