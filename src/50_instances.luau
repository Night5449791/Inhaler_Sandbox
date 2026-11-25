local DrawingObjects = setmetatable({}, {__mode = 'k'})
InhalerExecutor.DrawingObjects = DrawingObjects

local RefClones = setmetatable({}, {__mode = 'k'})
local Readonly = setmetatable({}, {__mode = 'k'})
local Scriptable = setmetatable({}, {__mode = 'k'})
local Simulation = InhalerExecutor.sharedTable('simulation', function()
	return {Radius = 1000}
end)

local PropertyNames = {
	'Name', 'ClassName', 'Parent', 'Position', 'Size', 'CFrame', 'Color', 'Transparency',
	'Value', 'Text', 'Visible', 'Health', 'MaxHealth', 'WalkSpeed', 'JumpPower', 'Anchored',
	'CanCollide', 'Shape', 'Material', 'BrickColor', 'Team', 'UserId', 'DisplayName',
	'Character', 'Humanoid', 'PrimaryPart', 'HoldDuration', 'Enabled', 'MaxActivationDistance'
}

local function define(name, provider, kind)
	InhalerExecutor.define(name, provider, kind)
end

define('getproperties', function(context)
	return function(object)
		local properties = {}

		for _, name in PropertyNames do
			local ok, value = pcall(function()
				return object[name]
			end)
			if ok then
				properties[name] = value
			end
		end

		local ok, attributes = pcall(function()
			return object:GetAttributes()
		end)

		if ok and type(attributes) == 'table' then
			for name, value in attributes do
				properties[name] = value
			end
		end

		return properties
	end
end)

define('gethiddenproperty', function(context)
	return function(object, name)
		local ok, value = pcall(function()
			return object[name]
		end)

		if not ok then
			return nil, false
		end

		return value, false
	end
end)

define('gethiddenprops', function(context)
	local env = context.env
	return function(object)
		return env.getproperties(object)
	end
end)

define('sethiddenproperty', function(context)
	return function(object, name, value)
		local ok = pcall(function()
			object[name] = value
		end)
		return ok
	end
end)

define('gethiddenprop', function(context)
	local env = context.env
	return function(object, name)
		return env.gethiddenproperty(object, name)
	end
end)

define('sethiddenprop', function(context)
	local env = context.env
	return function(object, name, value)
		return env.sethiddenproperty(object, name, value)
	end
end)

define('set_hidden_property', function(context)
	local env = context.env
	return function(object, name, value)
		return env.sethiddenproperty(object, name, value)
	end
end)

define('isscriptable', function(context)
	return function(object, name)
		local flags = Scriptable[object]
		if flags and flags[name] ~= nil then
			return flags[name]
		end

		local ok = pcall(function()
			return object[name]
		end)

		return ok
	end
end)

define('setscriptable', function(context)
	return function(object, name, state)
		if object == nil then
			return false
		end

		local flags = Scriptable[object]
		if not flags then
			flags = {}
			Scriptable[object] = flags
		end

		flags[tostring(name or '')] = state ~= false
		return true
	end
end)

define('isnetworkowner', function(context)
	return function(part)
		local ok, owner = pcall(function()
			return part:GetNetworkOwner()
		end)

		local players = InhalerExecutor.service('Players')
		local player = players and players.LocalPlayer
		return ok and owner == player
	end
end)

define('getsimulationradius', function(context)
	return function()
		return Simulation.Radius
	end
end)

define('setsimulationradius', function(context)
	return function(radius)
		Simulation.Radius = tonumber(radius) or Simulation.Radius
		return true
	end
end)

define('getrenderproperty', function(context)
	return function(object, property)
		local ok, value = pcall(function()
			return object[property]
		end)

		if not ok then
			return nil
		end

		return value
	end
end)

define('setrenderproperty', function(context)
	return function(object, property, value)
		local ok = pcall(function()
			object[property] = value
		end)
		return ok
	end
end)

define('readbinarystring', function(context)
	return function(object, property)
		return ''
	end
end)

define('readbinarystringpropertyvalue', function(context)
	local env = context.env
	return function(object, property)
		return env.readbinarystring(object, property)
	end
end)

define('getbspval', function(context)
	return function(object, property)
		return nil
	end
end)

define('readbspval', function(context)
	local env = context.env
	return function(object, property)
		return env.getbspval(object, property)
	end
end)

define('getpcd', function(context)
	return function(object)
		return nil
	end
end)

define('getpcdprop', function(context)
	return function(object, name)
		return nil
	end
end)

define('cloneref', function(context)
	return function(object)
		if type(object) ~= 'table' and type(object) ~= 'userdata' then
			return object
		end

		local proxy = setmetatable({}, {
			__index = function(_, key)
				local value = object[key]
				if type(value) == 'function' then
					return function(_, ...)
						return value(object, ...)
					end
				end
				return value
			end,
			__newindex = function(_, key, value)
				object[key] = value
			end,
			__tostring = function()
				return tostring(object)
			end
		})
		RefClones[proxy] = object
		return proxy
	end
end)

define('compareinstances', function(context)
	return function(a, b)
		return a == b or RefClones[a] == b or RefClones[b] == a
	end
end)

define('gethui', function(context)
	return function()
		local folder = InhalerExecutor.sharedTable('hui', function()
			local created = InhalerExecutor.newInstance('Folder')
			created.Name = 'Inhaler_Executor'

			local coreGui = InhalerExecutor.service('CoreGui')
			if coreGui ~= nil then
				pcall(function()
					created.Parent = coreGui
				end)
			end

			return created
		end)
		return folder
	end
end)

