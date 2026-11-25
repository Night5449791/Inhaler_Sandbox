-- UNC environment-check driver. Installs the fake executor into the host
-- globals, then runs FF_UNCCheckEnv.lua from the sandbox workspace.

local executor = dofile('Inhaler_Executor.luau')
local env = executor.new({ native = false })

for name, value in pairs(env) do
	if name ~= '_G' and rawget(_G, name) == nil then
		_G[name] = value
	end
end

_G.debug = env.debug

shared = getgenv()

-- The Rust host has no getfenv and keeps getgenv separate from _G, while the
-- executor surface assumes both resolve to the injected global table.
getfenv = function(level)
	return level == 0 and _G or setmetatable({}, { __index = _G })
end
getgenv = function()
	return _G
end

if type(math.round) ~= 'function' then
	math.round = function(value)
		return math.floor(value + 0.5)
	end
end

-- The host discards Luau print output; warn reaches the captured log.
print = function(...)
	local parts = {}
	for i = 1, select('#', ...) do
		parts[i] = tostring((select(i, ...)))
	end
	warn(table.concat(parts, '\t'))
end

local chunk, loadError = loadfile('FF_UNCCheckEnv.lua')
if not chunk then
	warn('unc runner: loadfile failed: '..tostring(loadError))
	return
end

local ok, err = pcall(chunk)
if not ok then
	warn('unc runner: '..tostring(err))
end
