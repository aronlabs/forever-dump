-- Standalone Lua 5.1 unit test harness for ForeverDump (zero external dependencies).
-- Verifies every file loads cleanly in TOC order, works with zero optional addons installed,
-- and validates core Interface 16001 collector behavior.

local passed = 0
local function assert_eq(actual, expected, msg)
	if actual ~= expected then
		error(string.format("FAIL: %s (expected %s, got %s)", tostring(msg), tostring(expected), tostring(actual)), 2)
	end
	passed = passed + 1
end

local function assert_true(val, msg)
	if not val then
		error("FAIL: " .. tostring(msg or "expected truthy"), 2)
	end
	passed = passed + 1
end

local function ReadTocFiles(tocPath)
	local files = {}
	local f = assert(io.open(tocPath, "r"))
	for line in f:lines() do
		line = line:gsub("\r$", ""):match("^%s*(.-)%s*$")
		if line ~= "" and line:sub(1, 1) ~= "#" then
			files[#files + 1] = "ForeverDump/" .. line
		end
	end
	f:close()
	return files
end

local function NewMockEnv()
	local frames = {}
	local nowTime = 1000
	local g = setmetatable({}, { __index = _G })
	g._G = g
	g.SlashCmdList = {}
	g.print = function() end
	g.GetTime = function() return nowTime end
	g.GetServerTime = function() return 1700000000 end
	g.debugprofilestop = function() return nowTime * 1000 end
	g.GetLocale = function() return "enUS" end
	g.GetBuildInfo = function() return "1.60.1", 71037, "Nov 12 2025", "16001" end
	g.GetRealmName = function() return "TestRealm" end
	g.GetNormalizedRealmName = function() return "TestRealm" end
	g.UnitName = function(u) return u == "player" and "Aldric" or nil end
	g.UnitFullName = function() return "Aldric", "TestRealm" end
	g.UnitGUID = function() return "Player-1-00000001" end
	g.UnitClass = function() return "Rogue", "ROGUE", 4 end
	g.UnitRace = function() return "Human", "HUMAN" end
	g.UnitFactionGroup = function() return "Alliance" end
	g.UnitSex = function() return 2 end
	g.UnitLevel = function() return 40 end
	g.UnitXP = function() return 5000 end
	g.UnitXPMax = function() return 20000 end
	g.UnitHealth = function() return 1200 end
	g.UnitHealthMax = function() return 1200 end
	g.UnitPowerType = function() return 3, "ENERGY" end
	g.UnitPower = function(_, i) return i == 3 and 100 or 0 end
	g.UnitPowerMax = function(_, i) return i == 3 and 100 or 0 end
	g.UnitAffectingCombat = function() return false end
	g.InCombatLockdown = function() return false end
	g.GetMoney = function() return 54321 end
	g.GetZoneText = function() return "Elwynn Forest" end
	g.GetSubZoneText = function() return "Goldshire" end
	g.GetBindLocation = function() return "Goldshire" end
	g.IsResting = function() return true end
	g.GetXPExhaustion = function() return 4000 end
	g.issecretvalue = function(v) return v == "SECRET" end
	g.UIParent = { GetEffectiveScale = function() return 0.75 end }
	g.GetPhysicalScreenSize = function() return 1920, 1080 end
	g.GetScreenWidth = function() return 1920 end
	g.GetScreenHeight = function() return 1080 end

	g.Enum = {
		BagIndex = { Backpack = 0, Bag_1 = 1, Bag_2 = 2, Bag_3 = 3, Bag_4 = 4, ReagentBag = 5, Keyring = 6 },
		BankType = { Character = 0 },
		SpellBookSpellBank = { Player = 0 },
		SpellBookItemType = { Spell = 1 },
		AddOnEnableState = { None = 0, Some = 1, All = 2 },
	}

	g.GetInventoryItemLink = function(_, slot)
		if slot == 16 then
			return "|cnIQ2:|Hitem:2654:4949:1:2:0:0:0:0:0:0|h[Fine Dagger of the Monkey]|h|r"
		end
		return nil
	end
	g.C_Item = {
		GetItemInfo = function(arg)
			return "Fine Dagger", "item:2654:::::::::", 2, 35, 30, "Weapon", "Daggers", 1, "INVTYPE_WEAPON", 135641, 4500
		end,
		GetItemInfoInstant = function(id) return tonumber(id) end,
		IsBound = function() return true end,
	}
	g.C_Container = {
		GetContainerNumSlots = function(bag) return bag == 0 and 2 or 0 end,
		GetContainerItemInfo = function(bag, slot)
			if bag == 0 and slot == 1 then
				return {
					itemID = 2654,
					stackCount = 1,
					isLocked = false,
					quality = 2,
					hyperlink = "|cnIQ2:|Hitem:2654:::::::::|h[Fine Dagger of the Owl]|h|r",
				}
			end
			return nil
		end,
		GetBagName = function(bag) return bag == 0 and "Backpack" or nil end,
	}
	g.C_TradeSkillUI = {
		GetBaseProfessionInfo = function() return { professionName = "Leatherworking" } end,
		GetAllRecipeIDs = function() return { 101 } end,
		GetRecipeInfo = function() return { name = "Light Armor Kit", learned = true, relativeDifficulty = 0 } end,
		GetRecipeSchematic = function()
			return {
				outputItemID = 2304,
				reagentSlotSchematics = {
					{ required = true, quantityRequired = 1, reagents = { { itemID = 2318, name = "Light Leather" } } },
					{ required = false, quantityRequired = 1, reagents = { { itemID = 9999, name = "Optional" } } },
				},
			}
		end,
	}
	g.C_FriendList = {
		GetNumFriends = function() return 0 end,
		GetNumIgnores = function() return 1 end,
		GetIgnoreName = function(i) return i == 1 and "Spammer" or nil end,
	}
	g.C_AddOns = {
		GetNumAddOns = function() return 1 end,
		GetAddOnInfo = function() return "ForeverDump", "ForeverDump", "", true, "", "INSECURE" end,
		GetAddOnMetadata = function() return "1.0.0" end,
		IsAddOnLoaded = function() return true, true end,
		GetAddOnEnableState = function() return 2 end,
	}
	g.Settings = {
		RegisterCanvasLayoutCategory = function(panel, name)
			return { panel = panel, name = name, GetID = function() return "CAT_" .. name end }
		end,
		RegisterAddOnCategory = function() end,
		OpenToCategory = function() end,
	}

	local noop = function() end
	local widgetMeta = { __index = function(_, k) if k:sub(1, 1) == "_" then return nil end return noop end }
	g.CreateFrame = function(frameType, name)
		local f = { _name = name, _events = {}, _scripts = {}, _shown = true }
		function f:RegisterEvent(ev) self._events[ev] = true end
		function f:RegisterUnitEvent(ev) self._events[ev] = true end
		function f:UnregisterEvent(ev) self._events[ev] = nil end
		function f:SetScript(kind, fn) self._scripts[kind] = fn end
		function f:Show() self._shown = true end
		function f:Hide() self._shown = false end
		function f:IsShown() return self._shown end
		function f:GetName() return self._name end
		function f:CreateFontString() return setmetatable({}, widgetMeta) end
		if frameType == "CheckButton" then
			f.Text = f:CreateFontString()
		end
		setmetatable(f, widgetMeta)
		if name then g[name] = f end
		frames[#frames + 1] = f
		return f
	end

	local ns = {}
	for _, path in ipairs(ReadTocFiles("ForeverDump/ForeverDump.toc")) do
		local chunk, err = loadfile(path)
		assert(chunk, "loadfile failed for " .. path .. ": " .. tostring(err))
		setfenv(chunk, g)
		chunk("ForeverDump", ns)
	end

	local function fire(ev, ...)
		for i = 1, #frames do
			local f = frames[i]
			if f._events[ev] and f._scripts.OnEvent then
				f._scripts.OnEvent(f, ev, ...)
			end
		end
	end

	local function run(ticks, dt)
		dt = dt or 0.1
		for _ = 1, ticks do
			nowTime = nowTime + dt
			for i = 1, #frames do
				local f = frames[i]
				if f._scripts.OnUpdate then f._scripts.OnUpdate(f, dt) end
			end
		end
	end

	return { g = g, ns = ns, fire = fire, run = run }
end

-- Boot with ZERO third-party addons installed (no ForeverLevelingBiS_API, etc.)
local env = NewMockEnv()
env.fire("ADDON_LOADED", "ForeverDump")
env.fire("PLAYER_LOGIN")
env.run(60)

local db = env.g.ForeverDumpCharDB
local ad = env.g.ForeverDumpDB

assert_true(type(db) == "table", "ForeverDumpCharDB created")
assert_eq(#db.meta.errors, 0, "zero collector errors with no optional addons")
assert_eq(db.gear_bis, nil, "gear_bis cleanly omitted when ForeverLevelingBiS is absent")
assert_eq(db.identity.name, "Aldric", "identity name captured")
assert_true(ad.characters["Aldric-TestRealm"] ~= nil, "UnitFullName 2-return preserves realm key")
assert_eq(#db.stats.power, 1, "Rogue has single Energy power entry")
assert_eq(db.stats.power[1].type, "ENERGY", "Rogue Energy captured without Mana/Rage break")
assert_eq(db.stats.power[1].max, 100, "Rogue Energy max=100")
assert_eq(db.equipment[1].itemId, 2654, "cnIQ2 equipment link parsed itemId")
assert_eq(db.bags[1].items[1].itemId, 2654, "cnIQ2 bag link parsed itemId")
assert_eq(db.bags[1].items[1].name, "Fine Dagger of the Owl", "random suffix preserved in bag item name")
assert_eq(db.bags[1].items[1].sellPrice, 4500, "sellPrice captured")
assert_eq(db.social.ignored[1], "Spammer", "C_FriendList.GetNumIgnores/GetIgnoreName works")
assert_eq(db.settings.addons[1].enabledLabel, "All", "Enum.AddOnEnableState reverse-mapped")

-- Open trade skill window -> captures Leatherworking via professionName and skips optional reagent
env.fire("TRADE_SKILL_SHOW")
env.run(60)
assert_true(db.recipes and db.recipes["Leatherworking"] ~= nil, "recipes captured via professionName")
assert_eq(#db.recipes["Leatherworking"].list[1].reagents, 1, "optional reagent slot skipped")

print(string.format("All ForeverDump standalone tests passed! (%d assertions)", passed))
