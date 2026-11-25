-- Simulated library tables and miscellaneous executor functions.

local function define(name, provider, kind)
	InhalerExecutor.define(name, provider, kind)
end

local Misc = InhalerExecutor.sharedTable('misc', function()
	return {
		FFlags = {},
		FpsCap = 60,
		ThreadIdentity = 8,
		ThreadContext = 8,
		Clipboard = '',
		RbxClipboard = '',
		TeleportQueue = {},
		LastError = nil
	}
end)

local Delta = {
	version = InhalerExecutor.DeltaVersion,
	version_num = InhalerExecutor.DeltaVersionNum,
	version_hash = InhalerExecutor.sha256(InhalerExecutor.DeltaVersion),
	roblox_version = InhalerExecutor.robloxVersion(),
	architecture = 'arm64',
	architecture_str = 'aarch64',
	get_platform = function()
		return 'Android'
	end,
	is_android = function()
		return true
	end,
	is_ios = function()
		return false
	end,
	is_mac = function()
		return false
	end,
	is_vng = function()
		return false
	end
}

define('Delta', function(context)
	return Delta
end, 'table')

local Duration = {}
Duration.__index = function(self, key)
	local seconds = rawget(self, 'Seconds') or 0

	if key == 'Milliseconds' then
		return seconds * 1000
	elseif key == 'Microseconds' then
		return seconds * 1000000
	elseif key == 'Nanoseconds' then
		return seconds * 1000000000
	elseif key == 'Minutes' then
		return seconds / 60
	elseif key == 'Hours' then
		return seconds / 3600
	elseif key == 'Days' then
		return seconds / 86400
	elseif key == 'Months' then
		return seconds / 2629746
	elseif key == 'Years' then
		return seconds / 31556952
	end

	return nil
end

local function durationFromSeconds(seconds)
	return setmetatable({Seconds = tonumber(seconds) or 0}, Duration)
end

Duration.FromSeconds = function(seconds)
	return durationFromSeconds(seconds)
end

Duration.FromMilliseconds = function(milliseconds)
	return durationFromSeconds((tonumber(milliseconds) or 0) / 1000)
end

Duration.FromMicroseconds = function(microseconds)
	return durationFromSeconds((tonumber(microseconds) or 0) / 1000000)
end

Duration.FromNanoseconds = function(nanoseconds)
	return durationFromSeconds((tonumber(nanoseconds) or 0) / 1000000000)
end

Duration.FromMinutes = function(minutes)
	return durationFromSeconds((tonumber(minutes) or 0) * 60)
end

Duration.FromHours = function(hours)
	return durationFromSeconds((tonumber(hours) or 0) * 3600)
end

Duration.FromDays = function(days)
	return durationFromSeconds((tonumber(days) or 0) * 86400)
end

Duration.FromMonths = function(months)
	return durationFromSeconds((tonumber(months) or 0) * 2629746)
end

Duration.FromYears = function(years)
	return durationFromSeconds((tonumber(years) or 0) * 31556952)
end

Duration.TimeSinceEpoch = function()
	return durationFromSeconds(os.time())
end

define('Duration', function(context)
	return Duration
end, 'table')

local StopwatchMethod = {}
StopwatchMethod.__index = StopwatchMethod

function StopwatchMethod:Start()
	if not self._started then
		self._started = os.clock()
	end
	return self
end

function StopwatchMethod:Stop()
	if self._started then
		self._elapsed = self._elapsed + (os.clock() - self._started)
		self._started = nil
	end
	return self
end

function StopwatchMethod:Reset()
	self._started = nil
	self._elapsed = 0
	return self
end

function StopwatchMethod:GetElapsed()
	local elapsed = self._elapsed
	if self._started then
		elapsed = elapsed + (os.clock() - self._started)
	end
	return elapsed
end

local Stopwatch = {}

function Stopwatch.new()
	return setmetatable({_started = nil, _elapsed = 0}, StopwatchMethod)
end

define('Stopwatch', function(context)
	return Stopwatch
end, 'table')

