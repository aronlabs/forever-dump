-- ForeverDump native Blizzard Settings panel (Esc -> Options -> AddOns -> ForeverDump).
-- Keeps every UI method call nil-safe via FD.W so missing templates/APIs never abort load.

local _, FD = ...

local INTERVAL_PRESETS = { 2, 5, 10, 15, 30 }

FD.optionsPanel = nil
FD.settingsCategory = nil
FD.optionControls = {}

local statusRows = {}
local intervalBtn = nil
local setupDone = false

local function W(obj, name, ...)
	if FD.W then return FD.W(obj, name, ...) end
	return nil
end

local function NextInterval(cur)
	cur = tonumber(cur) or 5
	for i = 1, #INTERVAL_PRESETS do
		if INTERVAL_PRESETS[i] > cur then
			return INTERVAL_PRESETS[i]
		end
	end
	return INTERVAL_PRESETS[1]
end

local function SetStatusRow(key, value, rCol, gCol, bCol)
	local row = statusRows[key]
	if not row then return end
	W(row.value, "SetText", tostring(value))
	if rCol and gCol and bCol then
		W(row.value, "SetTextColor", rCol, gCol, bCol)
	else
		W(row.value, "SetTextColor", 1, 1, 1)
	end
end

function FD.RefreshOptionsPanel(snap)
	if not FD.optionsPanel then return end
	if W(FD.optionsPanel, "IsShown") == false then return end
	local opts = FD.Options()

	for key, cb in pairs(FD.optionControls) do
		if cb then
			W(cb, "SetChecked", opts[key] == true)
		end
	end

	if intervalBtn then
		W(intervalBtn, "SetText", "Interval: " .. tostring(opts.intervalMinutes) .. " min")
	end

	local s = snap or FD.GetStatusSnapshot()
	SetStatusRow("character", s.who)
	SetStatusRow("lastSnap", s.lastSnapText)
	if s.state:sub(1, 10) == "collecting" then
		SetStatusRow("collectors", s.collectorText, 1, 0.82, 0.2)
	elseif s.state:find("paused", 1, true) then
		SetStatusRow("collectors", s.collectorText, 1, 0.65, 0.3)
	else
		SetStatusRow("collectors", s.collectorText)
	end
	SetStatusRow("slowest", s.slowestText or "n/a")
	SetStatusRow("events", s.eventsText .. "  (" .. s.sizeText .. ")")
	if s.errorCount == 0 then
		SetStatusRow("errors", s.errorsText, 0.35, 0.95, 0.45)
	else
		local detail = s.errorDetails[1] and (" — " .. s.errorDetails[1]) or ""
		SetStatusRow("errors", s.errorsText .. detail, 1, 0.35, 0.35)
	end
	SetStatusRow("client", s.buildText or "unknown")
end

function FD.OpenOptions()
	if InCombatLockdown and InCombatLockdown() then
		print("|cff66ccffForeverDump|r cannot open settings panel while in combat.")
		return true
	end
	if Settings and type(Settings.OpenToCategory) == "function" and FD.settingsCategory then
		local id = FD.settingsCategory.GetID and FD.settingsCategory:GetID() or FD.settingsCategory
		local ok = pcall(Settings.OpenToCategory, id)
		if ok then return true end
	end
	if type(InterfaceOptionsFrame_OpenToCategory) == "function" and FD.optionsPanel then
		pcall(InterfaceOptionsFrame_OpenToCategory, FD.optionsPanel)
		pcall(InterfaceOptionsFrame_OpenToCategory, FD.optionsPanel)
		return true
	end
	return false
end

