-- mail: SPEC section `mail = {capturedAt, items={{sender,subject,money,cod,daysLeft,
-- attachments={{itemId,link,count}}}}}` using the real GetInbox* return orders (item 26).
-- Keeps the previous scan (with capturedAt) when the window is closed.
local ADDON, FD = ...

local PREVIOUS = nil

local function Mail()
	-- while closed: keep the previous scan (nil leaves db.mail untouched)
	if not FD.win.mail then
		return PREVIOUS
	end

	-- nil count (no data yet) keeps the previous scan; only a real 0 writes empty
	local total = FD.Num(FD.Call(GetInboxNumItems))
	if total == nil then
		return PREVIOUS
	end
	if total == 0 then
		local out = { items = {}, capturedAt = FD.Call(GetServerTime) or FD.Call(GetTime) }
		PREVIOUS = out
		FD.Mark("mail", "GetInboxNumItems (empty)")
		return out
	end

	local out = { items = {} }
	local maxAttach = FD.Num(ATTACHMENTS_MAX_RECEIVE) or 12

	for i = 1, total do
		-- real order: packageIcon, stationeryIcon, sender, subject, money, COD, daysLeft, itemCount
		local _, _, sender, subject, money, cod, daysLeft, itemCount =
			FD.Call(GetInboxHeaderInfo, i)
		local entry = {}
		FD.Put(entry, "sender", FD.Str(sender))
		FD.Put(entry, "subject", FD.Str(subject))
		FD.Put(entry, "money", FD.Num(money))
		FD.Put(entry, "cod", FD.Num(cod))
		FD.Put(entry, "daysLeft", FD.Num(daysLeft))

		local nAttach = FD.Num(itemCount) or 0
		if nAttach > 0 then
			local attachments = {}
			-- Always scan 1..maxAttach because partial looting leaves gaps in earlier slots;
			-- stop early once all nAttach items are found.
			for j = 1, maxAttach do
				local _, itemID, _, count, quality = FD.Try(GetInboxItem, i, j)
				local id = FD.Num(itemID)
				if id then
					local item = { itemId = id }
					FD.Put(item, "count", FD.Num(count))
					FD.Put(item, "quality", FD.Num(quality))
					FD.Put(item, "link", FD.Str(FD.Try(GetInboxItemLink, i, j)))
					attachments[#attachments + 1] = item
					if #attachments >= nAttach then break end
				end
			end
			if #attachments > 0 then entry.attachments = attachments end
		end

		if next(entry) then
			out.items[#out.items + 1] = entry
		end
	end

	out.capturedAt = FD.Call(GetServerTime) or FD.Call(GetTime)
	PREVIOUS = out
	FD.Mark("mail", "GetInboxHeaderInfo/GetInboxItem/GetInboxItemLink")
	return out
end

FD.RegisterCollector("mail", Mail, { order = 60 })
