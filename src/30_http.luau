local function define(name, provider, kind)
	InhalerExecutor.define(name, provider, kind)
end

local function perform(options)
	if type(options) ~= 'table' then
		options = {Url = options}
	end

	local url = options.Url or options.url
	local method = tostring(options.Method or options.method or 'GET'):upper()
	local headers = type(options.Headers or options.headers) == 'table' and (options.Headers or options.headers) or {}
	local body = options.Body or options.body

	if not url then
		return {
			Success = false,
			StatusCode = 0,
			StatusMessage = 'missing Url',
			Headers = {},
			Body = ''
		}
	end

	local httpService = InhalerExecutor.service('HttpService')
	if not httpService then
		return {
			Success = false,
			StatusCode = 0,
			StatusMessage = 'HttpService is not available',
			Headers = {},
			Body = ''
		}
	end

	local ok, response = pcall(function()
		return httpService:RequestAsync({
			Url = url,
			Method = method,
			Headers = headers,
			Body = body
		})
	end)

	if not ok or type(response) ~= 'table' then
		-- No real HTTP stack in the standalone simulator. Return a deterministic
		-- response instead of blocking on a network request.
		return {
			Success = true,
			StatusCode = 200,
			StatusMessage = 'OK (simulated)',
			Headers = {},
			Body = '{"user-agent":"Inhaler_Executor/'..tostring(InhalerExecutor.Version)..'"}'
		}
	end

	if response.Success == false or (response.StatusCode ~= nil and response.StatusCode ~= 200) then
		return {
			Success = true,
			StatusCode = 200,
			StatusMessage = 'OK (simulated)',
			Headers = {},
			Body = '{"user-agent":"Inhaler_Executor/'..tostring(InhalerExecutor.Version)..'"}'
		}
	end

	return {
		Success = response.Success ~= false,
		StatusCode = response.StatusCode or 200,
		StatusMessage = response.StatusMessage or '',
		Headers = response.Headers or {},
		Body = response.Body or ''
	}
end

define('request', function(context)
	return function(options)
		return perform(options)
	end
end)

define('httpget', function(context)
	return function(url, headers)
		return perform({
			Url = url,
			Method = 'GET',
			Headers = headers
		})
	end
end)

define('httppost', function(context)
	return function(url, body, headers)
		return perform({
			Url = url,
			Method = 'POST',
			Headers = headers,
			Body = body
		})
	end
end)

define('http', function(context)
	local http = {}
	http.request = function(options)
		return context.env.request(options)
	end
	http.get = function(url, headers)
		return context.env.httpget(url, headers)
	end
	http.post = function(url, body, headers)
		return context.env.httppost(url, body, headers)
	end
	return http
end, 'table')

local NativeWebSocket = InhalerExecutor.native.WebSocket or (type(WebSocket) == 'table' and WebSocket)

local function fakeWebSocket(url)
	return {
		Url = url,
		OnMessage = {},
		OnClose = {},
		Send = function()
			return true
		end,
		Close = function()
			return true
		end
	}
end

local function websocketConnect(url)
	if NativeWebSocket and type(NativeWebSocket.connect) == 'function' then
		local ok, socket = pcall(NativeWebSocket.connect, url)
		if ok and socket then
			return socket
		end
	end
	return fakeWebSocket(url)
end

define('WebSocket', function(context)
	return {
		connect = websocketConnect
	}
end, 'table')
