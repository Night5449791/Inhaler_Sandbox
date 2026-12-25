-- Local audit helper: reports stubs, missing names and broken aliases for the
-- pure-Luau (native = false) environment. Not part of the test suite.
-- Run with `lune run test/audit.luau`.

local fs = require("@lune/fs")
local luau = require("@lune/luau")

local scriptPath = debug.info(1, "s")
local root = scriptPath:match("^(.*)/test/[^/]+$") or ".."

local prelude = fs.readFile(root .. "/test/prelude.luau")
local dist = fs.readFile(root .. "/dist/Inhaler_Executor.luau")

local probe = [=[
local E = (function()
]=] .. dist .. [=[
end)()
local env, caps = E.new({native = false})
local stubs = {}
for name, kind in caps do
	if kind == 'stub' then
		stubs[#stubs + 1] = name
	end
end
table.sort(stubs)
print('stub count', #stubs)
print(table.concat(stubs, ' '))

local missing = {}
for name in E.FunctionSet do
	if type(rawget(env, name)) ~= 'function' then
		missing[#missing + 1] = name
	end
end
table.sort(missing)
print('missing', #missing, table.concat(missing, ' '))

local broken = {}
for alias in E.Aliases do
	if rawget(env, alias) == nil then
		broken[#broken + 1] = alias
	end
end
table.sort(broken)
print('broken aliases', #broken, table.concat(broken, ' '))

local nonStubAliases = 0
for alias in E.Aliases do
	if caps[alias] ~= 'stub' then
		nonStubAliases = nonStubAliases + 1
	end
end
print('resolved aliases', nonStubAliases)
]=]

local fn = luau.load(prelude .. "\n" .. probe, { debugName = "inhaler-audit" })
fn()
