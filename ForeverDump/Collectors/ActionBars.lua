-- actionbars: SPEC section `actionbars` = flat array of {slot, type, id, name, macroText?}.
-- C_ActionBar first, then GetActionInfo whose returns are (type, id) (item 36).
local ADDON, FD = ...

local MAX_BUTTON = 180

local function FromCActionBar(slot, getCInfo)
	local info = FD.Try(getCInfo, slot)
	if type(info) ~= "table" then return nil end
	local name = FD.Str(info.name)
	local aType = FD.Str(info.actionType)
	if not name and not aType then return nil end
	local tlower = aType and aType:lower() or "unknown"
	if tlower == "blank" then return nil end
	local e = { slot = slot, type = tlower }
	FD.Put(e, "id", FD.Num(info.actionID))
	FD.Put(e, "name", name)
	return e
end

local function FromGetActionInfo(slot, getSpellName, getItemInfo)
	-- GetActionInfo returns the type as a STRING: "spell"/"item"/"macro"/"blank"
	local aType, id = FD.Try(GetActionInfo, slot)
	aType = FD.Str(aType)
	if not aType then return nil end
	local tlower = aType:lower()
	if tlower == "blank" then return nil end
	local e = { slot = slot, type = tlower }
	local numId = FD.Num(id)
	if numId then
		e.id = numId
		if tlower == "spell" then
			if getSpellName then
				FD.Put(e, "name", FD.Str(FD.Try(getSpellName, numId)))
			end
		elseif tlower == "item" then
			if getItemInfo then
				FD.Put(e, "name", FD.Str(FD.Try(getItemInfo, numId)))
			end
		elseif tlower == "macro" then
			local mname, _, body = FD.Try(GetMacroInfo, numId)
			FD.Put(e, "name", FD.Str(mname))
			FD.Put(e, "macroText", FD.Str(body))
		end
	end
	return e
end

local function ActionBars()
	local getCInfo = type(C_ActionBar) == "table" and C_ActionBar.GetActionInfo or nil
	local hasAction = (type(C_ActionBar) == "table" and C_ActionBar.HasAction) or HasAction
	local getSpellName = (type(C_Spell) == "table" and C_Spell.GetSpellName) or GetSpellInfo
	local getItemInfo = (type(C_Item) == "table" and C_Item.GetItemInfo) or GetItemInfo
	if not getCInfo and type(GetActionInfo) ~= "function" then return nil end

	local out = {}
	local usedC = false
	for slot = 1, MAX_BUTTON do
		if not hasAction or FD.Try(hasAction, slot) then
			local e = getCInfo and FromCActionBar(slot, getCInfo) or nil
			if e then
				usedC = true
			elseif type(GetActionInfo) == "function" then
				e = FromGetActionInfo(slot, getSpellName, getItemInfo)
			end
			if e then
				out[#out + 1] = e
			end
		end
	end
	if #out == 0 then return nil end
	if usedC then
		FD.Mark("actionbars", "C_ActionBar.GetActionInfo")
	else
		FD.Mark("actionbars", "classic GetActionInfo (type,id)")
	end
	return out
end

FD.RegisterCollector("actionbars", ActionBars, { order = 140 })
