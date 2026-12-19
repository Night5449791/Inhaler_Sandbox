-- our-sandbox/sandbox.luau
-- A local, fake-Roblox Luau sandbox driven by Lune.
-- Untrusted code only sees the tables below, never Lune's fs/net/process/require.

local fs = require("@lune/fs")
local net = require("@lune/net")
local process = require("@lune/process")
local serde = require("@lune/serde")
local luau = require("@lune/luau")

-- Prevent Inhaler_Executor from polluting the host _G before require.
shared = { InhalerExecutorAutoInstall = false }

local host = {
	type = type,
	typeof = typeof or type,
	tostring = tostring,
	tonumber = tonumber,
	select = select,
	pairs = pairs,
	ipairs = ipairs,
	next = next,
	pcall = pcall,
	xpcall = xpcall,
	error = error,
	assert = assert,
	setmetatable = setmetatable,
	getmetatable = getmetatable,
	rawget = rawget,
	rawset = rawset,
	rawequal = rawequal,
	rawlen = rawlen,
	pairs = pairs,
	coroutine = coroutine,
	math = math,
	string = string,
	table = table,
	buffer = buffer,
	bit32 = bit32,
	utf8 = utf8,
	os = os,
	vector = vector,
	loadstring = loadstring,
	newproxy = newproxy,
	getfenv = getfenv,
	setfenv = setfenv,
}
local function cloneTable(t)
	local copy = {}
	for k, v in host.pairs(t) do
		copy[k] = v
	end
	return copy
end

