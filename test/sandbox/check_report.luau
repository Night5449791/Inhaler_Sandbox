-- Validates the sandbox smoke report fields. Pure Lune.
local fs = require("@lune/fs")
local serde = require("@lune/serde")

local report = serde.decode("json", fs.readFile("smoke-report.json"))

for _, field in { "devirt", "findings", "follow", "layers", "run", "sandbox", "trace_code", "urls", "verdict", "level" } do
	if report[field] == nil then
		error("missing LuaLifter-compatible report field: " .. field)
	end
end

local timeline = report.sandbox and report.sandbox.timeline
if type(timeline) ~= "table" or #timeline == 0 then
	error("empty sandbox timeline")
end

print("sandbox report ok:", report.level, #report.layers, "layers", #timeline, "events")
