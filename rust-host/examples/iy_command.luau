-- Loads Infinite Yield, opens the main window, then runs a command through the
-- command bar the same way a user would (set Text, fire FocusLost).
--
--   ./target/debug/inhaler_host shot examples/iy_command.luau --out iy_cmd.png

local function fail(message)
	print('iy-cmd: FAIL ' .. message)
	error(message, 0)
end

if not isfile('iy.luau') then
	print('iy-cmd: skip (copy scripts/infiniteyield.luau to ../workspace/iy.luau)')
	return
end

local ok, error_message = pcall(loadfile('iy.luau'))
if not ok then
	fail('IY failed to load: ' .. tostring(error_message))
end

local coregui = game:GetService('CoreGui')
local screen = coregui:GetChildren()[1]
local scaled = screen and screen:GetChildren()[1]
local holder = nil

if scaled then
	for _, frame in ipairs(scaled:GetChildren()) do
		local size = frame.Size

		if frame.ClassName == 'Frame'
			and size.XScale == 0 and size.XOffset == 250
			and size.YScale == 0 and size.YOffset == 220 then
			holder = frame
			break
		end
	end
end

if not holder then
	fail('could not find the IY holder frame')
end

-- Bring the window on screen (IY assumes the holder sits at the bottom-right,
-- so keep the `1, -250, 1, -220` convention instead of an offset position).
holder.Position = UDim2.new(1, -250, 1, -220)
holder.Visible = true

-- IY wraps the command bar: `Holder → View(Frame, named "Cmdbar") → Input
-- (TextBox)`. Find it by walking from the holder.
local cmdbar = nil

local function find_cmdbar(node)
	if cmdbar then
		return
	end

	for _, child in ipairs(node:GetChildren()) do
		if child.ClassName == 'TextBox' and child.TextSize == 18 then
			cmdbar = child
			return
		end

		find_cmdbar(child)
	end
end

find_cmdbar(holder)

if not cmdbar then
	fail('could not find the IY command bar')
end

-- Type a command and press Enter (FocusLost with enterpressed=true).
-- `guiscale` is a real IY command: it updates `guiScale`, rescales the
-- ScreenGui and calls `updatesaves()`, so the run also proves that the
-- command bar dispatch and `writefile` persistence work end to end.
cmdbar.Text = ';guiscale 1.5'

local focus_lost = cmdbar.FocusLost

if not focus_lost then
	fail('command bar has no FocusLost signal')
end

focus_lost:Fire(true)

if guiScale ~= 1.5 then
	fail('guiscale did not update guiScale (got ' .. tostring(guiScale) .. ')')
end

local scale = scaled and scaled:FindFirstChildOfClass('UIScale')

if not scale or math.abs(scale.Scale - 1.5) > 1e-4 then
	fail('UIScale.Scale was not applied (got ' .. tostring(scale and scale.Scale) .. ')')
end

local saved = readfile('IY_FE.iy')

if not saved:find('"guiScale":1.5', 1, true) then
	fail('IY_FE.iy does not persist guiScale: ' .. tostring(saved))
end

print('iy-cmd: ok (ran ;guiscale 1.5 through the command bar)')
