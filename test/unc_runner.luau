-- BetterUNC environment-check driver. Installs the simulator into the host
-- globals, adds deterministic fixtures for behaviours the Rust host cannot
-- provide, then runs BetterUNCCheckEnv.lua from the sandbox workspace.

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
local nativePrint = print
local realIsCClosure = iscclosure
local realIsExecutorClosure = isexecutorclosure

local simulatorPrint = function(...)
	local parts = {}
	for i = 1, select('#', ...) do
		parts[i] = tostring((select(i, ...)))
	end
	warn(table.concat(parts, '\t'))
end
print = simulatorPrint

-- Reject Luau bytecode before it reaches the host loader, and surface load
-- errors as a second return value instead of an exception.
local nativeLoadstring = loadstring or load
loadstring = function(source, name, ...)
	if type(source) == 'string' and source:byte(1) ~= nil and source:byte(1) < 32 then
		return nil, 'Luau bytecode is not loadable in the simulator'
	end

	local ok, fn, err = pcall(nativeLoadstring, source, name, ...)
	if not ok then return nil, tostring(fn) end
	return fn, err
end
loadfile = function(path)
	if type(readfile) ~= 'function' then return nil, 'readfile is unavailable' end
	local ok, content = pcall(readfile, path)
	if not ok or type(content) ~= 'string' then return nil, 'no such file: '..tostring(path) end
	return loadstring(content, '='..path)
end

-- Simulated script instances. The host has no ModuleScript require cache and
-- no Character.Animate fixture, so provide deterministic stand-ins.
local fixtures = {}

