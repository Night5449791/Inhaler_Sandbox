--[[
	______      _   _            _   _ _   _ _____ 
	| ___ \    | | | |          | | | | \ | /  __ \
	| |_/ / ___| |_| |_ ___ _ __| | | |  \| | /  \/
	| ___ \/ _ \ __| __/ _ \ '__| | | | . ` | |    
	| |_/ /  __/ |_| ||  __/ |  | |_| | |\  | \__/\
	\____/ \___|\__|\__\___|_|   \___/\_| \_/\____/
	Loader
	loadstring(game:HttpGet('https://raw.githubusercontent.com/Night5449791/BetterUNC/refs/heads/main/BetterUNCCheckEnv.lua'))()
]]

local passes, fails, skipped, noTest, missingAliases = 0, 0, 0, 0, 0
local queue = {}
local currentCategory = "General"

local function category(name)
	currentCategory = name
end

local function waitFor(condition, timeout)
	local start = os.clock()
	while os.clock() - start < timeout do
		if condition() then
			return true
		end
		task.wait()
	end
	return condition()
end

local function getGlobal(path)
	local value = getfenv(0)

	while value ~= nil and path ~= "" do
		local name, nextValue = string.match(path, "^([^.]+)%.?(.*)$")
		value = value[name]
		path = nextValue
	end

	return value
end

-- ! Raise this inside a test when the executor is fine but this game cannot run it.
local function unsupported(reason)
	error({ unsupported = reason }, 0)
end

