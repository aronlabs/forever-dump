-- talents: SPEC section `talents = {spec, unspent, spent, trees, legacy}`; classic
-- GetTalentInfo return layout (item 33): name, icon, tier, column, rank, maxRank,
-- isSelectable, spellID.
-- Round-5: the real 16001 client answers the retail-style namespaces (C_Traits has
-- GetConfigInfo/GetTreeNodes/GetNodeInfo/..., C_ClassTalents has GetActiveConfigID/
-- GetConfigIDsBySpecID/..., C_SpecializationInfo has GetTalentInfo/...; note it has
-- NO C_Traits.GetConfigEntryIDs), so every attempt below runs independently and
-- records its raw outcome into `talents.diag` ({ok, value, count}, capped).
-- Structured data merges into `trees` / `spec` / `unspent` / `selected`; the
-- path(s) that yielded rows are recorded in apiPaths.talents. The section is NEVER
-- omitted: with no rows it is still written as {unavailable=true, tried=..., diag=...}.
local ADDON, FD = ...

local DIAG_CAP = 200   -- keep the diagnostic map bounded (round 6: deeper dumps)
local SHORT_CAP = 700  -- max characters per recorded diag value (Usage strings fit)
local TIER_MAX = 7
local COL_MAX = 5
local ID_MAX = 60

