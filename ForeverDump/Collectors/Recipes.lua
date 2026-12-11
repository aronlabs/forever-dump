-- recipes: SPEC section `recipes = { [profession] = {capturedAt, list} }` with the
-- Midnight trade-skill API; classic globals as guarded fallback.
local ADDON, FD = ...

-- Enum.TradeskillRelativeDifficulty: Optimal=0, Medium=1, Easy=2, Trivial=3
local DIFFICULTY = { [0] = "optimal", [1] = "medium", [2] = "easy", [3] = "trivial" }

local function Difficulty(info)
	local d = info.relativeDifficulty
	if d == nil then d = info.difficulty end
	local s = FD.Str(d)
	if s then return s end
	d = FD.Num(d)
	if d ~= nil and DIFFICULTY[d] then return DIFFICULTY[d] end
	return nil
end

local function ItemName(id, cache)
	if not id then return nil end
	if cache and cache[id] ~= nil then
		return cache[id] or nil
	end
	local getItemInfo = (type(C_Item) == "table" and C_Item.GetItemInfo) or GetItemInfo
	local name = getItemInfo and FD.Str(FD.Try(getItemInfo, id)) or nil
	if cache then cache[id] = name or false end
	return name
end

-- real schematic shape: { outputItemID, reagentSlotSchematics = { {required, quantityRequired,
-- reagents = { {itemID, name} } } } }
local function Reagents(recipeID, nameCache)
	if not (C_TradeSkillUI and C_TradeSkillUI.GetRecipeSchematic) then return nil end
	local sch = FD.Try(C_TradeSkillUI.GetRecipeSchematic, recipeID, false)
	if type(sch) ~= "table" then return nil end
	local crafted = FD.Num(sch.outputItemID)
	local slots = sch.reagentSlotSchematics
	if type(slots) ~= "table" then return nil, crafted end
	local out = {}
	for r = 1, #slots do
		local slot = slots[r]
		if type(slot) == "table" and slot.required ~= false then
			local need = FD.Num(slot.quantityRequired)
			local rg = type(slot.reagents) == "table" and slot.reagents[1] or nil
			if type(rg) == "table" then
				local itemId = FD.Num(rg.itemID)
				if itemId and itemId > 0 and need and need > 0 then
					local entry = { itemId = itemId, count = need }
					local nm = FD.Str(rg.name) or ItemName(itemId, nameCache)
					FD.Put(entry, "name", nm)
					out[#out + 1] = entry
				end
			end
		end
	end
	return (#out > 0 and out or nil), crafted
end

local function FromTradeSkillUI()
	if not (C_TradeSkillUI and C_TradeSkillUI.GetBaseProfessionInfo
		and C_TradeSkillUI.GetAllRecipeIDs and C_TradeSkillUI.GetRecipeInfo) then
		return nil
	end
	if C_TradeSkillUI.IsTradeSkillLinked and FD.Try(C_TradeSkillUI.IsTradeSkillLinked) then
		return nil
	end
	if C_TradeSkillUI.IsTradeSkillGuild and FD.Try(C_TradeSkillUI.IsTradeSkillGuild) then
		return nil
	end

	local base = FD.Call(C_TradeSkillUI.GetBaseProfessionInfo)
	local profName
	if type(base) == "table" then
		-- Real ProfessionInfo uses professionName (parentProfessionName for expansions);
		-- fall back to base.name for older/mocked shapes.
		profName = FD.Str(base.professionName) or FD.Str(base.parentProfessionName) or FD.Str(base.name)
	end
	if not profName then return nil end

	local list = {}
	local nameCache = {}
	local ids = FD.Call(C_TradeSkillUI.GetAllRecipeIDs)
	if type(ids) == "table" then
		for i = 1, #ids do
			local id = FD.Num(ids[i])
			if id then
				local info = FD.Try(C_TradeSkillUI.GetRecipeInfo, id)
				local recName = type(info) == "table" and FD.Str(info.name) or nil
				if recName and info.learned ~= false then
					local entry = { id = id, name = recName }
					local diff = Difficulty(info)
					if diff then entry.difficulty = diff end
					local reagents, crafted = Reagents(id, nameCache)
					if not crafted then crafted = FD.Num(info.itemID) end
					if crafted then entry.craftedItemId = crafted end
					if reagents then entry.reagents = reagents end
					local cd
					if C_TradeSkillUI.GetRecipeCooldown then
						cd = FD.Num(FD.Try(C_TradeSkillUI.GetRecipeCooldown, id))
					end
					if not cd then cd = FD.Num(info.cooldownTime) or FD.Num(info.cooldown) end
					if cd and cd > 0 then entry.cooldown = cd end
					list[#list + 1] = entry
				end
			end
		end
	end
	if #list == 0 then return nil end
	FD.Mark("recipes", "C_TradeSkillUI (relativeDifficulty, schematic)")
	return { [profName] = { list = list } }
end

local function FromClassic()
	local profName = FD.Str(FD.Try(GetTradeSkillLine))
	if not profName or profName == "UNKNOWN" then return nil end
	local n = FD.Num(FD.Try(GetNumTradeSkills))
	if not n or n <= 0 then return nil end
	local list = {}
	for i = 1, n do
		local name, skillType = FD.Try(GetTradeSkillInfo, i)
		name = FD.Str(name)
		if not name then break end
		if skillType ~= "header" and skillType ~= "subheader" then
			local entry = { name = name }
			FD.Put(entry, "difficulty", FD.Str(skillType))
			local link = FD.Str(FD.Try(GetTradeSkillRecipeLink, i))
			local id = link and tonumber(link:match("enchant:(%d+)") or link:match("spell:(%d+)"))
			if id then entry.id = id end
			list[#list + 1] = entry
		end
	end
	if #list == 0 then return nil end
	FD.Mark("recipes", "classic GetTradeSkill* globals")
	return { [profName] = { list = list } }
end

local function Recipes()
	-- When the profession window is closed, return nil so RunCollector leaves
	-- db.recipes untouched with zero table allocations.
	if not FD.win.trade then
		return nil
	end

	local fresh = FromTradeSkillUI() or FromClassic()
	if not fresh then
		return nil
	end

	local out = {}
	local db = FD.CharDB()
	if type(db) == "table" and type(db.recipes) == "table" then
		for k, v in pairs(db.recipes) do out[k] = v end
	end
	local now = FD.Call(GetServerTime) or FD.Call(GetTime)
	for prof, blob in pairs(fresh) do
		if type(blob) == "table" then
			blob.capturedAt = now
			out[prof] = blob
		end
	end
	if next(out) == nil then return nil end
	return out
end

FD.RegisterCollector("recipes", Recipes, { order = 110 })
