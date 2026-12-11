-- macros: SPEC entries {id, name, icon, body, perCharacter}. Account macros 1..numGeneral,
-- per-character macros start at MAX_ACCOUNT_MACROS+1 (121).
local ADDON, FD = ...

local function AddMacro(out, i, perChar)
	local name, icon, body = FD.Try(GetMacroInfo, i)
	name = FD.Str(name)
	if not name then return false end
	local e = { id = i, name = name, perCharacter = perChar }
	FD.Put(e, "icon", FD.Num(icon) or FD.Str(icon))
	FD.Put(e, "body", FD.Str(body))
	out[#out + 1] = e
	return true
end

local function Macros()
	if type(GetNumMacros) ~= "function" or type(GetMacroInfo) ~= "function" then return nil end
	local numGeneral, numPerChar = FD.Call(GetNumMacros)
	numGeneral = FD.Num(numGeneral) or 0
	numPerChar = FD.Num(numPerChar) or 0

	local acctMax = FD.Num(MAX_ACCOUNT_MACROS) or 120
	local charMax = FD.Num(MAX_CHARACTER_MACROS) or 18

	local out = {}
	for i = 1, math.min(numGeneral, acctMax) do
		if not AddMacro(out, i, false) then break end
	end
	for i = acctMax + 1, acctMax + math.min(numPerChar, charMax) do
		if not AddMacro(out, i, true) then break end
	end
	FD.Mark("macros", "GetNumMacros + GetMacroInfo(name,icon,body) + 121 per-char")
	return out
end

FD.RegisterCollector("macros", Macros, { order = 150 })
