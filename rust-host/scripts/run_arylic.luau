local executor = dofile('Inhaler_Executor.luau')
local env = executor.new({ native = false })

for name, value in pairs(env) do
	if name ~= '_G' and rawget(_G, name) == nil then
		_G[name] = value
	end
end

shared = getgenv()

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
