-- bindings: SPEC entries {command, keys, keys2?}. Classic GetNumBindings/GetBinding;
-- skips HEADER_* UI spacers and unbound commands so real keybindings are never
-- truncated by MAX_BINDINGS.
local ADDON, FD = ...

local MAX_BINDINGS = 400

local function Bindings()
	if not (GetNumBindings and GetBinding) then return nil end
	local n = FD.Num(FD.Call(GetNumBindings))
	if not n or n == 0 then return nil end
	local out = {}
	for i = 1, n do
		if #out >= MAX_BINDINGS then break end
		local cmd, _, key1, key2 = FD.Try(GetBinding, i)
		cmd = FD.Str(cmd)
		if cmd and cmd:sub(1, 7) ~= "HEADER_" then
			local k1, k2
			if GetBindingKey then
				k1, k2 = FD.Try(GetBindingKey, cmd)
				k1, k2 = FD.Str(k1), FD.Str(k2)
			end
			if not k1 then
				k1, k2 = FD.Str(key1), FD.Str(key2)
			end
			if k1 then
				local entry = { command = cmd, keys = k1 }
				if k2 then entry.keys2 = k2 end
				out[#out + 1] = entry
			end
		end
	end
	if #out == 0 then return nil end
	FD.Mark("bindings", "classic GetNumBindings/GetBinding(+GetBindingKey)")
	return out
end

FD.RegisterCollector("bindings", Bindings, { order = 160 })
