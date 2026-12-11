-- gear_bis: snapshots live ForeverLevelingBiS_API (v1-v5) spec, stat weights,
-- equipped item scores, weakest/empty combat slots, hit/defense caps, and
-- bag/later gear upgrades. Returns nil cleanly when ForeverLevelingBiS is not loaded.
local ADDON, FD = ...

-- Combat gear slots (skips 4=BODY/Shirt and 19=TABARD)
local COMBAT_SLOTS = { 1, 2, 3, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18 }

local SLOT_LABELS = {
	[1]  = "Head",
	[2]  = "Neck",
	[3]  = "Shoulders",
	[5]  = "Chest",
	[6]  = "Waist",
	[7]  = "Legs",
	[8]  = "Feet",
	[9]  = "Wrist",
	[10] = "Hands",
	[11] = "Ring 1",
	[12] = "Ring 2",
	[13] = "Trinket 1",
	[14] = "Trinket 2",
	[15] = "Back",
	[16] = "Main Hand",
	[17] = "Off Hand",
	[18] = "Ranged",
}

local REF_KEYS = {
	speedRef = true,
	ohSpeedRef = true,
	rangedSpeedRef = true,
}

local OPTS_CARRIED = { carried = true }
local OPTS_LATER = { carried = true, later = true }
local cachedBagIds = nil

local function Round2(v)
	if type(v) ~= "number" then return nil end
	return math.floor(v * 100 + 0.5) / 100
end

local function ItemMeta(link, itemId)
	local name, quality, ilvl, reqLevel, equipLoc
	if C_Item and C_Item.GetItemInfo then
		local n, _, q, il, rl, _, _, _, eq = FD.Try(C_Item.GetItemInfo, link or itemId)
		name, quality, ilvl, reqLevel, equipLoc = n, q, il, rl, eq
	end
	if not name and GetItemInfo then
		local n, _, q, il, rl, _, _, _, eq = FD.Try(GetItemInfo, link or itemId)
		name, quality, ilvl, reqLevel, equipLoc = n, q, il, rl, eq
	end
	if not equipLoc and itemId and C_Item and C_Item.GetItemInfoInstant then
		local _, _, _, eq = FD.Try(C_Item.GetItemInfoInstant, itemId)
		equipLoc = eq
	end
	return FD.Str(name) or FD.LinkName(link), FD.Num(quality), FD.Num(ilvl), FD.Num(reqLevel), FD.Str(equipLoc)
end

local function BagIndex(name, fallback)
	if Enum and Enum.BagIndex and Enum.BagIndex[name] ~= nil then
		return Enum.BagIndex[name]
	end
	return fallback
end

