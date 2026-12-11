-- spells: slot-based C_SpellBook API (item 30), classic globals only as guarded fallback.
local ADDON, FD = ...

local function PlayerBank()
	if type(Enum) == "table" and type(Enum.SpellBookSpellBank) == "table"
		and Enum.SpellBookSpellBank.Player ~= nil then
		return Enum.SpellBookSpellBank.Player
	end
	return 0
end

local function Modern()
	if not (type(C_SpellBook) == "table" and C_SpellBook.GetNumSpellBookSkillLines
		and C_SpellBook.GetSpellBookSkillLineInfo and C_SpellBook.GetSpellBookItemInfo) then
		return nil
	end
	local nLines = FD.Num(FD.Call(C_SpellBook.GetNumSpellBookSkillLines))
	if not nLines or nLines == 0 then return nil end

	local playerBank = PlayerBank()
	local spellType = type(Enum) == "table" and type(Enum.SpellBookItemType) == "table"
		and Enum.SpellBookItemType.Spell or nil
	local getItemInfo = C_SpellBook.GetSpellBookItemInfo
	local getItemType = C_SpellBook.GetSpellBookItemType

	local out = {}
	for line = 1, nLines do
		local lineInfo = FD.Call(C_SpellBook.GetSpellBookSkillLineInfo, line)
		if type(lineInfo) == "table" and not lineInfo.shouldHide
			and (lineInfo.offSpecID == nil or lineInfo.offSpecID == 0) then
			local offset = FD.Num(lineInfo.itemIndexOffset) or 0
			local count = FD.Num(lineInfo.numSpellBookItems) or 0
			local lineName = FD.Str(lineInfo.name)
			for slot = offset + 1, offset + count do
				local info = FD.Call(getItemInfo, slot, playerBank)
				if type(info) == "table" and not info.isOffSpec then
					local itemType = info.itemType
					if itemType == nil and spellType ~= nil and getItemType then
						itemType = FD.Try(getItemType, slot, playerBank)
					end
					if spellType == nil or itemType == nil or itemType == spellType then
						local id = FD.Num(info.spellID)
						local name = FD.Str(info.name)
						if id and name then
							out[#out + 1] = {
								id = id,
								name = name,
								tab = lineName,
								rank = FD.Str(info.subName),
								passive = info.isPassive == true or nil,
								icon = FD.Num(info.iconID),
							}
						end
					end
				end
			end
		end
	end
	if #out == 0 then return nil end
	FD.Mark("spells", "C_SpellBook slot API")
	return out
end

local function Classic()
	if type(GetNumSpellTabs) ~= "function" or type(GetSpellTabInfo) ~= "function" then return nil end
	local getSpellName = GetSpellBookItemName or GetSpellName
	if type(getSpellName) ~= "function" then return nil end
	local n = FD.Num(FD.Call(GetNumSpellTabs))
	if not n or n == 0 then return nil end
	local bookType = BOOKTYPE_SPELL or "spell"
	local out = {}
	for tab = 1, n do
		local name, _, offset, num = FD.Try(GetSpellTabInfo, tab)
		local tabName = FD.Str(name)
		offset = FD.Num(offset) or 0
		num = FD.Num(num) or 0
		for i = offset + 1, offset + num do
			local spellName, rank = FD.Try(getSpellName, i, bookType)
			spellName = FD.Str(spellName)
			if spellName then
				out[#out + 1] = {
					name = spellName,
					tab = tabName,
					rank = FD.Str(rank),
				}
			end
		end
	end
	if #out == 0 then return nil end
	FD.Mark("spells", "classic GetSpell* globals")
	return out
end

local function Spells()
	return Modern() or Classic()
end

FD.RegisterCollector("spells", Spells, { order = 80 })
