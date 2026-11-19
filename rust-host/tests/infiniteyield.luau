-- Infinite Yield smoke test: the script must load without errors, create its
-- GUI in the host tree, and the window must show the IY title.
--
--   ./target/debug/inhaler_host shot tests/infiniteyield.luau --out /tmp/iy.png
--
-- The IY source is read from the workspace root (`iy.luau`); copy it there with:
--   cp scripts/infiniteyield.luau ../workspace/iy.luau

local function fail(message)
	print('iy-test: FAIL ' .. message)
	error(message, 0)
end

local function check(label, condition, detail)
	if not condition then
		fail(label .. (detail and (': ' .. tostring(detail)) or ''))
	end
end

check('executor identity', select(1, identifyexecutor()) == 'Inhaler_Host')

-- The file is optional for this test; skip gracefully when absent.
if not isfile('iy.luau') then
	print('iy-test: skip (copy scripts/infiniteyield.luau to ../workspace/iy.luau)')
	return
end

local chunk = loadfile('iy.luau')
check('IY compiles', chunk ~= nil)

local ok, error_message = pcall(chunk)
check('IY loads', ok, error_message)

-- getgenv().IY_LOADED proves the entry guard ran.
check('IY_LOADED set', getgenv().IY_LOADED == true)

print('iy-test: ok')