function FD.SetupOptionsPanel()
	if setupDone then return end
	if type(CreateFrame) ~= "function" then return end
	local hasModern = (type(Settings) == "table" and type(Settings.RegisterCanvasLayoutCategory) == "function")
	local hasLegacy = (type(InterfaceOptions_AddCategory) == "function")
	if not hasModern and not hasLegacy then return end

	setupDone = true

	local panel = CreateFrame("Frame", "ForeverDumpOptionsPanel")
	panel.name = "ForeverDump"
	W(panel, "Hide")
	FD.optionsPanel = panel

	-- Header
	local title = W(panel, "CreateFontString", nil, "ARTWORK", "GameFontNormalLarge")
	W(title, "SetPoint", "TOPLEFT", 16, -16)
	W(title, "SetText", "|cff66ccffForeverDump|r  |cffaaaaaa" .. "v" .. tostring(FD.version) .. "|r")

	local subtitle = W(panel, "CreateFontString", nil, "ARTWORK", "GameFontHighlightSmall")
	W(subtitle, "SetPoint", "TOPLEFT", title, "BOTTOMLEFT", 0, -6)
	W(subtitle, "SetText", "Snapshots character state into SavedVariables for AI assistants, MCP servers, and external tools. Slash: /fd or /foreverdump")

	-- Section 1: Automation & Display
	local sec1 = W(panel, "CreateFontString", nil, "ARTWORK", "GameFontNormal")
	W(sec1, "SetPoint", "TOPLEFT", 16, -64)
	W(sec1, "SetText", "Snapshot & Display Options")

	local function MakeCheckbox(key, label, tooltip, yOffset, xOffset)
		local cb = CreateFrame("CheckButton", "ForeverDumpCB_" .. key, panel, "InterfaceOptionsCheckButtonTemplate")
		if not cb then return nil end
		W(cb, "SetPoint", "TOPLEFT", xOffset or 16, yOffset)
		local textObj = cb.Text or (cb.GetName and cb:GetName() and _G[cb:GetName() .. "Text"])
		if textObj then
			W(textObj, "SetText", label)
		else
			W(cb, "SetText", label)
		end
		cb.tooltipText = tooltip
		W(cb, "SetScript", "OnClick", function(self)
			local opts = FD.Options()
			local checked = W(self, "GetChecked")
			opts[key] = (checked == true or checked == 1)
			FD.RefreshAllUI()
		end)
		FD.optionControls[key] = cb
		return cb
	end

	MakeCheckbox(
		"autoSnapshots",
		"Enable automatic snapshots (login, level-up, quests, windows, periodic)",
		"Master switch for automatic snapshots. Manual /fd snap and buttons always work.",
		-86
	)
	MakeCheckbox(
		"windowSnapshots",
		"Capture window data automatically (Bank, Mail, Professions, Trainer)",
		"Automatically scans window-dependent collectors when those frames open or close.",
		-116
	)
	MakeCheckbox(
		"intervalSnapshots",
		"Enable periodic out-of-combat snapshots",
		"Runs a background time-sliced snapshot on a fixed interval while out of combat.",
		-146
	)

	intervalBtn = CreateFrame("Button", "ForeverDumpIntervalButton", panel, "UIPanelButtonTemplate")
	W(intervalBtn, "SetSize", 120, 22)
	W(intervalBtn, "SetPoint", "TOPLEFT", 310, -148)
	W(intervalBtn, "SetText", "Interval: 5 min")
	W(intervalBtn, "SetScript", "OnClick", function()
		local opts = FD.Options()
		opts.intervalMinutes = NextInterval(opts.intervalMinutes)
		FD.RefreshAllUI()
	end)

	MakeCheckbox(
		"chatSummaries",
		"Print chat summary on manual / reload snapshots",
		"Outputs a one-line snapshot summary in chat after /fd snap or /fd reload.",
		-176
	)
	MakeCheckbox(
		"verboseChat",
		"Also print chat summaries for automatic snapshots",
		"Logs every automatic snapshot to chat (off by default to keep chat clean).",
		-206
	)
	MakeCheckbox(
		"showPanelOnLogin",
		"Show floating status HUD (/fd ui) automatically on login",
		"Opens the compact draggable status HUD whenever you log in.",
		-236
	)

	-- Section 2: Quick Actions
	local sec2 = W(panel, "CreateFontString", nil, "ARTWORK", "GameFontNormal")
	W(sec2, "SetPoint", "TOPLEFT", 16, -276)
	W(sec2, "SetText", "Actions")

	local function MakeActionButton(name, label, width, xOffset, yOffset, onClick)
		local btn = CreateFrame("Button", name, panel, "UIPanelButtonTemplate")
		W(btn, "SetSize", width, 24)
		W(btn, "SetPoint", "TOPLEFT", xOffset, yOffset)
		W(btn, "SetText", label)
		W(btn, "SetScript", "OnClick", onClick)
		return btn
	end

	MakeActionButton("ForeverDumpOptSnapBtn", "Snapshot Now", 118, 16, -298, function()
		FD.TakeSnapshotFromPanel()
	end)
	MakeActionButton("ForeverDumpOptReloadBtn", "Snapshot & Reload", 136, 142, -298, function()
		FD.SnapshotAndReload()
	end)
	MakeActionButton("ForeverDumpOptHudBtn", "Toggle HUD", 104, 286, -298, function()
		FD.TogglePanel()
	end)
	MakeActionButton("ForeverDumpOptResetPosBtn", "Reset HUD Pos", 114, 398, -298, function()
		FD.ResetPanelPosition()
	end)
	MakeActionButton("ForeverDumpOptClearErrBtn", "Clear Errors", 104, 520, -298, function()
		FD.ClearErrors()
	end)

	-- Section 3: Live Status Card
	local sec3 = W(panel, "CreateFontString", nil, "ARTWORK", "GameFontNormal")
	W(sec3, "SetPoint", "TOPLEFT", 16, -340)
	W(sec3, "SetText", "Live Status")

	local card = CreateFrame("Frame", "ForeverDumpOptionsStatusCard", panel, "BackdropTemplate")
	W(card, "SetPoint", "TOPLEFT", 16, -360)
	W(card, "SetSize", 608, 148)
	W(card, "SetBackdrop", {
		bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background-Dark",
		edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
		edgeSize = 8,
		insets = { left = 4, right = 4, top = 4, bottom = 4 },
	})

	local rows = {
		{ key = "character",  label = "Character" },
		{ key = "lastSnap",   label = "Last snapshot" },
		{ key = "collectors", label = "Collectors" },
		{ key = "slowest",    label = "Slowest" },
		{ key = "events",     label = "Events / Size" },
		{ key = "errors",     label = "Errors" },
		{ key = "client",     label = "Client" },
	}
	for i = 1, #rows do
		local y = -(12 + (i - 1) * 18)
		local lbl = W(card, "CreateFontString", nil, "OVERLAY", "GameFontNormalSmall")
		W(lbl, "SetPoint", "TOPLEFT", card, "TOPLEFT", 12, y)
		W(lbl, "SetWidth", 105)
		W(lbl, "SetJustifyH", "LEFT")
		W(lbl, "SetText", rows[i].label)

		local val = W(card, "CreateFontString", nil, "OVERLAY", "GameFontHighlightSmall")
		W(val, "SetPoint", "TOPLEFT", card, "TOPLEFT", 122, y)
		W(val, "SetWidth", 474)
		W(val, "SetJustifyH", "LEFT")

		statusRows[rows[i].key] = { label = lbl, value = val }
	end

	W(panel, "SetScript", "OnShow", function() FD.RefreshOptionsPanel() end)

	if hasModern then
		local category = Settings.RegisterCanvasLayoutCategory(panel, panel.name)
		Settings.RegisterAddOnCategory(category)
		FD.settingsCategory = category
	elseif hasLegacy then
		InterfaceOptions_AddCategory(panel)
	end
end
