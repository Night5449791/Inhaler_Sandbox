-- Verifies the simulated Roblox GetService surface in the Rust host.

local function check(name, condition)
	if not condition then
		error('service test failed: '..name, 0)
	end
end

local function same(a, b)
	return a == b
end

for _, name in ipairs({'ReplicatedStorage', 'CoreGui', 'TextChatService', 'CollectionService', 'ContentProvider'}) do
	local first = game:GetService(name)
	local second = game:GetService(name)
	check(name..' identity', same(first, second))
	check(name..' ClassName', first.ClassName == name)
	check(name..' Name', first.Name == name)
	check(name..' IsA Instance', first:IsA('Instance'))
	check(name..' IsA class', first:IsA(name))
end

local text = game:GetService('TextChatService')
check('TextChatService GetChildren', type(text.GetChildren) == 'function')
check('TextChatService FindFirstChild', type(text.FindFirstChild) == 'function')
check('TextChatService WaitForChild', type(text.WaitForChild) == 'function')
check('TextChatService GetAttribute', type(text.GetAttribute) == 'function')
check('TextChatService GetService chaining', same(text:GetService('CoreGui'), game:GetService('CoreGui')))

local collection = game:GetService('CollectionService')
check('CollectionService GetTagged', type(collection.GetTagged) == 'function')
check('CollectionService GetTagged result', type(collection:GetTagged('x')) == 'table')

local content = game:GetService('ContentProvider')
check('ContentProvider PreloadAsync', type(content.PreloadAsync) == 'function')

check('Workspace service alias', same(game:GetService('Workspace'), workspace))

local http = game:GetService('HttpService')
check('HttpService RequestAsync', type(http.RequestAsync) == 'function')

local players = game:GetService('Players')
check('Players LocalPlayer', players.LocalPlayer ~= nil)

warn('services: ok')
