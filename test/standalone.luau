-- Standalone smoke test: run outside Roblox with the plain Luau CLI.
--   luau test/standalone.luau
-- Anything Roblox-specific must degrade to a neutral value instead of erroring.

local InhalerExecutor = require('../dist/Inhaler_Executor')

local function check(label, fn)
	local ok, result = pcall(fn)

	if not ok then
		error(label..': '..tostring(result), 2)
	end

	return result
end

local version = check('module loads', function()
	return InhalerExecutor.Version
end)

assert(type(version) == 'string' and version ~= '', 'version must be a string')
assert(InhalerExecutor.IsRoblox == false, 'expected IsRoblox == false outside Roblox')
assert(InhalerExecutor.task ~= nil, 'task stub missing')

local report = check('selftest runs', function()
	return InhalerExecutor.selftest()
end)

for label, message in report.failures do
	print(('FAIL %s: %s'):format(label, message))
end

assert(report.ok == true, 'selftest failed')
assert(report.passed >= 17, 'selftest ran '..tostring(report.passed)..' checks')

local env = check('new()', function()
	return InhalerExecutor.new({native = false})
end)

assert(InhalerExecutor.count() == 265, 'unexpected function count')

local function expectCount(a, b, c)
	local functions, tables, values = InhalerExecutor.count()
	assert(functions == a and tables == b and values == c, 'spec counts changed')
end

expectCount(265, 23, 3)

check('Roblox globals degrade gracefully', function()
	-- These must not raise even though `game`, `Instance` and `script` are nil.
	assert(type(env.getinstances()) == 'table', 'getinstances')
	assert(type(env.getobjects('rbxassetid://0')) == 'table', 'getobjects')
	assert(env.get_current_actor() == nil, 'get_current_actor')
	assert(type(env.gethui()) == 'table', 'gethui')
	assert(type(env.getgc(true)) == 'table', 'getgc')
	assert(type(env.getscripts()) == 'table', 'getscripts')
	assert(type(env.gethwid()) == 'string', 'gethwid')
end)

check('task shim', function()
	local hits = 0

	env.task.spawn(function()
		hits = hits + 1
	end)

	assert(hits == 1, 'task.spawn must run the function immediately')
	assert(type(env.task.wait(0)) == 'number', 'task.wait must return a number')
end)

check('core behavior without Roblox', function()
	assert(env.base64encode('hello') == 'aGVsbG8=', 'base64')
	assert(env.crypt.hash('abc', 'SHA256'):sub(1, 8) == 'ba7816bf', 'sha256')
	assert(env.Duration.FromSeconds(90).Minutes == 1.5, 'duration')
	assert(env.identifyexecutor() == 'Standalone Luau Executor Simulator', 'identifyexecutor')

	local signal = env.Signal.new()
	local fired = false
	signal:Connect(function()
		fired = true
	end)
	signal:Fire()
	assert(fired, 'signal')
end)

check('install into a plain table', function()
	local target = {}
	InhalerExecutor.install({target = target, native = false})

	assert(type(target.base64encode) == 'function', 'install did not expose globals')
	assert(type(target.crypt) == 'table', 'install did not expose tables')

	InhalerExecutor.uninstall()
	assert(rawget(target, 'base64encode') == nil, 'uninstall left globals behind')
end)

print(('standalone: ok (version %s, %d selftest checks)'):format(version, report.passed))
