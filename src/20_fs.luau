local Files = InhalerExecutor.sharedTable('files', function() return {} end)
local Folders = InhalerExecutor.sharedTable('folders', function()
	return {[''] = true}
end)

local function normalize(path)
	path = tostring(path or ''):gsub('\\', '/')
	path = path:gsub('^%./+', '')
	path = path:gsub('/+', '/')
	while path:sub(-1) == '/' do
		path = path:sub(1, -2)
	end
	return path
end

local function ensureFolder(path)
	path = normalize(path)
	if path == '' then return end

	local current = ''
	for part in path:gmatch('[^/]+') do
		current = current == '' and part or current..'/'..part
		Folders[current] = true
	end
end

local function ensureParent(path)
	local parent = path:match('^(.*)/')
	if parent then
		ensureFolder(parent)
	end
end

local function define(name, provider, kind)
	InhalerExecutor.define(name, provider, kind)
end

define('readfile', function(context)
	return function(path)
		path = normalize(path)
		local content = Files[path]
		if content == nil then
			error('Inhaler_Executor: no such file '..path, 2)
		end
		return content
	end
end)

define('writefile', function(context)
	return function(path, data)
		path = normalize(path)
		if path == '' then
			error('Inhaler_Executor: invalid path', 2)
		end
		ensureParent(path)
		Files[path] = tostring(data)
		return true
	end
end)

define('appendfile', function(context)
	return function(path, data)
		path = normalize(path)
		ensureParent(path)
		Files[path] = (Files[path] or '')..tostring(data)
		return true
	end
end)

define('listfiles', function(context)
	return function(directory)
		directory = normalize(directory)
		local prefix = directory == '' and '' or directory..'/'
		local seen, list = {}, {}

		for path in Files do
			if path:sub(1, #prefix) == prefix then
				local name = path:sub(#prefix + 1):match('^[^/]+')
				local child = prefix..(name or '')
				if name and not seen[child] then
					seen[child] = true
					list[#list + 1] = child
				end
			end
		end

		for path in Folders do
			if path ~= '' and path:sub(1, #prefix) == prefix then
				local name = path:sub(#prefix + 1):match('^[^/]+')
				local child = prefix..(name or '')
				if name and not seen[child] then
					seen[child] = true
					list[#list + 1] = child
				end
			end
		end

		table.sort(list)
		return list
	end
end)

define('isfile', function(context)
	return function(path)
		return Files[normalize(path)] ~= nil
	end
end)

define('isfolder', function(context)
	return function(path)
		return Folders[normalize(path)] == true
	end
end)

define('makefolder', function(context)
	return function(path)
		ensureFolder(path)
		return true
	end
end)

define('delfile', function(context)
	return function(path)
		path = normalize(path)
		if Files[path] == nil then return false end
		Files[path] = nil
		return true
	end
end)

define('delfolder', function(context)
	return function(path)
		path = normalize(path)
		if path == '' then return false end
		local prefix = path..'/'

		for file in Files do
			if file:sub(1, #prefix) == prefix then
				Files[file] = nil
			end
		end

		for folder in Folders do
			if folder == path or folder:sub(1, #prefix) == prefix then
				Folders[folder] = nil
			end
		end

		return true
	end
end)

define('loadfile', function(context)
	return function(path)
		path = normalize(path)
		local content = Files[path]
		if content == nil then
			return nil, 'Inhaler_Executor: no such file '..path
		end

		local loader = InhalerExecutor.native.loadstring or loadstring
		if type(loader) ~= 'function' then
			return nil, 'loadstring is not available'
		end

		local fn, err = loader(content, '='..path)
		if not fn then return nil, err end

		return function(...)
			if setfenv then
				pcall(setfenv, fn, context.env)
			end
			return pcall(fn, ...)
		end
	end
end)

define('dofile', function(context)
	return function(path)
		path = normalize(path)
		local content = Files[path]
		if content == nil then
			error('Inhaler_Executor: no such file '..path, 2)
		end
		return InhalerExecutor.run(content, '='..path, {env = context.env})
	end
end)

define('getcustomasset', function(context)
	return function(path)
		path = normalize(path)
		return 'rbxasset://'..path
	end
end)