local function GearBiS()
	local FLB = _G.ForeverLevelingBiS_API
	if type(FLB) ~= "table" then return nil end

	local spec, setup, classFile = FD.Try(FLB.GetSpec)
	spec = FD.Str(spec)
	if not spec then return nil end

	local out = {
		apiVersion = FD.Num(FLB.version) or 1,
		spec = spec,
		setup = FD.Str(setup),
		classFile = FD.Str(classFile),
	}

	-- Spec lines (v4+)
	local lines = FD.Try(FLB.GetSpecLines)
	if type(lines) == "table" and #lines > 0 then
		local outLines = {}
		for i = 1, #lines do
			local ln = lines[i]
			if type(ln) == "table" then
				outLines[#outLines + 1] = {
					index = i,
					spec = FD.Str(ln.spec),
					setup = FD.Str(ln.setup),
					weights = FD.Str(ln.weights),
					compare = FD.Str(ln.compare),
					talents = FD.Num(ln.talents),
				}
			end
		end
		if #outLines > 0 then out.specLines = outLines end
	end

	-- Active stat weights + localized labels (v2+)
	local labelMap = {}
	local statKeys = FD.Try(FLB.GetStatKeys)
	if type(statKeys) == "table" then
		for i = 1, #statKeys do
			local sk = statKeys[i]
			if type(sk) == "table" and sk.key and sk.label then
				labelMap[sk.key] = tostring(sk.label)
			end
		end
	end

	local weights, wInfo = FD.Try(FLB.GetWeights)
	if type(weights) == "table" then
		local wList = {}
		for k, v in pairs(weights) do
			local nv = FD.Num(v)
			if type(k) == "string" and nv and nv > 0 and not REF_KEYS[k] then
				wList[#wList + 1] = {
					key = k,
					label = labelMap[k] or k,
					weight = Round2(nv),
				}
			end
		end
		table.sort(wList, function(a, b)
			if a.weight ~= b.weight then return a.weight > b.weight end
			return a.key < b.key
		end)
		if #wList > 0 then out.weights = wList end
	end
	if type(wInfo) == "table" then
		local info = {}
		FD.Put(info, "source", FD.Str(wInfo.source))
		if wInfo.profile ~= nil then info.profile = wInfo.profile == true end
		FD.Put(info, "fromLevel", FD.Num(wInfo.fromLevel))
		FD.Put(info, "toLevel", FD.Num(wInfo.toLevel))
		if type(wInfo.hitCaps) == "table" and #wInfo.hitCaps > 0 then
			info.hitCaps = wInfo.hitCaps
		end
		if next(info) then out.weightsInfo = info end
	end

	-- Hit & Defense caps (v3+; non-nil at level 60 for applicable specs)
	local hit = FD.Try(FLB.GetHit)
	if type(hit) == "table" and #hit > 0 then
		out.hit = hit
	end
	local def = FD.Try(FLB.GetDefense)
	if type(def) == "table" and def.defense ~= nil then
		out.defense = {
			defense = FD.Num(def.defense),
			cap = FD.Num(def.cap),
		}
	end

	-- Equipped combat slots + scores (slot 16 precedes slot 17, so capture mhTwoHand in-loop)
	local equipped = {}
	local emptySlots = {}
	local totalScore = 0
	local mhTwoHand = false

	for i = 1, #COMBAT_SLOTS do
		local slot = COMBAT_SLOTS[i]
		local sname = (FD.SLOT_NAMES and FD.SLOT_NAMES[slot]) or tostring(slot)
		local slabel = SLOT_LABELS[slot] or sname
		local link = FD.Str(FD.Try(GetInventoryItemLink, "player", slot))
		if link then
			local ids = FD.LinkIds(link)
			local itemId = (ids and ids[1]) or FD.Num(FD.Try(GetInventoryItemID, "player", slot))
			local name, quality, ilvl, _, equipLoc = ItemMeta(link, itemId)
			if slot == 16 and equipLoc == "INVTYPE_2HWEAPON" then
				mhTwoHand = true
			end
			local score, loading = FD.Try(FLB.ScoreItem, link, slot == 17)
			local rScore = Round2(FD.Num(score))
			if rScore then totalScore = totalScore + rScore end
			local row = {
				slot = slot,
				slotName = sname,
				slotLabel = slabel,
				itemId = itemId,
				name = name,
			}
			FD.Put(row, "quality", quality)
			FD.Put(row, "ilvl", ilvl)
			FD.Put(row, "score", rScore)
			if loading then row.loading = true end
			equipped[#equipped + 1] = row
		else
			-- Skip off-hand empty warning when wielding a 2H weapon
			if not (slot == 17 and (mhTwoHand or out.setup == "twohand")) then
				emptySlots[#emptySlots + 1] = {
					slot = slot,
					slotName = sname,
					slotLabel = slabel,
				}
			end
		end
	end

	out.totalScore = Round2(totalScore) or 0
	out.equipped = equipped
	if #emptySlots > 0 then out.emptySlots = emptySlots end

	-- Scan bags for immediate upgrades and save-for-later (higher level) upgrades
	local threshold = FD.Num(FLB.UPGRADE_GAIN) or 0.05
	if not cachedBagIds then
		local bagCount = FD.Num(NUM_BAG_SLOTS) or 4
		cachedBagIds = { BagIndex("Backpack", 0) }
		for i = 1, math.min(bagCount, 4) do
			cachedBagIds[#cachedBagIds + 1] = BagIndex("Bag_" .. i, i)
		end
		cachedBagIds[#cachedBagIds + 1] = BagIndex("ReagentBag", 5)
	end
	local bagIds = cachedBagIds
	local getNumSlots = (type(C_Container) == "table" and C_Container.GetContainerNumSlots) or GetContainerNumSlots
	local getLink = (type(C_Container) == "table" and C_Container.GetContainerItemLink) or GetContainerItemLink

	local upNowMap = {}
	local upLaterMap = {}

	if getNumSlots and getLink then
		for bi = 1, #bagIds do
			local bagId = bagIds[bi]
			local nSlots = FD.Num(FD.Try(getNumSlots, bagId))
			if nSlots and nSlots > 0 then
				for s = 1, nSlots do
					local link = FD.Str(FD.Try(getLink, bagId, s))
					if link then
						local ids = FD.LinkIds(link)
						local itemId = ids and ids[1]
						local gain, loading = FD.Try(FLB.GetGain, link, nil, OPTS_CARRIED)
						local ngain = FD.Num(gain)
						if ngain and ngain >= threshold then
							local name, quality, ilvl, reqLevel, equipLoc = ItemMeta(link, itemId)
							local score = Round2(FD.Num(FD.Try(FLB.ScoreItem, link)))
							local isUp = FD.Try(FLB.IsUpgrade, link) == true
							local rgain = Round2(ngain)
							local key = tostring(itemId or s) .. ":" .. tostring(name or "")
							local prev = upNowMap[key]
							if not prev or rgain > prev.gain then
								upNowMap[key] = {
									itemId = itemId,
									name = name,
									quality = quality,
									ilvl = ilvl,
									reqLevel = reqLevel,
									equipLoc = equipLoc,
									bag = bagId,
									slot = s,
									score = score,
									gain = rgain,
									isUpgrade = isUp,
								}
							end
						elseif ngain == nil and not loading then
							local lgain = FD.Num(FD.Try(FLB.GetGain, link, nil, OPTS_LATER))
							if lgain and lgain >= threshold then
								local name, quality, ilvl, reqLevel, equipLoc = ItemMeta(link, itemId)
								local score = Round2(FD.Num(FD.Try(FLB.ScoreItem, link)))
								local rlgain = Round2(lgain)
								local key = tostring(itemId or s) .. ":" .. tostring(name or "")
								local prev = upLaterMap[key]
								if not prev or rlgain > prev.gain then
									upLaterMap[key] = {
										itemId = itemId,
										name = name,
										quality = quality,
										ilvl = ilvl,
										reqLevel = reqLevel,
										equipLoc = equipLoc,
										bag = bagId,
										slot = s,
										score = score,
										gain = rlgain,
										later = true,
									}
								end
							end
						end
					end
				end
			end
		end
	end

	local bagUpgrades = {}
	for _, v in pairs(upNowMap) do bagUpgrades[#bagUpgrades + 1] = v end
	table.sort(bagUpgrades, function(a, b) return (a.gain or 0) > (b.gain or 0) end)

	local laterUpgrades = {}
	for _, v in pairs(upLaterMap) do laterUpgrades[#laterUpgrades + 1] = v end
	table.sort(laterUpgrades, function(a, b)
		local al, bl = a.reqLevel or 999, b.reqLevel or 999
		if al ~= bl then return al < bl end
		return (a.gain or 0) > (b.gain or 0)
	end)

	if #bagUpgrades > 0 then out.bagUpgrades = bagUpgrades end
	if #laterUpgrades > 0 then out.laterUpgrades = laterUpgrades end

	FD.Mark("gear_bis", "ForeverLevelingBiS_API v" .. tostring(out.apiVersion))
	return out
end

FD.RegisterCollector("gear_bis", GearBiS, { order = 35 })
