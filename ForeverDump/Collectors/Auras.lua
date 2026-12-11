-- auras: SPEC section `auras = {buffs, debuffs}`. C_UnitAuras with secret-safe
-- guards; classic UnitAura fallback only when C_UnitAuras.GetAuraDataByIndex is absent.
local ADDON, FD = ...

local MAX_AURAS = 80

local function ScanHelp(filter, path)
	local out = {}
	if type(C_UnitAuras) == "table" and type(C_UnitAuras.GetAuraDataByIndex) == "function" then
		for i = 1, MAX_AURAS do
			local data = FD.Try(C_UnitAuras.GetAuraDataByIndex, "player", i, filter)
			if type(data) ~= "table" then break end
			local name = FD.Str(data.name)
			if name then
				local e = { name = name }
				FD.Put(e, "icon", FD.Num(data.icon))
				FD.Put(e, "count", FD.Num(data.applications) or FD.Num(data.count))
				FD.Put(e, "dispel", FD.Str(data.dispelName) or FD.Str(data.dispelType))
				FD.Put(e, "duration", FD.Num(data.duration))
				FD.Put(e, "expires", FD.Num(data.expirationTime))
				out[#out + 1] = e
			end
		end
		if #out > 0 then path = "C_UnitAuras.GetAuraDataByIndex" end
	elseif type(UnitAura) == "function" then
		for i = 1, MAX_AURAS do
			local name, icon, count, dispelType, duration, expires =
				FD.Try(UnitAura, "player", i, filter)
			if name == nil then break end
			local sname = FD.Str(name)
			if sname then
				local e = { name = sname }
				FD.Put(e, "icon", FD.Num(icon))
				FD.Put(e, "count", FD.Num(count))
				FD.Put(e, "dispel", FD.Str(dispelType))
				FD.Put(e, "duration", FD.Num(duration))
				FD.Put(e, "expires", FD.Num(expires))
				out[#out + 1] = e
			end
		end
		if #out > 0 then path = "classic UnitAura multi-return" end
	end
	return out, path
end

local function Auras()
	local buffs, path = ScanHelp("HELPFUL", nil)
	local debuffs, path2 = ScanHelp("HARMFUL", path)
	-- always write the section so cleared states flush stale data (item 30)
	local out = { buffs = buffs, debuffs = debuffs }
	if path2 or path then FD.Mark("auras", path2 or path) end
	return out
end

FD.RegisterCollector("auras", Auras, { order = 200 })
