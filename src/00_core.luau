-- Inhaler_Executor: a standalone Luau Executor Simulator.
-- Spec surface: ../../Luau_Executor_Func.md (265 functions / 23 tables / 3 values).
-- The build script concatenates src/*.luau in filename order into dist/Inhaler_Executor.luau.

local InhalerExecutor = {
	Name = 'Inhaler_Executor',
	Version = '1.1.40',
	Emulates = 'Standalone Luau Executor Simulator',
	DeltaVersion = '1.0.745.1142',
	DeltaVersionNum = 74500,
	Identity = {
		Name = 'Inhaler_Executor',
		Version = '1.1.40'
	},
	Registry = {},
	Aliases = {},
	Capabilities = {},
	Errors = {},
	installed = nil
}

-- Global primitives that differ between the Luau CLI and the Roblox client.
-- Everything else in this file must work with plain Luau.
local function detectShared()
	local ok, value = pcall(function()
		return shared
	end)

	if ok and type(value) == 'table' then
		return value
	end

	-- The Luau CLI exposes `_G` as a read-only table, so the fallback store may
	-- not be published as a global. It is still shared through the module.
	return {}
end

local Shared = detectShared()

-- `warn` exists in Roblox and in Lua 5.1-style consumers but not in the plain
-- Luau CLI. Executor code calls it freely, so provide a local fallback.
local Warn = nil
do
	local ok, value = pcall(function()
		return warn
	end)

	if ok and type(value) == 'function' then
		Warn = value
	else
		Warn = function(...)
			local parts = {}

			for index = 1, select('#', ...) do
				parts[index] = tostring(select(index, ...))
			end

			print('[WARN] '..table.concat(parts, ' '))
		end
	end
end

InhalerExecutor.warn = Warn

-- Flips to true once a Roblox `game` object is found.
local IsRoblox = false
do
	local ok, value = pcall(function()
		return game
	end)
	IsRoblox = ok and type(value) == 'userdata' or (ok and type(value) == 'table')
end

local HasTask = false
do
	local ok, value = pcall(function()
		return task
	end)
	HasTask = ok and type(value) == 'table'
end

-- Luau CLI: `task.spawn`/`task.defer`/`task.wait` do not exist, so route them
-- through coroutines. The simulator never needs real scheduling.
local TaskLib = nil
if HasTask then
	TaskLib = task
else
	local pending = setmetatable({}, {__mode = 'k'})

	local function resume(fn, ...)
		if type(fn) == 'thread' then
			local ok, err = coroutine.resume(fn, ...)
			if not ok then
				InhalerExecutor.warn('Inhaler_Executor: task thread error: '..tostring(err))
			end
			return fn
		end

		local thread = coroutine.create(fn)
		local ok, err = coroutine.resume(thread, ...)
		if not ok then
			InhalerExecutor.warn('Inhaler_Executor: task error: '..tostring(err))
		end
		return thread
	end

	local queue = {}

	TaskLib = {
		spawn = resume,
		defer = function(fn, ...)
			queue[#queue + 1] = {fn = fn, args = table.pack(...)}
			return resume(fn, ...)
		end,
		delay = function(_, fn, ...)
			return resume(fn, ...)
		end,
		cancel = function(thread)
			pending[thread] = true
		end,
		wait = function()
			return 0
		end,
		-- Drains anything queued by defer; harmless if empty.
		__drain = function()
			while #queue > 0 do
				local item = table.remove(queue, 1)
				resume(item.fn, table.unpack(item.args, 1, item.args.n))
			end
		end
	}

	-- On the client the real `task` library is used. In the CLI the stub lives
	-- in `InhalerExecutor.task` and is injected into script environments by
	-- `InhalerExecutor.run`; `_G` is read-only there.
end

InhalerExecutor.task = TaskLib

InhalerExecutor.IsRoblox = IsRoblox
InhalerExecutor.HasTask = HasTask
InhalerExecutor.shared = Shared

local Spawn = function(fn, ...)
	return TaskLib.spawn(fn, ...)
end

local Wait = function(seconds)
	TaskLib.wait(seconds)
end

local Defer = function(fn, ...)
	return TaskLib.defer(fn, ...)
end

InhalerExecutor.spawn = Spawn
InhalerExecutor.wait = Wait
InhalerExecutor.defer = Defer

local Marker = Shared.__InhalerExecutorMarker
if type(Marker) ~= 'table' then
	Marker = setmetatable({}, {__mode = 'k'})
	Shared.__InhalerExecutorMarker = Marker
end

local Genv = _G
if type(getgenv) == 'function' then
	local ok, value = pcall(getgenv)
	if ok and type(value) == 'table' then
		Genv = value
	end
end

local Renv = _G
if type(getrenv) == 'function' then
	local ok, value = pcall(getrenv)
	if ok and type(value) == 'table' then
		Renv = value
	end
elseif type(getfenv) == 'function' then
	local ok, value = pcall(function()
		return getfenv(0)
	end)
	if ok and type(value) == 'table' then
		Renv = value
	end
end
local Native = {}

for name, value in Genv do
	if not Marker[value] then
		Native[name] = value
	end
end

-- In the Luau CLI there is no `getgenv()`, so expose the Luau standard library
-- as the "native" surface. Only functions are copied, and anything the executor
-- implements itself takes precedence over them.
local function importStdlib(module, prefix)
	local ok, value = pcall(function()
		return _G[module]
	end)

	if not ok or type(value) ~= 'table' then
		return
	end

	for name, member in value do
		if type(member) == 'function' then
			local fullName = prefix and (prefix..'_'..name) or name
			if Native[fullName] == nil then
				Native[fullName] = member
			end
		end
	end
end

if not IsRoblox then
	importStdlib('math')
	importStdlib('string')
	importStdlib('table')
	importStdlib('os', 'os')
	importStdlib('coroutine', 'coroutine')
	importStdlib('utf8', 'utf8')
end

InhalerExecutor.genv = Genv
InhalerExecutor.renv = Renv
InhalerExecutor.native = Native
InhalerExecutor.marker = Marker

local function mark(value)
	if type(value) == 'function' or type(value) == 'table' then
		Marker[value] = true
	end
	return value
end

InhalerExecutor.mark = mark

function InhalerExecutor.sharedTable(key, factory)
	local store = Shared.__InhalerExecutorStore
	if type(store) ~= 'table' then
		store = {}
		Shared.__InhalerExecutorStore = store
	end

	if store[key] == nil then
		store[key] = factory and factory() or {}
	end

	return store[key]
end

function InhalerExecutor.define(name, provider, kind)
	InhalerExecutor.Registry[name] = {provider = provider, kind = kind or 'emulated'}
end

function InhalerExecutor.alias(name, target)
	InhalerExecutor.Aliases[name] = target
end

function InhalerExecutor.service(className)
	if not IsRoblox then
		return nil
	end

	local ok, service = pcall(function()
		return game:GetService(className)
	end)
	return ok and service or nil
end

function InhalerExecutor.game()
	if not IsRoblox then
		return nil
	end

	local ok, value = pcall(function()
		return game
	end)
	return ok and value or nil
end

-- Returns the current script when run inside Roblox; nil in the Luau CLI.
function InhalerExecutor.script()
	local ok, value = pcall(function()
		return script
	end)

	if not ok or value == nil then
		return nil
	end

	if type(value) == 'userdata' or (type(value) == 'table' and value.IsA ~= nil) then
		return value
	end

	return nil
end

-- Instance.new on the client, a plain table stand-in otherwise.
function InhalerExecutor.newInstance(className)
	if IsRoblox then
		local ok, instance = pcall(function()
			return Instance.new(className)
		end)
		if ok then
			return instance
		end
	end

	return {ClassName = className, Name = className}
end

InhalerExecutor.vector2 = function(x, y)
	if type(Vector2) == 'table' and type(Vector2.new) == 'function' then
		return Vector2.new(x, y)
	end

	return {X = x or 0, Y = y or 0}
end

InhalerExecutor.color3 = function(r, g, b)
	if type(Color3) == 'table' and type(Color3.new) == 'function' then
		return Color3.new(r, g, b)
	end

	return {R = r or 0, G = g or 0, B = b or 0}
end

InhalerExecutor.robloxVersion = function()
	if not IsRoblox then
		return 'standalone-luau', nil
	end

	local ok, value = pcall(function()
		return version()
	end)

	if ok and type(value) == 'string' then
		return value, nil
	end

	return 'unknown', nil
end

function InhalerExecutor.hash(text)
	text = tostring(text or '')
	local band, bxor = bit32.band, bit32.bxor
	local hash = 2166136261
	for index = 1, #text do
		hash = bxor(hash, string.byte(text, index))
		hash = band(hash * 16777619, 4294967295)
	end
	return string.format('%08x', hash)
end

function InhalerExecutor.trim(text)
	return (tostring(text or ''):gsub('^%s+', ''):gsub('%s+$', ''))
end

local FunctionNames = [[
appendfile base64_decode base64decode base64_encode base64encode cansignalreplicate checkcaller
checkclosure checkparallel cleardrawcache clearqueue_on_teleport clearqueueonteleport
clear_teleport_queue clearteleportqueue clonefunc clonefunction cloneref clonereference
compareinstances consoleclear consolecreate consoledestroy consoleinput consoleprint
consolesettitle create_comm_channel decompile deletefolder delfile delfolder detour_function
detourfunction dofile dumpbytecode dumpstring filtergc fireclickdetector fireproximityprompt
firesignal firetouchinterest get_actors getactors getactorstates getallactors getallthreads
getbspval getcallbackmember get_callback_value getcallbackvalue getcallingscript getcallstack
getcbvalue get_comm_channel getconnectionfunction getconnections getconnectionthread
getconstant getconstants get_current_actor getcurrentactor getcustomasset get_deleted_actors
getdeletedactors get_destroyed_actors getdestroyedactors getexecutorname getfflag get_fps_cap
getfpscap getfunctionbytecode getfunctionhash getgamestate getgc getgenv get_hidden_gui
get_hidden_properties gethiddenproperties gethiddenproperty gethiddenprops gethui gethwid
getidentity getinfo getinstancecache getinstances getloadedmodules getluastate getmenv
getmousepos getnamecallmethod get_nil_instances getnilinstances getobjects get_original_thread
getpcd getpcdprop get_properties getproperties getprops getproto getprotos
getproximitypromptduration getrawmetatable getreg getrenderproperty getrenderstepcallbacks
get_renderstepped_list getrendersteppedlist getrenv getrunningscripts getscriptbytecode
getscriptclosure getscriptfromthread getscriptfunction getscripthash getscripts
getscriptsthatrun getscriptthread getsenv getsignalarguments getsignalargumentsinfo
get_signal_cons getsignalwhitelist getsimulationradius getstack get_thread_context
getthreadcontext get_thread_identity getthreadidentity getupvalue getupvalues glooperror
hookfunc hookfunction hookmetamethod hookproto httpget httppost http_request identifyexecutor
is_c_closure iscclosure isconnectionenabled iscustomcclosure is_delta_closure isdeltafunction
is_executor_closure isexecutorclosure isexecutorthread isfile isfolder is_function_hooked
isfunctionhooked isgameactive isgamescriptconnection ishooked is_l_closure islclosure
isluaconnection isnetworkowner isnewcclosure is_our_closure isourclosure isourthread isparallel
isprotohooked isrbxactive isreadonly isrenderobj isscriptable isvalidlevel iswaitingconnection
iswindowactive iswritable keyclick keypress keyrelease keytap listfiles loadfile lz4_compress
lz4compress lz4_decompress lz4decompress makefolder make_readonly makereadonly makewritable
make_writeable messagebox mouse1click mouse1press mouse1release mouse2click mouse2press
mouse2release mousemoveabs mousemoverel mousescroll newcclosure newlclosure queue_on_teleport
queueonteleport rconsoleclear rconsolecreate rconsoledestroy rconsoleerr rconsolehide
rconsoleinfo rconsoleinput rconsolename rconsoleprint rconsolesettitle rconsoleshow
rconsolewarn readbinarystring readbinarystringpropertyvalue readbspval readfile replaceclosure
replacefunc replacefunction replicatesignal request restoreclosure restorefunc restorefunction
restoreproto run_on_actor runonactor set_clipboard setclipboard setconnectionenabled
setconstant setfflag set_fps_cap setfpscap sethiddenprop set_hidden_property sethiddenproperty
setidentity setnamecallmethod setproximitypromptduration set_raw_metatable setrawmetatable
set_rbx_clipboard setrbxclipboard setreadonly setrenderproperty setscriptable
setsimulationradius setstack setstackhidden set_thread_context setthreadcontext
set_thread_identity setthreadidentity setupvalue toclipboard validlevel writefile zstd_compress
zstdcompress zstd_decompress zstddecompress
]]

local TableNames = [[
Delta DeltaSignal Signal Drawing Duration LuaStateProxy RakNet Raknet raknet rnet Regex Stopwatch
WebSocket websocket _renv base64 bit cache crypt http oth pibble server
]]

local ValueNames = [[
BridgeURL bridgeurl DELTA_VERSION_NUM
]]

local MissingNames = [[
saveinstance getspecialinfo setnonreplicatedproperty isluau gettenv trampoline_call
]]

local FunctionSet, TableSet, ValueSet, MissingSet = {}, {}, {}, {}

for name in FunctionNames:gmatch('%S+') do
	FunctionSet[name] = true
end

for name in TableNames:gmatch('%S+') do
	TableSet[name] = true
end

for name in ValueNames:gmatch('%S+') do
	ValueSet[name] = true
end

for name in MissingNames:gmatch('%S+') do
	MissingSet[name] = true
end

InhalerExecutor.FunctionSet = FunctionSet
InhalerExecutor.TableSet = TableSet
InhalerExecutor.ValueSet = ValueSet
InhalerExecutor.MissingSet = MissingSet

local DebugExtensions = {
	'getupvalue', 'getupvalues', 'setupvalue', 'getconstant', 'getconstants',
	'setconstant', 'getproto', 'getprotos', 'getstack', 'setstack', 'getinfo',
	'getcallstack', 'validlevel', 'isvalidlevel'
}

function InhalerExecutor.count()
	local functions, tables, values = 0, 0, 0
	for _ in FunctionSet do functions = functions + 1 end
	for _ in TableSet do tables = tables + 1 end
	for _ in ValueSet do values = values + 1 end
	return functions, tables, values
end

local function resolveValue(name, entry, context, capabilities, errors)
	local nativeValue = nil
	if context.useNative then
		nativeValue = Native[name]
	end
	if nativeValue ~= nil and not Marker[nativeValue] then
		capabilities[name] = 'native'
		return nativeValue
	end

	local ok, value = pcall(entry.provider, context)
	if ok and value ~= nil then
		capabilities[name] = entry.kind or (type(value) == 'function' and 'emulated' or 'stub')
		mark(value)
		return value
	end

	errors[name] = ok and 'provider returned nil' or tostring(value)
	capabilities[name] = 'stub'

	if entry.kind == 'table' or entry.kind == 'value' then
		return nil
	end

	return mark(function()
		return nil
	end)
end

function InhalerExecutor.new(options)
	options = options or {}

	local env = {}
	local capabilities = {}
	local errors = {}
	local context = {
		env = env,
		genv = Genv,
		renv = Renv,
		native = Native,
		shared = shared,
		options = options,
		useNative = options.native ~= false,
		capabilities = capabilities
	}

	for name, entry in InhalerExecutor.Registry do
		local value = resolveValue(name, entry, context, capabilities, errors)
		if value ~= nil then
			env[name] = value
		end
	end

	for aliasName, targetName in InhalerExecutor.Aliases do
		if env[aliasName] == nil then
			env[aliasName] = env[targetName]
			capabilities[aliasName] = capabilities[targetName] or 'stub'
		end
	end

	for name in FunctionSet do
		if env[name] == nil and InhalerExecutor.Aliases[name] == nil then
			env[name] = mark(function()
				return nil
			end)
			capabilities[name] = 'stub'
		end
	end

	env._G = env

	if not HasTask then
		-- Roblox `task.*` is missing in the standalone Luau CLI; expose the
		-- coroutine-backed stub so scripts can call `task.wait` etc.
		env.task = TaskLib
	end

	setmetatable(env, {
		__index = Renv,
		__newindex = nil
	})

	local realDebug = (type(Renv) == 'table' and Renv.debug) or debug
	local debugProxy = setmetatable({}, {
		__index = type(realDebug) == 'table' and realDebug or nil
	})

	for _, name in DebugExtensions do
		if env[name] ~= nil then
			debugProxy[name] = env[name]
		end
	end

	env.debug = debugProxy
	mark(env)
	return env, capabilities, errors
end

function InhalerExecutor.install(options)
	options = options or {}

	local target = options.target or Genv
	local env, capabilities = InhalerExecutor.new(options)
	local saved = {}
	local added = {}
	local debugAdded = {}

	for name, value in env do
		if name ~= '_G' then
			local existing = rawget(target, name)
			if existing == nil or options.overwrite then
				saved[name] = existing
				if existing == nil then
					added[#added + 1] = name
				end
				target[name] = value
			end
		end
	end

	local targetDebug = rawget(target, 'debug')
	if type(targetDebug) == 'table' and targetDebug ~= env.debug then
		for _, name in DebugExtensions do
			if rawget(targetDebug, name) == nil and env[name] ~= nil then
				debugAdded[name] = true
				targetDebug[name] = env[name]
			end
		end
	end

	InhalerExecutor.installed = {
		target = target,
		env = env,
		saved = saved,
		added = added,
		debugAdded = debugAdded,
		capabilities = capabilities
	}

	Shared.InhalerExecutor = InhalerExecutor
	return env, capabilities
end

function InhalerExecutor.uninstall()
	local installed = InhalerExecutor.installed
	if not installed then return 0 end

	local target = installed.target
	local restored = 0

	for _, name in installed.added do
		if rawget(target, name) == installed.env[name] then
			target[name] = nil
			restored = restored + 1
		end
	end

	for name, value in installed.saved do
		if rawget(target, name) == installed.env[name] then
			target[name] = value
			restored = restored + 1
		end
	end

	local targetDebug = rawget(target, 'debug')
	if type(targetDebug) == 'table' then
		for name in installed.debugAdded do
			if rawget(targetDebug, name) == installed.env[name] then
				targetDebug[name] = nil
			end
		end
	end

	InhalerExecutor.installed = nil
	return restored
end

function InhalerExecutor.run(code, chunkname, options)
	options = options or {}

	local env = options.env or (InhalerExecutor.installed and InhalerExecutor.installed.env)

	if env == nil then
		-- `f()[1]` is not value-adjusted in Luau, so bind the first return
		-- value explicitly instead of indexing the call.
		local created, capabilities, errors = InhalerExecutor.new(options)
		env = created
	end

	local loader = Native.loadstring or loadstring
	if type(loader) ~= 'function' then
		return false, 'loadstring is not available'
	end

	-- `setfenv` only exists in Lua 5.1-style runtimes. Roblox and the Luau CLI
	-- ignore environment arguments to `loadstring`, so inject the executor globals
	-- into the real environment for the duration of the call and restore it.
	local nativeGlobals = Genv
	local injected = {}
	local injectedDebug = {}

	local function inject(name, value)
		if name == '_G' or name == 'debug' or value == nil then
			return
		end

		if rawget(nativeGlobals, name) ~= nil then
			return
		end

		injected[name] = true
		pcall(function()
			nativeGlobals[name] = value
		end)
	end

	for name in InhalerExecutor.Registry do
		inject(name, env[name])
	end

	for name in InhalerExecutor.Aliases do
		inject(name, env[name])
	end

	for name in FunctionSet do
		inject(name, env[name])
	end

	for name in TableSet do
		inject(name, env[name])
	end

	for name in ValueSet do
		inject(name, env[name])
	end

	inject('task', rawget(env, 'task'))

	local sandboxWritable = next(injected) ~= nil
		or not InhalerExecutor.IsRoblox and pcall(function()
			nativeGlobals.__inhalerProbe__ = true
			nativeGlobals.__inhalerProbe__ = nil
		end)

	local realDebug = type(debug) == 'table' and debug or nil
	if realDebug and type(env.debug) == 'table' then
		for name, value in env.debug do
			if rawget(realDebug, name) == nil then
				injectedDebug[name] = true
				pcall(function()
					realDebug[name] = value
				end)
			end
		end
	end

	if not sandboxWritable then
		-- The Luau CLI exposes `_G` as read-only, so globals cannot be injected
		-- for the duration of the chunk. Bind the environment as the chunk's
		-- argument instead: `run` passes it as the first variadic parameter.
		pcall(function()
			for name in injected do
				nativeGlobals[name] = nil
			end
		end)

		injected = {}

		local chunk = 'local __env = ...\n'
		local body = code

		if type(body) ~= 'string' then
			return false, 'code must be a string'
		end

		chunk = chunk..body

		local wrapped, wrapError = loader(chunk, chunkname or '=Inhaler_Executor')
		if not wrapped then
			return false, wrapError
		end

		return pcall(wrapped, env)
	end

	local fn, err = loader(code, chunkname or '=Inhaler_Executor')

	local results
	if not fn then
		results = {false, err}
	else
		if type(setfenv) == 'function' then
			pcall(setfenv, fn, env)
		end

		results = table.pack(pcall(fn))
	end

	for name in injected do
		pcall(function()
			nativeGlobals[name] = nil
		end)
	end

	if realDebug then
		for name in injectedDebug do
			pcall(function()
				realDebug[name] = nil
			end)
		end
	end

	return table.unpack(results, 1, results.n)
end

Shared.InhalerExecutor = InhalerExecutor

