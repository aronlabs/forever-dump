-- travel: taxi nodes via TaxiNodeGetType while the map is open, merged with the
-- previous scan so nodes survive closing (item 44); hearth via GetBindLocation.
local ADDON, FD = ...

local function NodesFromTaxi()
	if not (NumTaxiNodes and TaxiNodeName and TaxiNodeGetType) then return nil end
	local n = FD.Num(FD.Call(NumTaxiNodes))
	if not n or n == 0 then return nil end
	local out = {}
	for i = 1, n do
		local name = FD.Str(FD.Try(TaxiNodeName, i))
		if not name then break end
		local e = { index = i, name = name }
		local t = FD.Str(FD.Try(TaxiNodeGetType, i))
		if t then
			e.type = t
			e.current = (t == "CURRENT")
			e.explored = (t ~= "NONE")
		end
		if TaxiNodeCost then
			FD.Put(e, "cost", FD.Num(FD.Try(TaxiNodeCost, i)))
		end
		out[#out + 1] = e
	end
	if #out == 0 then return nil end
	return out
end

local function NodesFromC(mapId)
	if not (type(C_TaxiMap) == "table" and C_TaxiMap.GetAllTaxiNodes) or not mapId then return nil end
	local nodes = FD.Try(C_TaxiMap.GetAllTaxiNodes, mapId)
	if type(nodes) ~= "table" or #nodes == 0 then return nil end
	local out = {}
	for i = 1, #nodes do
		local nd = nodes[i]
		if type(nd) == "table" then
			local e = {}
			FD.Put(e, "index", FD.Num(nd.nodeID) or FD.Num(nd.index) or i)
			FD.Put(e, "name", FD.Str(nd.name))
			-- Real MapTaxiNodeInfo stores coordinates under nd.position (.x/.y or :GetXY());
			-- fall back to flat nd.x/nd.y for legacy/mocked shapes.
			local x, y = FD.Num(nd.x), FD.Num(nd.y)
			if (x == nil or y == nil) and type(nd.position) == "table" then
				x, y = FD.Num(nd.position.x), FD.Num(nd.position.y)
				if (x == nil or y == nil) and type(nd.position.GetXY) == "function" then
					local gx, gy = FD.Try(nd.position.GetXY, nd.position)
					x, y = FD.Num(gx), FD.Num(gy)
				end
			end
			FD.Put(e, "x", x)
			FD.Put(e, "y", y)
			local state = FD.Num(nd.state)
			if state ~= nil then
				e.current = (state == 0)
				e.explored = (state ~= 2)
			end
			if next(e) then out[#out + 1] = e end
		end
	end
	if #out == 0 then return nil end
	return out
end

local function Travel()
	-- seed from the SAVED section so taxi nodes survive session restarts (item 13)
	local out = {}
	local db = FD.CharDB()
	if type(db) == "table" and type(db.travel) == "table" then
		for k, v in pairs(db.travel) do out[k] = v end
	end

	-- current map id: global GetTaxiMapID() (or C_TaxiMap.GetTaxiMapID) while open, else zone map
	local mapId = nil
	if FD.win.taxi then
		mapId = FD.Num(FD.Try(GetTaxiMapID))
			or FD.Num(FD.Try(type(C_TaxiMap) == "table" and C_TaxiMap.GetTaxiMapID or nil))
	end
	if not mapId then
		mapId = FD.Num(FD.Try(type(C_Map) == "table" and C_Map.GetBestMapForUnit or nil, "player"))
	end
	if mapId then out.currentMapId = mapId end

	local nodes, path = nil, nil
	if FD.win.taxi then
		nodes = NodesFromTaxi()
		if nodes then
			path = "NumTaxiNodes/TaxiNodeGetType"
		else
			nodes = NodesFromC(out.currentMapId)
			if nodes then path = "C_TaxiMap.GetAllTaxiNodes" end
		end
	end
	if nodes then
		out.taxiNodes = nodes
		out.taxiMapId = out.currentMapId
		out.taxiCapturedAt = FD.Call(GetServerTime) or FD.Call(GetTime)
		FD.Mark("travel", path)
	elseif type(out.taxiNodes) == "table" then
		FD.Mark("travel", "kept previous taxiNodes")
	else
		FD.Mark("travel", "map id + hearth only (taxi map closed)")
	end

	FD.Put(out, "hearth", FD.Str(FD.Try(GetBindLocation)))

	if next(out) == nil then return nil end
	return out
end

FD.RegisterCollector("travel", Travel, { order = 210 })
