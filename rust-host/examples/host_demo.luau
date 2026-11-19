-- Drawing + GUI demo for the Rust host.
--
--   cargo run -- run examples/host_demo.luau
--   cargo run -- shot examples/host_demo.luau --out demo.png
--
-- Shows both halves of the host: `Drawing` overlays and a script-built GUI.

-- Drawing ----------------------------------------------------------------

local title = Drawing.new('Text')
title.Text = 'Inhaler Host'
title.Position = Vector2.new(40, 32)
title.Size = 28
title.Color = Color3.fromRGB(235, 238, 250)
title.Outline = true
title.OutlineColor = Color3.fromRGB(10, 12, 18)

local panel = Drawing.new('Square')
panel.Position = Vector2.new(40, 76)
panel.Size = Vector2.new(260, 8)
panel.Color = Color3.fromRGB(90, 160, 255)
panel.Filled = true

local ring = Drawing.new('Circle')
ring.Position = Vector2.new(360, 80)
ring.Radius = 44
ring.Color = Color3.fromRGB(80, 200, 140)
ring.Filled = true
ring.Thickness = 2

local outline_ring = Drawing.new('Circle')
outline_ring.Position = Vector2.new(360, 80)
outline_ring.Radius = 54
outline_ring.Color = Color3.fromRGB(140, 255, 200)
outline_ring.Filled = false
outline_ring.Thickness = 2

local marker = Drawing.new('Triangle')
marker.PointA = Vector2.new(470, 120)
marker.PointB = Vector2.new(540, 120)
marker.PointC = Vector2.new(505, 60)
marker.Color = Color3.fromRGB(255, 200, 90)
marker.Filled = true

local hud = Drawing.new('Text')
hud.Text = 'Drawing layer'
hud.Position = Vector2.new(40, 100)
hud.Size = 16
hud.Color = Color3.fromRGB(150, 156, 180)

-- GUI --------------------------------------------------------------------

local playerGui = Instance.new('Folder')
playerGui.Name = 'PlayerGui'
playerGui.Parent = game:GetService('CoreGui')

local screen = Instance.new('ScreenGui')
screen.Name = 'DemoGui'
screen.Parent = playerGui

local window = Instance.new('Frame')
window.Name = 'Window'
window.Size = UDim2.new(0, 420, 0, 300)
window.Position = UDim2.new(0, 640, 0, 220)
window.BackgroundColor3 = Color3.fromRGB(28, 31, 40)
window.BackgroundTransparency = 0.05
window.Parent = screen

local corner = Instance.new('UICorner')
corner.CornerRadius = UDim2.new(0, 14, 0, 14)
corner.Parent = window

local stroke = Instance.new('UIStroke')
stroke.Thickness = 1
stroke.Color = Color3.fromRGB(70, 78, 100)
stroke.Parent = window

local header = Instance.new('TextLabel')
header.Name = 'Header'
header.Size = UDim2.new(1, 0, 0, 46)
header.BackgroundColor3 = Color3.fromRGB(38, 42, 54)
header.BackgroundTransparency = 0
header.Text = 'Inhaler Host — script GUI'
header.TextSize = 18
header.TextColor3 = Color3.fromRGB(232, 236, 248)
header.Parent = window

local list = Instance.new('Frame')
list.Name = 'List'
list.Size = UDim2.new(1, -24, 1, -70)
list.Position = UDim2.new(0, 12, 0, 58)
list.BackgroundTransparency = 1
list.Parent = window

local layout = Instance.new('UIListLayout')
layout.PaddingItem = 8
layout.Parent = list

for index = 1, 4 do
	local row = Instance.new('TextLabel')
	row.Name = 'Row' .. index
	row.Size = UDim2.new(1, 0, 0, 40)
	row.BackgroundColor3 = Color3.fromRGB(44, 49, 64)
	row.BackgroundTransparency = 0
	row.Text = ('Row %d — created by Luau'):format(index)
	row.TextSize = 14
	row.TextXAlignment = Enum.TextXAlignment.Left
	row.TextColor3 = Color3.fromRGB(198, 205, 224)
	row.Parent = list

	local rowCorner = Instance.new('UICorner')
	rowCorner.CornerRadius = UDim2.new(0, 8, 0, 8)
	rowCorner.Parent = row
end

local button = Instance.new('TextButton')
button.Name = 'Action'
button.Size = UDim2.new(0, 140, 0, 36)
button.Position = UDim2.new(1, -152, 1, -48)
button.BackgroundColor3 = Color3.fromRGB(90, 160, 255)
button.Text = 'Click me'
button.TextSize = 15
button.TextColor3 = Color3.fromRGB(12, 16, 24)
button.Parent = window

local buttonCorner = Instance.new('UICorner')
buttonCorner.CornerRadius = UDim2.new(0, 8, 0, 8)
buttonCorner.Parent = button

-- Filesystem (sandboxed to ../workspace) --------------------------------

local path = 'host/demo.txt'
writefile(path, 'written by the Luau host\n')
appendfile(path, 'appended second line\n')

print('workspace:', getworkspace())
print('read back:', readfile(path))
print('listfiles:', table.concat(listfiles('host'), ', '))
print('identifyexecutor():', identifyexecutor())