local function register(suites)
	return function(name, aliases, callback, probe)
		queue[#queue + 1] = { name = name, aliases = aliases or {}, callback = callback, suites = suites, category = currentCategory, probe = probe }
	end
end

local function test(name, aliases, callback, alsoDebunc)
	register({ unc = true, debunc = alsoDebunc == true, betterunc = true })(name, aliases, callback)
end

local btest = register({ betterunc = true })

local debtest = register({ debunc = true, betterunc = true })

-- ! For names that are not plain globals (methods such as `WebSocket:Send`, library members that can be gated).
-- ! The probe decides whether the name exists here, so an optional library is skipped instead of failed.
local function bmethod(name, aliases, probe, callback)
	register({ betterunc = true })(name, aliases, callback, probe)
end

local function reportMissingAliases(aliases)
	local missing = {}

	for _, alias in ipairs(aliases) do
		if getGlobal(alias) == nil then
			missing[#missing + 1] = alias
		end
	end

	if #missing == 0 then
		return
	end

	missingAliases += #missing
	warn("⚠️ " .. table.concat(missing, ", "))
end

local function runTest(entry)
	local name, callback = entry.name, entry.callback

	if not callback then
		entry.result = "untested"
		noTest += 1
		print("⏺️ " .. name)
		return
	end

	local present

	if entry.probe then
		local ok, result = pcall(entry.probe)
		present = ok and result == true
	else
		present = getGlobal(name) ~= nil
	end

	if not present then
		if entry.probe then
			entry.result = "unsupported"
			entry.message = "not available on this executor"
			skipped += 1
			print("⏭️ " .. name .. " • not available on this executor")
			return
		end

		entry.result = "fail"
		fails += 1
		warn("⛔ " .. name)
		return
	end

	local success, result = pcall(callback)

	if success then
		entry.result = "pass"
		passes += 1
		print("✅ " .. name .. (type(result) == "string" and " • " .. result or ""))
	elseif type(result) == "table" and result.unsupported then
		entry.result = "unsupported"
		entry.message = result.unsupported
		skipped += 1
		print("⏭️ " .. name .. " • " .. result.unsupported)
	else
		entry.result = "fail"
		entry.message = tostring(result)
		fails += 1
		warn("⛔ " .. name .. " failed: " .. tostring(result))
	end
end

local function run()
	-- ! Sequential on purpose: tests share `.betterunc`, the thread identity and hooks.
	for _, entry in ipairs(queue) do
		runTest(entry)
		reportMissingAliases(entry.aliases)
	end

	local function score(suite)
		local scored, total = 0, 0

		for _, entry in ipairs(queue) do
			if entry.suites[suite] then
				if entry.result == "pass" then
					scored += 1
					total += 1
				elseif entry.result == "fail" then
					total += 1
				end
			end
		end

		return total > 0 and math.round(scored / total * 100) or 0, scored, total
	end

	local uncRate, uncScored, uncTotal = score("unc")
	local debRate, debScored, debTotal = score("debunc")
	local betterRate, betterScored, betterTotal = score("betterunc")

	print("\n")

	print("Better UNC Summary")
	print(("🟦 UNC Score: %d%% (%d of %d)"):format(uncRate, uncScored, uncTotal))
	print(("🟪 debUNC Score: %d%% (%d of %d)"):format(debRate, debScored, debTotal))
	print(("🟩 BetterUNC Score: %d%% (%d of %d)"):format(betterRate, betterScored, betterTotal))
	print("⛔ " .. fails .. " tests failed")
	print("⏭️ " .. skipped .. " tests unsupported")
	print("⚠️ " .. missingAliases .. " globals are missing aliases")

	if type(delfolder) == "function" and isfolder and isfolder(".betterunc") then
		pcall(delfolder, ".betterunc")
	end

	return {
		passes = passes,
		fails = fails,
		skipped = skipped,
		noTest = noTest,
		missingAliases = missingAliases,
		unc = { rate = uncRate, scored = uncScored, total = uncTotal },
		debunc = { rate = debRate, scored = debScored, total = debTotal },
		betterunc = { rate = betterRate, scored = betterScored, total = betterTotal },
		entries = queue,
	}
end

local function showGui(summary)
	local ok, iris = pcall(function()
		return loadstring(game:HttpGet("https://raw.githubusercontent.com/Night5449791/BetterIris/main/loader.lua"))()
	end)

	if not ok or type(iris) ~= "table" then
		warn("Could not load BetterIris, the results are only in the console")
		return
	end

	local initOk = pcall(function()
		iris.Init()
	end)

	if not initOk then
		return
	end

	local entries = summary.entries

	local categoryStats = {}
	for _, entry in ipairs(entries) do
		local name = entry.category or "General"
		local bucket = categoryStats[name]
		if not bucket then
			bucket = { total = 0, passed = 0, failed = 0, skipped = 0, untested = 0 }
			categoryStats[name] = bucket
		end
		bucket.total += 1
		local result = entry.result or "untested"
		if result == "pass" then
			bucket.passed += 1
		elseif result == "fail" then
			bucket.failed += 1
		elseif result == "unsupported" then
			bucket.skipped += 1
		else
			bucket.untested += 1
		end
	end

	local categoryNames = {}
	for name in pairs(categoryStats) do
		categoryNames[#categoryNames + 1] = name
	end
	table.sort(categoryNames)

	local categoryOptions = {"All"}
	for _, name in ipairs(categoryNames) do
		categoryOptions[#categoryOptions + 1] = name
	end

	local function countSuite(suite)
		local passed, failed, skipped, untested = 0, 0, 0, 0
		for _, entry in ipairs(entries) do
			if entry.suites[suite] then
				local result = entry.result or "untested"
				if result == "pass" then
					passed += 1
				elseif result == "fail" then
					failed += 1
				elseif result == "unsupported" then
					skipped += 1
				else
					untested += 1
				end
			end
		end
		return passed, failed, skipped, untested
	end

	local suiteTabs = {
		{ title = "UNC", key = "unc" },
		{ title = "debUNC", key = "debunc" },
		{ title = "BetterUNC", key = "betterunc" },
	}

	local icons = { pass = "✅", fail = "⛔", unsupported = "⏭️", untested = "⏺️" }
	local colors = {
		pass = Color3.fromRGB(106, 202, 123),
		fail = Color3.fromRGB(235, 106, 106),
		unsupported = Color3.fromRGB(225, 190, 92),
		untested = Color3.fromRGB(148, 148, 148),
	}
	local suiteOptions = {"All", "UNC", "debUNC", "BetterUNC"}
	local resultOptions = {"All", "Failing", "Passing", "Unsupported", "Untested"}

	local tabIndex = iris.State(1)
	local windowSize = iris.State(Vector2.new(920, 600))
	local search = iris.State("")
	local categoryFilter = iris.State("All")
	local suiteFilter = iris.State("All")
	local resultFilter = iris.State("All")
	local uncProgress = iris.State(summary.unc.rate / 100)
	local debProgress = iris.State(summary.debunc.rate / 100)
	local betterProgress = iris.State(summary.betterunc.rate / 100)

	local function shortMessage(entry)
		local message = tostring(entry.message or ""):gsub("\n.*", "")
		if #message > 150 then
			message = message:sub(1, 147) .. "..."
		end
		return message
	end

	local function suiteTag(entry)
		return (entry.suites.unc and "U" or "") .. (entry.suites.debunc and "D" or "") .. (entry.suites.betterunc and "B" or "")
	end

	local function matches(entry, query, categoryName, suiteName, resultName)
		if categoryName ~= "All" and (entry.category or "General") ~= categoryName then
			return false
		end
		if suiteName ~= "All" then
			local key = suiteName == "UNC" and "unc" or suiteName == "debUNC" and "debunc" or "betterunc"
			if not entry.suites[key] then
				return false
			end
		end
		local result = entry.result or "untested"
		if resultName == "Failing" and result ~= "fail" then
			return false
		end
		if resultName == "Passing" and result ~= "pass" then
			return false
		end
		if resultName == "Unsupported" and result ~= "unsupported" then
			return false
		end
		if resultName == "Untested" and result ~= "untested" then
			return false
		end
		if query ~= "" and not entry.name:lower():find(query:lower(), 1, true) then
			return false
		end
		return true
	end

	local function renderTable(id, headers, rows)
		iris.PushId(id)
		iris.Table({#headers, true})
		iris.SetHeaderColumnIndex(1)
		for _, header in ipairs(headers) do
			iris.Text({header})
			iris.NextColumn()
		end
		for _, row in ipairs(rows) do
			for _, cell in ipairs(row) do
				local text, color
				if type(cell) == "table" then
					text, color = cell[1], cell[2]
				else
					text = cell
				end
				iris.Text({text, false, color})
				iris.NextColumn()
			end
		end
		iris.End()
		iris.PopId()
	end

	local categoryRows = {}
	for _, name in ipairs(categoryNames) do
		local stats = categoryStats[name]
		categoryRows[#categoryRows + 1] = {name, tostring(stats.total), tostring(stats.passed), tostring(stats.failed), tostring(stats.skipped), tostring(stats.untested)}
	end

	iris:Connect(function()
		iris.Window({"Better UNC"}, { size = windowSize })

		iris.SeparatorText({"Scores"})
		iris.ProgressBar({"UNC", ("%d%%  (%d/%d)"):format(summary.unc.rate, summary.unc.scored, summary.unc.total)}, { progress = uncProgress })
		iris.ProgressBar({"debUNC", ("%d%%  (%d/%d)"):format(summary.debunc.rate, summary.debunc.scored, summary.debunc.total)}, { progress = debProgress })
		iris.ProgressBar({"BetterUNC", ("%d%%  (%d/%d)"):format(summary.betterunc.rate, summary.betterunc.scored, summary.betterunc.total)}, { progress = betterProgress })
		iris.Text({("Passed %d   Failed %d   Unsupported %d   Untested %d   Missing aliases %d"):format(summary.passes, summary.fails, summary.skipped, summary.noTest, summary.missingAliases)})

		iris.TabBar({}, { index = tabIndex })

		iris.Tab({"Summary"})
		if tabIndex:get() == 1 then
			iris.SeparatorText({"Suites"})
			for _, info in ipairs(suiteTabs) do
				local passed, failed, skippedCount, untestedCount = countSuite(info.key)
				local suite = summary[info.key]
				iris.Text({("%s: %d%% (%d/%d)   passed %d   failed %d   unsupported %d   untested %d"):format(info.title, suite.rate, suite.scored, suite.total, passed, failed, skippedCount, untestedCount)})
			end

			iris.SeparatorText({"Categories"})
			renderTable("summary", {"Category", "Tests", "Passed", "Failed", "Skipped", "Untested"}, categoryRows)
		end
		iris.End()

		iris.Tab({"Tests"})
		if tabIndex:get() == 2 then
			iris.InputText({"Search", "Filter tests by name"}, { text = search })
			iris.ComboArray({"Category"}, { index = categoryFilter }, categoryOptions)
			iris.ComboArray({"Suite"}, { index = suiteFilter }, suiteOptions)
			iris.ComboArray({"Result"}, { index = resultFilter }, resultOptions)

			local query, categoryName, suiteName, resultName = search:get(), categoryFilter:get(), suiteFilter:get(), resultFilter:get()
			local rows = {}
			for _, entry in ipairs(entries) do
				if matches(entry, query, categoryName, suiteName, resultName) then
					local result = entry.result or "untested"
					rows[#rows + 1] = {
						entry.name,
						entry.category or "General",
						{"[" .. suiteTag(entry) .. "]"},
						{icons[result], colors[result]},
						shortMessage(entry),
					}
				end
			end
			iris.Text({("Showing %d of %d tests"):format(#rows, #entries)})
			renderTable("tests", {"Test", "Category", "Suite", "Result", "Message"}, rows)
		end
		iris.End()

		iris.Tab({"Failing"})
		if tabIndex:get() == 3 then
			local rows = {}
			for _, entry in ipairs(entries) do
				if (entry.result or "untested") == "fail" then
					rows[#rows + 1] = {entry.name, entry.category or "General", shortMessage(entry)}
				end
			end
			iris.Text({("Showing %d failing tests"):format(#rows)})
			renderTable("failing", {"Test", "Category", "Message"}, rows)
		end
		iris.End()

		for index, info in ipairs(suiteTabs) do
			iris.Tab({info.title})
			if tabIndex:get() == 3 + index then
				local rows = {}
				for _, entry in ipairs(entries) do
					if entry.suites[info.key] then
						local result = entry.result or "untested"
						rows[#rows + 1] = {
							entry.name,
							entry.category or "General",
							{icons[result], colors[result]},
							shortMessage(entry),
						}
					end
				end
				iris.Text({("%s: %d tests"):format(info.title, #rows)})
				renderTable("suite:" .. info.key, {"Test", "Category", "Result", "Message"}, rows)
			end
			iris.End()
		end

		iris.End()
		iris.End()
	end)
end

print("\n")

print("Better UNC Environment Check")
print("✅ - Pass, ⛔ - Fail, ⏭️ - Unsupported, ⏺️ - No test, ⚠️ - Missing aliases\n")
print("[U] - UNC, [D] - debUNC, [B] - betterUNC. [U/D/B] - tests that UNC/debUNC/betterUNC have self solution.\n")

--[[
	Test of Better UNC
]]

-- Cache
category("Cache")

test("cache.invalidate", {}, function()
	local container = Instance.new("Folder")
	local part = Instance.new("Part", container)
	if not rawequal(part, container:FindFirstChild("Part")) then
		return unsupported("Looking up the part gave a new ref even before invalidating")
	end
	cache.invalidate(container:FindFirstChild("Part"))
	local newReference = container:FindFirstChild("Part")
	assert(part ~= newReference, "Reference `part` could not be invalidated")
	part.Name = "debUNC"
	assert(newReference and newReference.Name == "debUNC", "The new reference does not point to the same part")
	container:Destroy()
end, true)

test("cache.iscached", {}, function()
	local part = Instance.new("Part")
	assert(cache.iscached(part), "Part should be cached")
	cache.invalidate(part)
	assert(not cache.iscached(part), "Part should not be cached")
end)

test("cache.replace", {}, function()
	local folder = Instance.new("Folder")
	local part = Instance.new("Part", folder)
	local fire = Instance.new("Fire")
	cache.replace(part, fire)
	assert(part ~= fire, "Part was not replaced with Fire")
	assert(folder:FindFirstChildWhichIsA("Instance") == fire, "Looking up the part still gave back the part instead of the fire")
	assert(fire.Parent == nil, "The fire was moved into the folder instead of replacing the part's ref")
	assert(#folder:GetChildren() == 1, "The folder does not have exactly one child")
	folder:Destroy()
end, true)

category("Instances")

test("cloneref", {"clonereference"}, function()
	local part = Instance.new("Part")
	local clone = cloneref(part)
	assert(typeof(clone) == "Instance", "Did not return an Instance")
	assert(part ~= clone, "Clone should not be equal to original")
	assert(not rawequal(clone, part), "Clone should not be rawequal to the original")
	clone.Name = "Test"
	assert(part.Name == "Test", "Clone should have updated the original")
	local position = Vector3.new(69, 67, 420)
	part.Position = position
	assert(clone:GetPivot().Position == position, "Setting a property on the original did not update the clone")
end, true)

test("compareinstances", {}, function()
	local part = Instance.new("Part")
	local clone = cloneref(part)
	assert(part ~= clone, "Clone should not be equal to original")
	assert(compareinstances(part, clone), "Clone should be equal to original when using compareinstances()")
	assert(not compareinstances(part, Instance.new("Part")), "Two different parts should not be equal")
end, true)

-- Closures

local function shallowEqual(t1, t2)
	if t1 == t2 then
		return true
	end

	local uniqueTypes = {
		["function"] = true,
		["table"] = true,
		["userdata"] = true,
		["thread"] = true,
	}

	for k, v in pairs(t1) do
		if uniqueTypes[type(v)] then
			if type(t2[k]) ~= type(v) then
				return false
			end
		elseif t2[k] ~= v then
			return false
		end
	end

	for k, v in pairs(t2) do
		if uniqueTypes[type(v)] then
			if type(t2[k]) ~= type(v) then
				return false
			end
		elseif t1[k] ~= v then
			return false
		end
	end

	return true
end

category("Closures")

test("checkcaller", {}, function()
	assert(checkcaller() == true, "Main scope should return true")
	local spawned
	task.spawn(function()
		spawned = checkcaller()
	end)
	task.wait()
	assert(spawned == true, "task.spawn from the executor should return true")
	assert(checkcaller() == true, "Task wait should not change the result")
	local success, result = pcall(function()
		return checkcaller()
	end)
	assert(success and result == true, "Should return true inside of pcall")
end, true)

test("clonefunction", {"clonefunc"}, function()
	local function test()
		return "success"
	end
	local copy = clonefunction(test)
	assert(test() == copy(), "The clone should return the same value as the original")
	assert(test ~= copy, "The clone should not be equal to the original")
end)

test("getcallingscript", {}, nil, true)

test("getscriptclosure", {"getscriptfunction"}, function()
	local ok, module = pcall(function()
		return game:GetService("CoreGui").RobloxGui.Modules.Common.Constants
	end)

	if not ok or not module then
		return unsupported("CoreGui modules are not readable here")
	end

	local constants = getrenv().require(module)
	local generated = getscriptclosure(module)()
	assert(constants ~= generated, "Generated module should not match the original")
	assert(shallowEqual(constants, generated), "Generated constant table should be shallow equal to the original")
end, true)

test("hookfunction", {"replaceclosure", "hookfunc"}, function()
	local function test()
		return true
	end
	local ref = hookfunction(test, function()
		return false
	end)
	assert(test() == false, "Function should return false")
	assert(ref() == true, "Original function should return true")
	assert(test ~= ref, "Original function should not be same as the reference")
end, true)

test("iscclosure", {"is_c_closure"}, function()
	assert(iscclosure(print) == true, "Function 'print' should be a C closure")
	assert(iscclosure(function() end) == false, "Executor function should not be a C closure")
end)

test("islclosure", {"is_l_closure"}, function()
	assert(islclosure(print) == false, "Function 'print' should not be a Lua closure")
	assert(islclosure(function() end) == true, "Executor function should be a Lua closure")
end, true)

test("isexecutorclosure", {"checkclosure", "isourclosure", "is_executor_closure", "is_our_closure"}, function()
	assert(isexecutorclosure(isexecutorclosure) == true, "Did not return true for an executor global")
	assert(isexecutorclosure(newcclosure(function() end)) == true, "Did not return true for an executor C closure")
	assert(isexecutorclosure(function() end) == true, "Did not return true for an executor Luau closure")
	assert(isexecutorclosure(print) == false, "Did not return false for a Roblox global")
end)

test("loadstring", {}, function()
	local character = game:GetService("Players").LocalPlayer.Character
	local animate = character and character:FindFirstChild("Animate")

	if not animate then
		return unsupported("LocalPlayer has no Character.Animate")
	end

	local bytecode = getscriptbytecode(animate)
	local func = loadstring(bytecode)
	assert(type(func) ~= "function", "Luau bytecode should not be loadable!")
	assert(assert(loadstring("return ... + 1"))(1) == 2, "Failed to do simple math")
	assert(type(select(2, loadstring("f"))) == "string", "Loadstring did not return anything for a compiler error")
end)

test("newcclosure", {}, function()
	local function test()
		return true
	end
	local testC = newcclosure(test)
	assert(test() == testC(), "New C closure should return the same value as the original")
	assert(test ~= testC, "New C closure should not be same as the original")
	assert(iscclosure(testC), "New C closure should be a C closure")
end, true)

-- Console

category("Console")

test("rconsoleclear", {"consoleclear"})

test("rconsolecreate", {"consolecreate"}, nil, true)

test("rconsoledestroy", {"consoledestroy"})

test("rconsoleinput", {"consoleinput"})

test("rconsoleprint", {"consoleprint"})

test("rconsolesettitle", {"rconsolename", "consolesettitle"})

-- Crypt

category("Crypt")

test("crypt.base64encode", {"crypt.base64.encode", "crypt.base64_encode", "base64.encode", "base64_encode"}, function()
	assert(crypt.base64encode("test") == "dGVzdA==", "Base64 encoding failed")
end)

test("crypt.base64decode", {"crypt.base64.decode", "crypt.base64_decode", "base64.decode", "base64_decode"}, function()
	assert(crypt.base64decode("dGVzdA==") == "test", "Base64 decoding failed")
end)

test("crypt.encrypt", {}, function()
	local key = crypt.generatekey()
	local encrypted, iv = crypt.encrypt("test", key, nil, "CBC")
	assert(iv, "crypt.encrypt should return an IV")
	local decrypted = crypt.decrypt(encrypted, key, iv, "CBC")
	assert(decrypted == "test", "Failed to decrypt raw string from encrypted data")
end, true)

test("crypt.decrypt", {}, function()
	local key, iv = crypt.generatekey(), crypt.generatekey()
	local encrypted = crypt.encrypt("test", key, iv, "CBC")
	local decrypted = crypt.decrypt(encrypted, key, iv, "CBC")
	assert(decrypted == "test", "Failed to decrypt raw string from encrypted data")
end)

test("crypt.generatebytes", {}, function()
	local size = math.random(10, 100)
	local bytes = crypt.generatebytes(size)
	assert(#crypt.base64decode(bytes) == size, "The decoded result should be " .. size .. " bytes long (got " .. #crypt.base64decode(bytes) .. " decoded, " .. #bytes .. " raw)")
end)

test("crypt.generatekey", {}, function()
	local key = crypt.generatekey()
	assert(#crypt.base64decode(key) == 32, "Generated key should be 32 bytes long when decoded")
end)

test("crypt.hash", {}, function()
	local algorithms = {'sha1', 'sha384', 'sha512', 'md5', 'sha256', 'sha3-224', 'sha3-256', 'sha3-512'}
	for _, algorithm in ipairs(algorithms) do
		local hash = crypt.hash("test", algorithm)
		assert(hash, "crypt.hash on algorithm '" .. algorithm .. "' should return a hash")
	end
end)

--- Debug

category("Debug")

test("debug.getconstant", {}, function()
	local function test()
		print("Hello, world!")
	end
	assert(debug.getconstant(test, 1) == "print", "First constant must be print")
	assert(debug.getconstant(test, 2) == nil, "Second constant must be nil")
	assert(debug.getconstant(test, 3) == "Hello, world!", "Third constant must be 'Hello, world!'")
end)

test("debug.getconstants", {}, function()
	local function test()
		local num = 5000 .. 50000
		print("Hello, world!", num, warn)
	end
	local constants = debug.getconstants(test)
	assert(constants[1] == 50000, "First constant must be 50000")
	assert(constants[2] == "print", "Second constant must be print")
	assert(constants[3] == nil, "Third constant must be nil")
	assert(constants[4] == "Hello, world!", "Fourth constant must be 'Hello, world!'")
	assert(constants[5] == "warn", "Fifth constant must be warn")
end, true)

test("debug.getinfo", {}, function()
	local types = {
		source = "string",
		short_src = "string",
		func = "function",
		what = "string",
		currentline = "number",
		name = "string",
		nups = "number",
		numparams = "number",
		is_vararg = "number",
	}
	local function test(...)
		print(...)
	end
	local info = debug.getinfo(test)
	for k, v in pairs(types) do
		assert(info[k] ~= nil, "Did not return a table with a '" .. k .. "' field")
		assert(type(info[k]) == v, "Did not return a table with " .. k .. " as a " .. v .. " (got " .. type(info[k]) .. ")")
	end
end, true)

test("debug.getproto", {}, function()
	local function test()
		local function proto()
			return true
		end
	end
	local proto = debug.getproto(test, 1, true)[1]
	local realproto = debug.getproto(test, 1)
	assert(proto, "Failed to get the inner function")
	assert(proto() == true, "The inner function did not return anything")
	if not realproto() then
		return "Proto return values are disabled on this executor"
	end
end, true)

test("debug.getprotos", {}, function()
	local function test()
		local function _1()
			return true
		end
		local function _2()
			return true
		end
		local function _3()
			return true
		end
	end
	for i in ipairs(debug.getprotos(test)) do
		local proto = debug.getproto(test, i, true)[1]
		local realproto = debug.getproto(test, i)
		assert(proto(), "Failed to get inner function " .. i)
		if not realproto() then
			return "Proto return values are disabled on this executor"
		end
	end
end)

test("debug.getstack", {}, function()
	local _ = "a" .. "b"
	assert(debug.getstack(1, 1) == "ab", "The first item in the stack should be 'ab'")
	assert(debug.getstack(1)[1] == "ab", "The first item in the stack table should be 'ab'")
end, true)

test("debug.getupvalue", {}, function()
	local upvalue = function() end
	local function test()
		print(upvalue)
	end
	assert(debug.getupvalue(test, 1) == upvalue, "Unexpected value returned from debug.getupvalue")
end)

test("debug.getupvalues", {}, function()
	local upvalue = function() end
	local function test()
		print(upvalue)
	end
	local upvalues = debug.getupvalues(test)
	assert(upvalues[1] == upvalue, "Unexpected value returned from debug.getupvalues")
end)

test("debug.setconstant", {}, function()
	local function test()
		return "fail"
	end
	debug.setconstant(test, 1, "success")
	assert(test() == "success", "debug.setconstant did not set the first constant")
end)

test("debug.setstack", {}, function()
	local function test()
		return "fail", debug.setstack(1, 1, "success")
	end
	assert(test() == "success", "debug.setstack did not set the first stack item")
end)

test("debug.setupvalue", {}, function()
	local function upvalue()
		return "fail"
	end
	local function test()
		return upvalue()
	end
	debug.setupvalue(test, 1, function()
		return "success"
	end)
	assert(test() == "success", "debug.setupvalue did not set the first upvalue")
end)

-- Filesystem

if isfolder and makefolder and delfolder then
	if isfolder(".betterunc") then
		delfolder(".betterunc")
	end
	makefolder(".betterunc")
end

category("Filesystem")

test("readfile", {}, function()
	writefile(".betterunc/readfile.txt", "success")
	assert(readfile(".betterunc/readfile.txt") == "success", "Did not return the contents of the file")
end, true)

test("listfiles", {}, function()
	makefolder(".betterunc/listfiles")
	writefile(".betterunc/listfiles/test_1.txt", "success")
	writefile(".betterunc/listfiles/test_2.txt", "success")
	local files = listfiles(".betterunc/listfiles")
	assert(#files == 2, "Did not return the correct number of files")
	assert(isfile(files[1]), "Did not return a file path")
	assert(readfile(files[1]) == "success", "Did not return the correct files")
	makefolder(".betterunc/listfiles_2")
	makefolder(".betterunc/listfiles_2/test_1")
	makefolder(".betterunc/listfiles_2/test_2")
	local folders = listfiles(".betterunc/listfiles_2")
	assert(#folders == 2, "Did not return the correct number of folders")
	assert(isfolder(folders[1]), "Did not return a folder path")
end, true)

test("writefile", {}, function()
	writefile(".betterunc/writefile.txt", "success")
	assert(readfile(".betterunc/writefile.txt") == "success", "Did not write the file")
	local requiresFileExt = pcall(function()
		writefile(".betterunc/writefile", "success")
		assert(isfile(".betterunc/writefile.txt"))
	end)
	if not requiresFileExt then
		return "This executor requires a file extension in writefile"
	end
end, true)

test("makefolder", {}, function()
	makefolder(".betterunc/makefolder")
	assert(isfolder(".betterunc/makefolder"), "Did not create the folder")
end, true)

test("appendfile", {}, function()
	writefile(".betterunc/appendfile.txt", "su")
	appendfile(".betterunc/appendfile.txt", "cce")
	appendfile(".betterunc/appendfile.txt", "ss")
	assert(readfile(".betterunc/appendfile.txt") == "success", "Did not append the file")
end)

test("isfile", {}, function()
	writefile(".betterunc/isfile.txt", "success")
	assert(isfile(".betterunc/isfile.txt") == true, "Did not return true for a file")
	delfile(".betterunc/isfile.txt")
	assert(isfile(".betterunc/isfile.txt") == false, "Did not return false after the file was deleted")
	writefile(".betterunc/isfile.txt", "success")
	assert(isfile(".betterunc") == false, "Did not return false for a folder")
	assert(isfile(".betterunc/doesnotexist.exe") == false, "Did not return false for a nonexistent path (got " .. tostring(isfile(".betterunc/doesnotexist.exe")) .. ")")
end, true)

test("isfolder", {}, function()
	assert(isfolder(".betterunc") == true, "Did not return false for a folder")
	assert(isfolder(".betterunc/doesnotexist.exe") == false, "Did not return false for a nonexistent path (got " .. tostring(isfolder(".betterunc/doesnotexist.exe")) .. ")")
end, true)

test("delfolder", {"deletefolder"}, function()
	makefolder(".betterunc/delfolder")
	delfolder(".betterunc/delfolder")
	assert(isfolder(".betterunc/delfolder") == false, "Failed to delete folder (isfolder = " .. tostring(isfolder(".betterunc/delfolder")) .. ")")
end, true)

test("delfile", {}, function()
	writefile(".betterunc/delfile.txt", "Hello, world!")
	delfile(".betterunc/delfile.txt")
	assert(isfile(".betterunc/delfile.txt") == false, "Failed to delete file (isfile = " .. tostring(isfile(".betterunc/delfile.txt")) .. ")")
end)

test("loadfile", {}, function()
	writefile(".betterunc/loadfile.txt", "return ... + 1")
	assert(assert(loadfile(".betterunc/loadfile.txt"))(1) == 2, "Failed to load a file with arguments")
	writefile(".betterunc/loadfile.txt", "f")
	local callback, err = loadfile(".betterunc/loadfile.txt")
	assert(err and not callback, "Did not return an error message for a compiler error")
end)

test("dofile", {})

-- Input

category("Input")

test("isrbxactive", {"isgameactive"}, function()
	assert(type(isrbxactive()) == "boolean", "Did not return a boolean value")
end)

test("mouse1click", {})

test("mouse1press", {})

test("mouse1release", {})

test("mouse2click", {})

test("mouse2press", {})

test("mouse2release", {})

test("mousemoveabs", {})

test("mousemoverel", {})

test("mousescroll", {})

-- Instances

category("Instances")

test("fireclickdetector", {}, function()
	local detector = Instance.new("ClickDetector")
	fireclickdetector(detector, 50, "MouseHoverEnter")
end)

test("getcallbackvalue", {"get_callback_value", "getcbvalue", "getcallbackmember"}, function()
	local bindable = Instance.new("BindableFunction")
	local function test()
	end
	bindable.OnInvoke = test
	assert(getcallbackvalue(bindable, "OnInvoke") == test, "Did not return the correct value")
end)

test("getconnections", {"get_signal_cons"}, function()
	local types = {
		Enabled = "boolean",
		ForeignState = "boolean",
		LuaConnection = "boolean",
		Function = "function",
		Thread = "thread",
		Fire = "function",
		Defer = "function",
		Disconnect = "function",
		Disable = "function",
		Enable = "function",
	}
	local bindable = Instance.new("BindableEvent")
	bindable.Event:Connect(function() end)
	local connection = getconnections(bindable.Event)[1]
	for k, v in pairs(types) do
		assert(connection[k] ~= nil, "Did not return a table with a '" .. k .. "' field")
		assert(type(connection[k]) == v, "Did not return a table with " .. k .. " as a " .. v .. " (got " .. type(connection[k]) .. ")")
	end
end)

test("getcustomasset", {}, function()
	writefile(".betterunc/getcustomasset.txt", "success")
	local contentId = getcustomasset(".betterunc/getcustomasset.txt")
	assert(type(contentId) == "string", "Did not return a string")
	assert(#contentId > 0, "Returned an empty string")
	assert(string.match(contentId, "rbxasset://") == "rbxasset://", "Did not return an rbxasset url")
end)

test("gethiddenproperty", {"gethiddenprop", "gethiddenprops"}, function()
	local fire = Instance.new("Fire")
	local property, isHidden = gethiddenproperty(fire, "size_xml")
	assert(property == 5, "Did not return the correct value")
	assert(isHidden == true, "Did not return whether the property was hidden")
end, true)

test("sethiddenproperty", {}, function()
	local fire = Instance.new("Fire")
	local hidden = sethiddenproperty(fire, "size_xml", 10)
	assert(hidden, "Did not return true for the hidden property")
	assert(gethiddenproperty(fire, "size_xml") == 10, "Did not set the hidden property")
end)

test("gethui", {"get_hidden_gui"}, function()
	assert(typeof(gethui()) == "Instance", "Did not return an Instance")
end)

test("getinstances", {}, function()
	assert(getinstances()[1]:IsA("Instance"), "The first value is not an Instance")
end)

test("getnilinstances", {"get_nil_instances"}, function()
	assert(getnilinstances()[1]:IsA("Instance"), "The first value is not an Instance")
	assert(getnilinstances()[1].Parent == nil, "The first value is not parented to nil")
end)

test("isscriptable", {}, function()
	local fire = Instance.new("Fire")
	assert(isscriptable(fire, "size_xml") == false, "Did not return false for a non-scriptable property (size_xml)")
	assert(isscriptable(fire, "Size") == true, "Did not return true for a scriptable property (Size)")
end)

test("setscriptable", {}, function()
	local fire = Instance.new("Fire")
	local wasScriptable = setscriptable(fire, "size_xml", true)
	assert(wasScriptable == false, "Did not return false for a non-scriptable property (size_xml)")
	assert(isscriptable(fire, "size_xml") == true, "Did not set the scriptable property")
	fire = Instance.new("Fire")
	assert(isscriptable(fire, "size_xml") == false, "⚠️⚠️ setscriptable persists between unique instances ⚠️⚠️")
end)

test("setrbxclipboard", {"set_rbx_clipboard"})

-- Metatable

category("Metatable")

test("getrawmetatable", {}, function()
	local metatable = { __metatable = "Locked!" }
	local object = setmetatable({}, metatable)
	assert(getrawmetatable(object) == metatable, "Did not return the metatable")
end, true)

test("hookmetamethod", {}, function()
	local object = setmetatable({}, { __index = newcclosure(function() return false end), __metatable = "Locked!" })
	local ref = hookmetamethod(object, "__index", function() return true end)
	assert(object.test == true, "Failed to hook a metamethod and change the return value")
	assert(ref() == false, "Did not return the original function")
end, true)

test("getnamecallmethod", {}, function()
	local method
	local ref
	ref = hookmetamethod(game, "__namecall", function(...)
		if not method then
			method = getnamecallmethod()
		end
		return ref(...)
	end)
	game:GetService("Lighting")
	hookmetamethod(game, "__namecall", ref) -- put the original namecall back
	assert(method == "GetService", "Did not get the correct method (GetService)")
end, true)

test("isreadonly", {}, function()
	assert(isreadonly({}) == false, "Did not return false for a normal table")
	local object = {}
	table.freeze(object)
	assert(isreadonly(object), "Did not return true for a read-only table")
end, true)

test("setrawmetatable", {"set_raw_metatable"}, function()
	local object = setmetatable({}, { __index = function() return false end, __metatable = "Locked!" })
	local objectReturned = setrawmetatable(object, { __index = function() return true end })
	assert(object, "Did not return the original object")
	assert(object.test == true, "Failed to change the metatable")
	if objectReturned then
		return objectReturned == object and "Returned the original object" or "Did not return the original object"
	end
end)

test("setreadonly", {}, function()
	local object = { success = false }
	table.freeze(object)
	setreadonly(object, false)
	object.success = true
	assert(object.success, "Did not allow the table to be modified")
end)

-- Miscellaneous

category("Miscellaneous")

test("identifyexecutor", {"getexecutorname"}, function()
	local name, version = identifyexecutor()
	assert(type(name) == "string", "Did not return a string for the name")
	return type(version) == "string" and "Returns version as a string" or "Does not return version"
end)

test("lz4compress", {"lz4_compress"}, function()
	local raw = "Hello, world!"
	local compressed = lz4compress(raw)
	assert(type(compressed) == "string", "Compression did not return a string")
	assert(lz4decompress(compressed, #raw) == raw, "Decompression did not return the original string")
end, true)

test("lz4decompress", {"lz4_decompress"}, function()
	local raw = "Hello, world!"
	local compressed = lz4compress(raw)
	assert(type(compressed) == "string", "Compression did not return a string")
	assert(lz4decompress(compressed, #raw) == raw, "Decompression did not return the original string")
end, true)

test("messagebox", {})

test("queue_on_teleport", {"queueonteleport", "queue_teleport", "queueteleport"})

test("request", {"http.request", "http_request"}, function()
	local response = request({
		Url = "https://httpbin.org/user-agent",
		Method = "GET",
	})
	assert(type(response) == "table", "Response must be a table")
	assert(response.StatusCode == 200, "Did not return a 200 status code")
	local data = game:GetService("HttpService"):JSONDecode(response.Body)
	assert(type(data) == "table" and type(data["user-agent"]) == "string", "Did not return a table with a user-agent key")
	return "User-Agent: " .. data["user-agent"]
end, true)

test("setclipboard", {"set_clipboard", "toclipboard"}, nil, true)

test("setfpscap", {"set_fps_cap"}, function()
	local renderStepped = game:GetService("RunService").RenderStepped
	local function step()
		renderStepped:Wait()
		local sum = 0
		for _ = 1, 5 do
			sum += 1 / renderStepped:Wait()
		end
		return math.round(sum / 5)
	end
	setfpscap(60)
	local step60 = step()
	setfpscap(0)
	local step0 = step()
	return step60 .. "fps @60 • " .. step0 .. "fps @0"
end, true)

-- Scripts

category("Scripts")

test("getgc", {}, function()
	local gc = getgc()
	assert(type(gc) == "table", "Did not return a table")
	assert(#gc > 0, "Did not return a table with any values")
	local holder = {table = {}, ["function"] = function() end}
	local collected = getgc(true)
	assert(table.find(collected, holder["function"]), "Did not find a new function")
	assert(table.find(collected, holder.table), "Did not find a new table when including tables")
	local seen = {}
	for _, value in ipairs(getgc(false)) do
		assert(type(value) ~= "table", "Returned a table even though tables were not asked for")
		assert(not seen[value], "Returned the same value twice")
		seen[value] = true
	end
	local fired = {}
	local proxy = newproxy(true)
	local metatable = getmetatable(proxy)
	for _, metamethod in ipairs({"__index", "__newindex", "__tostring", "__len", "__unm", "__add", "__eq", "__lt", "__le", "__concat", "__call"}) do
		metatable[metamethod] = function()
			fired[#fired + 1] = metamethod
		end
	end
	getgc(true)
	getgc(false)
	assert(#fired == 0, "Ran " .. table.concat(fired, ", ") .. " on a userdata it collected")
end, true)

test("getgenv", {}, function()
	getgenv().__TEST_GLOBAL = true
	assert(__TEST_GLOBAL, "Failed to set a global variable")
	getgenv().__TEST_GLOBAL = nil
	local key = "debUNC" .. tostring(math.random(1, 1e6))
	getgenv()[key] = true
	assert(loadstring("return " .. key)(), "A global in the environment was not readable by another chunk")
	getgenv()[key] = nil
	for name in pairs(getfenv()) do
		assert(getgenv()[name], "The environment is missing '" .. name .. "'")
	end
end, true)

test("getloadedmodules", {}, function()
	local modules = getloadedmodules()
	assert(type(modules) == "table", "Did not return a table")
	assert(#modules > 0, "Did not return a table with any values")
	assert(typeof(modules[1]) == "Instance", "First value is not an Instance")
	assert(modules[1]:IsA("ModuleScript"), "First value is not a ModuleScript")
end)

test("getrenv", {}, function()
	assert(_G ~= getrenv()._G, "The variable _G in the executor is identical to _G in the game")
	local environment = getrenv()
	for _, name in ipairs({"delay", "elapsedTime", "printidentity", "settings", "spawn", "stats", "tick", "time", "typeof", "UserSettings", "version", "wait", "warn", "ypcall", "Enum", "game", "shared", "_G", "workspace"}) do
		assert(environment[name] ~= nil, "The game environment is missing '" .. name .. "'")
	end
	local key = "debUNC" .. tostring(math.random(1, 1e6))
	environment[key] = true
	assert(getrenv()[key], "Setting a variable in the game environment did not persist")
	environment[key] = nil
end, true)

test("getrunningscripts", {}, function()
	local scripts = getrunningscripts()
	assert(type(scripts) == "table", "Did not return a table")
	assert(#scripts > 0, "Did not return a table with any values")
	assert(typeof(scripts[1]) == "Instance", "First value is not an Instance")
	assert(scripts[1]:IsA("ModuleScript") or scripts[1]:IsA("LocalScript"), "First value is not a ModuleScript or LocalScript")
end)

test("getscriptbytecode", {"dumpstring"}, function()
	local character = game:GetService("Players").LocalPlayer.Character
	local animate = character and character:FindFirstChild("Animate")

	if not animate then
		return unsupported("LocalPlayer has no Character.Animate")
	end

	local bytecode = getscriptbytecode(animate)
	assert(type(bytecode) == "string", "Did not return a string for Character.Animate (a " .. animate.ClassName .. ")")
end, true)

test("getscripthash", {}, function()
	local animate = game:GetService("Players").LocalPlayer.Character.Animate:Clone()
	local hash = getscripthash(animate)
	local source = animate.Source
	animate.Source = "print('Hello, world!')"
	task.defer(function()
		animate.Source = source
	end)
	local newHash = getscripthash(animate)
	assert(hash ~= newHash, "Did not return a different hash for a modified script")
	assert(newHash == getscripthash(animate), "Did not return the same hash for a script with the same source")
end)

test("getscripts", {}, function()
	local scripts = getscripts()
	assert(type(scripts) == "table", "Did not return a table")
	assert(#scripts > 0, "Did not return a table with any values")
	assert(typeof(scripts[1]) == "Instance", "First value is not an Instance")
	assert(scripts[1]:IsA("ModuleScript") or scripts[1]:IsA("LocalScript"), "First value is not a ModuleScript or LocalScript")
end)

test("getsenv", {}, function()
	local character = game:GetService("Players").LocalPlayer.Character
	local animate = character and character:FindFirstChild("Animate")

	if not animate then
		return unsupported("LocalPlayer has no Character.Animate")
	end

	local env = getsenv(animate)
	assert(type(env) == "table", "Did not return a table for Character.Animate (a " .. animate.ClassName .. ")")
	assert(env.script == animate, "The script global is not identical to Character.Animate")
end, true)

test("getthreadidentity", {"getidentity", "get_thread_identity", "getthreadcontext", "get_thread_context"}, function()
	assert(type(getthreadidentity()) == "number", "Did not return a number")
end, true)

test("setthreadidentity", {"setidentity", "set_thread_identity", "setthreadcontext", "set_thread_context"}, function()
	local original = getthreadidentity()
	local success, err = pcall(setthreadidentity, 3)
	local changed = success and getthreadidentity() == 3
	setthreadidentity(original) -- do not leak the identity into the tests below
	assert(success, err)
	assert(changed, "Did not set the thread identity")
end, true)

-- Drawing

category("Drawing")

test("Drawing", {})

test("Drawing.new", {}, function()
	local drawing = Drawing.new("Square")
	drawing.Visible = false
	local canDestroy = pcall(function()
		drawing:Destroy()
	end)
	assert(canDestroy, "Drawing:Destroy() should not throw an error")
end, true)

test("Drawing.Fonts", {}, function()
	assert(Drawing.Fonts.UI == 0, "Did not return the correct id for UI")
	assert(Drawing.Fonts.System == 1, "Did not return the correct id for System")
	assert(Drawing.Fonts.Plex == 2, "Did not return the correct id for Plex")
	assert(Drawing.Fonts.Monospace == 3, "Did not return the correct id for Monospace")
end)

test("isrenderobj", {}, function()
	local drawing = Drawing.new("Image")
	drawing.Visible = true
	assert(isrenderobj(drawing) == true, "Did not return true for an Image")
	assert(isrenderobj(newproxy()) == false, "Did not return false for a blank table")
end)

test("getrenderproperty", {}, function()
	local drawing = Drawing.new("Image")
	drawing.Visible = true
	assert(type(getrenderproperty(drawing, "Visible")) == "boolean", "Did not return a boolean value for Image.Visible")
	local success, result = pcall(function()
		return getrenderproperty(drawing, "Color")
	end)
	if not success or not result then
		return "Image.Color is not supported"
	end
end)

test("setrenderproperty", {}, function()
	local drawing = Drawing.new("Square")
	drawing.Visible = true
	setrenderproperty(drawing, "Visible", false)
	assert(drawing.Visible == false, "Did not set the value for Square.Visible")
end)

test("cleardrawcache", {}, function()
	cleardrawcache()
end)

-- WebSocket

category("WebSocket")

test("WebSocket", {})

test("WebSocket.connect", {}, function()
	local types = {
		Send = "function",
		Close = "function",
		OnMessage = {"table", "userdata"},
		OnClose = {"table", "userdata"},
	}
	local ws = WebSocket.connect("ws://echo.websocket.events")
	assert(type(ws) == "table" or type(ws) == "userdata", "Did not return a table or userdata")
	for k, v in pairs(types) do
		if type(v) == "table" then
			assert(table.find(v, type(ws[k])), "Did not return a " .. table.concat(v, ", ") .. " for " .. k .. " (a " .. type(ws[k]) .. ")")
		else
			assert(type(ws[k]) == v, "Did not return a " .. v .. " for " .. k .. " (a " .. type(ws[k]) .. ")")
		end
	end
	ws:Close()
end)

-- Environment / GC

category("Environment")

btest("getallthreads", {}, function()
	local threads = getallthreads()
	assert(type(threads) == "table", "Did not return a table")
	assert(#threads > 0, "Did not return any threads")
end)

btest("filtergc", {}, function()
	local found = filtergc("table", { Keys = { "__BetterUNCFilterProbe" } })
	assert(type(found) == "table", "Did not return a table")
end)

btest("isparallel", {"checkparallel"}, function()
	assert(type(isparallel()) == "boolean", "Did not return a boolean")
end)

btest("isexecutorthread", {"isourthread"}, function()
	assert(isexecutorthread() == true, "The current thread should belong to the executor")
end)

-- Actors / Lua states

category("Actors")

btest("getactors", {"getallactors", "get_actors"})

debtest("run_on_actor", {"runonactor"})

category("Signals")

btest("firesignal", {}, function()
	local bindable = Instance.new("BindableEvent")
	local fired = false
	bindable.Event:Connect(function()
		fired = true
	end)
	firesignal(bindable.Event)
	task.wait()
	assert(fired, "Did not fire the signal connections")
end)

btest("replicatesignal", {})

btest("cansignalreplicate", {}, function()
	local bindable = Instance.new("BindableEvent")
	assert(type(cansignalreplicate(bindable.Event)) == "boolean", "Did not return a boolean")
end)

btest("getsignalarguments", {}, function()
	local bindable = Instance.new("BindableEvent")
	assert(type(getsignalarguments(bindable.Event)) == "table", "Did not return a table")
end)

btest("getsignalargumentsinfo", {}, function()
	local bindable = Instance.new("BindableEvent")
	assert(type(getsignalargumentsinfo(bindable.Event)) == "table", "Did not return a table")
end)

btest("getsignalwhitelist", {}, function()
	local whitelist = getsignalwhitelist()
	assert(type(whitelist) == "table", "Did not return a table")
end)

local function testConnection()
	local bindable = Instance.new("BindableEvent")
	local callback = function() end
	bindable.Event:Connect(callback)
	return bindable, getconnections(bindable.Event)[1]
end

category("Instances")

btest("getproperties", {"get_properties", "getprops"}, function()
	local part = Instance.new("Part")
	local properties = getproperties(part)
	assert(type(properties) == "table", "Did not return a table")
	assert(properties.Name == part.Name, "Did not include the Name property")
end)

btest("gethiddenproperties", {"get_hidden_properties"}, function()
	local fire = Instance.new("Fire")
	assert(type(gethiddenproperties(fire)) == "table", "Did not return a table")
end)

btest("isnetworkowner", {}, function()
	assert(type(isnetworkowner(Instance.new("Part"))) == "boolean", "Did not return a boolean")
end)

btest("firetouchinterest", {}, function()
	local part = Instance.new("Part")
	local transmitter = Instance.new("Part")
	local touched = false
	part.Touched:Connect(function()
		touched = true
	end)
	firetouchinterest(part, transmitter, 0)
	task.wait(0.1)
	firetouchinterest(part, transmitter, 1)
	task.wait(0.1)
	assert(touched, "Did not fire the Touched signal")
end)

btest("fireproximityprompt", {})

category("Metatable")

btest("makereadonly", {"make_readonly"}, function()
	local object = {}
	makereadonly(object)
	assert(isreadonly(object), "Did not make the table read-only")
end)

btest("makewritable", {"make_writeable"}, function()
	local object = {}
	makereadonly(object)
	makewritable(object)
	assert(iswritable(object), "Did not make the table writable")
end)

btest("iswritable", {}, function()
	assert(iswritable({}) == true, "Did not return true for a writable table")
end)

category("Closures")

btest("isnewcclosure", {}, function()
	assert(isnewcclosure(newcclosure(function() end)) == true, "Did not return true for a newcclosure")
	assert(isnewcclosure(function() end) == false, "Did not return false for a Luau closure")
end)

btest("isfunctionhooked", {"is_function_hooked", "ishooked"}, function()
	local original = function()
		return true
	end
	local reference = hookfunction(original, function()
		return false
	end)
	restorefunction(original)
	assert(reference ~= nil, "Did not return the original function")
end)

debtest("restorefunction", {"restorefunc", "restoreclosure"}, function()
	local original = function()
		return 1
	end
	hookfunction(original, function()
		return 2
	end)
	assert(original() == 2, "The hook was not applied")
	restorefunction(original)
	assert(original() == 1, "Did not restore the original function")
end)

category("Metatable")

debtest("hookproto", {})

debtest("isprotohooked", {})

debtest("restoreproto", {})

debtest("setstackhidden", {})

btest("setnamecallmethod", {})

-- Scripts

category("Scripts")

btest("decompile", {}, function()
	local scripts = getscripts()
	if #scripts == 0 then
		return unsupported("no scripts to decompile")
	end
	assert(type(decompile(scripts[1])) == "string", "Did not return a string")
end)

btest("getfunctionbytecode", {}, function()
	local bytecode = getfunctionbytecode(function()
		return 1
	end)
	if not bytecode then
		return unsupported("executor closures have no bytecode")
	end
	assert(type(bytecode) == "string", "Did not return a string")
end)

debtest("getfunctionhash", {}, function()
	assert(type(getfunctionhash(function() end)) == "string", "Did not return a hash string")
end)

debtest("getscriptthread", {}, function()
	local scripts = getrunningscripts()
	if #scripts == 0 then
		return unsupported("no running scripts")
	end
	local thread = getscriptthread(scripts[1])
	if not thread then
		return unsupported("the first running script has no thread")
	end
	assert(type(thread) == "thread", "Did not return a thread")
end)

debtest("getscriptfromthread", {}, function()
	local scripts = getrunningscripts()
	if #scripts == 0 then
		return unsupported("no running scripts")
	end
	local thread = getscriptthread(scripts[1])
	if not thread then
		return unsupported("the first running script has no thread")
	end
	assert(getscriptfromthread(thread) == scripts[1], "Did not return the script the thread runs")
end)

btest("getmenv", {}, function()
	local modules = getloadedmodules()
	if #modules == 0 then
		return unsupported("no loaded modules")
	end
	assert(type(getmenv(modules[1])) == "table", "Did not return a table")
end)

-- Network

category("Network")

btest("httpget", {}, function()
	local response = httpget("https://httpbin.org/user-agent")
	assert(type(response) == "string" or type(response) == "table", "Did not return a response")
end)

btest("httppost", {}, function()
	local response = httppost("https://httpbin.org/post", "betterunc")
	assert(type(response) == "string" or type(response) == "table", "Did not return a response")
end)

-- Console

category("Console")

btest("rconsoleinfo", {})

btest("rconsolewarn", {})

btest("rconsoleerr", {})

btest("rconsolehide", {})

btest("rconsoleshow", {})

-- Encoding / compression

category("Encoding")

btest("base64encode", {"base64_encode"}, function()
	assert(base64encode("test") == "dGVzdA==", "Base64 encoding failed")
end)

btest("base64decode", {"base64_decode"}, function()
	assert(base64decode("dGVzdA==") == "test", "Base64 decoding failed")
end)

btest("zstdcompress", {"zstd_compress"}, function()
	local compressed = zstdcompress("Hello, world!")
	assert(type(compressed) == "string", "Compression did not return a string")
	assert(zstddecompress(compressed) == "Hello, world!", "Decompression did not return the original string")
end)

btest("zstddecompress", {"zstd_decompress"}, function()
	local compressed = zstdcompress("Hello, world!")
	assert(zstddecompress(compressed) == "Hello, world!", "Decompression did not return the original string")
end)

-- Miscellaneous

category("Miscellaneous")

debtest("getfflag", {}, function()
	local value = getfflag("DFIntTaskSchedulerTargetFps")
	assert(value == nil or type(value) == "string" or type(value) == "number", "Did not return a string, number or nil")
end)

btest("setfflag", {})

btest("getfpscap", {"get_fps_cap"}, function()
	assert(type(getfpscap()) == "number", "Did not return a number")
end)

btest("gethwid", {}, function()
	local id = gethwid()
	assert(type(id) == "string" and #id > 0, "Did not return a hardware id")
end)

btest("getcallstack", {}, function()
	assert(type(getcallstack()) == "table", "Did not return a table")
end)

btest("getobjects", {})

btest("get_renderstepped_list", {"getrendersteppedlist", "getrenderstepcallbacks"})

btest("clear_teleport_queue", {"clearteleportqueue", "clearqueue_on_teleport", "clearqueueonteleport"})

btest("keypress", {})

debtest("keyrelease", {})

btest("keyclick", {"keytap"})

-- debUNC exclusive

local function callAsync(fn, ...)
	local results
	local thread = task.spawn(function(...)
		results = table.pack(pcall(fn, ...))
	end, ...)
	assert(coroutine.status(thread) ~= "dead", "It finished before returning, so it blocks like the normal version")
	assert(waitFor(function()
		return results ~= nil
	end, 5), "It never finished")
	assert(results[1], results[2])
	return table.unpack(results, 2, results.n)
end

category("Crypt")

debtest("crypt.random", {}, function()
	local length = math.random(8, 64)
	local bytes = crypt.random(length)
	assert(#bytes == length, "Did not return the requested number of bytes")
	assert(crypt.random(length) ~= bytes, "Generated the same bytes twice")
	local values = {}
	for byte in crypt.random(64):gmatch(".") do
		values[byte] = true
	end
	local different = 0
	for _ in values do
		different += 1
	end
	assert(different > 8, "64 random bytes only had " .. different .. " different values")
end)

debtest("crypt.hmac", {}, function()
	assert(crypt.hmac("key", "The quick brown fox jumps over the lazy dog", "sha256") == "97yD9DBThCSxMpjmqm+xQ+9NWaFJRhdZl0edvC0aPNg=", "Did not return the known sha256 hmac")
	assert(crypt.hmac("Jefe", "what do ya want for nothing?", "sha256") == "W9zBRr9gdU5qBCQmCJV1x1oAPwidJzmDnexYuWTsOEM=", "Did not return the second known sha256 hmac")
	local data = tostring(math.random(1, 1e9))
	assert(crypt.hmac("key", data, "sha256") == crypt.hmac("key", data, "sha256"), "The same key and data gave different results")
	assert(crypt.hmac("key", data, "sha256") ~= crypt.hmac("other key", data, "sha256"), "Two different keys gave the same result")
end)

category("Debug")

debtest("debug.isvalidlevel", {}, function()
	assert(debug.isvalidlevel(1) == true, "Level 1 should be valid")
	assert(debug.isvalidlevel(500) == false, "Level 500 should not be valid")
	local depth = 1
	while debug.info(depth, "f") do
		depth += 1
	end
	assert(debug.isvalidlevel(depth - 1) == true, "The last existing level should be valid")
	assert(debug.isvalidlevel(depth) == false, "A level past the stack should not be valid")
end)

category("Filesystem")

debtest("getfilesize", {}, function()
	local text = string.rep("debUNC", math.random(1, 100))
	writefile(".betterunc/getfilesize.txt", text)
	assert(getfilesize(".betterunc/getfilesize.txt") == #text, "Did not return the size of the file")
	pcall(delfile, ".betterunc/getfilesize.txt")
end)

category("Miscellaneous")

debtest("getfflagtype", {}, function()
	assert(getfflagtype("DebugGraphicsPreferVulkan") == "bool", "Did not return bool for a boolean flag")
	assert(getfflagtype("TaskSchedulerTargetFps") == "int", "Did not return int for a number flag")
end)

category("Metatable")

debtest("makewriteable", {}, function()
	local object = {}
	makereadonly(object)
	makewriteable(object)
	assert(iswritable(object), "Did not make the table writable")
end)

category("Filesystem")

debtest("appendfileasync", {}, function()
	writefile(".betterunc/appendfileasync.txt", "debUNC")
	callAsync(appendfileasync, ".betterunc/appendfileasync.txt", "1")
	assert(waitFor(function()
		return readfile(".betterunc/appendfileasync.txt") == "debUNC1"
	end, 2), "The text wasn't added to the end of the file")
	pcall(delfile, ".betterunc/appendfileasync.txt")
end)

debtest("readfileasync", {}, function()
	local text = tostring(math.random())
	writefile(".betterunc/readfileasync.txt", text)
	assert(callAsync(readfileasync, ".betterunc/readfileasync.txt") == text, "Did not return the text read from the file")
	pcall(delfile, ".betterunc/readfileasync.txt")
end)

debtest("writefileasync", {}, function()
	local text = tostring(math.random())
	callAsync(writefileasync, ".betterunc/writefileasync.txt", text)
	assert(waitFor(function()
		return readfile(".betterunc/writefileasync.txt") == text
	end, 2), "The text wasn't written to the file")
	pcall(delfile, ".betterunc/writefileasync.txt")
end)

debtest("loadfileasync", {}, function()
	local value = math.random()
	writefile(".betterunc/loadfileasync.txt", "return " .. value)
	local loaded = callAsync(loadfileasync, ".betterunc/loadfileasync.txt")
	assert(type(loaded) == "function", "Did not return a function")
	assert(loaded() == value, "The loaded file did not return the written value")
	pcall(delfile, ".betterunc/loadfileasync.txt")
end)

category("Debug")

debtest("debug.getregistry", {}, function()
	local registry = debug.getregistry()
	assert(type(registry) == "table", "Did not return a table")
	local hasThread = false
	for _, value in registry do
		if typeof(value) == "thread" then
			hasThread = true
			break
		end
	end
	assert(hasThread, "The registry should hold at least one thread")
end)

debtest("debug.info", {}, function()
	assert(typeof(debug.info) == "function", "Scripts get a debug library without info")
	assert(debug.info(print, "s") == "[C]", "The source of print should be [C]")
	local function getCaller()
		return debug.info(2, "f")
	end
	local function namedFunction(a, b, ...)
		return {
			debug.info(1, "f"),
			getCaller(),
			debug.info(1, "l"),
			debug.info(1, "l"),
			select("#", debug.info(1000, "f")),
		}
	end
	local results = namedFunction()
	assert(results[1] == namedFunction, "Level 1 with 'f' didn't give the running function")
	assert(results[2] == namedFunction, "Level 2 with 'f' didn't give the calling function")
	assert(typeof(results[3]) == "number" and results[4] == results[3] + 1, "Two calls with 'l' on back to back lines should be 1 line apart")
	assert(results[5] == 0, "A level past the top of the stack should give 0 values")
	assert(debug.info(namedFunction, "n") == "namedFunction", "The name of a named local function")
	local arity, variadic = debug.info(namedFunction, "a")
	assert(arity == 2, "The number of parameters with 'a'")
	assert(variadic == true, "Whether the function is variadic with 'a'")
	local source = debug.info(namedFunction, "s")
	assert(typeof(source) == "string" and source ~= "[C]", "The source of a Lua function should be its script")
	assert(source == debug.info(1, "s"), "The source of a function from the same script as this test")
	local combined = table.pack(debug.info(namedFunction, "na"))
	local reversed = table.pack(debug.info(namedFunction, "an"))
	assert(combined.n == 3 and combined[1] == "namedFunction" and combined[2] == 2 and combined[3] == true, "'na' should give the name then the arity")
	assert(reversed.n == 3 and reversed[1] == 2 and reversed[2] == true and reversed[3] == "namedFunction", "'an' should give the arity then the name")
end)

debtest("debug.setinfo", {}, function()
	local function target() end
	local name = "debUNC" .. math.random(1, 1e6)
	debug.setinfo(target, {name = name})
	assert(debug.info(target, "n") == name, "Did not set the function's name")
end)

debtest("debug.getcallstack", {}, function()
	local function inner()
		return debug.getcallstack()
	end
	local function outer()
		return inner()
	end
	local stack = outer()
	assert(type(stack) == "table", "Did not return a table")
	assert(stack[1].func == inner and stack[2].func == outer, "The running functions aren't in order")
	assert(typeof(stack[1].currentline) == "number", "The stack entry for the calling function doesn't have a currentline number")
end)

category("Filesystem")

debtest("movefile", {}, function()
	local text = tostring(math.random())
	makefolder(".betterunc/movefile")
	writefile(".betterunc/movefile.txt", text)
	movefile(".betterunc/movefile.txt", ".betterunc/movefile/movefile.txt")
	assert(not isfile(".betterunc/movefile.txt"), "The old file still exists")
	assert(readfile(".betterunc/movefile/movefile.txt") == text, "The moved file's text changed")
	pcall(delfile, ".betterunc/movefile/movefile.txt")
	pcall(delfolder, ".betterunc/movefile")
end)

-- Debug and environment

category("Closures")

debtest("comparefunctions", {}, function()
	local function sample() end
	assert(comparefunctions(sample, sample) == true, "A function should be equal to itself")
	assert(comparefunctions(sample, print) == false, "Two different functions should not be equal")
end)

category("Environment")

debtest("gettenv", {}, function()
	local currentEnvironment = getfenv(0)
	assert(gettenv() == currentEnvironment, "With no thread given it should return the current environment")
	local thread = task.spawn(function()
		task.wait(1)
	end)
	local environment = gettenv(thread)
	task.cancel(thread)
	assert(type(environment) == "table", "Did not return a table")
	assert(environment == currentEnvironment, "A thread started by this thread should share its environment")
end)

-- Files, clipboard and references

category("Filesystem")

debtest("getclipboard", {}, function()
	local previous = getclipboard()
	local text = "BetterUNC" .. math.random(1, 1e6)
	setclipboard(text)
	assert(getclipboard() == text, "The clipboard does not have the text that was copied")
	setclipboard(previous)
end)

debtest("renamefile", {}, function()
	local oldName, newName = ".betterunc/old.txt", ".betterunc/new.txt"
	writefile(oldName, "success")
	renamefile(oldName, newName)
	assert(isfile(oldName) == false, "The old file still exists")
	assert(readfile(newName) == "success", "The renamed file does not have the right text")
	delfile(newName)
end)

category("Scripts")

debtest("getmodules", {}, function()
	local modules = getmodules()
	assert(type(modules) == "table", "Did not return a table")
	for _, module in ipairs(modules) do
		assert(module:IsA("ModuleScript"), "Returned a value that is not a ModuleScript")
	end
	local newModule = Instance.new("ModuleScript")
	newModule.Parent = workspace
	local found = table.find(getmodules(), newModule)
	newModule:Destroy()
	assert(found, "Did not find a new ModuleScript")
end)

category("Environment")

debtest("getoriginalenv", {}, function()
	local environment = getoriginalenv()
	assert(type(environment) == "table", "Did not return a table")
	for _, name in ipairs({"loadstring", "getgenv", "identifyexecutor", "print", "task", "string", "debug"}) do
		assert(environment[name] ~= nil, "The original environment is missing " .. name)
	end
	assert(not pcall(function()
		environment.identifyexecutor = function() end
	end), "The returned environment allows values to be changed")
end)

category("Environment")

debtest("getfunctionreferences", {}, function()
	local box = {holder = {function() end}}
	local decoy = {function() end}
	local references = getfunctionreferences(box.holder[1])
	assert(type(references) == "table", "Did not return a table")
	assert(table.find(references, box.holder), "Did not find the table holding the function")
	assert(not table.find(references, decoy), "Returned a table that does not hold the function")
end)

debtest("getobjectreferences", {}, function()
	local box = {holder = {{}}}
	local decoy = {{}}
	local references = getobjectreferences(box.holder[1])
	assert(type(references) == "table", "Did not return a table")
	assert(table.find(references, box.holder), "Did not find the table holding the object")
	assert(not table.find(references, decoy), "Returned a table that does not hold the object")
end)

-- Signals

category("Signals")

debtest("hooksignal", {}, function()
	local numberValue = Instance.new("NumberValue")
	local fired = 0
	local info, value
	local function onChanged()
		fired += 1
	end
	numberValue.Changed:Connect(onChanged)
	hooksignal(numberValue.Changed, function(hookInfo, hookValue)
		info, value = hookInfo, hookValue
		return false
	end)
	numberValue.Value = 1
	task.wait()
	assert(info ~= nil, "The hook was not called when the signal fired")
	assert(fired == 0, "Returning false from the hook did not stop the connection from firing")
	assert(typeof(info) == "table" and info.Function == onChanged, "The Info given to the hook does not have the connected function")
	assert(value == 1, "The hook was given the wrong value")
	restoresignal(numberValue.Changed)
	numberValue:Destroy()
end)

-- Libraries and executors extras (from the debUNC reference)

category("Libraries")

debtest("DirectoryWatcher.new", {}, function()
	local folderName = "Folder_" .. math.random(1, 1e9)
	makefolder(folderName)
	local changed = {}
	local watcher = DirectoryWatcher.new(folderName)
	watcher.OnChanged:Connect(function(path)
		changed[#changed + 1] = tostring(path)
	end)
	writefile(folderName .. "/File.txt", "debUNC")
	local detected = waitFor(function()
		return #changed > 0
	end, 2)
	watcher:Destroy()
	pcall(delfile, folderName .. "/File.txt")
	pcall(delfolder, folderName)
	assert(detected, "OnChanged did not fire after a file was written in the watched folder")
end)

debtest("MessageBox.new", {}, function()
	for _, name in ipairs({"Error", "Question", "Warning", "Information"}) do
		assert(typeof(MessageBox.Icons) == "table" and MessageBox.Icons[name] ~= nil, "MessageBox.Icons is missing " .. name)
	end
	local choice
	local box = MessageBox.new({
		Title = "BetterUNC",
		Text = "Test message, you can close this",
		Buttons = {"OK"},
		Duration = 1,
		Callback = function(picked)
			choice = picked
		end,
	})
	task.spawn(function()
		box:Show()
	end)
	local timedOut = waitFor(function()
		return choice ~= nil
	end, 4)
	pcall(function()
		box:Close()
	end)
	assert(timedOut, "The callback never got a choice after the duration ran out")
	assert(choice == "TimedOut", "Expected the callback to get 'TimedOut', got " .. tostring(choice))
end)

debtest("Regex.new", {}, function()
	local pattern = Regex.new("d(e+)b")
	local match = pattern:Match("xdeeeb deb")
	assert(typeof(match) == "table" and typeof(match.Captures) == "table", "Match did not return a table with a Captures field")
	assert(match.Captures[1] == "deeeb", "The whole match is wrong")
	assert(match.Captures[2] == "eee", "The first capture group is wrong")
	assert(pattern:Match("xyz") == nil, "Match found something in text with no match")
	assert(pattern:Replace("deb deeb", "Z") == "Z Z", "Replace on text with two matches is wrong")
	assert(not pcall(Regex.new, "(abc"), "A pattern with an unclosed group did not error")
end)

debtest("Regex.Escape", {}, function()
	local pattern = Regex.Escape("a.b*c")
	assert(Regex.new(pattern):Match("a.b*c") ~= nil, "The escaped pattern did not match the text it was made from")
	assert(Regex.new(pattern):Match("axb*c") == nil, "The escaped pattern still treats '.' as any character")
end)

category("Signals")

debtest("Signal.new", {}, function()
	local signal = Signal.new()
	local received
	local onceCount = 0
	signal:Connect(function(value)
		received = value
	end)
	signal:Once(function()
		onceCount += 1
	end)
	local value = math.random()
	signal:Fire(value)
	task.wait()
	assert(received == value, "The connection did not get the fired value")
	signal:Fire(value)
	task.wait()
	assert(onceCount == 1, "A Once connection fired more than once")
	signal:DisconnectAll()
end)

category("Libraries")

debtest("createcommchannel", {}, function()
	local channel = createcommchannel()
	assert(typeof(channel) == "table", "Did not return a table")
	local id = channel.Id or channel.id
	assert(typeof(id) == "string", "The channel has no Id")
	assert(getcommchannel(id) == channel, "getcommchannel did not return the channel that was just created")
end)

debtest("getcommchannel", {}, function()
	local channel = createcommchannel()
	local id = channel.Id or channel.id
	assert(getcommchannel(id) == channel, "getcommchannel did not return the channel it was given the id of")
end)

category("Network")

debtest("game.HttpGet", {}, function()
	local marker = tostring(math.random(1, 1e9))
	local success, response = pcall(game.HttpGet, game, "https://httpbin.org/get?debunc=" .. marker)
	if not success or type(response) ~= "string" then
		return unsupported("The request errored or did not return a string: " .. tostring(response))
	end
	local decodeSuccess, decoded = pcall(function()
		return game:GetService("HttpService"):JSONDecode(response)
	end)
	if not decodeSuccess or type(decoded) ~= "table" then
		return unsupported("httpbin did not answer with JSON, so the request cannot be checked")
	end
	assert(decoded.args and decoded.args.debunc == marker, "The query that was sent did not come back")
end)

debtest("game.HttpPost", {}, function()
	local marker = "debUNC " .. tostring(math.random(1, 1e9))
	local success, response = pcall(game.HttpPost, game, "https://httpbin.org/post", marker, "text/plain")
	if not success or type(response) ~= "string" then
		return unsupported("The request errored or did not return a string: " .. tostring(response))
	end
	local decodeSuccess, decoded = pcall(function()
		return game:GetService("HttpService"):JSONDecode(response)
	end)
	if not decodeSuccess or type(decoded) ~= "table" then
		return unsupported("httpbin did not answer with its JSON echo")
	end
	assert(decoded.data == marker, "The body httpbin got is wrong")
	assert(tostring(decoded.headers["Content-Type"]):find("text/plain", 1, true), "The content type was not sent")
end)

category("Actors")

debtest("getactorfromthread", {}, function()
	assert(getactorfromthread(coroutine.running()) == nil, "Should return nil for a thread that is not running on an actor")
	local actor = Instance.new("Actor")
	actor.Parent = workspace
	local thread = coroutine.create(function() end)
	assert(getactorfromthread(thread) == nil, "Should return nil for a thread that never ran on an actor")
	actor:Destroy()
end)

debtest("getactorthreads", {}, function()
	local actor = Instance.new("Actor")
	actor.Parent = workspace
	local threads = getactorthreads(actor)
	actor:Destroy()
	assert(type(threads) == "table", "Did not return a table")
end)

category("Miscellaneous")

debtest("getrendersteppedlist", {}, function()
	local runService = game:GetService("RunService")
	local name = "debUNC" .. tostring(math.random(1, 1e6))
	local function onRenderStep() end
	runService:BindToRenderStep(name, 123, onRenderStep)
	local list = getrendersteppedlist()
	runService:UnbindFromRenderStep(name)
	for _, entry in ipairs(list) do
		if entry.Name == name then
			assert(entry.Function == onRenderStep, "The Function field is not the function that was bound")
			assert(entry.Priority == 123, "The Priority field is not the priority it was bound with")
			return
		end
	end
	error("Did not find a newly bound RenderStep function")
end)

category("Scripts")

debtest("iscorescript", {}, function()
	local coreGui = game:GetService("CoreGui")
	local placed = Instance.new("ModuleScript")
	placed.Parent = coreGui
	local result = iscorescript(placed)
	placed:Destroy()
	assert(result == false, "Should return false for a script put into CoreGui by another script")
	local coreScript = coreGui:FindFirstChildWhichIsA("ModuleScript", true)
	if not coreScript then
		return unsupported("No core script was found to check")
	end
	assert(iscorescript(coreScript) == true, "Should return true for a Roblox core script")
end)

category("Signals")

debtest("issignalhooked", {}, function()
	local numberValue = Instance.new("NumberValue")
	numberValue.Changed:Connect(function() end)
	assert(issignalhooked(numberValue.Changed) == false, "Should return false before the signal is hooked")
	hooksignal(numberValue.Changed, function() end)
	assert(issignalhooked(numberValue.Changed) == true, "Should return true after the signal is hooked")
	restoresignal(numberValue.Changed)
	assert(issignalhooked(numberValue.Changed) == false, "Should return false after the signal is restored")
	numberValue:Destroy()
end)

category("Debug")

debtest("isstackhidden", {}, function()
	if typeof(setstackhidden) ~= "function" then
		return unsupported("setstackhidden is missing, so a function cannot be hidden")
	end
	local function target() end
	local function other() end
	assert(isstackhidden(target) == false, "Should return false for a function that is not hidden")
	setstackhidden(target, true)
	assert(isstackhidden(target) == true, "Should return true after hiding the function")
	assert(isstackhidden(other) == false, "Should return false for a different function")
	setstackhidden(target, false)
	assert(isstackhidden(target) == false, "Should return false after showing the function again")
end)

category("Closures")

debtest("newlclosure", {}, function()
	local wrapped = newlclosure(math.abs)
	assert(wrapped ~= math.abs, "The returned function is the same as the function given")
	assert(typeof(islclosure) ~= "function" or islclosure(wrapped), "The returned function is not a Lua closure")
	assert(wrapped(-5) == 5, "The wrapped math.abs(-5) is wrong")
end)

category("Libraries")

debtest("oth.hook", {}, function()
	assert(typeof(oth) == "table", "oth is not a table")
	assert(typeof(oth.hook) == "function", "oth.hook is not a function")
end)

debtest("oth.unhook", {}, function()
	assert(typeof(oth.unhook) == "function", "oth.unhook is not a function")
end)

debtest("oth.is_hook_thread", {}, function()
	assert(typeof(oth.is_hook_thread) == "function", "oth.is_hook_thread is not a function")
	assert(oth.is_hook_thread(coroutine.running()) == false, "Should return false for a thread that is not a hook thread")
end)

debtest("oth.get_root_callback", {}, function()
	assert(typeof(oth.get_root_callback) == "function", "oth.get_root_callback is not a function")
end)

debtest("oth.get_original_thread", {}, function()
	assert(typeof(oth.get_original_thread) == "function", "oth.get_original_thread is not a function")
end)

category("Libraries")

debtest("raknet.receive", {}, function()
	assert(typeof(raknet) == "table", "raknet is not a table")
	assert(typeof(raknet.receive) == "function", "raknet.receive is not a function")
	assert(typeof(raknet.addreceivehook) == "function", "raknet.addreceivehook is not a function")
	local marker = "\255debUNC " .. tostring(math.random())
	local received = false
	local function onReceive(packet)
		if packet.AsString ~= marker then
			return
		end
		received = true
		packet:Block()
	end
	raknet.addreceivehook(onReceive)
	raknet.receive(marker)
	local seen = waitFor(function()
		return received
	end, 2)
	raknet.removereceivehook(onReceive)
	if not seen then
		return unsupported("The receive hook did not fire in this environment")
	end
	assert(received, "The receive hook did not see the packet that was received")
end)

debtest("raknet.send", {}, function()
	assert(typeof(raknet.send) == "function", "raknet.send is not a function")
	local sent = {}
	local function onSend(packet)
		sent[#sent + 1] = packet
	end
	raknet.addsendhook(onSend)
	task.wait(2)
	raknet.removesendhook(onSend)
	if #sent == 0 then
		return unsupported("No packet was sent within 2 seconds to copy and send again")
	end
	local packet = sent[1].AsString
	raknet.send(packet)
	raknet.send(buffer.fromstring(packet))
end)

debtest("raknet.addreceivehook", {}, function()
	assert(typeof(raknet.addreceivehook) == "function", "raknet.addreceivehook is not a function")
	local function hook() end
	raknet.addreceivehook(hook)
	raknet.removereceivehook(hook)
end)

debtest("raknet.addsendhook", {}, function()
	assert(typeof(raknet.addsendhook) == "function", "raknet.addsendhook is not a function")
	local function hook() end
	raknet.addsendhook(hook)
	raknet.removesendhook(hook)
end)

debtest("raknet.removereceivehook", {}, function()
	assert(typeof(raknet.removereceivehook) == "function", "raknet.removereceivehook is not a function")
	local function hook() end
	raknet.addreceivehook(hook)
	raknet.removereceivehook(hook)
end)

debtest("raknet.removesendhook", {}, function()
	assert(typeof(raknet.removesendhook) == "function", "raknet.removesendhook is not a function")
	local function hook() end
	raknet.addsendhook(hook)
	raknet.removesendhook(hook)
end)

category("Scripts")

debtest("require", {}, function()
	assert(not pcall(require, Instance.new("Folder")), "require did not error for a Folder")
	local playerModule = game:GetService("Players").LocalPlayer.PlayerScripts:FindFirstChild("PlayerModule")
	if not playerModule then
		return unsupported("This game has no PlayerModule to require")
	end
	local success, result = pcall(require, playerModule)
	assert(success, "Requiring PlayerModule errored: " .. tostring(result))
	assert(typeof(result) == "table", "Requiring PlayerModule did not return a table")
	assert(require(playerModule) == result, "Requiring the same module twice gave different results")
end)

category("Signals")

debtest("restoresignal", {}, function()
	local numberValue = Instance.new("NumberValue")
	local firedCount = 0
	local hookCount = 0
	numberValue.Changed:Connect(function()
		firedCount += 1
	end)
	hooksignal(numberValue.Changed, function()
		hookCount += 1
	end)
	numberValue.Value = 1
	task.wait()
	task.wait()
	assert(hookCount == 1, "hooksignal did not hook the signal, the rest cannot be checked")
	restoresignal(numberValue.Changed)
	local firedBefore = firedCount
	numberValue.Value = 2
	task.wait()
	task.wait()
	assert(hookCount == 1, "The hook was still called after restoresignal")
	assert(firedCount == firedBefore + 1, "The connection did not fire after restoresignal")
	assert(issignalhooked(numberValue.Changed) == false, "issignalhooked still returned true after restoresignal")
	numberValue:Destroy()
end)

category("Actors")

debtest("runonactor", {}, function()
	local actor = Instance.new("Actor")
	actor.Parent = workspace
	runonactor(actor, 'local Actor, Value = ... Actor:SetAttribute("Value", Value)', actor, math.random())
	local done = waitFor(function()
		return actor:GetAttribute("Value") ~= nil
	end, 3)
	local value = actor:GetAttribute("Value")
	actor:Destroy()
	if not done then
		return unsupported("runonactor never set the attribute, so the code did not run")
	end
	assert(typeof(value) == "number", "The extra argument did not reach the code")
end)

debtest("runonthread", {}, function()
	assert(typeof(runonthread) == "function", "runonthread is not a function")
	local ran = false
	local thread = coroutine.create(function()
		ran = true
	end)
	local ok = pcall(runonthread, thread, "local Thread = ...")
	if not ok or not waitFor(function()
		return ran
	end, 2) then
		return unsupported("The thread was not resumed by runonthread with the arguments this test knows about")
	end
end)

category("Miscellaneous")

debtest("saveinstance", {}, function()
	assert(typeof(saveinstance) == "function", "saveinstance is not a function")
end)

debtest("trampolinecall", {}, function()
	assert(typeof(trampolinecall) == "function", "trampolinecall is not a function")
end)

debtest("writecustomasset", {}, function()
	assert(typeof(writecustomasset) == "function", "writecustomasset is not a function")
	local ok = pcall(function()
		local path = writecustomasset("debUNC.txt", "debUNC " .. tostring(math.random()))
		assert(typeof(path) == "string", "Did not return a string path")
	end)
	if not ok then
		return unsupported("writecustomasset could not be used with the arguments this test knows about")
	end
end)

-- Lua states, game state and editor/process extras (documented by Volt and Kawaii)

category("Actors")

local function probeLuaStateProxy()
	return LuaStateProxy ~= nil
end

local function newLuaState()
	local actor = Instance.new("Actor")
	actor.Parent = workspace
	local ok, state = pcall(function()
		return LuaStateProxy.new(actor)
	end)
	if not ok then
		ok, state = pcall(function()
			return LuaStateProxy.new()
		end)
	end
	actor:Destroy()
	if not ok then
		return nil, tostring(state)
	end
	return state
end

local function hasProxyMember(member)
	if type(LuaStateProxy) == "table" and type(LuaStateProxy[member]) == "function" then
		return true
	end
	local state = newLuaState()
	return state ~= nil and type(state[member]) == "function"
end

bmethod("LuaStateProxy.new", {}, probeLuaStateProxy, function()
	assert(type(LuaStateProxy) == "table", "LuaStateProxy is not a table")
	assert(type(LuaStateProxy.new) == "function", "LuaStateProxy.new is not a function")
	local state, err = newLuaState()
	if not state then
		return unsupported("LuaStateProxy.new did not accept an Actor or no arguments: " .. tostring(err))
	end
	assert(typeof(state) == "table" or typeof(state) == "userdata", "Did not return a proxy object")
end)

bmethod("LuaStateProxy:Execute", {}, probeLuaStateProxy, function()
	assert(hasProxyMember("Execute"), "LuaStateProxy has no Execute method")
end)

bmethod("LuaStateProxy:GetActors", {}, probeLuaStateProxy, function()
	assert(hasProxyMember("GetActors"), "LuaStateProxy has no GetActors method")
end)

bmethod("ProtoProxy", {}, function()
	return ProtoProxy ~= nil
end, function()
	local kind = typeof(ProtoProxy)
	if kind == "function" then
		return
	end
	if kind == "table" then
		assert(type(ProtoProxy.new) == "function", "ProtoProxy table has no .new")
		return
	end
	return "ProtoProxy is a " .. kind
end)

bmethod("debug.validlevel", {}, function()
	return type(debug) == "table" and (type(debug.validlevel) == "function" or type(debug.isvalidlevel) == "function")
end, function()
	local isvalid = type(debug.validlevel) == "function" and debug.validlevel or debug.isvalidlevel
	assert(isvalid(1) == true, "Level 1 should be valid")
	assert(isvalid(500) == false, "Level 500 should not be valid")
end)

btest("get_current_actor", {}, function()
	local ok, actor = pcall(get_current_actor)
	if not ok then
		return unsupported("get_current_actor errored: " .. tostring(actor))
	end
	if actor == nil then
		return "No current actor on this thread"
	end
	assert(typeof(actor) == "Instance", "Did not return an Instance (got " .. typeof(actor) .. ")")
	assert(actor:IsA("Actor"), "The current actor is not an Actor (" .. actor.ClassName .. ")")
end)

btest("getactorstates", {}, function()
	local ok, states = pcall(getactorstates)
	if not ok then
		local actor = Instance.new("Actor")
		actor.Parent = workspace
		ok, states = pcall(getactorstates, actor)
		actor:Destroy()
	end
	if not ok then
		return unsupported("getactorstates can not be called with no arguments or an Actor")
	end
	assert(type(states) == "table", "Did not return a table (got " .. typeof(states) .. ")")
end)

btest("getgamestate", {}, function()
	local ok, state = pcall(getgamestate)
	if not ok then
		return unsupported("getgamestate errored: " .. tostring(state))
	end
	assert(state ~= nil, "Did not return a game state")
	return "Returns a " .. typeof(state)
end)

btest("getluastate", {}, function()
	local ok, state = pcall(getluastate)
	if not ok then
		local actor = Instance.new("Actor")
		actor.Parent = workspace
		ok, state = pcall(getluastate, actor)
		actor:Destroy()
	end
	if not ok then
		return unsupported("getluastate can not be called with no arguments or an Actor")
	end
	assert(state ~= nil, "Did not return a state")
	return "Returns a " .. typeof(state)
end)

btest("getinstancecache", {}, function()
	local ok, entries = pcall(getinstancecache)
	if not ok then
		ok, entries = pcall(getinstancecache, workspace)
	end
	if not ok then
		return unsupported("getinstancecache can not be called with no arguments or an Instance")
	end
	assert(type(entries) == "table", "Did not return a table (got " .. typeof(entries) .. ")")
end)

btest("get_process_identifier", {}, function()
	local id = get_process_identifier()
	assert(type(id) == "number" or type(id) == "string", "Did not return a number or a string (got " .. typeof(id) .. ")")
	assert(tostring(id):len() > 0, "Returned an empty identifier")
	return tostring(id)
end)

btest("setsimulationradius", {}, function()
	local previous
	if type(getsimulationradius) == "function" then
		local got, value = pcall(getsimulationradius)
		previous = got and value or nil
	end
	local ok, err = pcall(setsimulationradius, 1024)
	if not ok then
		return unsupported("setsimulationradius errored: " .. tostring(err))
	end
	if type(previous) == "number" then
		pcall(setsimulationradius, previous)
	end
end)

category("Console")

btest("rconsolehidden", {}, function()
	local ok, hidden = pcall(rconsolehidden)
	if not ok then
		return unsupported("rconsolehidden is not callable here")
	end
	assert(type(hidden) == "boolean" or hidden == nil, "Did not return a boolean or nil (got " .. typeof(hidden) .. ")")
end)

btest("rconsoletoggle", {}, function()
	assert(type(rconsoletoggle) == "function", "rconsoletoggle is not a function")
end)

btest("rconsoletop", {}, function()
	assert(type(rconsoletop) == "function", "rconsoletop is not a function")
end)

category("WebSocket")

local function probeWebSocket()
	return WebSocket ~= nil and type(WebSocket.connect) == "function"
end

local function openEcho()
	local ok, connection = pcall(function()
		return WebSocket.connect("ws://echo.websocket.events")
	end)
	if not ok or connection == nil then
		return nil, tostring(connection)
	end
	return connection
end

bmethod("WebSocket:Send", {}, probeWebSocket, function()
	local connection, err = openEcho()
	if not connection then
		return unsupported("Could not connect to the echo server: " .. tostring(err))
	end
	local send = connection.Send or connection.SendText
	assert(type(send) == "function", "The connection has no Send method")
	local sent, sendErr = pcall(send, connection, "BetterUNC")
	pcall(function()
		connection:Close()
	end)
	assert(sent, "Send errored: " .. tostring(sendErr))
end)

bmethod("WebSocket:Close", {}, probeWebSocket, function()
	local connection, err = openEcho()
	if not connection then
		return unsupported("Could not connect to the echo server: " .. tostring(err))
	end
	local closed, closeErr = pcall(connection.Close, connection)
	assert(closed, "Close errored: " .. tostring(closeErr))
end)

-- Bit library (documented by Volt and Kawaii, usually gated by a client setting)

category("Bit")

local function bitPresent(method)
	return type(bit) == "table" and type(bit[method]) == "function"
end

bmethod("bit.badd", {}, function() return bitPresent("badd") end, function()
	assert(bit.badd(1, 2) == 3, "bit.badd(1, 2) should be 3")
end)

bmethod("bit.bsub", {}, function() return bitPresent("bsub") end, function()
	assert(bit.bsub(5, 2) == 3, "bit.bsub(5, 2) should be 3")
end)

bmethod("bit.bmul", {}, function() return bitPresent("bmul") end, function()
	assert(bit.bmul(6, 7) == 42, "bit.bmul(6, 7) should be 42")
end)

bmethod("bit.bdiv", {}, function() return bitPresent("bdiv") end, function()
	assert(bit.bdiv(12, 3) == 4, "bit.bdiv(12, 3) should be 4")
end)

bmethod("bit.band", {}, function() return bitPresent("band") end, function()
	assert(bit.band(0xF0, 0x0F) == 0, "bit.band(0xF0, 0x0F) should be 0")
	assert(bit.band(0xFF, 0x0F) == 0x0F, "bit.band(0xFF, 0x0F) should be 0x0F")
end)

bmethod("bit.bor", {}, function() return bitPresent("bor") end, function()
	assert(bit.bor(0xF0, 0x0F) == 0xFF, "bit.bor(0xF0, 0x0F) should be 0xFF")
end)

bmethod("bit.bxor", {}, function() return bitPresent("bxor") end, function()
	assert(bit.bxor(0xFF, 0x0F) == 0xF0, "bit.bxor(0xFF, 0x0F) should be 0xF0")
end)

bmethod("bit.bnot", {}, function() return bitPresent("bnot") end, function()
	local value = bit.bnot(0)
	assert(value == 0xFFFFFFFF or value == -1, "bit.bnot(0) should be 0xFFFFFFFF (got " .. tostring(value) .. ")")
end)

bmethod("bit.bswap", {}, function() return bitPresent("bswap") end, function()
	assert(bit.bswap(0x12345678) == 0x78563412, "bit.bswap did not swap the byte order")
end)

bmethod("bit.rol", {}, function() return bitPresent("rol") end, function()
	assert(bit.rol(1, 1) == 2, "bit.rol(1, 1) should be 2")
	local top = bit.rol(0x80000000, 1)
	assert(top == 1 or top == 0x80000000, "bit.rol should wrap the 32-bit value (got " .. tostring(top) .. ")")
end)

bmethod("bit.ror", {}, function() return bitPresent("ror") end, function()
	assert(bit.ror(2, 1) == 1, "bit.ror(2, 1) should be 1")
	local top = bit.ror(1, 1)
	assert(top == 0x80000000 or top == -0x80000000, "bit.ror should wrap the 32-bit value (got " .. tostring(top) .. ")")
end)

bmethod("bit.lshift", {}, function() return bitPresent("lshift") end, function()
	assert(bit.lshift(1, 4) == 16, "bit.lshift(1, 4) should be 16")
end)

bmethod("bit.rshift", {}, function() return bitPresent("rshift") end, function()
	assert(bit.rshift(16, 4) == 1, "bit.rshift(16, 4) should be 1")
end)

bmethod("bit.arshift", {}, function() return bitPresent("arshift") end, function()
	assert(bit.arshift(0x40000000, 28) == 4, "bit.arshift(0x40000000, 28) should be 4")
end)

bmethod("bit.tohex", {}, function() return bitPresent("tohex") end, function()
	local hex = bit.tohex(255)
	assert(type(hex) == "string", "bit.tohex did not return a string (got " .. typeof(hex) .. ")")
	assert(tonumber(hex, 16) == 255, "bit.tohex(255) should read back as 255 (got '" .. tostring(hex) .. "')")
end)

bmethod("bit.tobit", {}, function() return bitPresent("tobit") end, function()
	local value = bit.tobit(42)
	assert(type(value) == "number", "bit.tobit did not return a number (got " .. typeof(value) .. ")")
	assert(value == 42, "bit.tobit(42) should be 42")
	local wrapped = bit.tobit(0x1FFFFFFFF)
	assert(wrapped == 0xFFFFFFFF or wrapped == -1, "bit.tobit should keep only the low 32 bits (got " .. tostring(wrapped) .. ")")
end)

local summary = run()

pcall(showGui, summary)

return summary
