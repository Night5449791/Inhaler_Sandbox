local chunk = loadfile('iy.luau')
assert(chunk, 'workspace/iy.luau is required for this test')
chunk()

task.delay(2, function()
	requestexit()
end)

task.wait(0.1)

local holder = Holder
local title = Title
local before = holder.Position
local absolute_position = title.AbsolutePosition
local absolute_size = title.AbsoluteSize
local x = absolute_position.X + absolute_size.X / 2
local y = absolute_position.Y + absolute_size.Y / 2

local began = __test.input(x, y, 'begin')
local changed = __test.input(x - 25, y + 10, 'change')
local ended = __test.input(x - 25, y + 10, 'end')

task.wait(0.3)

assert(began > 0 and changed > 0 and ended > 0, 'IY title did not receive mouse events')
assert(holder.Position.X.Offset == before.X.Offset - 25, 'IY main GUI did not move')
print('iy-drag-test: ok')
requestexit()