local function translatePattern(pattern)
	pattern = tostring(pattern)

	local out = {}
	local index = 1

	while index <= #pattern do
		local character = pattern:sub(index, index)

		if character == '\\' then
			local escaped = pattern:sub(index + 1, index + 1)

			if escaped == 'd' then
				out[#out + 1] = '%d'
			elseif escaped == 'D' then
				out[#out + 1] = '%D'
			elseif escaped == 'w' then
				out[#out + 1] = '%w'
			elseif escaped == 'W' then
				out[#out + 1] = '%W'
			elseif escaped == 's' then
				out[#out + 1] = '%s'
			elseif escaped == 'S' then
				out[#out + 1] = '%S'
			elseif escaped == 'a' then
				out[#out + 1] = '%a'
			elseif escaped == 'A' then
				out[#out + 1] = '%A'
			elseif escaped == 'n' then
				out[#out + 1] = '\n'
			elseif escaped == 't' then
				out[#out + 1] = '\t'
			elseif escaped == 'r' then
				out[#out + 1] = '\r'
			elseif escaped == '' then
				out[#out + 1] = '\\'
			else
				out[#out + 1] = '%'..escaped
			end

			index = index + 2
		else
			out[#out + 1] = character
			index = index + 1
		end
	end

	return table.concat(out)
end

local RegexMethod = {}
RegexMethod.__index = RegexMethod

function RegexMethod:Match(text)
	if not self._valid then
		return nil
	end

	text = tostring(text)

	local packed = table.pack(pcall(string.find, text, self._lua))
	if not packed[1] or packed[2] == nil then
		return nil
	end

	local captures = {}
	for index = 4, packed.n do
		captures[#captures + 1] = packed[index]
	end

	if #captures == 0 then
		captures[1] = text:sub(packed[2], packed[3])
	end

	return captures
end

function RegexMethod:Replace(text, replacement)
	if not self._valid then
		return tostring(text)
	end

	replacement = tostring(replacement or '')
	local ok, result = pcall(string.gsub, tostring(text), self._lua, replacement)
	return ok and result or tostring(text)
end

function RegexMethod:Status()
	return self._status
end

local Regex = {}

function Regex.new(pattern)
	local ok, translated = pcall(translatePattern, pattern)
	local valid, errorMessage = ok, translated

	if ok then
		local probeOk, probeError = pcall(string.find, '', translated)
		if not probeOk then
			valid = false
			errorMessage = probeError
		end
	end

	return setmetatable({
		Pattern = tostring(pattern),
		_lua = ok and translated or '',
		_valid = valid,
		_status = valid and 'OK' or tostring(errorMessage)
	}, RegexMethod)
end

function Regex.Escape(text)
	return (tostring(text):gsub('([%^%$%(%)%%%.%[%]%*%+%-%?])', '%%%1'))
end

define('Regex', function(context)
	return Regex
end, 'table')

local ConnectionMethod = {}
ConnectionMethod.__index = ConnectionMethod

function ConnectionMethod:Fire(...)
	if not self.Connected or not self.Enabled then
		return false
	end

	return pcall(self.Function, ...)
end

function ConnectionMethod:Disconnect()
	if not self.Connected then
		return false
	end

	self.Connected = false
	local signal = self._signal
	local connections = signal and signal._connections

	if connections then
		for index = #connections, 1, -1 do
			if connections[index] == self then
				table.remove(connections, index)
			end
		end
	end

	return true
end

function ConnectionMethod:Enable()
	self.Enabled = true
end

function ConnectionMethod:Disable()
	self.Enabled = false
end

function ConnectionMethod:Defer(...)
	if not self.Connected or not self.Enabled then
		return false
	end

	local args = table.pack(...)

	InhalerExecutor.defer(function()
		if self.Connected and self.Enabled then
			pcall(self.Function, table.unpack(args, 1, args.n))
		end
	end)

	return true
end

local SignalMethod = {}
SignalMethod.__index = SignalMethod

function SignalMethod:Connect(fn)
	if type(fn) ~= 'function' then
		error('Signal:Connect expects a function', 2)
	end

	local connection = setmetatable({
		Function = fn,
		Thread = coroutine.running(),
		Connected = true,
		Enabled = true,
		LuaConnection = true,
		ForeignState = false,
		_signal = self
	}, ConnectionMethod)

	self._connections[#self._connections + 1] = connection
	return connection
end

function SignalMethod:Once(fn)
	local connection

	connection = self:Connect(function(...)
		connection:Disconnect()
		return fn(...)
	end)

	return connection
end

function SignalMethod:Wait()
	local thread = coroutine.running()
	local connection

	connection = self:Connect(function(...)
		connection:Disconnect()
		InhalerExecutor.spawn(thread, ...)
	end)

	return coroutine.yield()
end

function SignalMethod:Fire(...)
	self.LastArgs = table.pack(...)

	local connections = table.clone(self._connections)

	for _, connection in connections do
		if connection.Connected and connection.Enabled then
			local ok, err = pcall(connection.Function, ...)
			if not ok then
				InhalerExecutor.warn('Inhaler_Executor Signal handler error: '..tostring(err))
			end
		end
	end
end

local Signal = {}

function Signal.new()
	return setmetatable({_connections = {}}, SignalMethod)
end

define('Signal', function(context)
	return Signal
end, 'table')

define('DeltaSignal', function(context)
	return Signal
end, 'table')

local CacheMap = InhalerExecutor.sharedTable('cache', function()
	return setmetatable({}, {__mode = 'k'})
end)

local Cache = {
	replace = function(instance, replacement)
		if replacement == nil then
			CacheMap[instance] = nil
			return instance
		end

		CacheMap[instance] = replacement
		return replacement
	end,
	invalidate = function(instance)
		if instance == nil then return nil end
		CacheMap[instance] = nil
		return instance
	end,
	iscached = function(instance)
		return CacheMap[instance] ~= nil
	end
}

define('cache', function(context)
	return Cache
end, 'table')

local Pibble = {
	getpibbles = function()
		return {}
	end,
	gmail = function(value)
		return nil
	end,
	washington = function(value)
		return nil
	end,
	is_pibble = function(name)
		return false
	end,
	is_detected = function(object)
		return false
	end
}

define('pibble', function(context)
	return Pibble
end, 'table')

local Server = {
	has_authority = function()
		local runService = InhalerExecutor.service('RunService')
		return runService ~= nil and runService:IsServer() or false
	end
}

define('server', function(context)
	return Server
end, 'table')

local RakNetState = InhalerExecutor.sharedTable('raknet', function()
	return {Enabled = false}
end)

local RakNet = {
	desync = function(enabled)
		RakNetState.Enabled = enabled and true or false
		return true
	end,
	is_enabled = function()
		return RakNetState.Enabled
	end
}

define('RakNet', function(context)
	return RakNet
end, 'table')

define('Raknet', function(context)
	return RakNet
end, 'table')

define('raknet', function(context)
	return RakNet
end, 'table')

define('rnet', function(context)
	return RakNet
end, 'table')

local LuaStateProxyMethod = {}
LuaStateProxyMethod.__index = LuaStateProxyMethod

function LuaStateProxyMethod:Execute(code, ...)
	local loader = InhalerExecutor.native.loadstring or loadstring
	if type(loader) ~= 'function' then
		return false, 'loadstring is not available'
	end

	local fn, err = loader(tostring(code), '=Inhaler_Executor.LuaState')
	if not fn then
		return false, err
	end

	return pcall(fn, ...)
end

function LuaStateProxyMethod:GetActors()
	return {}
end

local LuaStateProxy = {}

function LuaStateProxy.new(id, isActorState)
	return setmetatable({
		Id = id or 0,
		IsActorState = isActorState and true or false,
		IsActor = isActorState and true or false,
		Event = Signal.new()
	}, LuaStateProxyMethod)
end

define('LuaStateProxy', function(context)
	return LuaStateProxy
end, 'table')

define('_renv', function(context)
	return context.renv
end, 'value')

define('BridgeURL', function(context)
	return 'https://delta.bridge.local'
end, 'value')

define('bridgeurl', function(context)
	return 'https://delta.bridge.local'
end, 'value')

define('DELTA_VERSION_NUM', function(context)
	return InhalerExecutor.DeltaVersionNum
end, 'value')

define('identifyexecutor', function(context)
	return function()
		return InhalerExecutor.Emulates, InhalerExecutor.Version
	end
end)

define('getexecutorname', function(context)
	return function()
		return InhalerExecutor.Emulates, InhalerExecutor.Version
	end
end)

define('getfflag', function(context)
	return function(name)
		return Misc.FFlags[tostring(name)]
	end
end)

define('setfflag', function(context)
	return function(name, value)
		Misc.FFlags[tostring(name)] = value
		return true
	end
end)

define('getfpscap', function(context)
	return function()
		return Misc.FpsCap
	end
end)

define('setfpscap', function(context)
	return function(cap)
		Misc.FpsCap = math.clamp(tonumber(cap) or 60, 1, 1000)
		return true
	end
end)

define('gethwid', function(context)
	return function()
		local players = InhalerExecutor.service('Players')
		local player = players and players.LocalPlayer
		local userId = player and player.UserId or 0
		local gameInstance = InhalerExecutor.game()
		local placeId = gameInstance and gameInstance.PlaceId or 0
		return InhalerExecutor.sha256('Inhaler_Executor|'..tostring(userId)..'|'..tostring(placeId))
	end
end)

define('getthreadidentity', function(context)
	return function()
		return Misc.ThreadIdentity
	end
end)

define('setthreadidentity', function(context)
	return function(identity)
		Misc.ThreadIdentity = tonumber(identity) or 8
		return true
	end
end)

define('getidentity', function(context)
	return function()
		return Misc.ThreadIdentity
	end
end)

define('getthreadcontext', function(context)
	return function()
		return Misc.ThreadContext
	end
end)

define('setthreadcontext', function(context)
	return function(identity)
		Misc.ThreadContext = tonumber(identity) or 8
		return true
	end
end)

define('setclipboard', function(context)
	return function(text)
		Misc.Clipboard = tostring(text or '')
		return true
	end
end)

define('setrbxclipboard', function(context)
	return function(text)
		Misc.RbxClipboard = tostring(text or '')
		return true
	end
end)

define('clear_teleport_queue', function(context)
	return function()
		table.clear(Misc.TeleportQueue)
		return true
	end
end)

define('queue_on_teleport', function(context)
	return function(code)
		Misc.TeleportQueue[#Misc.TeleportQueue + 1] = tostring(code or '')
		return true
	end
end)

define('messagebox', function(context)
	local env = context.env
	return function(text, caption, style)
		env.rconsoleprint('[MessageBox] '..tostring(caption or 'Inhaler_Executor')..': '..tostring(text or ''))
		return true
	end
end)

define('isgameactive', function(context)
	local env = context.env
	return function()
		return env.iswindowactive()
	end
end)

define('isrbxactive', function(context)
	local env = context.env
	return function()
		return env.iswindowactive()
	end
end)

define('glooperror', function(context)
	return function(...)
		local parts = {}

		for index = 1, select('#', ...) do
			parts[index] = tostring(select(index, ...))
		end

		local message = table.concat(parts, ' ')
		Misc.LastError = message
		InhalerExecutor.warn('Inhaler_Executor glooperror: '..message)
		return nil
	end
end)

define('getrenderstepcallbacks', function(context)
	return function()
		return {}
	end
end)

define('get_renderstepped_list', function(context)
	return function()
		return {}
	end
end)

define('get_original_thread', function(context)
	return function()
		return nil
	end
end)

InhalerExecutor.Delta = Delta
InhalerExecutor.Duration = Duration
InhalerExecutor.Stopwatch = Stopwatch
InhalerExecutor.Regex = Regex
InhalerExecutor.Signal = Signal
InhalerExecutor.RakNet = RakNet
InhalerExecutor.Misc = Misc
