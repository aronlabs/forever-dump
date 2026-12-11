-- combat: aggregates derived from the event ring buffer. Uses monotonic event
-- sequence numbers so trimming never freezes the aggregate (item 10).
local ADDON, FD = ...

local moneyUnits = nil

local function GetMoneyUnits()
	if moneyUnits then return moneyUnits end
	local list = {}
	local defs = {
		{ _G.GOLD_AMOUNT, 10000 },
		{ _G.SILVER_AMOUNT, 100 },
		{ _G.COPPER_AMOUNT, 1 },
	}
	for i = 1, #defs do
		local fmt, mult = defs[i][1], defs[i][2]
		if type(fmt) == "string" then
			local word = fmt:match("(%S+)%s*$")
			if word and word ~= "%d" then
				list[#list + 1] = { word, mult }
			end
		end
	end
	if #list > 0 then moneyUnits = list end
	return list
end

local function ParseMoney(text)
	local total, matched = 0, false
	local units = GetMoneyUnits()
	for i = 1, #units do
		local word, mult = units[i][1], units[i][2]
		local raw = text:match("([%d,]+)%s*" .. word)
		if raw then
			local v = tonumber((raw:gsub(",", "")))
			if v then
				total = total + v * mult
				matched = true
			end
		end
	end
	if not matched then
		local g = text:match("([%d,]+)%s*[Gg]old")
		local s = text:match("([%d,]+)%s*[Ss]ilver")
		local c = text:match("([%d,]+)%s*[Cc]opper")
		if g then total = total + (tonumber((g:gsub(",", ""))) or 0) * 10000 end
		if s then total = total + (tonumber((s:gsub(",", ""))) or 0) * 100 end
		if c then total = total + (tonumber((c:gsub(",", ""))) or 0) end
	end
	return total
end

local function Combat()
	local db = FD.CharDB()
	local ev = db.events
	if not ev or #ev == 0 then return nil end

	local prev = type(db.combat) == "table" and db.combat or nil
	local lastSeq = prev and (FD.Num(prev.lastSeq) or 0) or 0
	local newest = ev[#ev]
	local newestSeq = newest and FD.Num(newest.n) or 0

	-- Fast O(1) path: if no new events arrived since the previous scan, return existing unchanged.
	if prev and newestSeq > 0 and newestSeq <= lastSeq then
		return nil
	end
	-- If eventSeq was reset below lastSeq (e.g. fresh DB), reset watermark.
	if newestSeq > 0 and newestSeq < lastSeq then
		lastSeq = 0
	end

	local agg = {
		kills = {},
		xp = prev and (FD.Num(prev.xp) or 0) or 0,
		money = prev and (FD.Num(prev.money) or 0) or 0,
		deaths = prev and (FD.Num(prev.deaths) or 0) or 0,
		lastSeq = lastSeq,
	}
	if prev and type(prev.kills) == "table" then
		for name, n in pairs(prev.kills) do
			agg.kills[name] = FD.Num(n) or 0
		end
	end

	-- Find the first unprocessed event from the tail (usually just a few events).
	local startIdx = #ev + 1
	for i = #ev, 1, -1 do
		local seq = FD.Num(ev[i].n)
		if seq and seq > agg.lastSeq then
			startIdx = i
		else
			break
		end
	end

	for i = startIdx, #ev do
		local e = ev[i]
		local seq = FD.Num(e.n)
		if seq and seq > agg.lastSeq then
			agg.lastSeq = seq
			local d = e.d
			if e.e == "CHAT_MSG_COMBAT_XP_GAIN" and type(d) == "table" and type(d.text) == "string" then
				local mob, xp = d.text:match("^(.-) dies, you gain (%d+)")
				if mob and mob ~= "" then
					agg.kills[mob] = (agg.kills[mob] or 0) + 1
					agg.xp = agg.xp + (tonumber(xp) or 0)
				else
					local soloXp = d.text:match("gain (%d+) experience")
					if soloXp then agg.xp = agg.xp + (tonumber(soloXp) or 0) end
				end
			elseif e.e == "CHAT_MSG_MONEY" and type(d) == "table" and type(d.text) == "string" then
				agg.money = agg.money + ParseMoney(d.text)
			elseif e.e == "PLAYER_DEAD" then
				agg.deaths = agg.deaths + 1
			end
		end
	end

	local n = 0
	for _, c in pairs(agg.kills) do n = n + c end
	agg.killsTotal = n
	if agg.xp == 0 and agg.money == 0 and agg.deaths == 0 and n == 0 then
		return nil
	end
	return agg
end

FD.RegisterCollector("combat", Combat, { order = 240 })