define('isrenderobj', function(context)
	return function(object)
		return DrawingObjects[object] == true or type(object) == 'userdata'
	end
end)

define('fireclickdetector', function(context)
	local env = context.env
	return function(clickdetector, distance)
		if type(clickdetector) ~= 'table' and type(clickdetector) ~= 'userdata' then
			return false
		end

		local signal = clickdetector.MouseClick
		if signal == nil then return false end

		local connections = env.getconnections(signal)
		if #connections == 0 then return false end

		for _, connection in connections do
			if connection.Fire then
				pcall(connection.Fire, connection)
			elseif connection.Function then
				pcall(connection.Function)
			end
		end

		return true
	end
end)

define('firetouchinterest', function(context)
	return function(part, transmitter, toggle)
		return false
	end
end)

define('fireproximityprompt', function(context)
	return function(prompt, amount)
		if type(prompt) ~= 'table' and type(prompt) ~= 'userdata' then
			return false
		end

		local hold = tonumber(amount) or tonumber(prompt.HoldDuration) or 0.2
		local began = pcall(function()
			prompt:InputHoldBegin()
		end)

		if not began then return false end

		InhalerExecutor.wait(hold)
		pcall(function()
			prompt:InputHoldEnd()
		end)

		return true
	end
end)

define('getproximitypromptduration', function(context)
	return function(prompt)
		if type(prompt) ~= 'table' then
			return 0
		end

		return tonumber(prompt.HoldDuration) or 0
	end
end)

define('setproximitypromptduration', function(context)
	return function(prompt, duration)
		if type(prompt) ~= 'table' then return false end
		local ok = pcall(function()
			prompt.HoldDuration = duration
		end)
		return ok
	end
end)

define('getrawmetatable', function(context)
	return function(object)
		if type(debug.getmetatable) == 'function' then
			local ok, metatable = pcall(debug.getmetatable, object)
			if ok then
				return metatable
			end
		end

		return getmetatable(object)
	end
end)

define('setrawmetatable', function(context)
	return function(object, metatable)
		local setter = debug.setmetatable or setmetatable
		local ok = pcall(setter, object, metatable)
		return ok
	end
end)

define('isreadonly', function(context)
	return function(target)
		return Readonly[target] == true
	end
end)

define('setreadonly', function(context)
	return function(target, state)
		if target == nil then
			return false
		end

		Readonly[target] = state ~= false
		return true
	end
end)

define('makewritable', function(context)
	local env = context.env
	return function(target)
		return env.setreadonly(target, false)
	end
end)

define('iswritable', function(context)
	local env = context.env
	return function(target)
		return not env.isreadonly(target)
	end
end)

define('getcallbackmember', function(context)
	return function(object, property)
		local ok, value = pcall(function()
			return object[property]
		end)

		if not ok then
			return nil
		end

		return value
	end
end)

define('getcallbackvalue', function(context)
	local env = context.env
	return function(object, property)
		return env.getcallbackmember(object, property)
	end
end)

define('getconnections', function(context)
	return function(signal)
		if type(signal) == 'table' and type(signal._connections) == 'table' then
			return table.clone(signal._connections)
		end

		return {}
	end
end)

define('getconnectionfunction', function(context)
	return function(connection)
		if type(connection) ~= 'table' then
			return nil
		end

		return connection.Function
	end
end)

define('getconnectionthread', function(context)
	return function(connection)
		if type(connection) ~= 'table' then
			return nil
		end

		return connection.Thread
	end
end)

define('getsignalarguments', function(context)
	return function(signal)
		if type(signal) == 'table' and type(signal.LastArgs) == 'table' then
			local args = signal.LastArgs
			local list = {}

			for index = 1, args.n or #args do
				list[#list + 1] = args[index]
			end

			return list
		end

		return {}
	end
end)

define('getsignalargumentsinfo', function(context)
	local env = context.env
	return function(signal)
		local args = env.getsignalarguments(signal)
		local info = {}

		for index, value in args do
			info[index] = type(value)
		end

		return info
	end
end)

define('getsignalwhitelist', function(context)
	return function()
		return {}
	end
end)

define('firesignal', function(context)
	return function(signal, ...)
		if type(signal) ~= 'table' and type(signal) ~= 'userdata' then
			return false
		end

		if type(signal.Fire) == 'function' then
			local ok = pcall(signal.Fire, signal, ...)
			return ok
		end

		if type(signal.fire) == 'function' then
			local ok = pcall(signal.fire, signal, ...)
			return ok
		end

		return false
	end
end)

define('replicatesignal', function(context)
	local env = context.env
	return function(signal, ...)
		return env.firesignal(signal, ...)
	end
end)

define('cansignalreplicate', function(context)
	return function(signal)
		return false
	end
end)

define('isconnectionenabled', function(context)
	return function(connection)
		if type(connection) ~= 'table' then
			return false
		end

		return connection.Enabled ~= false
	end
end)

define('setconnectionenabled', function(context)
	return function(connection, state)
		if type(connection) ~= 'table' then return false end

		if state then
			if type(connection.Enable) == 'function' then
				pcall(connection.Enable, connection)
			end
		elseif type(connection.Disable) == 'function' then
			pcall(connection.Disable, connection)
		end

		pcall(function()
			connection.Enabled = state
		end)

		return true
	end
end)

define('isluaconnection', function(context)
	return function(connection)
		if type(connection) ~= 'table' then
			return false
		end

		return connection.LuaConnection ~= false
	end
end)

define('iswaitingconnection', function(context)
	return function(connection)
		return false
	end
end)

define('isgamescriptconnection', function(context)
	return function(connection)
		return false
	end
end)
