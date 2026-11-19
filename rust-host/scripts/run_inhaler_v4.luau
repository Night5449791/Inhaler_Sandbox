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
