local executor = dofile('Inhaler_Executor.luau')
local env = executor.new({ native = false })

for name, value in pairs(env) do
	if name ~= '_G' and rawget(_G, name) == nil then
		_G[name] = value
	end
end

shared = getgenv()

if type(Font) ~= 'table' then
	Font = {
		fromEnum = function()
			return {}
		end,
		new = function()
			return {}
		end
	}
end

if type(ColorSequenceKeypoint) ~= 'table' then
	ColorSequenceKeypoint = {
		new = function(offset, color)
			return { Offset = offset, Color = color }
		end
	}
end

if type(ColorSequence) ~= 'table' then
	ColorSequence = {
		new = function(keypoints)
			return { Keypoints = keypoints }
		end
	}
end

if type(getfontbounds) ~= 'function' then
	getfontbounds = function(text, size)
		return { X = tostring(text):len() * (size or 8) * 0.5, Y = size or 8 }
	end
end

if type(NumberSequenceKeypoint) ~= 'table' then
	NumberSequenceKeypoint = {
		new = function(time, value)
			return { Time = time, Value = value }
		end
	}
end

if type(NumberSequence) ~= 'table' then
	NumberSequence = {
		new = function(keypoints)
			return { Keypoints = keypoints }
		end
	}
end

local ok, err = pcall(function()
	dofile('ArylicHub.lua')
end)

if ok then
	print('arylic: ran')
else
	warn('arylic: ' .. tostring(err))
end

local coreGui = game:GetService('CoreGui')
for _, instance in ipairs(coreGui:GetDescendants()) do
	if instance:IsA('ScreenGui') then
		print('arylic: gui mounted')
		break
	end
end
