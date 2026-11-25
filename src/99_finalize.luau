-- Alias registration, auto-stubs for the remaining spec names, self-test,
-- and default installation.
--
-- Aliases must be registered before install/new() runs. Names that are aliases
-- are skipped by the auto-stub pass so the alias pass in 00_core can resolve
-- them to the real implementation.

local function define(name, provider, kind)
	InhalerExecutor.define(name, provider, kind)
end

local function defineWrapperAlias(name, target)
	InhalerExecutor.define(name, function(context)
		return function(...)
			return context.env[target](...)
		end
	end)
end

-- The spec requires these to be distinct function objects from their targets.
defineWrapperAlias('clonefunc', 'clonefunction')
defineWrapperAlias('clonereference', 'cloneref')
defineWrapperAlias('hookfunc', 'hookfunction')
defineWrapperAlias('set_clipboard', 'setclipboard')
defineWrapperAlias('get_thread_identity', 'getthreadidentity')
defineWrapperAlias('toclipboard', 'setclipboard')

define('keytap', function(context)
	local env = context.env
	return function(key)
		local pressed = env.keypress(key)
		local released = env.keyrelease(key)
		return pressed and released
	end
end)

define('make_readonly', function(context)
	local env = context.env
	return function(object)
		if object == nil then
			return false
		end

		return env.setreadonly(object, true)
	end
end)

define('makereadonly', function(context)
	local env = context.env
	return function(object)
		if object == nil then
			return false
		end

		return env.setreadonly(object, true)
	end
end)

local AliasTargets = {
	base64_encode = 'base64encode',
	base64_decode = 'base64decode',
	clearqueue_on_teleport = 'clear_teleport_queue',
	clearqueueonteleport = 'clear_teleport_queue',
	clearteleportqueue = 'clear_teleport_queue',
	consoleclear = 'rconsoleclear',
	consolecreate = 'rconsolecreate',
	consoledestroy = 'rconsoledestroy',
	consoleinput = 'rconsoleinput',
	consoleprint = 'rconsoleprint',
	consolesettitle = 'rconsolesettitle',
	detourfunction = 'detour_function',
	deletefolder = 'delfolder',
	get_actors = 'getactors',
	getallactors = 'getactors',
	get_callback_value = 'getcallbackvalue',
	getcbvalue = 'getcallbackvalue',
	getcurrentactor = 'get_current_actor',
	get_deleted_actors = 'getdeletedactors',
	get_destroyed_actors = 'getdestroyedactors',
	get_fps_cap = 'getfpscap',
	get_hidden_gui = 'gethui',
	get_hidden_properties = 'getproperties',
	gethiddenproperties = 'getproperties',
	get_nil_instances = 'getnilinstances',
	get_properties = 'getproperties',
	getprops = 'getproperties',
	getrendersteppedlist = 'get_renderstepped_list',
	getscriptfunction = 'getscriptclosure',
	get_signal_cons = 'getconnections',
	get_thread_context = 'getthreadcontext',
	http_request = 'request',
	is_c_closure = 'iscclosure',
	is_executor_closure = 'isexecutorclosure',
	is_function_hooked = 'isfunctionhooked',
	ishooked = 'isfunctionhooked',
	is_l_closure = 'islclosure',
	is_our_closure = 'isourclosure',
	isourclosure = 'is_delta_closure',
	isvalidlevel = 'validlevel',
	make_writeable = 'makewritable',
	queueonteleport = 'queue_on_teleport',
	rconsolesettitle = 'rconsolename',
	replacefunc = 'replaceclosure',
	replacefunction = 'replaceclosure',
	restorefunc = 'restorefunction',
	runonactor = 'run_on_actor',
	set_fps_cap = 'setfpscap',
	sethiddenprop = 'sethiddenproperty',
	setidentity = 'setthreadidentity',
	set_raw_metatable = 'setrawmetatable',
	set_rbx_clipboard = 'setrbxclipboard',
	set_thread_context = 'setthreadcontext',
	set_thread_identity = 'setthreadidentity',
	websocket = 'WebSocket'
}

local function resolveAlias(name)
	local seen = {}
	local target = AliasTargets[name]

	while target do
		if InhalerExecutor.Registry[target] then
			return target
		end

		if seen[target] then
			error('Inhaler_Executor: alias cycle at '..target)
		end

		seen[target] = true
		target = AliasTargets[target]
	end

	return nil
end

for name in AliasTargets do
	local target = resolveAlias(name)

	if not target then
		error('Inhaler_Executor: alias '..name..' does not resolve to a registered name')
	end

	InhalerExecutor.alias(name, target)
