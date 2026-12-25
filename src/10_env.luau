local function define(name, provider, kind)
	InhalerExecutor.define(name, provider, kind)
end

local function scriptChildren(classFilter)
	local list = {}
	local gameInstance = InhalerExecutor.game()

	if gameInstance == nil then
		return list
	end

	local ok = pcall(function()
		for _, instance in gameInstance:GetDescendants() do
			if instance:IsA(classFilter) then
				list[#list + 1] = instance
			end
		end
	end)
	return ok and list or {}
end

define('getgenv', function(context)
	return function()
		return context.env
	end
end)

define('getrenv', function(context)
	return function()
		return context.renv
	end
end)

define('getreg', function(context)
	return function()
		if type(debug.getregistry) == 'function' then
			local ok, registry = pcall(debug.getregistry)
			if ok and type(registry) == 'table' then
				return registry
			end
		end

		return InhalerExecutor.sharedTable('registry')
	end
end)

define('getgc', function(context)
	return function(includeTables)
		local list, seen = {}, {}

		local function add(value)
			local valueType = type(value)
			local wanted = valueType == 'function'
				or valueType == 'userdata'
				or (includeTables and valueType == 'table')

			if wanted and not seen[value] then
				seen[value] = true
				list[#list + 1] = value
			end
		end

		for _, value in context.genv do
			add(value)
		end

		for _, value in context.renv do
			add(value)
		end

		for _, value in context.env do
			add(value)
		end

		local gameInstance = InhalerExecutor.game()
		local descendants = {}

		if gameInstance ~= nil then
			local ok, result = pcall(function()
				return gameInstance:GetDescendants()
			end)

			if ok and type(result) == 'table' then
				descendants = result
			end
		end

		for _, instance in descendants do
			add(instance)
		end

		return list
	end
end)

define('getallthreads', function(context)
	return function()
		local thread = coroutine.running()
		return {thread}
	end
end)

define('filtergc', function(context)
	local env = context.env
	return function(kind, options, returnOne)
		options = options or {}

		if kind ~= 'function' and kind ~= 'table' then
			return returnOne and nil or {}
		end

		local matches = {}

		local function upvaluesOf(fn)
			local list = {}

			if type(debug.getupvalue) ~= 'function' then
				return list
			end

			for index = 1, 200 do
				local ok, name, value = pcall(debug.getupvalue, fn, index)
				if not ok or name == nil then
					break
				end
				list[#list + 1] = value
			end

			return list
		end

		for _, value in env.getgc(true) do
			if type(value) == kind then
				local keep = true

				if options.IgnoreExecutor ~= false and InhalerExecutor.marker[value] then
					keep = false
				end

				if keep and kind == 'function' then
					if options.Name then
						local ok, name = pcall(debug.info, value, 'n')
						keep = ok and name == options.Name
					end

					if keep and options.Source then
						local ok, source = pcall(debug.info, value, 's')
						keep = ok and source == options.Source
					end

					if keep and options.StartLine then
						local ok, line = pcall(debug.info, value, 'l')
						keep = ok and line == options.StartLine
					end

					if keep and (options.UpvalueCount or options.Upvalues) then
						local values = upvaluesOf(value)

						if options.UpvalueCount then
							keep = #values == options.UpvalueCount
						end

						if keep and options.Upvalues then
							for _, expected in options.Upvalues do
								local found = false

								for _, actual in values do
									if actual == expected then
										found = true
										break
									end
								end

								if not found then
									keep = false
									break
								end
							end
						end
					end

					if keep and options.Hash then
						keep = InhalerExecutor.hash(env.getfunctionbytecode(value)) == options.Hash
					end

					if keep and options.Constants then
						local dumped = env.getfunctionbytecode(value)

						for _, expected in options.Constants do
							if type(expected) == 'string' and not string.find(dumped, expected, 1, true) then
								keep = false
								break
							end
						end
					end

					if keep and options.Environment and type(getfenv) == 'function' then
						local ok, environment = pcall(getfenv, value)
						keep = ok and environment == options.Environment
					end
				elseif keep and kind == 'table' then
					if options.Keys then
						for _, key in options.Keys do
							if rawget(value, key) == nil then
								keep = false
								break
							end
						end
					end

					if keep and options.Values then
						for _, expected in options.Values do
							local found = false

							for _, actual in value do
								if actual == expected then
									found = true
									break
								end
							end

							if not found then
								keep = false
								break
							end
						end
					end

					if keep and options.KeyValuePairs then
						for key, expected in options.KeyValuePairs do
							if rawget(value, key) ~= expected then
								keep = false
								break
							end
						end
					end

					if keep and options.Metatable then
						keep = env.getrawmetatable(value) == options.Metatable
					end
				end

				if keep then
					matches[#matches + 1] = value

					if returnOne then
						return value
					end
				end
			end
		end

		return returnOne and nil or matches
	end
end)

define('getinstances', function(context)
	return function()
		local gameInstance = InhalerExecutor.game()
		local list = {}

		if gameInstance ~= nil then
			local ok, descendants = pcall(function()
				return gameInstance:GetDescendants()
			end)

			if ok and type(descendants) == 'table' then
				list = descendants
			end

			table.insert(list, 1, gameInstance)
		end

		return list
	end
end)

define('getnilinstances', function(context)
	return function()
		return {}
	end
end)

define('getinstancecache', function(context)
	local env = context.env
	return function()
		return env.getinstances()
	end
end)

define('getobjects', function(context)
	return function(url)
		local gameInstance = InhalerExecutor.game()
		if gameInstance == nil then
			return {}
		end

		local ok, objects = pcall(function()
			return gameInstance:GetObjects(url)
		end)
		return ok and type(objects) == 'table' and objects or {}
	end
end)

define('getgamestate', function(context)
	local env = context.env
	return function()
		return InhalerExecutor.sharedTable('gameState', function()
			return env.LuaStateProxy.new(0, false)
		end)
	end
end)

define('getluastate', function(context)
	local env = context.env
	return function(actor)
		local ok, id = false, 0

		if actor ~= nil then
			ok, id = pcall(function()
				return actor.Id
			end)
		end

		return env.LuaStateProxy.new(ok and id or 0, actor ~= nil)
	end
end)

define('getactors', function(context)
	return function()
		return scriptChildren('Actor')
	end
end)

define('getactorstates', function(context)
	local env = context.env
	return function()
		local states = {}

		for _, actor in env.getactors() do
			local ok, id = pcall(function()
				return actor.Id
			end)
			states[#states + 1] = env.LuaStateProxy.new(ok and id or 0, true)
		end

		return states
	end
end)

define('get_current_actor', function(context)
	return function()
		local current = InhalerExecutor.script()
		local gameInstance = InhalerExecutor.game()
		local actor = nil

		while current ~= nil and current ~= gameInstance do
			local ok, isActor = pcall(function()
				return current:IsA('Actor')
			end)

			if ok and isActor then
				actor = current
				break
			end

			local okParent, parent = pcall(function()
				return current.Parent
			end)
			current = okParent and parent or nil
		end

		return actor
	end
end)

define('run_on_actor', function(context)
	return function(actor, code, ...)
		if type(code) ~= 'string' then return false, 'code must be a string' end
		local loader = InhalerExecutor.native.loadstring or loadstring
		if type(loader) ~= 'function' then return false, 'loadstring is not available' end
		local fn, err = loader(code, '=Inhaler_Executor.Actor')
		if not fn then return false, err end
		return pcall(fn, ...)
	end
end)

define('create_comm_channel', function(context)
	local env = context.env
	return function(name)
		name = tostring(name or '')
		local channels = InhalerExecutor.sharedTable('channels', function() return {} end)
		if not channels[name] then
			channels[name] = {
				Name = name,
				Event = env.Signal.new()
			}
		end
		return channels[name]
	end
end)

define('get_comm_channel', function(context)
	return function(name)
		name = tostring(name or '')
		local channels = InhalerExecutor.sharedTable('channels', function() return {} end)
		return channels[name]
	end
end)

define('getdeletedactors', function(context)
	return function()
		return {}
	end
end)

define('getdestroyedactors', function(context)
	return function()
		return {}
	end
end)

define('isparallel', function(context)
	return function()
		return false
	end
end)

define('isexecutorthread', function(context)
	return function(thread)
		return thread == nil or thread == coroutine.running()
	end
end)

define('isourthread', function(context)
	local env = context.env
	return function(thread)
		return env.isexecutorthread(thread)
	end
end)

define('getscripts', function(context)
	return function()
		return scriptChildren('LuaSourceContainer')
	end
end)

define('getrunningscripts', function(context)
	return function()
		local list = {}

		for _, instance in scriptChildren('LuaSourceContainer') do
			local ok, isModule = pcall(function()
				return instance:IsA('ModuleScript')
			end)

			if not ok or not isModule then
				list[#list + 1] = instance
			end
		end

		return list
	end
end)

define('getloadedmodules', function(context)
	return function()
		return scriptChildren('ModuleScript')
	end
end)

define('getscriptbytecode', function(context)
	local env = context.env
	return function(script)
		if type(script) ~= 'userdata' and type(script) ~= 'table' then
			return ''
		end

		local ok, source = pcall(function()
			return script.Source
		end)

		if not ok or type(source) ~= 'string' then
			return ''
		end

		local closure = env.getscriptclosure(script)
		if closure then
			local bytecode = env.getfunctionbytecode(closure)
			if type(bytecode) == 'string' and bytecode ~= '' then
				return bytecode
			end
		end

		-- Without string.dump (Lune) expose a non-loadable pseudo-bytecode
		-- carrying the source so hashes still reflect edits.
		return '\27'..source
	end
end)

define('getscriptclosure', function(context)
	return function(script)
		local ok, source = pcall(function()
			return script.Source
		end)

		if not ok or type(source) ~= 'string' or source == '' then
			return nil
		end

		local loader = InhalerExecutor.native.loadstring or loadstring
		if type(loader) ~= 'function' then
			return nil
		end

		local name = '=Inhaler_Executor.Script'

		local okName, fullName = pcall(function()
			return script.GetFullName ~= nil and script:GetFullName() or nil
		end)

		if okName and type(fullName) == 'string' and fullName ~= '' then
			name = '='..fullName
		end

		local fn = loader(source, name)
		return fn
	end
end)

define('getscriptthread', function(context)
	return function(script)
		return nil
	end
end)

define('getscriptfromthread', function(context)
	return function(thread)
		return nil
	end
end)

define('getscriptsthatrun', function(context)
	return function(script)
		return script and {script} or {}
	end
end)

define('getscripthash', function(context)
	local env = context.env
	return function(script)
		return InhalerExecutor.hash(env.getscriptbytecode(script))
	end
end)

define('getfunctionbytecode', function(context)
	return function(fn)
		if type(string.dump) ~= 'function' then
			return ''
		end

		local ok, dumped = pcall(string.dump, fn)
		return ok and dumped or ''
	end
end)

define('getfunctionhash', function(context)
	local env = context.env
	return function(fn)
		if type(fn) ~= 'function' then
			error('Inhaler_Executor: getfunctionhash expects a function', 2)
		end

		if env.iscclosure(fn) then
			error('Inhaler_Executor: getfunctionhash only supports Luau closures', 2)
		end

		return InhalerExecutor.hash(env.getfunctionbytecode(fn))
	end
end)

define('getsenv', function(context)
	return function(script)
		if script == nil then
			return {}
		end

		local environments = InhalerExecutor.sharedTable('scriptEnvironments', function() return setmetatable({}, {__mode = 'k'}) end)
		if environments[script] == nil then
			environments[script] = {}
		end
		return environments[script]
	end
end)

define('getmenv', function(context)
	local env = context.env
	return function(module)
		return env.getsenv(module)
	end
end)

define('getcallingscript', function(context)
	return function()
		return nil
	end
end)

define('decompile', function(context)
	return function(script)
		local ok, source = pcall(function()
			return script.Source
		end)

		if ok and type(source) == 'string' then
			return source
		end

		return ''
	end
end)

define('dumpbytecode', function(context)
	local env = context.env
	return function(fn)
		return env.getfunctionbytecode(fn)
	end
end)

define('dumpstring', function(context)
	local env = context.env
	return function(value)
		if type(value) == 'function' then
			return env.getfunctionbytecode(value)
		end

		return tostring(value)
	end
end)

define('getupvalue', function(context)
	return function(fn, index)
		if type(debug.getupvalue) ~= 'function' then return nil end
		local ok, name, value = pcall(debug.getupvalue, fn, index)
		return ok and name ~= nil and value or nil
	end
end)

define('getupvalues', function(context)
	return function(fn)
		local values = {}

		if type(debug.getupvalue) ~= 'function' then
			return values
		end

		for index = 1, 200 do
			local ok, name, value = pcall(debug.getupvalue, fn, index)
			if not ok or name == nil then
				break
			end
			values[#values + 1] = value
		end

		return values
	end
end)

define('setupvalue', function(context)
	return function(fn, index, value)
		if type(debug.setupvalue) ~= 'function' then return false end
		local ok = pcall(debug.setupvalue, fn, index, value)
		return ok
	end
end)

define('getconstant', function(context)
	return function(fn, index)
		return nil
	end
end)

define('getconstants', function(context)
	return function(fn)
		return {}
	end
end)

define('setconstant', function(context)
	return function(fn, index, value)
		return false
	end
end)

define('getproto', function(context)
	return function(fn, index)
		return nil
	end
end)

define('getprotos', function(context)
	return function(fn)
		return {}
	end
end)

define('getstack', function(context)
	return function(fn, index)
		return nil
	end
end)

define('setstack', function(context)
	return function(fn, index, value)
		return false
	end
end)

define('getinfo', function(context)
	return function(fn, what)
		if type(debug.info) ~= 'function' then
			return nil
		end

		local info = {
			source = '=[C]',
			short_src = '=[C]',
			what = 'Lua',
			func = fn,
			currentline = 0,
			name = '?',
			nups = 0,
			numparams = 0,
			is_vararg = 0
		}

		local ok, source = pcall(debug.info, fn, 's')
		if ok and type(source) == 'string' then
			info.source = source
			info.short_src = source
		end

		local okLine, line = pcall(debug.info, fn, 'l')
		if okLine and type(line) == 'number' then
			info.line = line
			info.currentline = line
		end

		local okName, name = pcall(debug.info, fn, 'n')
		if okName and type(name) == 'string' then
			info.name = name
		end

		local okArity, arity, isVararg = pcall(debug.info, fn, 'a')
		if okArity then
			info.arity = arity
			info.numparams = tonumber(arity) or 0
			info.is_vararg = isVararg and 1 or 0
		end

		for index = 1, 200 do
			local okUpvalue, upvalueName = pcall(debug.getupvalue, fn, index)
			if not okUpvalue or upvalueName == nil then break end
			info.nups = info.nups + 1
		end

		return info
	end
end)

define('getcallstack', function(context)
	return function(level)
		if type(debug.info) ~= 'function' then
			return {}
		end

		local stack = {}
		local index = tonumber(level) or 1

		while index < 128 do
			local ok, source, name, line = pcall(debug.info, index, 'snl')
			if not ok or source == nil then
				break
			end

			stack[#stack + 1] = {
				Source = source,
				Name = name,
				Line = line
			}

			index = index + 1
		end

		return stack
	end
end)

define('validlevel', function(context)
	return function(level)
		level = tonumber(level)
		if not level or type(debug.info) ~= 'function' then
			return false
		end

		local ok, source = pcall(debug.info, level, 's')
		return ok and source ~= nil
	end
end)