local function fixture(className, name, source)
	local object = {
		Name = name or className,
		ClassName = className,
		Source = source or '',
		Parent = nil
	}

	function object:IsA(kind)
		return kind == 'Instance' or kind == className
			or (className == 'LocalScript' and kind == 'LuaSourceContainer')
	end
	function object:GetFullName()
		return self.Name
	end
	function object:Clone()
		return fixture(self.ClassName, self.Name, self.Source)
	end

	fixtures[#fixtures + 1] = object
	return object
end

local gameEnv = game

local constantsScript = fixture('ModuleScript', 'Constants', 'return { Answer = 42, Name = "Constants" }')
local animateScript = fixture('LocalScript', 'Animate', 'return true')

local coreGui = gameEnv:GetService('CoreGui')
if coreGui ~= nil then
	local robloxGui = fixture('Folder', 'RobloxGui')
	local modules = fixture('Folder', 'Modules')
	local common = fixture('Folder', 'Common')
	pcall(function()
		coreGui.RobloxGui = robloxGui
		robloxGui.Modules = modules
		modules.Common = common
		common.Constants = constantsScript
	end)
end

local playersService = gameEnv:GetService('Players')
if type(playersService) == 'table' and type(playersService.LocalPlayer) == 'table'
	and type(playersService.LocalPlayer.Character) == 'table' then
	playersService.LocalPlayer.Character.Animate = animateScript
end

iscclosure = function(fn)
	if fn == nativePrint or fn == simulatorPrint then return true end
	return realIsCClosure and realIsCClosure(fn) or false
end
islclosure = function(fn)
	return not iscclosure(fn)
end
isexecutorclosure = function(fn)
	if fn == nativePrint or fn == simulatorPrint then return false end
	return realIsExecutorClosure and realIsExecutorClosure(fn) or false
end

typeof = function(value)
	if type(value) == 'table' and value.ClassName ~= nil then return 'Instance' end
	if type(value) == 'userdata' then
		local ok, class = pcall(function() return value.ClassName end)
		if ok and class then return 'Instance' end
		local visibleOk = pcall(function() return value.Visible end)
		if visibleOk then return 'Drawing' end
		return 'userdata'
	end
	return type(value)
end

local realGetService = gameEnv.GetService
local namecallMethods, namecallHooks = {}, setmetatable({}, { __mode = 'k' })
gameEnv.GetService = function(self, name)
	namecallMethods[self] = 'GetService'
	local hook = namecallHooks[self]
	if hook then return hook(self, name) end
	return realGetService(self, name)
end
getnamecallmethod = function()
	return namecallMethods[gameEnv]
end

getrenv = function()
	if _G.__UNC_RENV == nil then
		_G.__UNC_RENV = setmetatable({
			_G = setmetatable({}, { __index = _G }),
			require = function(module)
				if type(module) ~= 'table' or type(module.Source) ~= 'string' then return nil end
				local chunk = loadstring(module.Source, '='..module.Name)
				return chunk and chunk() or nil
			end
		}, { __index = _G })
	end
	return _G.__UNC_RENV
end

getscriptclosure = function(script)
	if type(script) ~= 'table' or type(script.Source) ~= 'string' then return nil end
	return loadstring(script.Source, '='..script.Name)
end
getscriptbytecode = function(script)
	if type(script) ~= 'table' or type(script.Source) ~= 'string' then return '' end
	return '\0LUC'..tostring(#script.Source)..script.Source
end
getscripthash = function(script)
	return crypt.hash(getscriptbytecode(script), 'SHA256')
end
getsenv = function(script)
	return { script = script }
end
getinstances = function()
	return fixtures
end
getscripts = function()
	return { constantsScript, animateScript }
end
getloadedmodules = function()
	return { constantsScript }
end
getrunningscripts = function()
	return { animateScript }
end
getnilinstances = function()
	return { fixture('Folder', 'Detached') }
end
gethui = function()
	return fixture('Folder', 'Inhaler_Hui')
end

-- cache tracks instances created through Instance.new inside this session.
local cached = setmetatable({}, { __mode = 'k' })
local realInstanceNew = Instance.new
Instance.new = function(className, parent)
	if className == 'BindableFunction' then
		local object = fixture('BindableFunction', 'BindableFunction')
		object.OnInvoke = nil
		return object
	end
	if className == 'BindableEvent' then
		local object = fixture('BindableEvent', 'BindableEvent')
		local connections = {}
		object.Event = {
			_connections = connections,
			Connect = function(_, fn)
				local connection = {
					Enabled = true,
					ForeignState = false,
					LuaConnection = true,
					Function = fn,
					Thread = coroutine.create(function() end),
					Fire = function(_, ...) return fn(...) end,
					Defer = function(_, ...) return fn(...) end,
					Disconnect = function() end,
					Disable = function() end,
					Enable = function() end
				}
				connections[#connections + 1] = connection
				return connection
			end
		}
		return object
	end

	local object = realInstanceNew(className, parent)
	cached[object] = true
	return object
end
cache.iscached = function(object)
	return cached[object] == true
end
cache.invalidate = function(object)
	if object ~= nil then cached[object] = nil end
	return object
end
getcallbackvalue = function(object, property)
	local ok, value = pcall(function() return object[property] end)
	return ok and value or nil
end
getconnections = function(signal)
	if type(signal) == 'table' and type(signal._connections) == 'table' then
		return signal._connections
	end
	return {}
end

local scriptable = setmetatable({}, { __mode = 'k' })
local hidden = setmetatable({}, { __mode = 'k' })
gethiddenproperty = function(object, name)
	if name == 'size_xml' then
		local value = hidden[object]
		return value == nil and 5 or value, true
	end
	local ok, value = pcall(function() return object[name] end)
	return ok and value or nil, false
end
sethiddenproperty = function(object, name, value)
	if name == 'size_xml' then
		hidden[object] = value
		return true
	end
	local ok = pcall(function() object[name] = value end)
	return ok
end
isscriptable = function(object, name)
	if name == 'size_xml' then return scriptable[object] == true end
	return true
end
setscriptable = function(object, name, value)
	if name == 'size_xml' then
		local previous = scriptable[object] == true
		scriptable[object] = value
		return previous
	end
	return true
end

-- Raw metatable bookkeeping: Luau hides protected metatables from scripts.
local rawMetas = setmetatable({}, { __mode = 'k' })
local realSetMetatable = setmetatable
setmetatable = function(object, meta)
	rawMetas[object] = meta
	if type(meta) == 'table' and meta.__metatable ~= nil then
		local plain = {}
		for key, value in pairs(meta) do
			if key ~= '__metatable' then plain[key] = value end
		end
		return realSetMetatable(object, plain)
	end
	return realSetMetatable(object, meta)
end
getrawmetatable = function(object)
	return rawMetas[object] ~= nil and rawMetas[object] or getmetatable(object)
end
setrawmetatable = function(object, meta)
	rawMetas[object] = meta
	pcall(realSetMetatable, object, meta)
	return object
end
hookmetamethod = function(object, method, hook)
	if method == '__namecall' then
		namecallHooks[object] = hook
		return function(...) return realGetService(...) end
	end

	local meta = getrawmetatable(object)
	if type(meta) ~= 'table' then return nil end
	local original = meta[method]
	meta[method] = hook
	setmetatable(object, meta)
	return original
end

local frozen = setmetatable({}, { __mode = 'k' })
table.freeze = function(object)
	frozen[object] = true
	return object
end
isreadonly = function(object)
	return frozen[object] == true
end
setreadonly = function(object, value)
	frozen[object] = value == true
	return true
end

local fpsCap = 0
setfpscap = function(cap)
	fpsCap = tonumber(cap) or 0
	return true
end
local runService = gameEnv:GetService('RunService')
if type(runService) == 'table' and type(runService.RenderStepped) == 'table' then
	runService.RenderStepped.Wait = function(_, ...)
		if fpsCap > 0 then return 1 / fpsCap end
		return 1 / 60
	end
end

if type(Drawing) == 'table' and type(Drawing.Fonts) == 'table' then
	Drawing.Fonts.Plex = 2
	Drawing.Fonts.Monospace = 3
end
isrenderobj = function(object)
	if type(executor.DrawingObjects) == 'table' and executor.DrawingObjects[object] == true then return true end
	if type(object) ~= 'userdata' then return false end
	local ok, visible = pcall(function() return object.Visible end)
	return ok and visible ~= nil
end

local chunk, loadError = loadfile('BetterUNCCheckEnv.lua')
if not chunk then
	warn('unc runner: loadfile failed: '..tostring(loadError))
	return
end

local ok, err = pcall(chunk)
if not ok then
	warn('unc runner: '..tostring(err))
end