end

for name in InhalerExecutor.FunctionSet do
	if not InhalerExecutor.Registry[name] and not InhalerExecutor.Aliases[name] then
		InhalerExecutor.define(name, function()
			return function()
				return nil
			end
		end, 'stub')
	end
end

local function expect(condition, message)
	if not condition then
		error(message or 'expectation failed', 2)
	end
end

function InhalerExecutor.selftest()
	local passed, failed, failures = 0, 0, {}

	local function check(label, fn)
		local ok, result = pcall(fn)

		if ok then
			passed = passed + 1
		else
			failed = failed + 1
			failures[label] = tostring(result)
		end
	end

	local function freshEnv()
		return InhalerExecutor.new({native = false})
	end

	check('spec counts', function()
		local functions, tables, values = InhalerExecutor.count()
		expect(functions == 265, 'expected 265 functions, got '..functions)
		expect(tables == 23, 'expected 23 tables, got '..tables)
		expect(values == 3, 'expected 3 values, got '..values)
	end)

	check('spec coverage', function()
		local env = freshEnv()

		for name in InhalerExecutor.FunctionSet do
			expect(type(rawget(env, name)) == 'function', 'missing function '..name)
		end

		for name in InhalerExecutor.TableSet do
			expect(type(rawget(env, name)) == 'table', 'missing table '..name)
		end

		for name in InhalerExecutor.ValueSet do
			local valueType = type(rawget(env, name))
			expect(valueType == 'string' or valueType == 'number', 'missing value '..name)
		end
	end)

	check('missing names absent', function()
		local env = freshEnv()

		for name in InhalerExecutor.MissingSet do
			expect(rawget(env, name) == nil, 'documented-missing name leaked: '..name)
		end
	end)

	check('base64', function()
		local env = freshEnv()

		expect(env.base64encode('hello') == 'aGVsbG8=', 'encode mismatch')
		expect(env.base64_encode('hello') == 'aGVsbG8=', 'alias encode mismatch')
		expect(env.base64decode('aGVsbG8=') == 'hello', 'decode mismatch')
		expect(env.base64.decode(env.base64.encode('round trip')) == 'round trip', 'table round trip')
		expect(env.base64encode('\0\255\128') == 'AP+A', 'binary encode')
		expect(env.base64decode('AP+A') == '\0\255\128', 'binary decode')
		expect(env.base64encode ~= env.base64_encode, 'global aliases should be distinct functions')
	end)

	check('bit', function()
		local env = freshEnv()

		expect(env.bit.band(0xF0, 0x0F) == 0, 'band')
		expect(env.bit.bor(0xF0, 0x0F) == 0xFF, 'bor')
		expect(env.bit.bxor(0xFF, 0x0F) == 0xF0, 'bxor')
		expect(env.bit.byteswap(0x12345678) == 0x78563412, 'byteswap')
		expect(env.bit.countlz(1) == 31, 'countlz')
	end)

	check('crypt', function()
		local env = freshEnv()

		expect(
			env.crypt.hash('abc', 'SHA256') == 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
			'SHA256 mismatch'
		)

		expect(#env.crypt.generatebytes(16) == 24, 'generatebytes should be base64 of 16 bytes')
		expect(#env.crypt.generatekey() == 44, 'generatekey should be base64 of 32 bytes')
		expect(#env.crypt.random(8) == 8, 'random should return raw bytes')
		expect(
			env.crypt.hmac('key', 'The quick brown fox jumps over the lazy dog', 'SHA256')
				== '97yD9DBThCSxMpjmqm+xQ+9NWaFJRhdZl0edvC0aPNg=',
			'HMAC-SHA256 mismatch'
		)
	end)

	check('duration', function()
		local env = freshEnv()
		local duration = env.Duration.FromSeconds(90)

		expect(duration.Seconds == 90, 'seconds')
		expect(duration.Minutes == 1.5, 'minutes')
		expect(duration.Milliseconds == 90000, 'milliseconds')
		expect(env.Duration.FromMinutes(2).Seconds == 120, 'from minutes')
	end)

	check('stopwatch', function()
		local env = freshEnv()
		local watch = env.Stopwatch.new()

		expect(watch:Start() == watch, 'start')
		expect(watch:Stop() == watch, 'stop')
		expect(watch:Reset() == watch, 'reset')
	end)

	check('signal', function()
		local env = freshEnv()
		local signal = env.Signal.new()
		local calls, onceCalls, received = 0, 0, nil

		local connection = signal:Connect(function(value)
			calls = calls + 1
			received = value
		end)

		signal:Once(function()
			onceCalls = onceCalls + 1
		end)

		signal:Fire('hello')
		signal:Fire('hello')

		expect(calls == 2, 'connect should fire twice')
		expect(onceCalls == 1, 'once should fire once')
		expect(received == 'hello', 'signal argument')
		expect(connection.Connected == true, 'connection state')
		expect(connection.Thread ~= nil, 'connection thread')

		connection:Disconnect()
		expect(connection.Connected == false, 'disconnect state')
		expect(env.Signal == env.DeltaSignal, 'DeltaSignal should be the same table')
	end)

	check('connection control', function()
		local env = freshEnv()
		local signal = env.Signal.new()
		local calls = 0

		local connection = signal:Connect(function()
			calls = calls + 1
		end)

		local listed = env.getconnections(signal)
		expect(#listed == 1 and listed[1] == connection, 'getconnections')
		expect(env.getconnectionfunction(connection) == connection.Function, 'getconnectionfunction')
		expect(env.getconnectionthread(connection) ~= nil, 'getconnectionthread')

		env.setconnectionenabled(connection, false)
		expect(env.isconnectionenabled(connection) == false, 'disable')
		signal:Fire()
		expect(calls == 0, 'disabled connection fired')

		env.setconnectionenabled(connection, true)
		signal:Fire()
		expect(calls == 1, 'enabled connection did not fire')

		env.firesignal(signal)
		expect(calls == 2, 'firesignal')
		expect(env.getsignalarguments(signal)[1] == nil, 'getsignalarguments')
	end)

	check('lua state proxy', function()
		local env = freshEnv()
		local state = env.LuaStateProxy.new(0, false)

		expect(state.Id == 0, 'LuaStateProxy id')
		expect(state.IsActorState == false, 'LuaStateProxy actor flag')
		expect(type(state.Execute) == 'function', 'LuaStateProxy Execute')
	end)

	check('regex', function()
		local env = freshEnv()
		local regex = env.Regex.new('(\\d+)')

		local match = regex:Match('abc123')
		expect(match and match[1] == '123', 'match')
		expect(regex:Replace('abc123', 'X') == 'abcX', 'replace')
		expect(env.Regex.Escape('a.b') == 'a%.b', 'escape')
		expect(regex:Status() == 'OK', 'status')
	end)

	check('drawing', function()
		local env = freshEnv()
		local line = env.Drawing.new('Line')

		line.Visible = true
		expect(env.isrenderobj(line) == true, 'isrenderobj before remove')
		expect(env.getrenderproperty(line, 'Visible') == true, 'getrenderproperty')
		expect(env.setrenderproperty(line, 'Thickness', 4) == true, 'setrenderproperty')
		expect(line.Thickness == 4, 'property write')

		line.Visible = false
		expect(env.getrenderproperty(line, 'Visible') == false, 'false property should not become nil')
		line.Visible = true

		line:Remove()
		expect(env.isrenderobj(line) == false, 'isrenderobj after remove')
	end)

	check('virtual filesystem', function()
		local env = freshEnv()
		local folder = '__inhaler_selftest__'
		local path = folder..'/note.txt'

		env.writefile(path, 'hello')
		env.appendfile(path, ' world')

		expect(env.readfile(path) == 'hello world', 'read/write')
		expect(env.isfile(path) == true, 'isfile')
		expect(env.isfolder(folder) == true, 'isfolder')

		local listed = env.listfiles(folder)
		expect(#listed == 1 and listed[1] == path, 'listfiles')

		expect(env.delfile(path) == true, 'delfile')
		expect(env.isfile(path) == false, 'isfile after delete')
		expect(env.delfolder(folder) == true, 'delfolder')
		expect(env.isfolder(folder) == false, 'isfolder after delete')
	end)

	check('aliases and values', function()
		local env = freshEnv()

		expect(env.BridgeURL == env.bridgeurl, 'bridge aliases')
		expect(env.DELTA_VERSION_NUM == 74500, 'version number')
		expect(env.RakNet == env.Raknet and env.Raknet == env.raknet and env.raknet == env.rnet, 'raknet aliases')
		expect(env.WebSocket == env.websocket, 'websocket aliases')
		expect(env._renv == env.getrenv(), '_renv should equal getrenv()')
		expect(env._renv ~= env.getgenv(), '_renv should differ from getgenv()')
		expect(env.base64encode ~= env.base64.encode, 'base64 global should differ from table member')
		expect(env.clonefunc ~= env.clonefunction, 'clonefunc should differ from clonefunction')
		expect(env.clonereference ~= env.cloneref, 'clonereference should differ from cloneref')
		expect(env.hookfunc ~= env.hookfunction, 'hookfunc should differ from hookfunction')
		expect(env.set_clipboard ~= env.setclipboard, 'set_clipboard should differ from setclipboard')
		expect(env.get_thread_identity ~= env.getthreadidentity, 'thread identity aliases should differ')
		expect(env.identifyexecutor() == 'Standalone Luau Executor Simulator', 'identifyexecutor name')
		expect(select(2, env.identifyexecutor()) == '1.1.40', 'identifyexecutor version')
		expect(type(env.debug.getupvalue) == 'function', 'debug extension getupvalue')
		expect(env.debug.getinfo == env.getinfo, 'debug extension getinfo')
		expect(env.getprops({Name = 'sample'}).Name == 'sample', 'getprops alias behavior')
		expect(env.get_thread_identity() == 8, 'thread identity alias behavior')

		local sampleFunction = function()
			return 1
		end
		expect(env.clonefunc(sampleFunction) ~= sampleFunction, 'clonefunc alias behavior')
		expect(env.hookfunc(sampleFunction, function() end) == sampleFunction, 'hookfunc alias behavior')
	end)

	check('reflection', function()
		local env = freshEnv()
		local sample = function()
			return 'secret'
		end

		expect(env.getinfo(sample, 's').source ~= nil, 'getinfo source table')
		expect(env.validlevel(1) == true, 'validlevel')
		expect(env.validlevel(9999) == false, 'invalid level')
		expect(env.getscriptsthatrun(nil)[1] == nil, 'getscriptsthatrun nil')

		local cacheTarget = {}
		local replacement = {}
		expect(env.cache.replace(cacheTarget, replacement) == replacement, 'cache replace')
		expect(env.cache.iscached(cacheTarget) == true, 'cache iscached')
		env.cache.invalidate(cacheTarget)
		expect(env.cache.iscached(cacheTarget) == false, 'cache invalidate')

		local instance = {Name = 'sample'}
		expect(env.gethiddenprop(instance, 'Name') == 'sample', 'gethiddenprop alias')
		expect(env.sethiddenprop(instance, 'Name', 'changed') == true, 'sethiddenprop alias')
		expect(instance.Name == 'changed', 'sethiddenprop write')
		expect(env.set_hidden_property(instance, 'Name', 'again') == true, 'set_hidden_property')
		expect(env.gethiddenproperties(instance).Name == 'again', 'gethiddenproperties')
		expect(env.isscriptable(instance, 'Name') == true, 'isscriptable')
		env.setscriptable(instance, 'Name', false)
		expect(env.isscriptable(instance, 'Name') == false, 'setscriptable')
	end)

	check('install and uninstall', function()
		local env = freshEnv()
		local previousInstall = InhalerExecutor.installed

		expect(env.getgenv() == env, 'fresh getgenv should return the env')

		local ok, err = pcall(function()
			local target = {getgenv = 'sentinel', base64encode = 'original'}
			InhalerExecutor.install({target = target, native = false})

			expect(type(target.crypt) == 'table', 'install did not expose tables')
			expect(target.getgenv == 'sentinel', 'install overwrote an existing global')
			expect(target.debug ~= nil, 'install did not expose the debug proxy')

			for name in InhalerExecutor.MissingSet do
				expect(rawget(target, name) == nil, 'install exposed a documented-missing name: '..name)
			end

			InhalerExecutor.uninstall()
			expect(target.base64encode == 'original', 'uninstall did not restore an existing global')
			expect(target.getgenv == 'sentinel', 'uninstall changed a pre-existing global')
			expect(rawget(target, 'bridgeurl') == nil, 'uninstall left an added global behind')
			expect(rawget(target, 'debug') == nil, 'uninstall left the debug proxy behind')

			local overwriteTarget = {base64encode = 'original'}
			InhalerExecutor.install({target = overwriteTarget, native = false, overwrite = true})
			expect(type(overwriteTarget.base64encode) == 'function', 'overwrite install did not replace')
			InhalerExecutor.uninstall()
			expect(overwriteTarget.base64encode == 'original', 'overwrite uninstall did not restore')
		end)

		if InhalerExecutor.installed ~= previousInstall then
			InhalerExecutor.uninstall()
		end
		InhalerExecutor.installed = previousInstall

		expect(ok, tostring(err))
	end)

	return {
		ok = failed == 0,
		passed = passed,
		failed = failed,
		failures = failures
	}
end

if InhalerExecutor.shared.InhalerExecutorAutoInstall ~= false then
	pcall(function()
		InhalerExecutor.install()
	end)
end
