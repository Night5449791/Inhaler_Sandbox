-- Roblox stubs for running Inhaler_Executor outside the game client.
-- Used by test/run.js, which concatenates: prelude + dist + check.

shared = {}

task = {
	wait = function() end,
	spawn = function(fn, ...)
		return fn(...)
	end,
	delay = function(_, fn, ...)
		return fn(...)
	end
}

warn = print

local genv = {}

local function getGenv()
	return genv
end

local function getRenv()
	return _G
end

getgenv = getGenv
getrenv = getRenv

local services = {}

game = {
	PlaceId = 0,
	JobId = 'offline-harness',
	GetService = function(self, name)
		if not services[name] then
			services[name] = {ClassName = name}
		end
		return services[name]
	end,
	GetDescendants = function()
		return {}
	end,
	GetObjects = function()
		return {}
	end
}

Instance = {
	new = function(className)
		return {ClassName = className, Name = className}
	end
}

Color3 = {
	new = function(r, g, b)
		return {R = r or 0, G = g or 0, B = b or 0}
	end
}

Vector2 = {
	new = function(x, y)
		return {X = x or 0, Y = y or 0}
	end
}
