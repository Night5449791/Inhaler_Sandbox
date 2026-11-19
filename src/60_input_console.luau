local InputState = InhalerExecutor.sharedTable('input', function()
	local state = {Active = true}
	local userInput = InhalerExecutor.service('UserInputService')

	if userInput then
		pcall(function()
			userInput.WindowFocused:Connect(function()
				state.Active = true
			end)
			userInput.WindowFocusReleased:Connect(function()
				state.Active = false
			end)
		end)
	end

	return state
end)

local Console = InhalerExecutor.sharedTable('console', function()
	return {
		Lines = {},
		Title = 'Inhaler_Executor',
		Visible = true
	}
end)

local function inputManager()
	return InhalerExecutor.service('VirtualInputManager')
end

local function define(name, provider, kind)
	InhalerExecutor.define(name, provider, kind)
end

define('keypress', function(context)
	return function(key)
		local manager = inputManager()
		if not manager then return false end
		local ok = pcall(function()
			manager:SendKeyEvent(true, key, false, false)
		end)
		return ok
	end
end)

define('keyrelease', function(context)
	return function(key)
		local manager = inputManager()
		if not manager then return false end
		local ok = pcall(function()
			manager:SendKeyEvent(false, key, false, false)
		end)
		return ok
	end
end)

define('keyclick', function(context)
	local env = context.env
	return function(key)
		local pressed = env.keypress(key)
		local released = env.keyrelease(key)
		return pressed and released
	end
end)

local function mouseButton(x, y, button, pressed)
	local manager = inputManager()
	if not manager then return false end
	local ok = pcall(function()
		manager:SendMouseButtonEvent(x, y, button, pressed, 1, false)
	end)
	return ok
end

define('mouse1press', function(context)
	return function()
		return mouseButton(0, 0, 0, true)
	end
end)

define('mouse1release', function(context)
	return function()
		return mouseButton(0, 0, 0, false)
	end
end)

define('mouse1click', function(context)
	local env = context.env
	return function()
		return env.mouse1press() and env.mouse1release()
	end
end)

define('mouse2press', function(context)
	return function()
		return mouseButton(0, 0, 1, true)
	end
end)

define('mouse2release', function(context)
	return function()
		return mouseButton(0, 0, 1, false)
	end
end)

define('mouse2click', function(context)
	local env = context.env
	return function()
		return env.mouse2press() and env.mouse2release()
	end
end)

define('mousemoverel', function(context)
	return function(x, y)
		local manager = inputManager()
		if not manager then return false end
		local ok = pcall(function()
			manager:SendMouseMoveEvent(x, y, true)
		end)
		return ok
	end
end)

define('mousemoveabs', function(context)
	return function(x, y)
		local manager = inputManager()
		if not manager then return false end
		local ok = pcall(function()
			manager:SendMouseMoveEvent(x, y, false)
		end)
		return ok
	end
end)

define('mousescroll', function(context)
	return function(amount)
		local manager = inputManager()
		if not manager then return false end
		local ok = pcall(function()
			manager:SendMouseWheelEvent(0, 0, (tonumber(amount) or 0) > 0)
		end)
		return ok
	end
end)

define('getmousepos', function(context)
	return function()
		local userInput = InhalerExecutor.service('UserInputService')
		if not userInput then return 0, 0 end
		local ok, position = pcall(function()
			return userInput:GetMouseLocation()
		end)
		if ok and position then
			return position.X, position.Y
		end
		return 0, 0
	end
end)

define('iswindowactive', function(context)
	return function()
		return InputState.Active
	end
end)

local function appendConsole(text)
	Console.Lines[#Console.Lines + 1] = tostring(text)
	if #Console.Lines > 1000 then
		table.remove(Console.Lines, 1)
	end
end

define('rconsoleprint', function(context)
	return function(text)
		appendConsole(text)
		print(text)
	end
end)

define('rconsoleinfo', function(context)
	return function(text)
		appendConsole('[INFO] '..tostring(text))
		print('[INFO] '..tostring(text))
	end
end)

define('rconsolewarn', function(context)
	return function(text)
		appendConsole('[WARN] '..tostring(text))
		InhalerExecutor.warn('[WARN] '..tostring(text))
	end
end)

define('rconsoleerr', function(context)
	return function(text)
		appendConsole('[ERROR] '..tostring(text))
		InhalerExecutor.warn('[ERROR] '..tostring(text))
	end
end)

define('rconsoleclear', function(context)
	return function()
		table.clear(Console.Lines)
	end
end)

define('rconsolecreate', function(context)
	return function()
		Console.Visible = true
	end
end)

define('rconsoledestroy', function(context)
	return function()
		Console.Visible = false
		table.clear(Console.Lines)
	end
end)

define('rconsoleinput', function(context)
	return function()
		return ''
	end
end)

define('rconsolename', function(context)
	return function(title)
		Console.Title = tostring(title)
	end
end)

define('rconsolehide', function(context)
	return function()
		Console.Visible = false
	end
end)

define('rconsoleshow', function(context)
	return function()
		Console.Visible = true
	end
end)

InhalerExecutor.Console = Console
