-- Loads Infinite Yield, then opens its main window before the screenshot.
--
--   ./target/debug/inhaler_host shot examples/iy_open.luau --out iy_open.png

local function fail(message)
	print('iy-open: FAIL ' .. message)
	error(message, 0)
end

if not isfile('iy.luau') then
	print('iy-open: skip (copy scripts/infiniteyield.luau to ../workspace/iy.luau)')
	return
end

local chunk = loadfile('iy.luau')
local ok, error_message = pcall(chunk)

if not ok then
	fail('IY failed to load: ' .. tostring(error_message))
end

-- IY minimises its holder by default (StayOpen=false). Find the holder frame in
-- the CoreGui tree and pull it back on screen so the screenshot shows the full UI.
local coregui = game:GetService('CoreGui')
local holder = nil

-- Holder lives at `CoreGui → ScreenGui → ScaledHolder(Frame) → Holder(Frame)`;
-- IY randomises the names, so navigate by shape instead.
local screen = coregui:GetChildren()[1]

if screen then
	local scaled = screen:GetChildren()[1]

	if scaled then
		for _, frame in ipairs(scaled:GetChildren()) do
			local size = frame.Size
			local matches = frame.ClassName == 'Frame'
				and size.XScale == 0 and size.XOffset == 250
				and size.YScale == 0 and size.YOffset == 220

			if matches then
				holder = frame
				break
			end
		end
	end
end

if holder then
	-- IY minimises itself on load by tweening `Holder` to the bottom-right
	-- corner with `Position.X.Scale = 1`. Keep that scale and offset convention
	-- (-250 / -220) so the full window stays on screen; using offset 1020 would
	-- make IY's later `TweenPosition(UDim2.new(1, Holder.Position.X.Offset, ...))`
	-- push the window off-screen.
	holder.Position = UDim2.new(1, -250, 1, -220)
	holder.Visible = true

	-- The command list fills lazily; ask the layout to update by touching size.
	holder.Size = UDim2.new(0, 250, 0, 220)
end

print('iy-open: ok (holder ' .. (holder and 'moved on-screen' or 'not found') .. ')')