-- shallow serialisation for diag: scalars via tostring, tables as {k=v,...}
-- (sorted keys, max 20 pairs, nested tables expanded one level, first 20 items)
local function Dump(v, depth)
	if v == nil then return "nil" end
	local t = type(v)
	if t == "number" or t == "boolean" then return tostring(v) end
	if t ~= "table" then return tostring(v) end
	if (depth or 0) >= 2 then
		local n = 0
		for _ in pairs(v) do n = n + 1 end
		return "table:" .. n
	end
	local keys = {}
	for k in pairs(v) do keys[#keys + 1] = k end
	table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
	local parts = {}
	for i = 1, math.min(#keys, 20) do
		local k = keys[i]
		parts[#parts + 1] = tostring(k) .. "=" .. Dump(v[k], (depth or 0) + 1)
	end
	local s = "{" .. table.concat(parts, ",") .. "}"
	if #keys > 20 then s = s .. "(+" .. (#keys - 20) .. ")" end
	return s
end

-- first string among the (possibly many) return values of a call
local function FirstString(...)
	local n = select("#", ...)
	for i = 1, n do
		local v = select(i, ...)
		if type(v) == "string" and not FD.IsSecret(v) and v ~= "" then return v end
	end
	return nil
end

-- Helper to pack pcall returns without losing trailing/embedded nils (Lua 5.1 safe).
local function PackCall(ok, ...)
	return ok, select("#", ...), { ... }
end

-- call an API, record raw return values into diag[step] (only for summary/failed calls
-- when fastMode is true, or all calls up to DIAG_CAP during shape discovery).
local function Call(diag, nDiag, step, fn, ...)
	if type(fn) ~= "function" then
		if nDiag[1] < DIAG_CAP then
			nDiag[1] = nDiag[1] + 1
			diag[step] = { ok = false, value = "missing" }
		end
		return nil
	end
	local ok, n, r = PackCall(pcall(fn, ...))
	if nDiag[1] < DIAG_CAP then
		nDiag[1] = nDiag[1] + 1
		local vals = {}
		for i = 1, n do vals[i] = Dump(r[i], 0) end
		local val = table.concat(vals, " | ")
		if #val > SHORT_CAP then val = val:sub(1, SHORT_CAP) end
		if ok then diag[step] = { ok = true, value = val, count = n }
		else diag[step] = { ok = false, value = val } end
	end
	if not ok or n == 0 then return nil end
	return unpack(r, 1, n)
end

-- Fast per-node call: skips Dump()/table.sort() overhead on the 100+ inner node/entry
-- calls (which get pruned anyway once rows exist), while still recording failures in diag.
local function FastCall(diag, nDiag, step, fn, ...)
	if type(fn) ~= "function" then return nil end
	local ok, a, b, c, d, e, f, g, h = pcall(fn, ...)
	if not ok then
		if nDiag[1] < DIAG_CAP then
			nDiag[1] = nDiag[1] + 1
			diag[step] = { ok = false, value = tostring(a):sub(1, SHORT_CAP) }
		end
		return nil
	end
	return a, b, c, d, e, f, g, h
end

local function Talents()
	local diag, nDiag = {}, { 0 }
	local result = {}
	local trees = {}
	local tried
	local selected, selectedSeen = {}, {}
	local specNames = {}
	local paths = {}

	local function addSelected(id)
		if not id or selectedSeen[id] then return end
		selectedSeen[id] = true
		selected[#selected + 1] = id
	end

	local function SpellName(id)
		if type(C_Spell) ~= "table" then return nil end
		return FD.Str(FD.Try(C_Spell.GetSpellName, id))
	end

	-- ------------------------------------------------------------ (classic globals)
	tried = {}
	tried[1] = "classic GetNumTalentTabs/GetTalentInfo"
	tried[2] = "C_SpecializationInfo"
	tried[3] = "C_ClassTalents+C_Traits"
	tried[4] = "unspent APIs"
	local okC, classic = pcall(function()
		if type(GetNumTalentTabs) ~= "function" then return nil end
		local tabs = FD.Num(Call(diag, nDiag, "classic.GetNumTalentTabs", GetNumTalentTabs))
		if not tabs or tabs == 0 then return nil end
		local out, spent = {}, {}
		local spec, specPoints, anyRank = nil, -1, false
		for tab = 1, tabs do
			local tabName, icon, _, _, specId =
				Call(diag, nDiag, "classic.GetTalentTabInfo." .. tab, GetTalentTabInfo, tab)
			local tree = { talents = {}, points = 0 }
			if type(tabName) == "string" then tree.name = tabName end
			local n = FD.Num(Call(diag, nDiag, "classic.GetNumTalents." .. tab, GetNumTalents, tab))
			if n and n > 0 then
				for i = 1, n do
					-- classic: name, icon, tier, column, rank, maxRank, isSelectable, spellID
					local name, _, tier, column, rank, maxRank, selectable, spellID =
						FastCall(diag, nDiag, "classic.GetTalentInfo." .. tab .. "." .. i,
							GetTalentInfo, tab, i)
					if name then
						local e = { name = tostring(name) }
						local id = FD.Num(spellID)
						if id then e.id = id end
						FD.Put(e, "tier", FD.Num(tier))
						FD.Put(e, "col", FD.Num(column))
						if e.tier then e.row = e.tier end
						rank = FD.Num(rank)
						maxRank = FD.Num(maxRank)
						if rank then e.rank = rank; anyRank = true end
						if rank and rank > 0 then
							tree.points = tree.points + rank
							if id then addSelected(id) end
						end
						if maxRank then e.max = maxRank end
						if selectable ~= nil then e.selectable = (selectable == true or selectable == 1) end
						tree.talents[#tree.talents + 1] = e
					end
				end
			end
			spent[tab] = tree.points
			if type(tabName) == "string" and tree.points > specPoints then
				spec, specPoints = tabName, tree.points
			end
			if icon then tree.icon = FD.Num(icon) end
			if specId then tree.specId = FD.Num(specId) end
			out[#out + 1] = tree
		end
		local res = { trees = out, spent = spent }
		if spec then res.spec = spec end
		local unspent = FD.Num(FD.Try(GetNumUnspentTalents))
		if unspent ~= nil then res.unspent = unspent end
		local group = FD.Num(FD.Try(GetActiveTalentGroup))
		if group then res.group = group end
		if not anyRank then
			local legacy
			local spentPts = FD.Num(FD.Try(GetNumLegacyTalentPoints))
			if spentPts then legacy = { pointsSpent = spentPts }
			else
				local avail = FD.Num(FD.Try(GetNumAvailableLegacyTalentPoints))
				if avail then legacy = { pointsAvailable = avail } end
			end
			if legacy then res.legacy = legacy end
		end
		return res
	end)
	if okC and type(classic) == "table" and classic.trees and #classic.trees > 0 then
		for _, t in ipairs(classic.trees) do trees[#trees + 1] = t end
		result.spec = classic.spec
		result.spent = classic.spent
		if classic.unspent ~= nil then result.unspent = classic.unspent end
		if classic.group then result.group = classic.group end
		if classic.legacy then result.legacy = classic.legacy end
		paths[#paths + 1] = "classic GetNumTalentTabs/GetTalentInfo"
		diag["attempt.classic"] = { ok = true, value = "rows=" .. #classic.trees }
	else
		diag["attempt.classic"] = { ok = false, value = "no rows" }
	end

	-- ------------------------------------------------------------ (a) spec list
	local active
	local classID, className
	if type(C_SpecializationInfo) == "table" then
		local ns = C_SpecializationInfo
		active = FD.Num(Call(diag, nDiag, "C_SpecializationInfo.GetSpecialization",
			ns.GetSpecialization))
		local specCount = FD.Num(Call(diag, nDiag, "GetNumSpecializations", GetNumSpecializations))
		if not specCount then
			specCount = FD.Num(Call(diag, nDiag, "C_SpecializationInfo.GetNumSpecializationsForClassID",
				ns.GetNumSpecializationsForClassID))
		end
		if not specCount or specCount == 0 then specCount = 3 end
		local got = 0
		for i = 1, math.min(specCount, 8) do
			-- the real client returns 7 values (first may be the numeric specID,
			-- e.g. 1488); all returns go to diag, the name is the first string
			local nm = FirstString(Call(diag, nDiag,
				"C_SpecializationInfo.GetSpecializationInfo." .. i,
				ns.GetSpecializationInfo, i))
			if nm then
				specNames[i] = nm
				got = got + 1
			end
		end
		-- diagnostic extras (recorded, not required for rows)
		Call(diag, nDiag, "C_SpecializationInfo.GetActiveSpecGroup", ns.GetActiveSpecGroup)
		local specIDs = Call(diag, nDiag, "C_SpecializationInfo.GetSpecIDs", ns.GetSpecIDs)
		local firstSpec = type(specIDs) == "table" and FD.Num(specIDs[1]) or nil
		-- classID: UnitClass 3rd return (retail), else derived from the first spec id
		if type(UnitClass) == "function" then
			local cname, ctok, cid = Call(diag, nDiag, "UnitClass.player", UnitClass, "player")
			classID = FD.Num(cid)
			if type(cname) == "string" then className = cname
			elseif type(ctok) == "string" then className = ctok end
		end
		-- probe GetClassIDFromSpecID regardless so its shape is known too
		local derived
		if firstSpec and type(ns.GetClassIDFromSpecID) == "function" then
			derived = FD.Num(Call(diag, nDiag,
				"C_SpecializationInfo.GetClassIDFromSpecID." .. firstSpec,
				ns.GetClassIDFromSpecID, firstSpec))
		end
		if not classID then classID = derived end
		if classID then
			local ids2 = Call(diag, nDiag, "C_SpecializationInfo.GetSpecIDs.class" .. classID,
				ns.GetSpecIDs, classID)
			if not firstSpec and type(ids2) == "table" then firstSpec = FD.Num(ids2[1]) end
			local cnt = FD.Num(Call(diag, nDiag,
				"C_SpecializationInfo.GetNumSpecializationsForClassID.class" .. classID,
				ns.GetNumSpecializationsForClassID, classID))
			if (not specCount or specCount == 0) and cnt then specCount = cnt end
		end
		if firstSpec then
			diag["probe.firstSpecID"] = { ok = true, value = tostring(firstSpec) }
		end
		if classID then
			diag["probe.classID"] = { ok = true, value = tostring(classID) }
		end
		Call(diag, nDiag, "C_SpecializationInfo.HasPlayerEarnedATalentPoint",
			ns.HasPlayerEarnedATalentPoint)
		if got > 0 then
			if not result.spec then
				result.spec = (active and specNames[active]) or specNames[1]
			end
			paths[#paths + 1] = "C_SpecializationInfo"
			diag["attempt.C_SpecializationInfo"] = { ok = true, value = "specs=" .. got }
		else
			diag["attempt.C_SpecializationInfo"] = { ok = false, value = "no spec names" }
		end

		-- -------------------------------------------------------- (b) talent grid
		-- C_SpecializationInfo.GetTalentInfo(talentID) -> spellID, selected, tier,
		-- column, known.
		local grid = {}
		local bySpellId = {}
		if type(ns.GetTalentInfo) == "function" then
			for id = 1, ID_MAX do
				local spellID, sel, tier, column, known =
					FastCall(diag, nDiag, "C_SpecializationInfo.GetTalentInfo." .. id,
						ns.GetTalentInfo, id)
				if spellID == nil then break end
				spellID = FD.Num(spellID)
				if spellID and not bySpellId[spellID] then
					local e = { id = spellID }
					local nm = SpellName(spellID)
					if nm then e.name = nm end
					FD.Put(e, "tier", FD.Num(tier))
					FD.Put(e, "col", FD.Num(column))
					if e.tier then e.row = e.tier end
					local selB = (sel == true or sel == 1)
					local knownB = (known == true or known == 1)
					e.selected = selB
					e.known = knownB
					e.rank = selB and 1 or (knownB and 1 or 0)
					if e.rank == 1 then addSelected(spellID) end
					bySpellId[spellID] = e
					grid[#grid + 1] = e
				end
			end
		end
		-- per-tier labels
		local ctx = active or 1
		if type(GetTalentTierInfo) == "function" then
			for tier = 1, TIER_MAX do
				local tn = FastCall(diag, nDiag, "GetTalentTierInfo." .. tier,
					GetTalentTierInfo, tier, ctx)
				if tn == nil then break end
			end
		end
		-- global GetTalentInfoByID fills ranks/names the grid call left blank (O(1) lookup)
		if type(GetTalentInfoByID) == "function" then
			for id = 1, ID_MAX do
				local name, _, tier, column, rank, maxRank, isSelectable, spellID =
					FastCall(diag, nDiag, "GetTalentInfoByID." .. id, GetTalentInfoByID, id, ctx)
				if name == nil then break end
				spellID = FD.Num(spellID)
				if spellID then
					local existing = bySpellId[spellID]
					if not existing then
						existing = { id = spellID }
						bySpellId[spellID] = existing
						grid[#grid + 1] = existing
					end
					if type(name) == "string" and not FD.IsSecret(name) then existing.name = name end
					if not existing.tier then FD.Put(existing, "tier", FD.Num(tier)) end
					if not existing.col then FD.Put(existing, "col", FD.Num(column)) end
					if existing.tier then existing.row = existing.tier end
					local r = FD.Num(rank)
					if r ~= nil then
						existing.rank = r
						if r > 0 then addSelected(spellID) end
					end
					local m = FD.Num(maxRank)
					if m then existing.max = m end
					if isSelectable ~= nil then
						existing.selectable = (isSelectable == true or isSelectable == 1)
					end
				end
			end
		end
		if #grid > 0 then
			local pts = 0
			for _, e in ipairs(grid) do
				local r = e.rank or 0
				if r > 0 then pts = pts + r end
			end
			trees[#trees + 1] = {
				name = (active and specNames[active]) or specNames[1] or "Spec",
				talents = grid, points = pts,
			}
			if paths[#paths] ~= "C_SpecializationInfo" then paths[#paths + 1] = "C_SpecializationInfo" end
		end
	end

	-- ------------------------------------------------------------ (c) traits config
	if type(C_ClassTalents) == "table" and type(C_Traits) == "table" then
		local ccl, ctr = C_ClassTalents, C_Traits
		local configID = FD.Num(Call(diag, nDiag, "C_ClassTalents.GetActiveConfigID",
			ccl.GetActiveConfigID))
		if not configID and active then
			local ids = Call(diag, nDiag, "C_ClassTalents.GetConfigIDsBySpecID." .. active,
				ccl.GetConfigIDsBySpecID, active)
			if type(ids) == "table" then configID = FD.Num(ids[1]) end
		end
		if not configID then
			for t = 1, 3 do
				local ids = Call(diag, nDiag, "C_Traits.GetConfigsByType." .. t,
					ctr.GetConfigsByType, t)
				if type(ids) == "table" and FD.Num(ids[1]) then
					configID = FD.Num(ids[1])
					break
				end
			end
		end
		if not configID then
			for sid = 0, 1 do
				local id = FD.Num(Call(diag, nDiag, "C_Traits.GetConfigIDBySystemID." .. sid,
					ctr.GetConfigIDBySystemID, sid))
				if id then configID = id break end
			end
		end
		if configID then
			Call(diag, nDiag, "C_ClassTalents.IsConfigPopulated", ccl.IsConfigPopulated, configID)
			local treeIDs
			local cfg = Call(diag, nDiag, "C_Traits.GetConfigInfo", ctr.GetConfigInfo, configID)
			if type(cfg) == "table" then
				-- log every key so the next run reveals the real shape
				local ks = {}
				for k in pairs(cfg) do ks[#ks + 1] = tostring(k) end
				table.sort(ks)
				local kvals = table.concat(ks, ",")
				if #kvals > SHORT_CAP then kvals = kvals:sub(1, SHORT_CAP) end
				diag["C_Traits.GetConfigInfo.keys"] = { ok = true, value = kvals }
				-- accept the tree id list under any common key name...
				for _, k in ipairs({ "trees", "treeIDs", "traitTreeIDs", "treesIDs",
					"connectedNodeIDs" }) do
					if type(cfg[k]) == "table" and #cfg[k] > 0 then treeIDs = cfg[k] break end
				end
				-- ...or as the plain array part of the result
				if (not treeIDs or #treeIDs == 0) and #cfg > 0 then
					local allNum = true
					for _, v in ipairs(cfg) do
						if type(v) ~= "number" then allNum = false break end
					end
					if allNum then treeIDs = cfg end
				end
			end
			if (not treeIDs or #treeIDs == 0) and active then
				local tid = FD.Num(Call(diag, nDiag, "C_ClassTalents.GetTraitTreeForSpec." .. active,
					ccl.GetTraitTreeForSpec, active))
				if tid then treeIDs = { tid } end
			end

			local function FromEntry(entryID)
				local einfo = FastCall(diag, nDiag, "C_Traits.GetEntryInfo." .. tostring(entryID),
					ctr.GetEntryInfo, configID, entryID)
				if type(einfo) ~= "table" then return nil end
				local defID = einfo.definitionID
				if not defID then return nil end
				local def = FastCall(diag, nDiag, "C_Traits.GetDefinitionInfo." .. tostring(defID),
					ctr.GetDefinitionInfo, defID)
				local spellID = type(def) == "table" and FD.Num(def.spellID) or nil
				if not spellID then return nil end
				return spellID, FD.Num(def.maxRank), einfo
			end

			local traitRows = false

			if treeIDs and #treeIDs > 0 then
				for _, treeID in ipairs(treeIDs) do
					local key = tostring(treeID)
					local tree = { name = "Tree " .. key, talents = {}, points = 0 }
					local ti = Call(diag, nDiag, "C_Traits.GetTreeInfo." .. key, ctr.GetTreeInfo, treeID)
					if ti == nil then
						-- some builds take (configID, treeID); cheap second probe
						ti = Call(diag, nDiag, "C_Traits.GetTreeInfo.2arg." .. key,
							ctr.GetTreeInfo, configID, treeID)
					end
					if type(ti) == "table" then
						if type(ti.name) == "string" then tree.name = ti.name end
						FD.Put(tree, "specId", FD.Num(ti.specID))
					end
					-- cheap sibling probes (shape discovery only)
					if type(ctr.GetSystemIDByTreeID) == "function" then
						Call(diag, nDiag, "C_Traits.GetSystemIDByTreeID." .. key,
							ctr.GetSystemIDByTreeID, treeID)
					end
					if type(ctr.GetSubTreeInfo) == "function" then
						Call(diag, nDiag, "C_Traits.GetSubTreeInfo." .. key,
							ctr.GetSubTreeInfo, treeID)
					end
					if tree.name == "Tree " .. key then
						-- no real tree name on this client: use the class name
						tree.name = className or tree.name
					end
					local nodes = FastCall(diag, nDiag, "C_Traits.GetTreeNodes." .. key,
						ctr.GetTreeNodes, treeID)
					if type(nodes) == "table" then
						-- first pass: raw node data + resolved spell ids
						local raw = {}
						for ni = 1, math.min(#nodes, 120) do
							local nodeID = nodes[ni]
							local info = FastCall(diag, nDiag, "C_Traits.GetNodeInfo." .. tostring(nodeID),
								ctr.GetNodeInfo, configID, nodeID)
							if type(info) == "table" then
								local rank = FD.Num(info.currentRankIndex) or FD.Num(info.currentRank) or 0
								local maxR = FD.Num(info.maxRanks) or FD.Num(info.maxRank)
								local x, y = FD.Num(info.posX), FD.Num(info.posY)
								local activeEntryID
								if type(info.activeEntry) == "table" then
									activeEntryID = FD.Num(info.activeEntry.entryID) or FD.Num(info.activeEntry.id)
								else
									activeEntryID = FD.Num(info.activeEntry) or FD.Num(info.activeEntryID)
								end
								local spellID, defMax
								if activeEntryID then spellID, defMax = FromEntry(activeEntryID) end
								if not spellID and type(info.entryIDs) == "table" then
									for _, eid in ipairs(info.entryIDs) do
										spellID, defMax = FromEntry(eid)
										if spellID then break end
									end
								end
								if spellID then
									raw[#raw + 1] = {
										id = spellID, rank = rank,
										max = defMax or maxR,
										name = SpellName(spellID),
										x = x, y = y,
										nodeId = nodeID, entryId = activeEntryID,
									}
								end
							end
						end
						-- second pass: tier/col are SMALL ints derived from the raw
						-- posX/posY: step = the smallest positive gap between the
						-- distinct coordinate values of this tree; index =
						-- round((pos-min)/step)+1. Raw coords stay in posX/posY.
						local function StepOf(vals)
							local seen, sorted = {}, {}
							for _, v in ipairs(vals) do
								if v and not seen[v] then seen[v] = true sorted[#sorted + 1] = v end
							end
							table.sort(sorted)
							local step
							for i = 2, #sorted do
								local d = sorted[i] - sorted[i - 1]
								if d > 0 and (not step or d < step) then step = d end
							end
							return step or 1, sorted[1] or 0
						end
						local xs, ys = {}, {}
						for _, r in ipairs(raw) do
							xs[#xs + 1] = r.x
							ys[#ys + 1] = r.y
						end
						local xStep, xMin = StepOf(xs)
						local yStep, yMin = StepOf(ys)
						for _, r in ipairs(raw) do
							local e = { id = r.id, rank = r.rank }
							if r.name then e.name = r.name end
							if r.max then e.max = r.max end
							if r.y then
								e.posY = r.y
								e.tier = math.floor((r.y - yMin) / yStep + 0.5) + 1
								e.row = e.tier
							end
							if r.x then
								e.posX = r.x
								e.col = math.floor((r.x - xMin) / xStep + 0.5) + 1
							end
							e.nodeId = r.nodeId
							if r.entryId then e.entryId = r.entryId end
							tree.talents[#tree.talents + 1] = e
							if (r.rank or 0) > 0 then
								tree.points = tree.points + r.rank
								addSelected(r.id)
							end
						end
					end
					if #tree.talents > 0 then trees[#trees + 1] = tree traitRows = true end
				end
			else
				-- flat-entry fallback (round-4 shape; absent on 16001 but cheap to try)
				local entryIDs = Call(diag, nDiag, "C_Traits.GetConfigEntryIDs",
					ctr.GetConfigEntryIDs, configID)
				if type(entryIDs) == "table" then
					local tree = { name = "Class", talents = {}, points = 0 }
					for _, entryID in ipairs(entryIDs) do
						local spellID, defMax, einfo = FromEntry(entryID)
						if spellID then
							local e = { id = spellID }
							local nm = SpellName(spellID)
							if nm then e.name = nm end
							local used = type(einfo) == "table" and
								(einfo.isUsed == true or einfo.isUsed == 1)
							e.rank = used and 1 or 0
							if e.rank == 1 then tree.points = tree.points + 1 addSelected(spellID) end
							if defMax then e.max = defMax end
							tree.talents[#tree.talents + 1] = e
						end
					end
					if #tree.talents > 0 then trees[#trees + 1] = tree traitRows = true end
				end
			end
			if not result.spec and active and specNames[active] then result.spec = specNames[active] end
			if traitRows then paths[#paths + 1] = "C_ClassTalents+C_Traits" end
			diag["attempt.C_ClassTalents+C_Traits"] =
				{ ok = traitRows, value = "configID=" .. tostring(configID) }
		else
			diag["attempt.C_ClassTalents+C_Traits"] = { ok = false, value = "no configID" }
		end
	else
		diag["attempt.C_ClassTalents+C_Traits"] = { ok = false, value = "namespaces missing" }
	end

	-- ------------------------------------------------------------ (d) unspent points
	local unspent = FD.Num(Call(diag, nDiag, "GetNumUnspentTalents", GetNumUnspentTalents))
	if unspent == nil and type(C_ClassTalents) == "table" then
		local has = Call(diag, nDiag, "C_ClassTalents.HasUnspentTalentPoints",
			C_ClassTalents.HasUnspentTalentPoints)
		if has ~= nil then unspent = (has == true or has == 1) and 1 or 0 end
	end
	if unspent == nil and type(C_Traits) == "table" then
		local cur = Call(diag, nDiag, "C_Traits.GetTraitCurrencyInfo", C_Traits.GetTraitCurrencyInfo)
		if type(cur) == "table" then unspent = FD.Num(cur.availablePoints) or FD.Num(cur.unspent) end
	end
	if unspent ~= nil then result.unspent = unspent end
	diag["attempt.unspent"] = { ok = unspent ~= nil, value = tostring(unspent) }
	if type(AreTalentsLocked) == "function" then
		Call(diag, nDiag, "AreTalentsLocked", AreTalentsLocked)
	end

	-- ------------------------------------------------------------ finalize
	result.trees = trees
	if #selected > 0 then result.selected = selected end
	if not result.spent then
		local spent = {}
		for i, t in ipairs(trees) do spent[i] = t.points or 0 end
		if #spent > 0 then result.spent = spent end
	end
	-- prune per-node dumps once a path yielded rows (round 7): keep only the
	-- summary + failure entries to bound the saved file size; without rows the
	-- full diag is kept for shape discovery
	if #trees > 0 then
		local keep = {}
		for k, v in pairs(diag) do
			if type(k) == "string" and (
				k:sub(1, 8) == "attempt." or
				k:sub(1, 6) == "probe." or
				k == "C_Traits.GetConfigInfo" or
				k == "C_Traits.GetConfigInfo.keys" or
				k:find("^C_Traits%.GetTreeInfo%.2arg%.") or
				k:find("^C_Traits%.GetSystemIDByTreeID%.") or
				(type(v) == "table" and v.ok == false)) then
				keep[k] = v
			end
		end
		diag = keep
	end
	result.diag = diag
	result.tried = tried
	if #trees > 0 or result.spec or result.unspent ~= nil then
		FD.Mark("talents", #paths > 0 and table.concat(paths, " + ") or "partial")
		return result
	end
	-- SPEC allows the explicit unavailable section; diag keeps it actionable
	result.unavailable = true
	return result
end

FD.RegisterCollector("talents", Talents, { order = 90 })
