-- Offline tests. Pure Lune: run with `lune run test/run.luau`.
-- Two passes:
--   1. standalone: test/standalone.luau with no Roblox globals at all.
--      This is the primary configuration: the executor must run in plain Luau.
--   2. stubbed: test/prelude.luau + dist + test/check.luau, which fakes the
--      Roblox globals so `game`/`task` code paths are covered too.

local fs = require("@lune/fs")
local luau = require("@lune/luau")

local scriptPath = debug.info(1, "s")
local root = scriptPath:match("^(.*)/test/[^/]+$") or ".."

require("../build")

-- Pass 1: standalone. Load the module the same way a Lune user would.
require("./standalone")

-- Pass 2: stubbed Roblox globals.
local prelude = fs.readFile(root .. "/test/prelude.luau")
local dist = fs.readFile(root .. "/dist/Inhaler_Executor.luau")
local check = fs.readFile(root .. "/test/check.luau")

local source = table.concat({
	prelude,
	"",
	"local InhalerExecutor = (function()",
	dist,
	"end)()",
	"",
	check
}, "\n")

local ok, fn = pcall(luau.load, source, { debugName = "inhaler-selftest" })
if not ok then
	error(fn, 0)
end

local called, err = pcall(fn)
if not called then
	error(err, 0)
end