local cfgPath = process.args[1]
assert(cfgPath and #cfgPath > 0, "usage: lune run sandbox.luau <config.json>")
local cfg = serde.decode("json", fs.readFile(cfgPath))
cfg.follow = cfg.follow == true
cfg.allowedHosts = cfg.allowedHosts or {}
cfg.network = if cfg.network == "allow" then "allow" else "mock"
cfg.maxBytes = cfg.maxBytes or 8 * 1024 * 1024
cfg.maxLayers = cfg.maxLayers or 512
cfg.maxEvents = cfg.maxEvents or 5000
cfg.maxPrints = cfg.maxPrints or 500
cfg.handlerRuns = cfg.handlerRuns or 3
cfg.maxTaskSteps = cfg.maxTaskSteps or 5000
cfg.maxTasks = cfg.maxTasks or 500
cfg.outPath = cfg.outPath or "sandbox-report.json"
cfg.saveLayersDir = cfg.saveLayersDir or ""
cfg.allowAllHosts = cfg.allowAllHosts == true
cfg.allowPrivateHosts = cfg.allowPrivateHosts == true
cfg.executorPath = cfg.executorPath or ""
cfg.responseMap = cfg.responseMap or {}
cfg.followFiles = cfg.followFiles or {}
cfg.debugMissing = cfg.debugMissing == true

local InhalerExecutor
local executorEnv, executorCapabilities, executorErrors
if cfg.executorPath ~= "" then
	local ok, mod = pcall(require, cfg.executorPath)
	if ok and type(mod) == "table" and type(mod.new) == "function" then
		InhalerExecutor = mod
		executorEnv, executorCapabilities, executorErrors = InhalerExecutor.new({ native = false })
	else
		executorErrors = { loadError = if ok then "module has no new()" else tostring(mod) }
	end
end

local report = {
	-- LuaLifter-compatible top-level schema.
	verdict = "",
	level = "unverified",
	findings = {},
	follow = {
		enabled = cfg.follow,
		fetched = {},
		handshake = nil,
		http = {},
		live = false,
		refused = {},
		servers = {},
		stopped = nil,
	},
	is_obscura = false,
	layers = {},
	run = {
		cut_short = false,
		mode = if cfg.full then "full" else "quick",
		total_ms = 0,
	},
	sandbox = {
		completed = false,
		failed = false,
		key_gate = nil,
		kick_waited = nil,
		kicked = nil,
		prints = {},
		remote_code = {},
		stopped = nil,
		timeline = {},
		mode = cfg.network,
		follow = cfg.follow,
		handlerRuns = cfg.handlerRuns,
		virtualClock = true,
		executor = if InhalerExecutor then InhalerExecutor.Name else "builtin-fakes",
		executorVersion = if InhalerExecutor then InhalerExecutor.Version else nil,
		executorErrors = executorErrors,
	},
	trace_code = {
		remotes = {},
		script = "",
		statements = 0,
		stats = {
			calls = 0,
			handlers = 0,
			instances = 0,
			loops = 0,
			property_sets = 0,
			steps_dropped = 0,
			steps_recorded = 0,
			steps_shown = 0,
		},
		truncated = false,
	},
	urls = {},
	devirt = {
		coverage = "",
		engine = "",
		hub = {
			compiles = false,
			functions = 0,
			modules = 0,
			places_not_lifted = 0,
			program = "",
			traced = 0,
		},
		layer = nil,
		script = "",
		script_truncated = false,
		status = "not_started",
		target_note = "local Lune sandbox; no VM lifting performed",
		verified = false,
		verify_note = "local replay only; behaviour is recorded, not lifted",
	},

	-- Our own extensions (kept for observability).
	ok = false,
	status = "not_started",
	engine = "our-sandbox (Lune fake-Roblox)",
	source = {},
	trace = {},
	network = {},
	prints = {},
	warns = {},
	files = {},
	clipboard = {},
	signals = {},
	errors = {},
}

local seq = 0
local traceTruncated = false
local clockNow = 1000
local function severityRank(kind)
	if kind == "http" or kind == "network" or kind == "http_invalid" or kind == "http_too_large" then return "info" end
	if kind == "layer" or kind == "print" or kind == "warn" then return "info" end
	if kind == "writefile" or kind == "appendfile" or kind == "setclipboard" or kind == "queue_on_teleport" then return "suspicious" end
	if kind == "error" or kind == "task_error" or kind == "syntax_error" or kind == "loadstring_error" then return "suspicious" end
	return "info"
end
local function rec(kind, data)
	seq += 1
	if #report.trace >= cfg.maxEvents then
		traceTruncated = true
		return
	end
	local e = data or {}
	e.seq = seq
	e.kind = kind
	e.t = host.math.floor(clockNow * 1000 + 0.5) / 1000
	table.insert(report.trace, e)
	-- LuaLifter-compatible timeline entry.
	table.insert(report.sandbox.timeline, {
		seq = e.seq,
		t = 0,
		layer = if e.kind == "layer" then e.index else nil,
		kind = kind,
		text = e.text or e.url or e.error or e.path or e.key or kind,
		count = e.count or 1,
		flagged = (severityRank(kind) ~= "info"),
	})
end
local function addFinding(tag, detail, severity, source)
	table.insert(report.findings, {
		tag = tag,
		detail = detail,
		evidence = nil,
		seq = if seq > 0 then seq else nil,
		severity = severity or "info",
		source = source or "sandbox",
	})
end

local function sha256(s)
	return serde.hash("sha256", s)
end

-- Helpers to keep host references out of reach of guest code.
local htype = host.type
local htypeof = host.typeof
local hstr = host.tostring
local hnum = host.tonumber
local hsel = host.select
local hpcall = host.pcall
local herror = host.error
local hass = host.assert
local hsetmeta = host.setmetatable
local hgetmeta = host.getmetatable
local hrawget = host.rawget
local hrawset = host.rawset
local hnext = host.next
local hpairs = host.pairs
local hipairs = host.ipairs
local hmath = host.math
local hstring = host.string
local htable = host.table
local hbuffer = host.buffer
local hbit32 = host.bit32
local hutf8 = host.utf8
local hcoroutine = host.coroutine
local hloadstring = host.loadstring
local hgetfenv = host.getfenv
local hsetfenv = host.setfenv
local hnewproxy = host.newproxy
local hvector = host.vector
local hostStringMeta = hgetmeta and hgetmeta("") or nil

-- ---------------------------------------------------------------------------
-- Trace / findings
-- ---------------------------------------------------------------------------
local function addPrint(level, packed)
	local parts = {}
	for i = 1, packed.n do
		local v = packed[i]
		local s
		if htype(v) == "string" then
			s = v
		else
			local ok, str = hpcall(hstr, v)
			s = if ok then str else "<" .. htype(v) .. ">"
		end
		parts[i] = s
	end
	local line = htable.concat(parts, "\t")
	local bucket = if level == "warn" then report.warns else report.prints
	if #bucket < cfg.maxPrints then
		htable.insert(bucket, { seq = seq + 1, t = clockNow - 1000, text = line })
	end
	local target = if level == "warn" then "warning: " .. line else line
	if #report.sandbox.prints < cfg.maxPrints then
		htable.insert(report.sandbox.prints, target)
	end
	rec(level, { text = line })
end

-- ---------------------------------------------------------------------------
-- Fake Roblox value types
-- ---------------------------------------------------------------------------
local function makeTypeMetatable(typeName, methods, extra)
	local mt = { __rbxType = typeName, __index = methods }
	if extra then
		for k, v in hpairs(extra) do mt[k] = v end
	end
	return mt
end

local Vector3 = {}
Vector3.__index = Vector3
local v3mt
local function newVector3(x, y, z)
	if htype(x) == "table" and x.X then return x end
	return hsetmeta({
		X = hnum(x) or 0,
		Y = hnum(y) or 0,
		Z = hnum(z) or 0,
	}, v3mt)
end
Vector3.new = newVector3
v3mt = makeTypeMetatable("Vector3", function(self, key)
	if key == "Magnitude" then
		return hmath.sqrt(self.X * self.X + self.Y * self.Y + self.Z * self.Z)
	elseif key == "Unit" then
		local m = hmath.sqrt(self.X * self.X + self.Y * self.Y + self.Z * self.Z)
		if m == 0 then return newVector3(0, 0, 0) end
		return newVector3(self.X / m, self.Y / m, self.Z / m)
	elseif key == "Dot" then
		return function(a, b) return a.X * b.X + a.Y * b.Y + a.Z * b.Z end
	elseif key == "Cross" then
		return function(a, b)
			return newVector3(a.Y * b.Z - a.Z * b.Y, a.Z * b.X - a.X * b.Z, a.X * b.Y - a.Y * b.X)
		end
	elseif key == "Lerp" then
		return function(a, b, t)
			return newVector3(a.X + (b.X - a.X) * t, a.Y + (b.Y - a.Y) * t, a.Z + (b.Z - a.Z) * t)
		end
	elseif key == "Abs" then
		return function(a) return newVector3(hmath.abs(a.X), hmath.abs(a.Y), hmath.abs(a.Z)) end
	elseif key == "Floor" or key == "Ceil" then
		local fn = if key == "Floor" then hmath.floor else hmath.ceil
		return function(a) return newVector3(fn(a.X), fn(a.Y), fn(a.Z)) end
	end
	return nil
end, {
	__add = function(a, b) return newVector3(a.X + b.X, a.Y + b.Y, a.Z + b.Z) end,
	__sub = function(a, b) return newVector3(a.X - b.X, a.Y - b.Y, a.Z - b.Z) end,
	__mul = function(a, b)
		if htype(a) == "number" then return newVector3(a * b.X, a * b.Y, a * b.Z) end
		if htype(b) == "number" then return newVector3(a.X * b, a.Y * b, a.Z * b) end
		return newVector3(a.X * b.X, a.Y * b.Y, a.Z * b.Z)
	end,
	__div = function(a, b)
		if htype(b) == "number" then return newVector3(a.X / b, a.Y / b, a.Z / b) end
		return newVector3(a.X / b.X, a.Y / b.Y, a.Z / b.Z)
	end,
	__unm = function(a) return newVector3(-a.X, -a.Y, -a.Z) end,
	__eq = function(a, b) return a.X == b.X and a.Y == b.Y and a.Z == b.Z end,
	__tostring = function(a) return hstring.format("Vector3(%g, %g, %g)", a.X, a.Y, a.Z) end,
})
Vector3.zero = newVector3(0, 0, 0)
Vector3.one = newVector3(1, 1, 1)

local Vector2 = {}
Vector2.__index = Vector2
local v2mt
local function newVector2(x, y)
	if htype(x) == "table" and x.X then return x end
	return hsetmeta({ X = hnum(x) or 0, Y = hnum(y) or 0 }, v2mt)
end
Vector2.new = newVector2
v2mt = makeTypeMetatable("Vector2", function(self, key)
	if key == "Magnitude" then return hmath.sqrt(self.X * self.X + self.Y * self.Y) end
	if key == "Unit" then
		local m = hmath.sqrt(self.X * self.X + self.Y * self.Y)
		return if m == 0 then newVector2(0, 0) else newVector2(self.X / m, self.Y / m)
	end
	if key == "Dot" then return function(a, b) return a.X * b.X + a.Y * b.Y end end
	if key == "Lerp" then
		return function(a, b, t) return newVector2(a.X + (b.X - a.X) * t, a.Y + (b.Y - a.Y) * t) end
	end
	return nil
end, {
	__add = function(a, b) return newVector2(a.X + b.X, a.Y + b.Y) end,
	__sub = function(a, b) return newVector2(a.X - b.X, a.Y - b.Y) end,
	__mul = function(a, b)
		if htype(a) == "number" then return newVector2(a * b.X, a * b.Y) end
		if htype(b) == "number" then return newVector2(a.X * b, a.Y * b) end
		return newVector2(a.X * b.X, a.Y * b.Y)
	end,
	__tostring = function(a) return hstring.format("Vector2(%g, %g)", a.X, a.Y) end,
})
Vector2.zero = newVector2(0, 0)
Vector2.one = newVector2(1, 1)

local Color3 = {}
Color3.__index = Color3
local c3mt
local function newColor3(r, g, b)
	if htype(r) == "table" and r.R then return r end
	return hsetmeta({ R = hnum(r) or 0, G = hnum(g) or 0, B = hnum(b) or 0 }, c3mt)
end
Color3.new = newColor3
Color3.fromRGB = function(r, g, b) return newColor3((hnum(r) or 0) / 255, (hnum(g) or 0) / 255, (hnum(b) or 0) / 255) end
Color3.fromHSV = function(h, s, v)
	-- Minimal HSV conversion (enough for UI color code).
	h = (hnum(h) or 0) % 1
	s = hnum(s) or 0
	v = hnum(v) or 0
	local i = hmath.floor(h * 6)
	local f = h * 6 - i
	local p, q, t = v * (1 - s), v * (1 - f * s), v * (1 - (1 - f) * s)
	local r, g, b
	if i % 6 == 0 then r, g, b = v, t, p
	elseif i % 6 == 1 then r, g, b = q, v, p
	elseif i % 6 == 2 then r, g, b = p, v, t
	elseif i % 6 == 3 then r, g, b = p, q, v
	elseif i % 6 == 4 then r, g, b = t, p, v
	else r, g, b = v, p, q end
	return newColor3(r, g, b)
end
Color3.toHSV = function(c)
	local r, g, b = c.R, c.G, c.B
	local mx, mn = hmath.max(r, g, b), hmath.min(r, g, b)
	local d = mx - mn
	local h = 0
	if d ~= 0 then
		if mx == r then h = ((g - b) / d) % 6
		elseif mx == g then h = (b - r) / d + 2
		else h = (r - g) / d + 4 end
		h = h / 6
	end
	return h, if mx == 0 then 0 else d / mx, mx
end
c3mt = makeTypeMetatable("Color3", function(self, key)
	if key == "Lerp" then
		return function(a, b, t)
			return newColor3(a.R + (b.R - a.R) * t, a.G + (b.G - a.G) * t, a.B + (b.B - a.B) * t)
		end
	end
	return nil
end, {
	__tostring = function(a) return hstring.format("Color3(%g, %g, %g)", a.R, a.G, a.B) end,
	__eq = function(a, b) return a.R == b.R and a.G == b.G and a.B == b.B end,
})

local UDim = {}
UDim.new = function(scale, offset) return hsetmeta({ Scale = hnum(scale) or 0, Offset = hnum(offset) or 0 }, makeTypeMetatable("UDim", {})) end
local UDim2 = {}
UDim2.new = function(xs, xo, ys, yo)
	return hsetmeta({
		X = UDim.new(xs, xo),
		Y = UDim.new(ys, yo),
		Width = UDim.new(xs, xo),
		Height = UDim.new(ys, yo),
	}, makeTypeMetatable("UDim2", {}, {
		__add = function(a, b)
			return UDim2.new(a.X.Scale + b.X.Scale, a.X.Offset + b.X.Offset, a.Y.Scale + b.Y.Scale, a.Y.Offset + b.Y.Offset)
		end,
		__sub = function(a, b)
			return UDim2.new(a.X.Scale - b.X.Scale, a.X.Offset - b.X.Offset, a.Y.Scale - b.Y.Scale, a.Y.Offset - b.Y.Offset)
		end,
	}))
end
UDim2.fromScale = function(xs, ys) return UDim2.new(xs, 0, ys, 0) end
UDim2.fromOffset = function(xo, yo) return UDim2.new(0, xo, 0, yo) end

local Rect = {}
Rect.new = function(minx, miny, maxx, maxy)
	return hsetmeta({ Min = newVector2(minx, miny), Max = newVector2(maxx, maxy), Width = (hnum(maxx) or 0) - (hnum(minx) or 0), Height = (hnum(maxy) or 0) - (hnum(miny) or 0) }, makeTypeMetatable("Rect", {}))
end

local cframeMethods = {}
local CFrame = {}
local function newCFrame(x, y, z)
	if htype(x) == "table" and hgetmeta(x) and hgetmeta(x).__rbxType == "CFrame" then return x end
	local pos
	if htype(x) == "table" and x.X then pos = x else pos = newVector3(x, y, z) end
	return hsetmeta({ Position = pos, X = pos.X, Y = pos.Y, Z = pos.Z, LookVector = newVector3(0, 0, -1), RightVector = newVector3(1, 0, 0), UpVector = newVector3(0, 1, 0) }, makeTypeMetatable("CFrame", cframeMethods, {
		__mul = function(a, b)
			if htype(b) == "table" and hgetmeta(b) and hgetmeta(b).__rbxType == "Vector3" then
				return newVector3(a.Position.X + b.X, a.Position.Y + b.Y, a.Position.Z + b.Z)
			end
			if htype(b) == "table" and b.Position then return newCFrame(a.Position.X + b.Position.X, a.Position.Y + b.Position.Y, a.Position.Z + b.Position.Z) end
			return newCFrame(a.Position.X, a.Position.Y, a.Position.Z)
		end,
		__add = function(a, b)
			if htype(b) == "table" and b.X then return newCFrame(a.Position.X + b.X, a.Position.Y + b.Y, a.Position.Z + b.Z) end
			return a
		end,
	}))
end
CFrame.new = newCFrame
CFrame.Angles = function(rx, ry, rz)
	local c = newCFrame(0, 0, 0)
	c.Rotation = newVector3(rx, ry, rz)
	return c
end
CFrame.fromEulerAnglesXYZ = CFrame.Angles
CFrame.fromEulerAnglesYXZ = CFrame.Angles
CFrame.identity = newCFrame(0, 0, 0)
cframeMethods.__index = cframeMethods
cframeMethods.Lerp = function(a, b, t)
	local p = newVector3(
		a.Position.X + (b.Position.X - a.Position.X) * t,
		a.Position.Y + (b.Position.Y - a.Position.Y) * t,
		a.Position.Z + (b.Position.Z - a.Position.Z) * t
	)
	return newCFrame(p)
end
cframeMethods.PointToObjectSpace = function(a, b)
	if htype(b) == "table" and b.Position then b = b.Position end
	if htype(b) == "table" and b.X then return newVector3(b.X - a.Position.X, b.Y - a.Position.Y, b.Z - a.Position.Z) end
	return newVector3(0, 0, 0)
end
cframeMethods.ToObjectSpace = cframeMethods.PointToObjectSpace
cframeMethods.PointToWorldSpace = cframeMethods.PointToObjectSpace
cframeMethods.ToWorldSpace = cframeMethods.PointToObjectSpace
cframeMethods.GetComponents = function(a)
	return a.Position.X, a.Position.Y, a.Position.Z, 0, 0, 0, 1, 0, 0, 0, 1, 0
end

local function newSimpleType(typeName, fields)
	local mt = makeTypeMetatable(typeName, {}, {})
	mt.__index = function(self, key)
		local v = hrawget(self, key)
		if v ~= nil then return v end
		return nil
	end
	return function(...)
		local obj = hsetmeta({}, mt)
		local args = { ... }
		for i, name in hipairs(fields or {}) do
			obj[name] = args[i]
		end
		return obj
	end
end

local TweenInfo = {
	new = function(time, style, direction, repeatCount, reverses, delayTime)
		return newSimpleType("TweenInfo", { "Time", "EasingStyle", "EasingDirection", "RepeatCount", "Reverses", "DelayTime" })(
			time or 1, style or 0, direction or 0, repeatCount or 0, reverses or false, delayTime or 0
		)
	end,
}
local NumberRange = { new = function(min, max) return newSimpleType("NumberRange", { "Min", "Max" })(min, max or min) end }
local NumberSequenceKeypoint = { new = function(t, v, e) return newSimpleType("NumberSequenceKeypoint", { "Time", "Value", "Envelope" })(t, v, e or 0) end }
local NumberSequence = {
	new = function(a, b)
		if htype(a) == "table" then return a end
		return newSimpleType("NumberSequence", { "Keypoints" })({ NumberSequenceKeypoint.new(0, a or 0), NumberSequenceKeypoint.new(1, b or a or 0) })
	end,
}
local ColorSequenceKeypoint = { new = function(t, c) return newSimpleType("ColorSequenceKeypoint", { "Time", "Value" })(t, c) end }
local ColorSequence = {
	new = function(a, b)
		if htype(a) == "table" then return a end
		return newSimpleType("ColorSequence", { "Keypoints" })({ ColorSequenceKeypoint.new(0, a or newColor3(0, 0, 0)), ColorSequenceKeypoint.new(1, b or a or newColor3(0, 0, 0)) })
	end,
}
local Ray = { new = function(origin, direction) return newSimpleType("Ray", { "Origin", "Direction" })(origin or newVector3(0, 0, 0), direction or newVector3(0, 0, -1)) end }
local Region3 = { new = function(min, max) return newSimpleType("Region3", { "CFrame", "Size" })(newCFrame(min), max or newVector3(0, 0, 0)) end }
local PhysicalProperties = {
	new = function(...) return newSimpleType("PhysicalProperties", { "Density", "Friction", "Elasticity", "FrictionWeight", "ElasticityWeight" })(...) end,
}
local BrickColor = {
	new = function(v)
		local c = newSimpleType("BrickColor", { "Number", "Name", "Color", "r", "g", "b" })(tonumber(v) or 0, hstr(v), newColor3(0.5, 0.5, 0.5), 0.5, 0.5, 0.5)
		return c
	end,
}
BrickColor.palette = BrickColor.new
BrickColor.random = function() return BrickColor.new(1) end
local Axes = { new = function(x, y, z) return newSimpleType("Axes", { "X", "Y", "Z" })(x or false, y or false, z or false) end }
local Faces = { new = function(r, t, b, l, f, bk) return newSimpleType("Faces", { "Right", "Top", "Back", "Left", "Bottom", "Front" })(r or false, t or false, b or false, l or false, f or false, bk or false) end }

-- Enum proxy with cached items so equality works.
local enumCache = {}
local enumItemMeta = {
	__rbxType = "EnumItem",
	__tostring = function(self) return "Enum." .. self.EnumType .. "." .. self.Name end,
}
local enumLibrary = {}
local enumMt = {
	__index = function(_, enumName)
		enumCache[enumName] = enumCache[enumName] or {}
		local cache = enumCache[enumName]
		return hsetmeta({}, {
			__index = function(_, itemName)
				cache[itemName] = cache[itemName] or hsetmeta({ Name = itemName, Value = 0, EnumType = enumName }, enumItemMeta)
				return cache[itemName]
			end,
		})
	end,
}
local Enum = hsetmeta(enumLibrary, enumMt)

local function newRandom(seed)
	local state = hnum(seed) or 0
	local rng = {}
	rng.NextInteger = function(_, a, b)
		state = (state * 1103515245 + 12345) % 2147483648
		a, b = a or 1, b or (a or 1)
		if a > b then a, b = b, a end
		return a + state % (b - a + 1)
	end
	rng.NextNumber = function(_, a, b)
		state = (state * 1103515245 + 12345) % 2147483648
		a, b = a or 0, b or 1
		return a + (b - a) * (state / 2147483648)
	end
	rng.Shuffle = function(_, t)
		for i = #t, 2, -1 do
			local j = rng:NextInteger(1, i)
			t[i], t[j] = t[j], t[i]
		end
	end
	rng.Clone = function() return newRandom(state) end
	return hsetmeta(rng, makeTypeMetatable("Random", {}))
end
local RandomLib = { new = newRandom }

-- ---------------------------------------------------------------------------
-- Signals / scheduler
-- ---------------------------------------------------------------------------
local allSignals = {}
local allConnections = {}
local function newSignal(name)
	local signal = { _name = name or "Signal", _handlers = {}, _waiters = {} }
	local methods = {}
	function methods:Connect(fn)
		hass(htype(fn) == "function", "Connect expects a function")
		local entry = { fn = fn, connected = true, signal = self }
		htable.insert(self._handlers, entry)
		htable.insert(allConnections, entry)
		rec("connect", { signal = self._name })
		return {
			Connected = true,
			Disconnect = function(conn)
				conn.Connected = false
				entry.connected = false
				rec("disconnect", { signal = self._name })
			end,
		}
	end
	function methods:Once(fn)
		local conn
		conn = self:Connect(function(...)
			if conn then conn.Disconnect(conn) end
			return fn(...)
		end)
		return conn
	end
	function methods:Wait()
		rec("signal_wait", { signal = self._name })
		return hcoroutine.yield(0)
	end
	function methods:Fire(...)
		for _, h in hipairs(self._handlers) do
			if h.connected then
				hpcall(h.fn, ...)
			end
		end
	end
	hsetmeta(signal, { __rbxType = "RBXScriptSignal", __index = methods })
	htable.insert(allSignals, signal)
	return signal
end

local deferred = {}
local taskSteps = 0
local taskCount = 0
local function schedule(fn, at, ...)
	if taskCount >= cfg.maxTasks then return nil end
	taskCount += 1
	local co = hcoroutine.create(fn)
	local args = htable.pack(...)
	htable.insert(deferred, { co = co, wake = at, args = args, waitStart = clockNow })
	return co
end
local function resumeCo(entry)
	if hcoroutine.status(entry.co) == "dead" then return end
	taskSteps += 1
	local resumedAt = hmath.max(clockNow, entry.wake)
	local elapsed = resumedAt - entry.waitStart
	clockNow = resumedAt
	entry.waitStart = clockNow
	local args
	if entry.args then
		args = entry.args
		entry.args = nil
	end
	local ok, yielded
	if args then
		ok, yielded = hcoroutine.resume(entry.co, htable.unpack(args, 1, args.n))
	else
		ok, yielded = hcoroutine.resume(entry.co, elapsed)
	end
	if not ok then
		htable.insert(report.errors, { kind = "task_error", message = hstr(yielded) })
		rec("task_error", { error = hstr(yielded) })
		return
	end
	if hcoroutine.status(entry.co) ~= "dead" then
		local waitTime = if htype(yielded) == "number" then yielded else 0
		entry.wake = clockNow + hmath.max(0, waitTime)
		entry.waitStart = clockNow
		htable.insert(deferred, entry)
	end
end
local function runScheduler()
	while #deferred > 0 and taskSteps < cfg.maxTaskSteps do
		local bestIndex = 1
		for i = 2, #deferred do
			if deferred[i].wake < deferred[bestIndex].wake then bestIndex = i end
		end
		local entry = htable.remove(deferred, bestIndex)
		resumeCo(entry)
	end
end

local taskLib = {}
function taskLib.spawn(fn, ...)
	return schedule(fn, clockNow, ...)
end
function taskLib.defer(fn, ...)
	schedule(fn, clockNow, ...)
end
function taskLib.delay(t, fn, ...)
	schedule(fn, clockNow + (hnum(t) or 0), ...)
end
function taskLib.wait(t)
	local dt = hnum(t) or 0
	if hcoroutine.isyieldable() then
		return hcoroutine.yield(dt)
	end
	clockNow += dt
	return dt
end
function taskLib.cancel(thread)
	for i, e in hipairs(deferred) do
		if e.co == thread then
			htable.remove(deferred, i)
			return
		end
	end
end
function taskLib.synchronize(fn, ...)
	if fn then return fn(...) end
end
function taskLib.desynchronize(fn, ...)
	if fn then return fn(...) end
end

-- ---------------------------------------------------------------------------
-- Fake Instances / services
-- ---------------------------------------------------------------------------
local httpRequest -- forward declaration; implemented below
local InstanceMethods = {}
local InstanceMt = {}
local classParents = {
	BasePart = "PVInstance",
	Part = "BasePart",
	MeshPart = "BasePart",
	WedgePart = "BasePart",
	Seat = "BasePart",
	VehicleSeat = "BasePart",
	Decal = "Instance",
	TextLabel = "GuiObject",
	TextButton = "GuiButton",
	ImageLabel = "GuiObject",
	ImageButton = "GuiButton",
	GuiObject = "GuiBase2d",
	ScreenGui = "LayerCollector",
	Frame = "GuiObject",
	ScrollingFrame = "GuiObject",
	TextBox = "GuiObject",
	UIStroke = "Instance",
	UICorner = "Instance",
	UIGradient = "Instance",
	UIPadding = "Instance",
	UIListLayout = "Instance",
	UIGridLayout = "Instance",
	UIStroke = "Instance",
	Highlight = "Instance",
	Humanoid = "Instance",
	Player = "Instance",
	Folder = "Instance",
	Model = "Instance",
	Tool = "BackpackItem",
	Backpack = "Instance",
	Camera = "Instance",
	Sound = "Instance",
	RemoteEvent = "Instance",
	RemoteFunction = "Instance",
}
local Instance = {}
local function newInstance(className, parent)
	local obj = {
		ClassName = className,
		Name = className,
		Parent = nil,
		_children = {},
		_props = {},
		_attrs = {},
		_signals = {},
	}
	hsetmeta(obj, InstanceMt)
	if parent then
		local old = parent
		htable.insert(old._children or {}, obj)
		hrawset(obj, "Parent", old)
	end
	return obj
end
function InstanceMethods:IsA(className)
	local cur = self.ClassName
	if cur == className or className == "Instance" then return true end
	while classParents[cur] do
		cur = classParents[cur]
		if cur == className then return true end
	end
	return false
end
function InstanceMethods:FindFirstChild(name, recursive)
	for _, c in hipairs(self._children or {}) do
		if c.Name == name then return c end
	end
	if recursive then
		for _, c in hipairs(self._children or {}) do
			local found = c:FindFirstChild(name, true)
			if found then return found end
		end
	end
	return nil
end
function InstanceMethods:WaitForChild(name, timeout)
	local found = self:FindFirstChild(name)
	if found then return found end
	local child = newInstance("Folder", self)
	child.Name = name
	return child
end
function InstanceMethods:GetChildren()
	local out = {}
	for i, c in hipairs(self._children or {}) do out[i] = c end
	return out
end
function InstanceMethods:GetDescendants()
	local out = {}
	local function walk(node)
		for _, c in hipairs(node._children or {}) do
			htable.insert(out, c)
			walk(c)
		end
	end
	walk(self)
	return out
end
function InstanceMethods:FindFirstChildOfClass(className)
	for _, c in hipairs(self._children or {}) do
		if c.ClassName == className then return c end
	end
	return nil
end
function InstanceMethods:FindFirstChildWhichIsA(className)
	for _, c in hipairs(self._children or {}) do
		if c:IsA(className) then return c end
	end
	return nil
end
function InstanceMethods:FindFirstAncestor(className)
	local p = self.Parent
	while p do
		if p.ClassName == className or p:IsA(className) then return p end
		p = p.Parent
	end
	return nil
end
function InstanceMethods:GetFullName()
	if self.Parent then return self.Parent:GetFullName() .. "." .. self.Name end
	return self.Name
end
function InstanceMethods:Destroy()
	self.Parent = nil
	rec("instance_destroy", { class = self.ClassName, name = self.Name })
end
function InstanceMethods:Remove() self:Destroy() end
function InstanceMethods:ClearAllChildren()
	for _, c in hipairs(self._children) do c.Parent = nil end
	self._children = {}
end
function InstanceMethods:Clone()
	local copy = newInstance(self.ClassName, nil)
	copy.Name = self.Name
	for k, v in hpairs(self._props or {}) do copy[k] = v end
	for k, v in hpairs(self._attrs or {}) do copy._attrs[k] = v end
	for _, c in hipairs(self._children or {}) do
		local cc = c:Clone()
		cc.Parent = copy
	end
	return copy
end
function InstanceMethods:SetAttribute(k, v)
	self._attrs[k] = v
	rec("set_attribute", { class = self.ClassName, name = self.Name, key = hstr(k), value = hstr(v) })
end
function InstanceMethods:GetAttribute(k)
	return self._attrs[k]
end
function InstanceMethods:GetAttributes()
	local out = {}
	for k, v in hpairs(self._attrs) do out[k] = v end
	return out
end
function InstanceMethods:GetPropertyChangedSignal(prop)
	local key = "__pcs_" .. hstr(prop)
	if not self._signals[key] then
		self._signals[key] = newSignal("PropertyChanged:" .. hstr(prop))
	end
	return self._signals[key]
end
function InstanceMethods:GetAttributeChangedSignal(attr)
	local key = "__acs_" .. hstr(attr)
	if not self._signals[key] then self._signals[key] = newSignal("AttributeChanged:" .. hstr(attr)) end
	return self._signals[key]
end
function InstanceMethods:GetChildrenOfClass(className)
	local out = {}
	for _, c in hipairs(self._children or {}) do
		if c.ClassName == className then htable.insert(out, c) end
	end
	return out
end
function InstanceMethods:IsDescendantOf(ancestor)
	local p = self.Parent
	while p do
		if p == ancestor then return true end
		p = p.Parent
	end
	return false
end
function InstanceMethods:GetDescendants()
	local out = {}
	local function walk(node)
		for _, c in hipairs(node._children or {}) do
			htable.insert(out, c)
			walk(c)
		end
	end
	walk(self)
	return out
end
function InstanceMethods:GetService(name)
	if self._services and self._services[name] then return self._services[name] end
	local svc = newInstance(name, nil)
	if self._services then self._services[name] = svc end
	return svc
end
function InstanceMethods:HttpGet(url)
	return httpRequest({ Url = url, Method = "GET" }).Body
end
function InstanceMethods:HttpGetAsync(url) return self:HttpGet(url) end
function InstanceMethods:HttpPost(url, body, contentType)
	return httpRequest({
		Url = url,
		Method = "POST",
		Body = body or "",
		Headers = { ["Content-Type"] = contentType or "text/plain" },
	}).Body
end

InstanceMt.__rbxType = "Instance"
InstanceMt.__index = function(self, key)
	if key == "Parent" then return hrawget(self, "_parent") end
	local raw = hrawget(self, key)
	if raw ~= nil then return raw end
	local methods = InstanceMethods[key]
	if methods then return methods end
	local prop = hrawget(self, "_props")[key]
	if prop ~= nil then return prop end
	local sig = hrawget(self, "_signals")[key]
	if sig then return sig end
	-- Common events lazily become signals.
	if htype(key) == "string" and (
		key == "Changed" or key == "ChildAdded" or key == "ChildRemoved" or
		key == "DescendantAdded" or key == "DescendantRemoving" or
		key == "AncestryChanged" or key == "Destroying" or
		key == "Heartbeat" or key == "RenderStepped" or key == "Stepped" or
		key == "PreSimulation" or key == "PostSimulation" or
		key == "CharacterAdded" or key == "CharacterRemoving" or
		key == "PlayerAdded" or key == "PlayerRemoving" or
		key == "InputBegan" or key == "InputEnded" or key == "InputChanged" or
		key == "Activated" or key == "MouseButton1Click" or key == "MouseButton1Down" or
		key == "MouseButton1Up" or key == "MouseEnter" or key == "MouseLeave" or
		key == "Touched" or key == "TouchEnded" or key == "FocusLost" or
		key == "FocusGained" or key == "TextChanged" or key == "TextFocusLost"
	) then
		local s = newSignal(key)
		self._signals[key] = s
		return s
	end
	if key == "AbsolutePosition" then return newVector2(0, 0) end
	if key == "AbsoluteSize" then return newVector2(800, 600) end
	if key == "Position" then return newVector2(0, 0) end
	if key == "Size" then return newVector2(100, 100) end
	if key == "CFrame" then return newCFrame(0, 0, 0) end
	if key == "Color" or key == "Color3" or key == "BackgroundColor3" or key == "TextColor3" or key == "BorderColor3" then
		return newColor3(1, 1, 1)
	end
	if key == "Transparency" or key == "BackgroundTransparency" or key == "TextTransparency" or key == "TextStrokeTransparency" or key == "ImageTransparency" then
		return 0
	end
	if key == "Text" or key == "Name" then return "" end
	if key == "Visible" or key == "Enabled" or key == "Active" then return true end
	if key == "ZIndex" or key == "LayoutOrder" or key == "BorderSizePixel" then return 0 end
	if key == "AnchorPoint" then return newVector2(0.5, 0.5) end
	if key == "Rotation" then return 0 end
	if key == "Font" then return Enum.Font.Legacy end
	if key == "TextScaled" or key == "RichText" or key == "ClipsDescendants" then return false end
	if key == "Health" then return 100 end
	if key == "MaxHealth" then return 100 end
	if key == "WalkSpeed" then return 16 end
	if key == "JumpPower" then return 50 end
	if key == "UserId" then return 0 end
	if key == "DisplayName" then return self.Name or "" end
	if key == "Character" then return nil end
	if key == "Humanoid" then return nil end
	return nil
end
InstanceMt.__newindex = function(self, key, value)
	if key == "Parent" then
		local old = hrawget(self, "_parent")
		if old and old._children then
			for i, c in hipairs(old._children) do
				if c == self then htable.remove(old._children, i) break end
			end
		end
		hrawset(self, "_parent", value)
		if value and value._children then htable.insert(value._children, self) end
		rec("parent_changed", { class = self.ClassName, name = self.Name })
		return
	end
	hrawset(self, "_props", hrawget(self, "_props") or {})
	hrawget(self, "_props")[key] = value
end

-- ---------------------------------------------------------------------------
-- Environment construction
-- ---------------------------------------------------------------------------
local guestEnv = {}
local sharedGlobals = {}
local virtualFiles = {}
local clipboardData = ""
local layerCount = 0
local layerSources = {}
local lastHttpResponse = nil

local function isPrivateHost(hostName)
	if hostName == "localhost" or hostName == "::1" or hostName == "0.0.0.0" then return true end
	if hostName:match("^127%.") or hostName:match("^10%.") or hostName:match("^192%.168%.") or hostName:match("^169%.254%.") or hostName:match("^0%.") then return true end
	local a, b = hostName:match("^172%.(%d+)%.%d+%.")
	if a and b then end
	local second = hostName:match("^172%.(%d+)%.")
	if second and tonumber(second) >= 16 and tonumber(second) <= 31 then return true end
	return false
end
local function hostAllowed(hostName)
	if isPrivateHost(hostName) then return cfg.allowPrivateHosts end
	if cfg.network ~= "allow" then return false end
	if cfg.allowAllHosts then return true end
	for _, h in hipairs(cfg.allowedHosts) do
		h = hstring.lower(h)
		if hostName == h or hostName:match("%." .. h:gsub("%.", "%%.") .. "$") then return true end
	end
	return false
end
local function mockResponse(method, url, body, blocked, why)
	return {
		Success = true,
		StatusCode = 200,
		Status = 200,
		StatusMessage = "OK",
		Body = "",
		Headers = {},
		_sandbox = { mocked = true, blocked = blocked, reason = why },
	}
end
httpRequest = function(opts)
	if htype(opts) == "string" then opts = { Url = opts, Method = "GET" } end
	opts = opts or {}
	local url = opts.Url or opts.url or opts.URL or ""
	local method = hstring.upper(hstr(opts.Method or opts.method or "GET"))
	local headers = opts.Headers or opts.headers or {}
	local body = opts.Body or opts.body or ""
	if htype(body) ~= "string" then body = hstr(body) end
	local hostName = hstring.lower(url:match("^%a[%w+.-]*://([^/:?#]+)") or "")
	if url == "" or hostName == "" or not (url:match("^https?://")) then
		rec("http_invalid", { url = hstr(url) })
		return { Success = false, StatusCode = 0, Status = 0, Body = "", Headers = {}, Error = "invalid url" }
	end
	local allowed = hostAllowed(hostName)
	local simulated = true
	local response
	if allowed then
		simulated = false
		local ok, res = hpcall(net.request, {
			url = url,
			method = method,
			headers = headers,
			body = if method == "GET" or method == "HEAD" then nil else body,
		})
		if ok and res then
			local respBody = res.body or ""
			if #respBody > cfg.maxBytes then
				rec("http_too_large", { url = url, bytes = #respBody, limit = cfg.maxBytes })
				respBody = respBody:sub(1, cfg.maxBytes)
			end
			response = {
				Success = res.ok == true,
				StatusCode = res.statusCode or 0,
				Status = res.statusCode or 0,
				StatusMessage = res.statusMessage or "",
				Body = respBody,
				Headers = res.headers or {},
			}
		else
			response = { Success = false, StatusCode = 0, Status = 0, Body = "", Headers = {}, Error = hstr(res) }
		end
	else
		local blocked = not (cfg.network == "allow" and (cfg.allowAllHosts or #cfg.allowedHosts > 0))
		local why = if isPrivateHost(hostName) then "private_host" elseif cfg.network ~= "allow" then "network_mock" else "host_not_allowed"
		local status = if isPrivateHost(hostName) then 403 else 200
		response = mockResponse(method, url, body, blocked, why)
		response.StatusCode, response.Status, response.Success = status, status, status == 200
		-- Follow loader downloads: answer known URLs with captured layer files.
		local mappedPath = nil
		for needle, path in hpairs(cfg.followFiles) do
			if hstring.find(url, needle, 1, true) then
				mappedPath = path
				break
			end
		end
		if mappedPath then
			local ok, content = hpcall(fs.readFile, hstr(mappedPath))
			if ok then
				response.Body = content
				response.StatusCode, response.Status, response.Success = 200, 200, true
				rec("follow_file", { url = url, path = hstr(mappedPath), bytes = #content })
			else
				rec("follow_file_error", { url = url, path = hstr(mappedPath), error = hstr(content) })
			end
		end
	end
	local entry = {
		method = method,
		url = url,
		host = hostName,
		requestBodyBytes = #body,
		status = response.StatusCode,
		responseBytes = #(response.Body or ""),
		responseSha256 = if response.Body and #response.Body > 0 then sha256(response.Body) else nil,
		simulated = simulated,
		allowed = allowed,
	}
	htable.insert(report.network, entry)
	rec("http", entry)
	if not simulated then
		addFinding("network", "HTTP " .. method .. " " .. url .. " -> " .. hstr(response.StatusCode) .. " (" .. #(response.Body or "") .. " bytes)", "info")
	else
		addFinding("network_mock", "HTTP " .. method .. " " .. url .. " answered by sandbox (no real request)", "info")
	end
	lastHttpResponse = response
	sharedGlobals.__sandboxLastResponse = response
	sharedGlobals.__sandboxLastResponseUrl = url
	return response
end

local guestLoadstring
local function recordLayer(source, name, kind)
	layerCount += 1
	local info = {
		index = layerCount,
		bytes = #source,
		sha256 = sha256(source),
		kind = kind or "loadstring",
		name = name or ("layer " .. layerCount),
		preview = if #source > 240 then source:sub(1, 240) .. "…" else source,
	}
	htable.insert(report.layers, info)
	htable.insert(layerSources, source)
	if cfg.saveLayersDir ~= "" then
		local path = cfg.saveLayersDir .. "/layer_" .. hstring.format("%03d", layerCount) .. ".lua"
		local ok, err = hpcall(fs.writeFile, path, source)
		if ok then info.saved = path else info.saveError = hstr(err) end
	end
	rec("layer", info)
	addFinding("dynamic_code", "loadstring compiled " .. #source .. " bytes (" .. hstring.format("%s", info.sha256):sub(1, 12) .. "…)", "info")
	-- Keep a partial report if a later VM layer blocks until the outer timeout.
	fs.writeFile(cfg.outPath, serde.encode("json", report, true))
	return info
end

local function safeLoadstring(source, chunkName)
	if htype(source) ~= "string" then
		return nil, "loadstring expects a string"
	end
	if layerCount >= cfg.maxLayers then
		rec("layer_limit", { count = layerCount })
		return nil, "sandbox layer limit exceeded"
	end
	local name = if htype(chunkName) == "string" and #chunkName > 0 then chunkName else "=(loadstring)"
	local info = recordLayer(source, name, "loadstring")
	local ok, fn = hpcall(luau.load, source, { environment = guestEnv, debugName = name })
	if not ok then
		info.error = hstr(fn)
		rec("loadstring_error", { error = hstr(fn) })
		return nil, hstr(fn)
	end
	return fn
end

-- Public host request aliases.
local function requestWrapper(opts)
	-- Support syn.request({Url=..., Method=..., Headers=..., Body=...})
	return httpRequest(opts)
end

local function makePlayer(label)
	local p = newInstance("Player", nil)
	p.Name = label or cfg.username or "QuietComet5503"
	p.DisplayName = cfg.displayName or "QuietComet"
	p.UserId = hnum(cfg.userId) or 1611544250
	p._props.Team = nil
	return p
end

local game = newInstance("DataModel", nil)
game.Name = "Game"
game.PlaceId = hnum(cfg.placeId) or 135564683255158
game.GameId = hnum(cfg.gameId) or 0
game.JobId = cfg.jobId or "e887e498-26b6-4dca-ae6c-2490d0861190"
game.CreatorId = 0
game.GamePlaceVersion = 1
game._services = {}
game.IsLoaded = function() return true end
game.HttpGet = function(a, b)
	local url = if b == nil then a else b
	return httpRequest({ Url = url, Method = "GET" }).Body
end
game.HttpPost = function(a, b, c, d)
	local url, body, contentType
	if c == nil then
		url, body, contentType = a, b, nil
	else
		url, body, contentType = b, c, d
	end
	return httpRequest({
		Url = url,
		Method = "POST",
		Body = body or "",
		Headers = { ["Content-Type"] = contentType or "text/plain" },
	}).Body
end
local workspace = newInstance("Workspace", game)
workspace.Name = "Workspace"
game._props.Workspace = workspace

local localPlayer = makePlayer()
local playersService = newInstance("Players", nil)
playersService.Name = "Players"
playersService._props.LocalPlayer = localPlayer
playersService._props.LocalPlayerAdded = newSignal("LocalPlayerAdded")
playersService._props.PlayerAdded = newSignal("PlayerAdded")
playersService._props.PlayerRemoving = newSignal("PlayerRemoving")
playersService._props.LocalPlayerRemoving = newSignal("LocalPlayerRemoving")
game._services.Players = playersService
playersService.GetPlayers = function(self)
	return { localPlayer }
end
playersService.GetPlayerByUserId = function(self, id)
	if hnum(id) == localPlayer.UserId then return localPlayer end
end
playersService.GetPlayerByName = function(self, name)
	if hstr(name) == localPlayer.Name then return localPlayer end
end
localPlayer.Character = nil
localPlayer._props.CharacterAdded = newSignal("CharacterAdded")
localPlayer._props.CharacterRemoving = newSignal("CharacterRemoving")
localPlayer._props.AncestryChanged = newSignal("AncestryChanged")

local function makeService(name)
	local existing = game._services[name]
	if existing then return existing end
	local svc = newInstance(name, nil)
	svc.Name = name
	game._services[name] = svc
	return svc
end
local runService = makeService("RunService")
runService._props.Heartbeat = newSignal("Heartbeat")
runService._props.RenderStepped = newSignal("RenderStepped")
runService._props.Stepped = newSignal("Stepped")
runService._props.PreSimulation = newSignal("PreSimulation")
runService._props.PostSimulation = newSignal("PostSimulation")
runService.IsClient = function() return true end
runService.IsServer = function() return false end
runService.IsStudio = function() return false end
local httpService = makeService("HttpService")
httpService.JSONEncode = function(_, value)
	local ok, out = hpcall(serde.encode, "json", value)
	if ok then return out end
	return "{}"
end
httpService.JSONDecode = function(_, text)
	local ok, out = hpcall(serde.decode, "json", text)
	if ok then return out end
	return nil
end
httpService.GenerateGUID = function(_, wrap)
	local guid = cfg.hwid or "ED1922E9-22D8-4D39-B0C2-B7E31F9632E3"
	if wrap then return "{" .. guid .. "}" end
	return guid
end
local analytics = makeService("RbxAnalyticsService")
analytics.GetClientId = function() return "ED1922E9-22D8-4D39-B0C2-B7E31F9632E3" end
local inputService = makeService("UserInputService")
inputService._props.InputBegan = newSignal("InputBegan")
inputService._props.InputEnded = newSignal("InputEnded")
inputService._props.InputChanged = newSignal("InputChanged")
inputService.TouchEnabled = false
inputService.MouseEnabled = true
inputService.KeyboardEnabled = true
inputService.GamepadEnabled = false
inputService.GetFocusedTextBox = function() return nil end
local tweenService = makeService("TweenService")
tweenService.Create = function(_, instance, info, goal)
	rec("tween_create", { class = instance.ClassName, name = instance.Name })
	local tween = {
		Completed = newSignal("Completed"),
		Play = function(self) rec("tween_play", { class = instance.ClassName, name = instance.Name }) end,
		Cancel = function() end,
		Pause = function() end,
		PlaybackState = Enum.PlaybackState and Enum.PlaybackState.Begin or 0,
	}
	return tween
end
local lighting = makeService("Lighting")
local replicatedStorage = makeService("ReplicatedStorage")
replicatedStorage.Name = "ReplicatedStorage"
local teleportService = makeService("TeleportService")
teleportService.TeleportToPlaceInstance = function(_, placeId, jobId)
	rec("teleport", { placeId = placeId, jobId = jobId })
end
teleportService.Teleport = teleportService.TeleportToPlaceInstance
local teleportService2 = teleportService
local soundService = makeService("SoundService")
local coreGui = makeService("CoreGui")
local starterGui = makeService("StarterGui")
local chat = makeService("Chat")
local collectionService = makeService("CollectionService")
local marketplaceService = makeService("MarketplaceService")
local textChat = makeService("TextChatService")
local teams = makeService("Teams")
teams.GetTeams = function() return {} end
local vrService = makeService("VRService")
local guiService = makeService("GuiService")
local stats = makeService("Stats")
local policyService = makeService("PolicyService")
local userSettings = makeService("UserSettings")
local gamepadService = makeService("GamepadService")
local localPlayerService = makeService("LocalizationService")

local function safeGetfenv(fn)
	-- Never hand out the host environment.
	return guestEnv
end
local function safeSetfenv(fn, env)
	-- Only allow changing guest functions. Native host wrappers are shared.
	if htype(fn) ~= "function" then return fn end
	if htype(env) ~= "table" then return fn end
	-- Try to set only when the function is not a known host/native wrapper.
	local ok, err = hpcall(hsetfenv, fn, env)
	if ok then return fn end
	return fn
end
local function safeGetmetatable(v)
	if htype(v) == "string" or htype(v) == "number" or htype(v) == "boolean" then return nil end
	return hgetmeta(v)
end
local function safeNewproxy(addMetatable)
	local ok, p = hpcall(hnewproxy, addMetatable == true)
	if ok then return p end
	return {}
end

local guestStringLib = cloneTable(host.string)
local guestTableLib = cloneTable(host.table)
local guestMathLib = cloneTable(host.math)
local guestBit32Lib = cloneTable(host.bit32)
local guestBufferLib = cloneTable(host.buffer)
local guestCoroutineLib = cloneTable(host.coroutine)
local guestUtf8Lib = cloneTable(host.utf8)
local guestVectorLib = cloneTable(host.vector)
local guestDebugLib = {
	traceback = function(msg, _level)
		return if msg ~= nil then hstr(msg) else ""
	end,
	info = function()
		return "?", "?", 1, 1
	end,
	profilebegin = function() end,
	profileend = function() end,
}
local guestOsLib = {
	clock = function() return clockNow - 1000 end,
	time = function() return 1700000000 + hmath.floor(clockNow - 1000) end,
	date = function(fmt, t)
		if htype(fmt) == "string" then return fmt end
		return { year = 2026, month = 12, day = 19, hour = 0, min = 0, sec = 0, wday = 1, yday = 1, isdst = false }
	end,
	difftime = function(a, b) return (hnum(a) or 0) - (hnum(b) or 0) end,
}

local function writeFileVirtual(path, content, append)
	path = hstr(path)
	content = hstr(content or "")
	if append then virtualFiles[path] = (virtualFiles[path] or "") .. content else virtualFiles[path] = content end
	report.files[path] = #virtualFiles[path]
	rec("writefile", { path = path, bytes = #content, append = append == true })
	addFinding("filesystem", "writefile(" .. path .. ", " .. #content .. " bytes) — sandboxed in memory", "suspicious")
end
local function readFileVirtual(path)
	path = hstr(path)
	local v = virtualFiles[path]
	rec("readfile", { path = path, exists = v ~= nil })
	if v == nil then return nil end
	return v
end

-- Build guest environment.
-- Inhaler_Executor supplies the 265/23/3 executor surface. We copy its entries,
-- then overwrite the ones that must be traced, sandboxed, or Roblox-aware.
if executorEnv then
	for k, v in hpairs(executorEnv) do
		if k ~= "_G" and k ~= "debug" and k ~= "getgenv" and k ~= "getrenv" and k ~= "loadstring" and k ~= "load" then
			guestEnv[k] = v
		end
	end
end

guestEnv._G = guestEnv
-- Ensure standard libraries are present in the guest env even when coming from
-- Inhaler_Executor (Lune's luau.load does not automatically supply them).
guestEnv.table = guestEnv.table or htable
guestEnv.string = guestEnv.string or hstring
guestEnv.math = guestEnv.math or hmath
guestEnv.buffer = guestEnv.buffer or hbuffer
guestEnv.bit32 = guestEnv.bit32 or hbit32
guestEnv.coroutine = guestEnv.coroutine or hcoroutine
guestEnv.utf8 = guestEnv.utf8 or hutf8
guestEnv.vector = guestEnv.vector or hvector
guestEnv.type = htype
guestEnv.typeof = function(v)
	if htype(v) == "table" then
		local mt = hgetmeta(v)
		if mt and mt.__rbxType then return mt.__rbxType end
	elseif htype(v) == "userdata" then
		local mt = hgetmeta(v)
		if mt and mt.__rbxType then return mt.__rbxType end
	end
	return htypeof(v)
end
guestEnv.tostring = hstr
guestEnv.tonumber = hnum
guestEnv.select = hsel
guestEnv.pairs = hpairs
guestEnv.ipairs = hipairs
guestEnv.next = hnext
guestEnv.pcall = hpcall
guestEnv.xpcall = host.xpcall
guestEnv.error = herror
guestEnv.assert = hass
guestEnv.setmetatable = hsetmeta
guestEnv.getmetatable = safeGetmetatable
guestEnv.rawget = hrawget
guestEnv.rawset = hrawset
guestEnv.rawequal = host.rawequal
guestEnv.rawlen = host.rawlen
guestEnv.unpack = host.table.unpack
guestEnv.pack = host.table.pack
guestEnv.require = function()
	rec("require", {})
	return {}
end
guestEnv.newproxy = safeNewproxy
guestEnv.getfenv = safeGetfenv
guestEnv.setfenv = safeSetfenv
guestEnv.debug = guestDebugLib
guestEnv.string = guestStringLib
guestEnv.table = guestTableLib
guestEnv.math = guestMathLib
guestEnv.bit32 = guestBit32Lib
guestEnv.buffer = guestBufferLib
guestEnv.coroutine = guestCoroutineLib
guestEnv.utf8 = guestUtf8Lib
guestEnv.os = guestOsLib
guestEnv.vector = guestVectorLib
guestEnv.task = taskLib
guestEnv.loadstring = safeLoadstring
guestEnv.load = safeLoadstring
guestEnv.print = function(...) addPrint("print", htable.pack(...)) end
guestEnv.warn = function(...) addPrint("warn", htable.pack(...)) end
guestEnv.wait = taskLib.wait
guestEnv.delay = taskLib.delay
guestEnv.spawn = taskLib.spawn
guestEnv.tick = function() return clockNow end
guestEnv.time = function() return clockNow - 1000 end
guestEnv.elapsedTime = function() return clockNow - 1000 end
guestEnv.shared = sharedGlobals
guestEnv.getgenv = function() return sharedGlobals end
guestEnv.getrenv = function() return guestEnv end
guestEnv.getsenv = function() return guestEnv end
-- Layer loaders stash checkpoints in getgenv(); mirror our checkpoint table into
-- the raw sandbox env so loaders written as `local kx_env = getgenv()` see it.
for k, v in hpairs(sharedGlobals) do
	guestEnv[k] = v
end
guestEnv.identifyexecutor = function() return cfg.executor or "Synapse X", "our-sandbox" end
guestEnv.getexecutorname = guestEnv.identifyexecutor
guestEnv.checkcaller = function() return true end
guestEnv.iscclosure = function(fn) return htype(fn) == "function" and hgetfenv and not (hgetfenv(fn) == guestEnv) end
guestEnv.islclosure = function(fn) return not guestEnv.iscclosure(fn) end
guestEnv.isunluau = function() return false end
guestEnv.getrawmetatable = function(v) return hgetmeta(v) end
guestEnv.setrawmetatable = function(v, mt) if htype(v) == "table" then return hsetmeta(v, mt) end end
guestEnv.setreadonly = function() return true end
guestEnv.isreadonly = function() return true end
guestEnv.make_writeable = function() end
guestEnv.newcclosure = function(fn) return fn end
guestEnv.hookfunction = function(fn, hook)
	rec("hookfunction", {})
	return fn
end
guestEnv.replaceclosure = function(fn, repl)
	rec("replaceclosure", {})
	return fn
end
guestEnv.getgc = function() return {} end
guestEnv.getconnections = function() return {} end
guestEnv.getconnection = function() return nil end
guestEnv.fireclickdetector = function(...) rec("fireclickdetector", {}) end
guestEnv.firetouchinterest = function(...) rec("firetouchinterest", {}) end
guestEnv.firetouchinterest = guestEnv.firetouchinterest
guestEnv.sethiddenproperty = function(...) rec("sethiddenproperty", {}) end
guestEnv.gethiddenproperty = function() return nil end
guestEnv.getproperties = function(v) return if htype(v) == "table" and v._props then v._props else {} end
guestEnv.getcustomasset = function(path) rec("getcustomasset", { path = hstr(path) }); return "rbxasset://sandbox/" .. hstr(path) end
guestEnv.decompile = function() return "-- sandbox: decompile unavailable" end
guestEnv.getscriptbytecode = function() return "" end
guestEnv.dumpstring = guestEnv.getscriptbytecode
guestEnv.setclipboard = function(text)
	clipboardData = hstr(text or "")
	htable.insert(report.clipboard, { seq = seq + 1, bytes = #clipboardData })
	rec("setclipboard", { bytes = #clipboardData })
end
guestEnv.getclipboard = function() return clipboardData end
guestEnv.writefile = function(path, content) writeFileVirtual(path, content, false) end
guestEnv.appendfile = function(path, content) writeFileVirtual(path, content, true) end
guestEnv.readfile = readFileVirtual
guestEnv.isfile = function(path) return virtualFiles[hstr(path)] ~= nil end
guestEnv.isfolder = function(path)
	path = hstr(path)
	for k in hpairs(virtualFiles) do
		if k:sub(1, #path + 1) == path .. "/" then return true end
	end
	return false
end
guestEnv.delfile = function(path) virtualFiles[hstr(path)] = nil; rec("delfile", { path = hstr(path) }) end
guestEnv.listfiles = function(path)
	local out = {}
	for k in hpairs(virtualFiles) do
		if not path or k:sub(1, #path) == path then htable.insert(out, k) end
	end
	return out
end
guestEnv.makefolder = function(path) rec("makefolder", { path = hstr(path) }) end
guestEnv.setfpscap = function(n) rec("setfpscap", { fps = hstr(n) }) end
guestEnv.getfpscap = function() return 60 end
guestEnv.queue_on_teleport = function(code) rec("queue_on_teleport", { bytes = #hstr(code or "") }); addFinding("persistence", "queue_on_teleport attempted (" .. #hstr(code or "") .. " bytes)", "suspicious") end
guestEnv.http_request = requestWrapper
guestEnv.request = requestWrapper
guestEnv.httpRequest = requestWrapper
guestEnv.syn = {
	request = requestWrapper,
	http_request = requestWrapper,
	queue_on_teleport = guestEnv.queue_on_teleport,
	protect_gui = function() end,
	unprotect_gui = function() end,
	set_thread_identity = function() end,
	get_thread_identity = function() return 8 end,
}
guestEnv.WebSocket = {
	connect = function(url)
		rec("websocket", { url = hstr(url) })
		local ws = {}
		function ws:Send() end
		function ws:Close() end
		ws.OnMessage = newSignal("WebSocket.OnMessage")
		ws.OnClosed = newSignal("WebSocket.OnClosed")
		return ws
	end,
}
guestEnv.Instance = Instance
guestEnv.Enum = Enum
guestEnv.Vector3 = Vector3
guestEnv.Vector2 = Vector2
guestEnv.Color3 = Color3
-- Some VM tables capture constructor globals directly at load time. Reassert
-- them after the Inhaler_Executor merge so `.new` is never nil.
guestEnv.UDim = UDim
guestEnv.UDim2 = UDim2
guestEnv.Rect = Rect
guestEnv.CFrame = CFrame
guestEnv.Path2DControlPoint = {
	new = function(x, y, depth)
		return { X = x or 0, Y = y or 0, Depth = depth or 0 }
	end,
}
guestEnv.UDim = UDim
guestEnv.UDim2 = UDim2
guestEnv.Rect = Rect
guestEnv.CFrame = CFrame
guestEnv.Path2DControlPoint = {
	new = function(x, y, depth)
		return { X = x or 0, Y = y or 0, Depth = depth or 0 }
	end,
}
guestEnv.TweenInfo = TweenInfo
guestEnv.NumberRange = NumberRange
guestEnv.NumberSequence = NumberSequence
guestEnv.NumberSequenceKeypoint = NumberSequenceKeypoint
guestEnv.ColorSequence = ColorSequence
guestEnv.ColorSequenceKeypoint = ColorSequenceKeypoint
guestEnv.Ray = Ray
guestEnv.Region3 = Region3
guestEnv.PhysicalProperties = PhysicalProperties
guestEnv.BrickColor = BrickColor
guestEnv.Axes = Axes
guestEnv.Faces = Faces
guestEnv.Random = RandomLib
guestEnv.game = game
guestEnv.workspace = workspace
guestEnv.Workspace = workspace
guestEnv.script = newInstance("Script", nil)
guestEnv.script.Name = "Script"
guestEnv.shared = sharedGlobals
guestEnv.UserSettings = userSettings
guestEnv.settings = function() return {} end
guestEnv.getservice = function(name) return game:GetService(name) end
guestEnv.Vector3int16 = Vector3
guestEnv.Vector2int16 = Vector2
guestEnv.Region3int16 = Region3
guestEnv.UDim2 = UDim2
guestEnv.UDim = UDim
guestEnv.Color3 = Color3
guestEnv.BrickColor = BrickColor

-- We need Instance table usable as constructor too.
Instance.new = function(className, parent)
	local obj = newInstance(className or "Folder", parent)
	rec("instance_new", { class = className, parent = if parent then parent.ClassName else nil })
	return obj
end

-- Base environment for nested loader chunks.
guestEnv._VERSION = if _VERSION then _VERSION else "Luau"

-- Resolve globals that layer loaders use.
guestEnv.HttpService = httpService
guestEnv.http = { request = requestWrapper }
guestEnv.getgenv = guestEnv.getgenv
guestEnv.warn = guestEnv.warn
guestEnv.ypcall = guestEnv.pcall

-- ---------------------------------------------------------------------------
-- Compile and execute the submitted source.
-- ---------------------------------------------------------------------------
local function fallbackSource()
	local sourcePath = cfg.sourcePath
	if sourcePath and #sourcePath > 0 then
		local ok, src = hpcall(fs.readFile, sourcePath)
		if ok then return src end
	end
	return cfg.source or ""
end

local source = fallbackSource()
local sourceName = cfg.sourceName or cfg.sourcePath or "source"
report.source = {
	name = sourceName,
	bytes = #source,
	sha256 = sha256(source),
	kind = cfg.sourceKind or "source",
}
if cfg.link and #cfg.link > 0 then
	report.source.link = cfg.link
end

if cfg.debugMissing then
	hsetmeta(guestEnv, {
		__index = function(_, key)
			rec("missing_global", { key = hstr(key) })
			return nil
		end,
	})
end

-- Final constructor reassert (layer tables capture these at load time).
guestEnv.Vector3 = Vector3
guestEnv.Vector2 = Vector2
guestEnv.Color3 = Color3
guestEnv.UDim = UDim
guestEnv.UDim2 = UDim2
guestEnv.Rect = Rect
guestEnv.CFrame = CFrame
guestEnv.Path2DControlPoint = {
	new = function(x, y, depth)
		return { X = x or 0, Y = y or 0, Depth = depth or 0 }
	end,
}
guestEnv.TweenInfo = TweenInfo

local compiledOk, compiled = hpcall(luau.load, source, {
	environment = guestEnv,
	debugName = sourceName,
})
if not compiledOk then
	report.ok = false
	report.status = "syntax_error"
	htable.insert(report.errors, { kind = "syntax_error", message = hstr(compiled) })
	rec("syntax_error", { error = hstr(compiled) })
	report.elapsedMs = 0
	fs.writeFile(cfg.outPath, serde.encode("json", report, true))
	return
end

report.status = "running"
local rootEntry = { co = hcoroutine.create(compiled), wake = clockNow, args = nil, waitStart = clockNow }
deferred = { rootEntry }
runScheduler()

-- Fire signal handlers (LuaLifter-style: each connected handler up to N times).
if cfg.handlerRuns > 0 and #allSignals > 0 then
	for round = 1, cfg.handlerRuns do
		for _, sig in hipairs(allSignals) do
			for _, h in hipairs(sig._handlers) do
				if h.connected then
					local fakeArg = if sig._name == "PlayerAdded" or sig._name == "LocalPlayerAdded" then localPlayer else nil
					local fn = h.fn
					local entry = { co = hcoroutine.create(function() return fn(fakeArg) end), wake = clockNow, args = nil, waitStart = clockNow }
					htable.insert(deferred, entry)
					rec("signal_fire", { signal = sig._name, round = round })
				end
			end
		end
		runScheduler()
		if taskSteps >= cfg.maxTaskSteps then break end
	end
end

if #report.errors == 0 then
	report.ok = true
	report.status = "ok"
else
	report.ok = false
	report.status = "runtime_error"
end
report.elapsedMs = hmath.floor((clockNow - 1000) * 1000 + 0.5)
report.traceTruncated = traceTruncated
report.stats = {
	events = #report.trace,
	network = #report.network,
	layers = #report.layers,
	prints = #report.prints,
	warns = #report.warns,
	files = #report.files,
	signals = #allSignals,
	connections = #allConnections,
}
if #report.findings == 0 then
	addFinding("clean", "no suspicious sandbox calls recorded", "info")
end
-- Derive LuaLifter-style verdict/level and URL list.
local hasDanger, hasSuspicious = false, false
for _, f in ipairs(report.findings) do
	if f.severity == "malicious" then
		hasDanger = true
	elseif f.severity == "suspicious" then
		hasSuspicious = true
	end
end
local seenUrls = {}
for _, n in ipairs(report.network) do
	if n.url and not seenUrls[n.url] then
		seenUrls[n.url] = true
		htable.insert(report.urls, n.url)
	end
end
if hasDanger then
	report.level = "danger"
	report.verdict = "DANGER: the script performs high-risk actions (" .. #report.findings .. " findings)."
elseif hasSuspicious then
	report.level = "suspicious"
	report.verdict = "SUSPICIOUS: the script performs suspicious actions (" .. #report.findings .. " findings)."
else
	report.level = "clean"
	report.verdict = "CLEAN: no suspicious behaviour was recorded (" .. #report.findings .. " findings)."
end
fs.writeFile(cfg.outPath, serde.encode("json", report, true))
