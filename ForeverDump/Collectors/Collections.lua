-- collections: mounts, pets, toys, titles, achievements with real 16001 APIs;
-- every optional API is pcall-guarded and skips invalid/unfiltered placeholder IDs.
local ADDON, FD = ...

local function Mounts()
	if type(C_MountJournal) == "table" and C_MountJournal.GetMountIDs and C_MountJournal.GetMountInfoByID then
		local ids = FD.Try(C_MountJournal.GetMountIDs)
		if type(ids) == "table" and #ids > 0 then
			local out = {}
			for i = 1, #ids do
				local id = FD.Num(ids[i])
				if id then
					local name, spellID, _, _, _, _, _, _, _, _, isCollected =
						FD.Try(C_MountJournal.GetMountInfoByID, id)
					name = FD.Str(name)
					if name then
						out[#out + 1] = {
							id = id,
							name = name,
							spellId = FD.Num(spellID),
							collected = isCollected == true or nil,
						}
					end
				end
			end
			if #out > 0 then
				FD.Mark("collections.mounts", "C_MountJournal.GetMountIDs/GetMountInfoByID")
				return out
			end
		end
	end
	return nil
end

local function Pets()
	if type(C_PetJournal) ~= "table" then return nil end
	if C_PetJournal.GetNumPets and C_PetJournal.GetPetInfoByIndex then
		local n = FD.Num(FD.Try(C_PetJournal.GetNumPets)) or 0
		if n > 0 then
			local out = {}
			for i = 1, n do
				-- Real retail/16001 order:
				-- petID, speciesID, owned(3), customName(4), level(5), favorite(6),
				-- isRevoked(7), speciesName(8), icon(9), petType(10)
				local _, speciesID, owned, customName, _, _, _, speciesName, _, r10 =
					FD.Try(C_PetJournal.GetPetInfoByIndex, i)
				local name = FD.Str(customName) or FD.Str(speciesName)
				if name then
					local isCollected
					if type(owned) == "boolean" then
						isCollected = owned
					elseif type(r10) == "boolean" then
						isCollected = r10
					end
					local entry = { name = name, collected = isCollected == true or nil }
					FD.Put(entry, "speciesId", FD.Num(speciesID))
					out[#out + 1] = entry
				end
			end
			if #out > 0 then
				FD.Mark("collections.pets", "C_PetJournal.GetPetInfoByIndex")
				return out
			end
		end
	end
	return nil
end

local function Toys()
	if type(C_ToyBox) ~= "table" then return nil end
	if C_ToyBox.GetToyFromIndex and C_ToyBox.GetToyInfo then
		-- GetToyFromIndex indexes the filtered toy list (returns -1 past GetNumFilteredToys).
		local n = (C_ToyBox.GetNumFilteredToys and FD.Num(FD.Try(C_ToyBox.GetNumFilteredToys)))
			or FD.Num(FD.Try(C_ToyBox.GetNumToys)) or 0
		if n > 0 then
			local out = {}
			local hasToyFn = PlayerHasToy
			for i = 1, n do
				local itemID = FD.Num(FD.Try(C_ToyBox.GetToyFromIndex, i))
				if itemID and itemID > 0 then
					local _, name, icon = FD.Try(C_ToyBox.GetToyInfo, itemID)
					local entry = { itemId = itemID }
					FD.Put(entry, "name", FD.Str(name))
					FD.Put(entry, "icon", FD.Num(icon))
					if hasToyFn then
						local owned = FD.Try(hasToyFn, itemID)
						if owned == true then entry.collected = true end
					end
					out[#out + 1] = entry
				end
			end
			if #out > 0 then
				FD.Mark("collections.toys", "C_ToyBox.GetToyFromIndex + GetToyInfo(itemID)")
				return out
			end
		end
	end
	return nil
end

local function Titles()
	local n = FD.Num(FD.Try(GetNumTitles)) or 0
	if n <= 0 or not GetTitleName then return nil end
	local out = {}
	for i = 1, n do
		local name = FD.Str(FD.Try(GetTitleName, i))
		if name then
			local known = IsTitleKnown and (FD.Try(IsTitleKnown, i) == true) or false
			out[#out + 1] = { id = i, name = name, known = known }
		end
	end
	if #out > 0 then
		FD.Mark("collections.titles", "GetNumTitles/GetTitleName/IsTitleKnown")
		return out
	end
	return nil
end

local function Achievements()
	local n = FD.Num(FD.Try(C_AchievementInfo and C_AchievementInfo.GetNumAchievements))
	local path = "C_AchievementInfo.GetNumAchievements"
	if not n or n == 0 then
		n = FD.Num(FD.Try(GetNumAchievements))
		path = "classic GetNumAchievements"
	end
	if not n or n == 0 or not GetAchievementInfo then return nil end
	local out = {}
	for i = 1, n do
		-- Real GetAchievementInfo(id): id(1), name(2), points(3), completed(4),
		-- month(5), day(6), year(7), description(8), flags(9), icon(10)...
		-- Accept boolean at #4 (real) or #7 (legacy stub) gracefully.
		local id, name, _, r4, _, _, r7, _, r9 = FD.Try(GetAchievementInfo, i)
		name = FD.Str(name)
		if not name then break end
		local completed = (type(r4) == "boolean" and r4) or (type(r7) == "boolean" and r7) or nil
		local entry = {
			id = FD.Num(id) or i,
			name = name,
			completed = completed or nil,
		}
		if type(r4) ~= "boolean" then
			FD.Put(entry, "criteria", FD.Num(r9))
		end
		out[#out + 1] = entry
	end
	if #out == 0 then return nil end
	FD.Mark("collections.achievements", path)
	return out
end

local function Collections()
	local out = {}
	local m = Mounts()
	if m then out.mounts = m end
	local p = Pets()
	if p then out.pets = p end
	local t = Toys()
	if t then out.toys = t end
	local ti = Titles()
	if ti then out.titles = ti end
	local a = Achievements()
	if a then out.achievements = a end
	if next(out) == nil then return nil end
	return out
end

FD.RegisterCollector("collections", Collections, { order = 220 })
