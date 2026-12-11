-- settings: C_AddOns.GetAddOnInfo multi-return (item 46), loaded/enabled via the
-- dedicated APIs; real CVars and UI screen metrics.
local ADDON, FD = ...

local ADDON_MAX = 120

-- Build reverse map for Enum.AddOnEnableState (None=0, Some=1, All=2).
local enableStateLabels = nil
local cachedEnableEnum = nil
local function EnableStateLabel(state)
	local enumTbl = type(Enum) == "table" and type(Enum.AddOnEnableState) == "table" and Enum.AddOnEnableState or nil
	if enumTbl and cachedEnableEnum ~= enumTbl then
		cachedEnableEnum = enumTbl
		enableStateLabels = {}
		for k, v in pairs(enumTbl) do
			if type(v) == "number" then
				enableStateLabels[v] = tostring(k)
			end
		end
	end
	if enableStateLabels and enableStateLabels[state] then
		return enableStateLabels[state]
	end
	return tostring(state)
end

local function AddOns()
	local out = {}
	if type(C_AddOns) ~= "table" or type(C_AddOns.GetNumAddOns) ~= "function"
		or type(C_AddOns.GetAddOnInfo) ~= "function" then
		return out, 0
	end
	local n = FD.Num(FD.Call(C_AddOns.GetNumAddOns)) or 0
	if n == 0 then return out, 0 end

	local charName = FD.Str(FD.Try(UnitName, "player"))
	local getMeta = C_AddOns.GetAddOnMetadata
	local isLoadedFn = C_AddOns.IsAddOnLoaded
	local getEnableState = C_AddOns.GetAddOnEnableState
	local hasEnum = type(Enum) == "table" and type(Enum.AddOnEnableState) == "table"

	for i = 1, math.min(n, ADDON_MAX) do
		-- real returns: name, title, notes, loadable, reason, security
		local name, title, notes, loadable, reason, security =
			FD.Try(C_AddOns.GetAddOnInfo, i)
		name = FD.Str(name)
		if not name then break end
		local e = { name = name }
		FD.Put(e, "title", FD.Str(title))
		FD.Put(e, "notes", FD.Str(notes))
		if loadable ~= nil and not FD.IsSecret(loadable) then e.loadable = loadable == true end
		FD.Put(e, "reason", FD.Str(reason))
		FD.Put(e, "security", FD.Str(security))
		if getMeta then
			FD.Put(e, "version", FD.Str(FD.Try(getMeta, name, "Version")))
		end
		if isLoadedFn then
			local loadedOrLoading, loaded = FD.Try(isLoadedFn, name)
			local val = (loaded ~= nil) and loaded or loadedOrLoading
			if val ~= nil and not FD.IsSecret(val) then
				e.loaded = (val == true or val == 1)
			end
		end
		if getEnableState and charName then
			local state = FD.Num(FD.Try(getEnableState, name, charName))
			if state ~= nil then
				e.enabled = state
				if hasEnum then
					e.enabledLabel = EnableStateLabel(state)
				end
			end
		end
		out[#out + 1] = e
	end
	return out, n
end

-- Real WoW CVars read via C_CVar.GetCVar / global GetCVar (only non-nil CVars are emitted).
local CVAR_WHITELIST = {
	"gxWindowedResolution",
	"gxMaximize",
	"cameraDistanceMaxZoomFactor",
	"uiScale",
	"useUiScale",
	"realmName",
	-- Legacy aliases kept only if present on a custom build/harness
	"gxRes",
	"cameraDistanceMax",
	"realm1",
}

local function CVars()
	local out = {}
	local getCVar = (type(C_CVar) == "table" and C_CVar.GetCVar) or GetCVar
	if type(getCVar) ~= "function" then return out end
	local getDefault = (type(C_CVar) == "table" and C_CVar.GetCVarDefault) or GetCVarDefault

	for i = 1, #CVAR_WHITELIST do
		local name = CVAR_WHITELIST[i]
		local value = FD.Str(FD.Try(getCVar, name))
		if value ~= nil then
			local entry = { name = name, value = value }
			if type(getDefault) == "function" then
				local default = FD.Str(FD.Try(getDefault, name))
				if default ~= nil then entry.default = default end
			end
			out[#out + 1] = entry
		end
	end
	return out
end

local function UIInfo()
	local out = {}
	local w, h = FD.Try(GetPhysicalScreenSize)
	w, h = FD.Num(w), FD.Num(h)
	if w and h then
		out.screen = { width = w, height = h }
	end
	local uiW = FD.Num(FD.Try(GetScreenWidth))
	local uiH = FD.Num(FD.Try(GetScreenHeight))
	if uiW and uiH then
		out.uiResolution = { width = math.floor(uiW + 0.5), height = math.floor(uiH + 0.5) }
	end
	return out
end

local function Settings()
	local out = {}
	local addons, addonsTotal = AddOns()
	if #addons > 0 then
		out.addons = addons
		if addonsTotal > #addons then
			out.addonsTotal = addonsTotal
			out.addonsTruncated = true
		end
	end
	local cvars = CVars()
	if #cvars > 0 then out.cvars = cvars end
	local ui = UIInfo()
	FD.Put(ui, "locale", FD.Str(FD.Try(GetLocale)))
	if type(UIParent) == "table" and type(UIParent.GetEffectiveScale) == "function" then
		FD.Put(ui, "scale", FD.Num(FD.Try(UIParent.GetEffectiveScale, UIParent)))
	end
	if next(ui) ~= nil then out.ui = ui end
	if next(out) == nil then return nil end
	FD.Mark("settings", "C_AddOns.GetAddOnInfo(name,title,notes,loadable,reason,security)")
	return out
end

FD.RegisterCollector("settings", Settings, { order = 230 })
