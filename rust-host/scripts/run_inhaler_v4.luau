local executor = dofile('Inhaler_Executor.luau')
local env = executor.new({ native = false })

for name, value in pairs(env) do
	if name ~= '_G' and rawget(_G, name) == nil then
		_G[name] = value
	end
end

shared = getgenv()
shared.VapeDeveloper = true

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

if type(Instance) == 'table' and type(Instance.fromExisting) ~= 'function' then
	Instance.fromExisting = function(instance)
		return instance:Clone()
	end
end

local guiService = game:GetService('GuiService')
if type(guiService) == 'table' and type(guiService.GetErrorType) ~= 'function' then
	guiService.GetErrorType = function()
		return Enum.ConnectionError and Enum.ConnectionError.OK or nil
	end
end

local runService = game:GetService('RunService')
if type(runService) == 'table' and type(runService.SetRobloxGuiFocused) ~= 'function' then
	runService.SetRobloxGuiFocused = function() end
end

local players = game:GetService('Players')

local function patchCharacter(character)
	if type(character) ~= 'table' then
		return
	end

	if type(character.FindFirstChildWhichIsA) ~= 'function' then
		character.FindFirstChildWhichIsA = function(self, className)
			if className == 'Humanoid' then
				return self.Humanoid
			end
			if className == 'Part' or className == 'BasePart' then
				return self.HumanoidRootPart
			end
			return nil
		end
	end

	local humanoid = character.Humanoid
	if type(humanoid) == 'table' then
		humanoid.RootPart = character.HumanoidRootPart
		humanoid.FindFirstChildWhichIsA = function(self, className)
			if className == 'RootPart' or className == 'Part' or className == 'BasePart' then
				return self.RootPart
			end
			return nil
		end
	end
end

if players.LocalPlayer then
	patchCharacter(players.LocalPlayer.Character)
end

for _, player in ipairs(players:GetPlayers()) do
	patchCharacter(player.Character)
end

if type(RaycastParams) ~= 'table' then
	RaycastParams = {
		new = function()
			return { FilterDescendantsInstances = {} }
		end
	}
end

if type(Ray) ~= 'table' then
	Ray = {
		new = function(origin, direction)
			return { Origin = origin, Direction = direction }
		end
	}
end

local chunk, loadError = loadfile('NewMainScript.lua')
if not chunk then
	warn('inhaler-v4: loadfile failed: ' .. tostring(loadError))
	return
end

local ok, err = pcall(chunk)
if ok then
	print('inhaler-v4: loader returned')
else
	warn('inhaler-v4: ' .. tostring(err))
end

local coreGui = game:GetService('CoreGui')
for _, instance in ipairs(coreGui:GetDescendants()) do
	if instance:IsA('ScreenGui') then
		print('inhaler-v4: gui mounted')
		break
	end
end
