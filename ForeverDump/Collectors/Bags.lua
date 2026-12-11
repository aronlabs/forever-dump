-- bags: SPEC section `bags` = array of {bag, name, slots, free, items}; the keyring
-- is the sibling section `keyring` with the same single-entry shape.
local ADDON, FD = ...

local function BagIndex(name, fallback)
	if Enum and Enum.BagIndex and Enum.BagIndex[name] ~= nil then
		return Enum.BagIndex[name]
	end
	return fallback
end

local function BagName(bagId)
	local getBagName = (type(C_Container) == "table" and C_Container.GetBagName) or GetBagName
	if getBagName then
		return FD.Str(FD.Try(getBagName, bagId))
	end
	return nil
end

local function ScanBag(bagId, nSlots)
	local items, free = FD.ScanContainerSlots(bagId, nSlots)
	local bag = { bag = bagId, slots = nSlots, free = free, items = items }
	local nm = BagName(bagId)
	if nm then bag.name = nm end
	return bag
end

local cachedBagIds = nil
local function GetBagIds()
	if cachedBagIds then return cachedBagIds end
	local count = FD.Num(NUM_BAG_SLOTS) or 4
	local ids = { BagIndex("Backpack", 0) }
	for i = 1, math.min(count, 4) do
		ids[#ids + 1] = BagIndex("Bag_" .. i, i)
	end
	ids[#ids + 1] = BagIndex("ReagentBag", 5)
	cachedBagIds = ids
	return ids
end

local function Bags()
	local out = {}
	local bagIds = GetBagIds()
	local getNumSlots = (type(C_Container) == "table" and C_Container.GetContainerNumSlots) or GetContainerNumSlots
	if not getNumSlots then return nil end

	for i = 1, #bagIds do
		local bagId = bagIds[i]
		local nSlots = FD.Num(FD.Call(getNumSlots, bagId))
		if nSlots and nSlots > 0 then
			out[#out + 1] = ScanBag(bagId, nSlots)
		end
	end
	if #out == 0 then return nil end
	FD.Mark("bags", "C_Container + Enum.BagIndex")
	return out
end

local KEYRING_PREVIOUS = nil

local function Keyring()
	local keyring = BagIndex("Keyring", -2)
	local krSize = FD.Num(FD.Try(GetKeyRingSize))
	if not krSize or krSize == 0 then
		return KEYRING_PREVIOUS
	end
	local bag = ScanBag(keyring, krSize)
	bag.name = bag.name or "KeyRing"
	KEYRING_PREVIOUS = bag
	FD.Mark("keyring", "Enum.BagIndex.Keyring + GetKeyRingSize")
	return bag
end

FD.RegisterCollector("bags", Bags, { order = 40 })
FD.RegisterCollector("keyring", Keyring, { order = 45 })
