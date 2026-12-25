local State = InhalerExecutor.sharedTable('closures', function()
	return {
		NewC = setmetatable({}, {__mode = 'k'}),
		Hooks = setmetatable({}, {__mode = 'k'}),
		Protos = setmetatable({}, {__mode = 'k'}),
		Replaced = setmetatable({}, {__mode = 'k'}),
		Hidden = setmetatable({}, {__mode = 'k'}),
		NamecallMethod = nil
	}
end)

local function define(name, provider, kind)
	InhalerExecutor.define(name, provider, kind)
end

define('newcclosure', function(context)
	return function(fn)
		if type(fn) ~= 'function' then
			error('newcclosure expects a function', 2)
		end
		local wrapped = function(...)
			return fn(...)
		end
		State.NewC[wrapped] = true
		InhalerExecutor.mark(wrapped)
		return wrapped
	end
end)

define('newlclosure', function(context)
	return function(fn)
		return fn
	end
end)

define('clonefunction', function(context)
	return function(fn)
		if type(fn) ~= 'function' then return fn end
		local copy = function(...)
			return fn(...)
		end
		InhalerExecutor.mark(copy)
		return copy
	end
end)

define('hookfunction', function(context)
	return function(old, hook)
		if type(old) ~= 'function' or type(hook) ~= 'function' then
			error('hookfunction expects two functions', 2)
		end
		State.Hooks[old] = hook
		return old
	end
end)

define('hookmetamethod', function(context)
	local env = context.env
	return function(object, method, hook)
		local metatable = env.getrawmetatable(object)
		if type(metatable) ~= 'table' then
			return nil
		end

		local original = metatable[method]
		if original == nil then
			return nil
		end

		State.Hooks[original] = hook
		local ok = pcall(function()
			metatable[method] = function(self, ...)
				return hook(self, ...)
			end
		end)

		if not ok then
			State.Hooks[original] = nil
			return nil
		end

		return original
	end
end)

define('hookproto', function(context)
	return function(proto, hook)
		if type(hook) ~= 'function' then
			error('hookproto expects a function', 2)
		end
		State.Protos[proto] = hook
		return proto
	end
end)

define('detour_function', function(context)
	local env = context.env
	return function(fn, hook)
		return env.hookfunction(fn, hook)
	end
end)

define('replaceclosure', function(context)
	return function(old, new)
		if type(new) ~= 'function' then
			error('replaceclosure expects a function', 2)
		end
		State.Replaced[old] = new
		return old
	end
end)

define('restoreclosure', function(context)
	return function(fn)
		if fn == nil then
			return false
		end

		State.Replaced[fn] = nil
		State.Hooks[fn] = nil
		return true
	end
end)

define('restorefunction', function(context)
	return function(fn)
		if fn == nil then
			return false
		end

		State.Hooks[fn] = nil
		return true
	end
end)

define('restoreproto', function(context)
	return function(proto)
		if proto == nil then
			return false
		end

		State.Protos[proto] = nil
		return true
	end
end)

define('setstackhidden', function(context)
	return function(fn, hidden)
		if fn == nil then
			return false
		end

		State.Hidden[fn] = hidden ~= false
		return fn
	end
end)

define('oth', function(context)
	return {
		hook = function(target, hook)
			if type(target) ~= 'function' or type(hook) ~= 'function' then
				return nil
			end
			State.Hooks[target] = hook
			return target
		end,
		unhook = function(target)
			State.Hooks[target] = nil
			return true
		end,
		get_root_callback = function()
			return nil
		end,
		is_hook_thread = function()
			return false
		end,
		get_original_thread = function()
			return nil
		end
	}
end, 'table')

define('checkcaller', function(context)
	return function()
		if type(debug.info) == 'function' then
			local ok, fn = pcall(debug.info, 2, 'f')
			if ok and fn ~= nil then
				return InhalerExecutor.marker[fn] == true or State.NewC[fn] == true
			end
		end
		return true
	end
end)

define('checkclosure', function(context)
	return function(fn)
		return InhalerExecutor.marker[fn] == true or State.NewC[fn] == true
	end
end)

define('checkparallel', function(context)
	return function()
		return false
	end
end)

define('iscclosure', function(context)
	return function(fn)
		if type(fn) ~= 'function' then
			return false
		end

		if type(debug.info) == 'function' then
			local ok, source = pcall(debug.info, fn, 's')
			if ok and source ~= nil then
				local isStringChunk = source:sub(1, 7) == '[string'
				return State.NewC[fn] == true or (source:sub(1, 1) == '[' and not isStringChunk)
			end
		end

		if type(string.dump) == 'function' then
			local ok = pcall(string.dump, fn)
			return not ok
		end

		return false
	end
end)

define('islclosure', function(context)
	local env = context.env
	return function(fn)
		return not env.iscclosure(fn)
	end
end)

define('isexecutorclosure', function(context)
	local env = context.env
	return function(fn)
		if type(fn) ~= 'function' then return false end
		if State.NewC[fn] or env.checkclosure(fn) then return true end
		if env.iscclosure(fn) then return false end
		return true
	end
end)

define('isnewcclosure', function(context)
	return function(fn)
		return State.NewC[fn] == true
	end
end)

define('iscustomcclosure', function(context)
	local env = context.env
	return function(fn)
		return env.isnewcclosure(fn)
	end
end)

define('is_delta_closure', function(context)
	return function(fn)
		return InhalerExecutor.marker[fn] == true
	end
end)

define('isdeltafunction', function(context)
	local env = context.env
	return function(fn)
		return env.is_delta_closure(fn)
	end
end)

define('isfunctionhooked', function(context)
	return function(fn)
		return State.Hooks[fn] ~= nil
	end
end)

define('isprotohooked', function(context)
	return function(proto)
		return State.Protos[proto] ~= nil
	end
end)

define('getnamecallmethod', function(context)
	return function()
		return State.NamecallMethod
	end
end)

define('setnamecallmethod', function(context)
	return function(name)
		State.NamecallMethod = name
		return true
	end
end)
