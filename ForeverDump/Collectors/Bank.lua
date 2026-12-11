-- bank: SPEC section `bank = {capturedAt, bags={ {bag, slots, free, items} }}`.
-- Bank tab bag ids come from Enum.BagIndex.CharacterBankTab_1..9 (item 25).
-- Keeps the previous scan (with capturedAt) when the window is closed.
local ADDON, FD = ...

local PREVIOUS = nil

local function BankType()
	if type(Enum) == "table" and type(Enum.BankType) == "table" and Enum.BankType.Character ~= nil then
		return Enum.BankType.Character
	end
	return 0
end

local function TabBagId(tabNo)
	if Enum and Enum.BagIndex and Enum.BagIndex["CharacterBankTab_" .. tabNo] ~= nil then
		return Enum.BagIndex["CharacterBankTab_" .. tabNo]
	end
	return nil
end

local function ScanTab(tabBagId, nSlots, tabName)
	local getNumSlots = (type(C_Container) == "table" and C_Container.GetContainerNumSlots) or GetContainerNumSlots
	if nSlots == nil and getNumSlots then
		nSlots = FD.Num(FD.Try(getNumSlots, tabBagId))
	end
	nSlots = nSlots or 0
	local items, free = FD.ScanContainerSlots(tabBagId, nSlots)
	local tab = { bag = tabBagId, slots = nSlots, free = free, items = items }
	FD.Put(tab, "name", FD.Str(tabName))
	return tab
end

local function Bank()
	-- while closed: keep the previous scan, do not wipe it
	if not FD.win.bank then
		return PREVIOUS
	end

	local bankType = BankType()
	local bags = {}
	local allTabs
	if C_Bank and C_Bank.FetchPurchasedBankTabData then
		allTabs = FD.Call(C_Bank.FetchPurchasedBankTabData, bankType)
	end

	if type(allTabs) == "table" and #allTabs > 0 then
		for i = 1, #allTabs do
			local details = allTabs[i]
			local bagId, tabName
			if type(details) == "table" then
				tabName = details.name
				-- Modern BankTabData.ID is already the Enum.BagIndex bag ID;
				-- fall back to 1-based tabID or loop index mapped via TabBagId.
				local directId = FD.Num(details.ID)
				if directId then
					bagId = directId
				else
					bagId = TabBagId(FD.Num(details.tabID) or i)
				end
			else
				bagId = TabBagId(i)
			end
			if bagId ~= nil then
				bags[#bags + 1] = ScanTab(bagId, nil, tabName)
			end
		end
		FD.Mark("bank", "C_Bank.FetchPurchasedBankTabData + C_Container")
	else
		local getNumSlots = (type(C_Container) == "table" and C_Container.GetContainerNumSlots) or GetContainerNumSlots
		local maxTabs = FD.Num(FD.Try(C_Bank and C_Bank.FetchMaxNumBankTabs, bankType)) or 9
		if getNumSlots then
			for tabNo = 1, maxTabs do
				local bagId = TabBagId(tabNo)
				if bagId ~= nil then
					local n = FD.Num(FD.Try(getNumSlots, bagId))
					if n and n > 0 then
						bags[#bags + 1] = ScanTab(bagId, n)
					end
				end
			end
		end
		FD.Mark("bank", "C_Container CharacterBankTab ids")
	end

	if #bags == 0 then return PREVIOUS end

	local out = { bags = bags }
	if C_Bank and C_Bank.FetchDepositedMoney then
		local money = FD.Num(FD.Call(C_Bank.FetchDepositedMoney, bankType))
		if money then out.depositedMoney = money end
	end

	out.capturedAt = FD.Call(GetServerTime) or FD.Call(GetTime)
	PREVIOUS = out
	return out
end

FD.RegisterCollector("bank", Bank, { order = 50 })
