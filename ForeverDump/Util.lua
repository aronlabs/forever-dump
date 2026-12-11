-- Shared defensive helpers. Every collector uses these so nil/secret handling is uniform.
-- The Forever (Midnight-style) client tears values down at PLAYER_LOGOUT and some values are
-- "secret"; every read goes through these helpers so a missing API simply omits the field.

local ADDON, FD = ...

FD.version = "1.0.0"
FD.schema = 1

-- Assign only real values. nil/secret leaves the old value in place (SPEC 9: never zero good data).
function FD.Put(t, k, v)
	if v == nil then return end
	if FD.IsSecret(v) then return end
	t[k] = v
end

function FD.Append(arr, v)
	if v == nil then return end
	if FD.IsSecret(v) then return end
	arr[#arr + 1] = v
end

function FD.IsSecret(v)
	if v ~= nil and issecretvalue and issecretvalue(v) then return true end
	return false
end

-- tonumber is safe on strings only; everything else passes through.
-- Secret values are dropped to nil (round-2 item 21) so downstream arithmetic never sees them.
function FD.Num(v)
	if v == nil then return nil end
	if FD.IsSecret(v) then return nil end
	if type(v) == "number" then return v end
	if type(v) == "string" then return tonumber(v) end
	return nil
end

-- Call an API that may not exist on this client build; nil for a missing function.
-- Multiple returns are preserved: use multi-assignment, never wrap in FD.Num for tuples.
-- A raised API error is propagated (2nd return carries the message) so
-- RunNextCollector's pcall can record it per section.
function FD.Call(fn, ...)
	if type(fn) ~= "function" then return nil end
	local ok, a, b, c, d, e, f, g, h, i, j, k, l = pcall(fn, ...)
	if not ok then error(a, 2) end
	return a, b, c, d, e, f, g, h, i, j, k, l
end

-- Soft pcall for optional multi-flavor APIs: returns nil on missing function or error
-- so one unsupported API never drops the rest of a collector section.
function FD.Try(fn, ...)
	if type(fn) ~= "function" then return nil end
	local ok, a, b, c, d, e, f, g, h, i, j, k, l = pcall(fn, ...)
	if not ok then return nil end
	return a, b, c, d, e, f, g, h, i, j, k, l
end

-- Non-empty, non-secret string or nil.
function FD.Str(v)
	if type(v) ~= "string" or v == "" or FD.IsSecret(v) then return nil end
	return v
end

-- Item link parsing. Real Forever links keep empty fields:
--   "item:828::::::::21:1488:::::::::"
-- Positions MUST be kept: [1]=itemID, [2]=enchant, [3..6]=gems, [8]=suffix,
-- [9]=linkLevel, [10]=specializationID (Syndicator saved data). Empty fields become 0
-- (never dropped — that misaligns enchant/gems).
function FD.LinkIds(link)
	if type(link) ~= "string" then return nil end
	local body = link:match("|Hitem:([^|]+)|h")
	if not body then
		body = link:match("^item:(.+)")
	end
	if not body then return nil end
	body = (body:gsub(":$", ""))
	local ids = {}
	local i = 0
	for num in (body .. ":"):gmatch("([^:]*):") do
		i = i + 1
		ids[i] = tonumber(num) or 0
	end
	return #ids > 0 and ids or nil
end

-- Position-safe accessor into a parsed link: keeps 0 for empty fields.
function FD.LinkId(ids, pos)
	if type(ids) ~= "table" then return nil end
	local v = ids[pos]
	if v == nil or v == 0 then return nil end
	return v
end

function FD.LinkName(link)
	if type(link) ~= "string" then return nil end
	return link:match("%[(.-)%]")
end

-- Shared container slot scanner used by Bags.lua and Bank.lua.
-- Reads C_Container.GetContainerItemInfo once per slot (falls back to link APIs
-- when unavailable), uses info.itemID + FD.LinkIds, and queries C_Item.GetItemInfo
-- by hyperlink so random-suffix names and scaled item levels are preserved.
function FD.ScanContainerSlots(bagId, nSlots)
	local items, free = {}, 0
	local getInfo = type(C_Container) == "table" and C_Container.GetContainerItemInfo or nil
	local getLink = (type(C_Container) == "table" and C_Container.GetContainerItemLink) or GetContainerItemLink
	local getItemInfo = (type(C_Item) == "table" and C_Item.GetItemInfo) or GetItemInfo

	for s = 1, nSlots do
		local info = getInfo and FD.Try(getInfo, bagId, s) or nil
		local link = (type(info) == "table" and FD.Str(info.hyperlink)) or nil
		if not link and getLink then
			link = FD.Str(FD.Try(getLink, bagId, s))
		end
		local itemId = type(info) == "table" and FD.Num(info.itemID) or nil
		if link or itemId then
			local ids = link and FD.LinkIds(link) or nil
			if not itemId and ids then itemId = FD.Num(ids[1]) end
			local entry = { slot = s }
			FD.Put(entry, "link", link)
			FD.Put(entry, "itemId", itemId)
			FD.Put(entry, "name", FD.LinkName(link))
			if type(info) == "table" then
				FD.Put(entry, "count", FD.Num(info.stackCount))
				if info.isLocked ~= nil then entry.locked = (info.isLocked == true) end
				FD.Put(entry, "quality", FD.Num(info.quality))
				FD.Put(entry, "ilvl", FD.Num(info.level))
			end
			if getItemInfo and (link or itemId) then
				local n, _, q, ilvl, _, _, _, _, _, _, sell = FD.Try(getItemInfo, link or itemId)
				if not entry.name then FD.Put(entry, "name", FD.Str(n)) end
				if entry.quality == nil then FD.Put(entry, "quality", FD.Num(q)) end
				if entry.ilvl == nil then FD.Put(entry, "ilvl", FD.Num(ilvl)) end
				if sell ~= nil then FD.Put(entry, "sellPrice", FD.Num(sell)) end
			end
			items[#items + 1] = entry
		else
			free = free + 1
		end
	end
	return items, free
end

-- Rough byte estimate of a SavedVariables table (strings + numbers + key overhead).
function FD.ApproxSize(t, seen, depth)
	if type(t) ~= "table" then
		if type(t) == "string" then return #t + 2 end
		return 8
	end
	seen = seen or {}
	depth = depth or 0
	if depth > 40 then return 0 end
	if seen[t] then return 0 end
	seen[t] = true
	local n = 2
	for k, v in pairs(t) do
		if type(k) == "string" then n = n + #k + 2 else n = n + 8 end
		if type(v) == "table" then n = n + FD.ApproxSize(v, seen, depth + 1)
		elseif type(v) == "string" then n = n + #v + 2
		else n = n + 8 end
	end
	return n
end
