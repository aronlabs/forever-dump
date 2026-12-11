-- equipment: equipped items per slot with real GetItemInfo return order
-- (name, link, quality, ilvl, minLevel) and position-keeping link parsing.
local ADDON, FD = ...

local MAX_SLOT = 19

-- standard inventory slot ids 1..19 (reviewer item 3)
local SLOT_NAMES = {
	"HEAD", "NECK", "SHOULDERS", "BODY", "CHEST", "WAIST", "LEGS", "FEET",
	"WRIST", "HANDS", "FINGER1", "FINGER2", "TRINKET1", "TRINKET2", "BACK",
	"MAINHAND", "OFFHAND", "RANGED", "TABARD",
}
FD.SLOT_NAMES = SLOT_NAMES

-- Reused across slots to avoid per-slot table allocations.
local ITEM_LOC = { equipmentSlotIndex = 0 }

local function EquipItem(slot, link, marks)
	local getItemInfo = (type(C_Item) == "table" and C_Item.GetItemInfo) or GetItemInfo
	local entry = { slot = slot }
	local sname = SLOT_NAMES[slot]
	if sname then entry.slotName = sname end

	local ids = FD.LinkIds(link)
	local itemId = (ids and FD.Num(ids[1])) or FD.Num(FD.Try(GetInventoryItemID, "player", slot))
	if itemId and itemId > 0 then
		entry.itemId = itemId
	end

	-- real return order: name, link, quality, ilvl, minLevel (reviewer item 18)
	local name, _, quality, ilvl, minLevel
	if getItemInfo then
		name, _, quality, ilvl, minLevel = FD.Try(getItemInfo, link or itemId)
	end
	name = FD.Str(name) or FD.LinkName(link)
	if name then
		entry.name = name
		FD.Put(entry, "quality", FD.Num(quality))
		FD.Put(entry, "ilvl", FD.Num(ilvl))
		-- 5th return is the required level (reviewer item 19)
		FD.Put(entry, "reqLevel", FD.Num(minLevel))
		marks.itemInfo = true
	end

	-- existence/type check via the instant API: its FIRST return is the item id
	if itemId and itemId > 0 and C_Item and C_Item.GetItemInfoInstant then
		local instantId = FD.Try(C_Item.GetItemInfoInstant, itemId)
		if instantId then entry.exists = true end
	end

	-- link fields keep positions: [2]=enchant, [3..6]=gems.
	-- [9]=linkLevel, [10]=specializationID — not transmog (item 17).
	if ids then
		local enchant = FD.LinkId(ids, 2)
		if enchant then
			local ename = FD.Str(FD.Try(GetItemBonus, itemId, enchant)) or ("bonus:" .. enchant)
			entry.enchant = ename
		end
		local gems
		for pos = 3, 6 do
			local gem = FD.LinkId(ids, pos)
			if gem then
				local gname
				if getItemInfo then
					gname = FD.Str(FD.Try(getItemInfo, gem))
				end
				gems = gems or {}
				gems[#gems + 1] = { itemId = gem, name = gname }
			end
		end
		if gems then entry.gems = gems end
	end

	-- durability via GetInventoryItemDurability -> cur,max (reviewer item 20)
	local cur, max = FD.Try(GetInventoryItemDurability, slot)
	cur, max = FD.Num(cur), FD.Num(max)
	if cur and max and max > 0 then
		entry.durability = { cur = cur, max = max }
		marks.durability = true
	end

	-- bound flag via ItemLocation table (reviewer item 21)
	if C_Item and C_Item.IsBound then
		ITEM_LOC.equipmentSlotIndex = slot
		local bound = FD.Try(C_Item.IsBound, ITEM_LOC)
		if bound ~= nil then
			entry.bound = bound == true
			marks.bound = true
		end
	end

	local count = FD.Num(FD.Try(GetInventoryItemCount, "player", slot))
	if count and count > 1 then entry.count = count end

	return entry
end

local function Equipment()
	local out = {}
	local marks = {}
	for slot = 1, MAX_SLOT do
		local link = FD.Str(FD.Call(GetInventoryItemLink, "player", slot))
		if link then
			out[#out + 1] = EquipItem(slot, link, marks)
		end
	end
	if #out == 0 then return nil end
	if marks.itemInfo then FD.Mark("equipment.itemInfo", "GetItemInfo name,link,quality,ilvl,minLevel") end
	if marks.durability then FD.Mark("equipment.durability", "GetInventoryItemDurability") end
	if marks.bound then FD.Mark("equipment.bound", "C_Item.IsBound({equipmentSlotIndex})") end
	return out
end

FD.RegisterCollector("equipment", Equipment, { order = 30 })
