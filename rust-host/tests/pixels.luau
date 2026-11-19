-- Headless host tests: scripts run through the Rust host in `shot` mode and
-- assert on pixel colours plus Luau-visible behaviour.
--
--   cargo run -- shot tests/pixels.luau --out /tmp/pixels.png --frames 1
--
-- The host decodes nothing itself; assertions that need pixels read them back
-- from the PNG written by the host (see tests/run.sh).

local function fail(message)
	print('host-test: FAIL ' .. message)
	error(message, 0)
end

local function check(label, condition, detail)
	if not condition then
		fail(label .. (detail and (': ' .. tostring(detail)) or ''))
	end
end

-- Reference points the runner inspects in the PNG (physical pixels).
PIXEL_POINTS = {
	square = { x = 120, y = 90, expect = { 240, 40, 40 } },
	circle = { x = 300, y = 90, expect = { 40, 110, 240 } },
	background = { x = 10, y = 190, expect = { 24, 26, 32 } },
	image_fit = { x = 1120, y = 210, expect = { 255, 0, 0 } },
}

local ok, err = pcall(function()
	-- Drawing ---------------------------------------------------------

	local box = Drawing.new('Square')
	box.Size = Vector2.new(160, 100)
	box.Position = Vector2.new(40, 40)
	box.Color = Color3.fromRGB(240, 40, 40)
	box.Filled = true
	box.Transparency = 0

	check('square radius default', box.ZIndex == 1, box.ZIndex)
	check('square color', math.abs(box.Color.R - 240 / 255) < 0.01)

	local ring = Drawing.new('Circle')
	ring.Position = Vector2.new(300, 90)
	ring.Radius = 60
	ring.Color = Color3.fromRGB(40, 110, 240)
	ring.Filled = true
	ring.Transparency = 0

	-- Integer literals must round-trip (regression: LuaValue::Integer).
	ring.Thickness = 5
	check('integer property write', ring.Thickness == 5, ring.Thickness)

	ring.Radius = 60
	check('float property write', ring.Radius == 60, ring.Radius)

	-- Unsigned/huge values must not crash.
	box.ZIndex = 1000
	check('zindex write', box.ZIndex == 1000)
	box.ZIndex = 1

	-- GUI -------------------------------------------------------------

	local screen = Instance.new('ScreenGui')
	screen.Parent = game:GetService('CoreGui')
	check('screen parented', screen.Parent ~= nil)

	local window = Instance.new('Frame')
	window.Size = UDim2.new(0, 200, 0, 120)
	window.Position = UDim2.new(0, 640, 0, 200)
	window.BackgroundColor3 = Color3.fromRGB(60, 70, 90)
	window.BackgroundTransparency = 0
	window.Parent = screen

	local corner = Instance.new('UICorner')
	corner.CornerRadius = UDim2.new(0, 12, 0, 12)
	corner.Parent = window

	local label = Instance.new('TextLabel')
	label.Size = UDim2.new(1, 0, 0, 30)
	label.BackgroundTransparency = 1
	label.Text = 'host test'
	label.TextSize = 14
	label.Font = 4
	label.TextXAlignment = 0
	label.TextYAlignment = 0
	label.Parent = window

	check('label text', label.Text == 'host test', label.Text)
	check('numeric font enum', label.Font.Name == 'SourceSansBold' and label.Font.Value == 4)
	check('numeric text x alignment', label.TextXAlignment.Name == 'Left')
	check('numeric text y alignment', label.TextYAlignment.Name == 'Top')
	check('text stroke default is transparent', label.TextStrokeTransparency == 1)
	check('label parent', label.Parent == window)
	check('children count', #window:GetChildren() == 2, #window:GetChildren())
	check('find first child', window:FindFirstChild('UICorner') ~= nil)
	check('is a', window:IsA('Frame'))
	check('find first child which is a', window:FindFirstChildWhichIsA('TextLabel') == label)
	local hidden_frame = Instance.new('Frame')
	hidden_frame.Visible = false
	hidden_frame.Parent = window
	local nested_button = Instance.new('TextButton')
	nested_button.Parent = hidden_frame
	check('which is a is direct by default', window:FindFirstChildWhichIsA('TextLabel') == label)
	check('which is a does not search recursively by default',
		window:FindFirstChildWhichIsA('TextButton') == nil)
	check('which is a searches recursively when requested',
		window:FindFirstChildWhichIsA('TextButton', true) == nested_button)
	check('which is a matches abstract classes',
		window:FindFirstChildWhichIsA('GuiObject') == label)

	-- Click dispatch --------------------------------------------------

	local button = Instance.new('TextButton')
	button.Size = UDim2.new(0, 100, 0, 40)
	button.Position = UDim2.new(0, 640, 0, 340)
	button.Text = 'clicks 0'
	button.Parent = screen

	local clicks = 0
	button:Connect('MouseButton1Click', function()
		clicks = clicks + 1
		button.Text = 'clicks ' .. clicks
	end)

	local right_clicks = 0
	button:Connect('MouseButton2Click', function()
		right_clicks = right_clicks + 1
		button.Text = button.Text .. ' right=' .. right_clicks
	end)

	local mouse = game:GetService('Players').LocalPlayer:GetMouse()
	local mouse_x, mouse_y, button_down
	mouse.Move:Connect(function(x, y)
		mouse_x, mouse_y = x, y
	end)
	mouse.Button1Down:Connect(function()
		button_down = true
	end)
	check('test mouse move hook', __test.mouse(42, 57, 'move') == 1)
	check('mouse Move signal delivery', mouse_x == 42 and mouse_y == 57)
	check('test primary down hook', __test.mouse(42, 57, 'button1down') == 1)
	check('mouse Button1Down signal delivery', button_down == true)

	local input_delta
	button:Connect('InputChanged', function(input)
		input_delta = { input.Delta.X, input.Delta.Y }
	end)
	__test.input(680, 360, 'begin')
	__test.input(686, 364, 'change')
	check('test input change Delta',
		input_delta and input_delta[1] == 6 and input_delta[2] == 4)
	__test.input(686, 364, 'end')

	check('hit inside button', __test.click(680, 360) == 1)
	check('miss outside button', __test.click(20, 700) == 0)
	check('hit again', __test.click(660, 350) == 1)
	check('click counter', clicks == 2, clicks)
	check('click updates text', button.Text == 'clicks 2', button.Text)
	check('right click fires', __test.click(680, 360, 'right') == 1)
	check('right click counter', right_clicks == 1, right_clicks)

	local keyboard_box = Instance.new('TextBox')
	keyboard_box.Size = UDim2.new(0, 120, 0, 24)
	keyboard_box.Position = UDim2.new(0, 640, 0, 390)
	keyboard_box.Text = ''
	keyboard_box.Parent = screen
	local mouse_key
	mouse.KeyDown:Connect(function(key)
		mouse_key = key
	end)
	local keyboard_key_code
	game:GetService('UserInputService').InputBegan:Connect(function(input)
		keyboard_key_code = input.KeyCode.Name
	end)
	keyboard_box:CaptureFocus()
	check('keyboard test hook types text', __test.type('a1') == 2)
	check('keyboard test hook edits focused TextBox', keyboard_box.Text == 'a1')
	check('mouse KeyDown signal delivery', mouse_key == '1')
	check('winit KeyCode mapping is exposed', keyboard_key_code == 'One')
	check('KeyCode enum mapping', Enum.KeyCode.A.Name == 'A')
	check('test key state is released',
		not game:GetService('UserInputService'):IsKeyDown(Enum.KeyCode.A))

	-- UIListLayout ordering and cross-axis alignment are checked in rendered pixels.
	local list_frame = Instance.new('Frame')
	list_frame.Size = UDim2.new(0, 120, 0, 60)
	list_frame.Position = UDim2.new(0, 400, 0, 300)
	list_frame.BackgroundTransparency = 1
	list_frame.Parent = screen

	local list_layout = Instance.new('UIListLayout')
	list_layout.FillDirection = 'Vertical'
	list_layout.SortOrder = 'LayoutOrder'
	list_layout.Padding = UDim.new(0, 5)
	list_layout.HorizontalAlignment = 'Center'
	list_layout.VerticalAlignment = 'Top'
	list_layout.Parent = list_frame

	local list_red = Instance.new('Frame')
	list_red.Size = UDim2.new(0, 40, 0, 20)
	list_red.LayoutOrder = 2
	list_red.BackgroundColor3 = Color3.fromRGB(240, 40, 40)
	list_red.BorderSizePixel = 0
	list_red.Parent = list_frame

	local list_green = Instance.new('Frame')
	list_green.Size = UDim2.new(0, 40, 0, 20)
	list_green.LayoutOrder = 1
	list_green.BackgroundColor3 = Color3.fromRGB(20, 220, 80)
	list_green.BorderSizePixel = 0
	list_green.Parent = list_frame

	-- Destroy must remove hit targets.
	button:Destroy()
	check('destroyed button never hits', __test.click(680, 360) == 0)

	-- Image atlas -----------------------------------------------------
	-- A 1x1 red PNG written by the script must decode through
	-- `getcustomasset` and reach the image pipeline.
	local red_png = string.char(
		137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82,
		0, 0, 0, 1, 0, 0, 0, 1, 8, 2, 0, 0, 0, 144, 119, 83, 222,
		0, 0, 0, 12, 73, 68, 65, 84, 120, 156, 99, 248, 207, 192, 0,
		0, 3, 1, 1, 0, 201, 254, 146, 239, 0, 0, 0, 0, 73, 69, 78,
		68, 174, 66, 96, 130
	)
	writefile('host/red.png', red_png)
	check('image file exists', isfile('host/red.png'))

	local image = Instance.new('ImageLabel')
	image.Size = UDim2.new(0, 40, 0, 40)
	image.Position = UDim2.new(0, 1100, 0, 200)
	image.BackgroundTransparency = 1
	image.Image = getcustomasset('host/red.png')
	image.ScaleType = 'Fit'
	image.Size = UDim2.new(0, 40, 0, 20)
	image.Parent = screen
	check('image uri', image.Image:sub(1, 11) == 'rbxasset://', image.Image)
	check('image fit property', image.ScaleType.Name == 'Fit')

	local tiled = Instance.new('ImageLabel')
	tiled.Size = UDim2.new(0, 20, 0, 10)
	tiled.Position = UDim2.new(0, 1140, 0, 200)
	tiled.BackgroundTransparency = 1
	tiled.Image = image.Image
	tiled.ScaleType = 'Tile'
	tiled.Parent = screen
	check('image tile property', tiled.ScaleType.Name == 'Tile')

	local gradient_frame = Instance.new('Frame')
	gradient_frame.Size = UDim2.new(0, 120, 0, 40)
	gradient_frame.Position = UDim2.new(0, 500, 0, 500)
	gradient_frame.BackgroundColor3 = Color3.fromRGB(255, 255, 255)
	gradient_frame.Parent = screen
	local gradient = Instance.new('UIGradient')
	gradient.ColorSequence = { Color3.fromRGB(255, 0, 0), Color3.fromRGB(0, 0, 255) }
	gradient.Parent = gradient_frame

	local outlined = Instance.new('Frame')
	outlined.Size = UDim2.new(0, 60, 0, 40)
	outlined.Position = UDim2.new(0, 650, 0, 500)
	outlined.BackgroundColor3 = Color3.fromRGB(30, 30, 30)
	outlined.Parent = screen
	local outline = Instance.new('UIStroke')
	outline.Color = Color3.fromRGB(255, 220, 20)
	outline.Thickness = 2
	outline.ApplyStrokeMode = 'Border'
	outline.Parent = outlined
	check('stroke mode property', outline.ApplyStrokeMode.Name == 'Border')

	local contextual_label = Instance.new('TextLabel')
	contextual_label.Size = UDim2.new(0, 60, 0, 40)
	contextual_label.Position = UDim2.new(0, 850, 0, 500)
	contextual_label.Text = 'A'
	contextual_label.TextColor3 = Color3.fromRGB(255, 255, 255)
	contextual_label.Parent = screen
	local contextual_stroke = Instance.new('UIStroke')
	contextual_stroke.Color = Color3.fromRGB(20, 220, 80)
	contextual_stroke.ApplyStrokeMode = 'Contextual'
	contextual_stroke.Parent = contextual_label
	check('contextual stroke mode property', contextual_stroke.ApplyStrokeMode.Name == 'Contextual')

	local textbox = Instance.new('TextBox')
	textbox.Size = UDim2.new(0, 100, 0, 30)
	textbox.Position = UDim2.new(0, 750, 0, 500)
	textbox.BackgroundColor3 = Color3.fromRGB(35, 40, 50)
	textbox.TextColor3 = Color3.fromRGB(255, 255, 255)
	textbox.Text = ' '
	textbox.TextXAlignment = 0
	textbox.CursorPosition = 2
	textbox.SelectionStart = 1
	textbox.Parent = screen
	textbox:CaptureFocus()
	check('textbox cursor position', textbox.CursorPosition == 2)
	check('textbox selection start', textbox.SelectionStart == 1)

	-- Shape geometry must remain on the shape pipeline after text batches.
	local after_text = Instance.new('Frame')
	after_text.Size = UDim2.new(0, 60, 0, 40)
	after_text.Position = UDim2.new(0, 900, 0, 400)
	after_text.BackgroundColor3 = Color3.fromRGB(20, 220, 80)
	after_text.Parent = screen

	local hidden_frame = Instance.new('Frame')
	hidden_frame.Size = UDim2.new(0, 40, 0, 40)
	hidden_frame.Position = UDim2.new(0, 1000, 0, 400)
	hidden_frame.BackgroundColor3 = Color3.fromRGB(240, 40, 40)
	hidden_frame.Visible = false
	hidden_frame.Parent = screen
	check('invisible gui stays hidden', not hidden_frame.Visible)

	local disabled_screen = Instance.new('ScreenGui')
	disabled_screen.Parent = game:GetService('CoreGui')
	disabled_screen.Enabled = false
	local disabled_frame = Instance.new('Frame')
	disabled_frame.Size = UDim2.new(0, 40, 0, 40)
	disabled_frame.Position = UDim2.new(0, 1060, 0, 400)
	disabled_frame.BackgroundColor3 = Color3.fromRGB(40, 110, 240)
	disabled_frame.Parent = disabled_screen
	check('disabled screen gui stays disabled', not disabled_screen.Enabled)

	-- Filesystem sandbox ---------------------------------------------

	writefile('host/test.txt', 'alpha')
	appendfile('host/test.txt', '-beta')
	check('readfile', readfile('host/test.txt') == 'alpha-beta', readfile('host/test.txt'))
	check('isfile', isfile('host/test.txt'))
	check('isfolder', isfolder('host'))
	check('listfiles', #listfiles('host') >= 1)

	local escaped = pcall(function()
		readfile('../../etc/passwd')
	end)
	check('sandbox blocks escapes', escaped == false)

	delfile('host/test.txt')
	check('delfile', isfile('host/test.txt') == false)

	-- Scrolling and dragging -------------------------------------------

	local scroller = Instance.new('ScrollingFrame')
	scroller.Size = UDim2.new(0, 200, 0, 100)
	scroller.Position = UDim2.new(0, 1000, 0, 300)
	scroller.BackgroundTransparency = 1
	scroller.CanvasSize = UDim2.new(0, 0, 0, 400)
	scroller.Parent = screen

	-- CanvasPosition round-trips through a UDim2.
	scroller.CanvasPosition = UDim2.new(0, 0, 0, 25)
	check(
		'CanvasPosition round-trip',
		scroller.CanvasPosition.Y.Offset == 25,
		tostring(scroller.CanvasPosition.Y.Offset)
	)
	check('CanvasSize round-trip', scroller.CanvasSize.Y.Offset == 400)

	scroller.CanvasPosition = UDim2.new(0, 0, 0, 0)

	-- A frame inside the canvas must move when the canvas scrolls. Its
	-- colour is what the pixel assertion checks.
	-- Screen geometry: scroller at (1000, 300), 200x100. The row is 40x40 at
	-- (20, 20), so it paints at y 320..360 unscrolled; a 50px scroll moves it to
	-- y 270..310, and its lower half stays inside the clip (300..400).
	local row = Instance.new('Frame')
	row.Size = UDim2.new(0, 40, 0, 40)
	row.Position = UDim2.new(0, 20, 0, 20)
	row.BackgroundColor3 = Color3.fromRGB(30, 200, 90)
	row.BorderSizePixel = 0
	row.Parent = scroller

	check('scroll hook hits a scrollable frame', __test.scroll(1010, 320, 50) == 1)

	local clamp = scroller.CanvasPosition.Y.Offset
	check('scroll offset follows the wheel', clamp == 50, tostring(clamp))

	-- Over-scrolling stops at the canvas end (400 - 100 = 300).
	__test.scroll(1010, 320, 10000)
	check(
		'scroll clamps at the bottom',
		scroller.CanvasPosition.Y.Offset == 300,
		tostring(scroller.CanvasPosition.Y.Offset)
	)
	__test.scroll(1010, 320, -10000)
	check('scroll clamps at the top', scroller.CanvasPosition.Y.Offset == 0)
	scroller.ScrollBarImageColor3 = Color3.fromRGB(20, 160, 240)

	-- Draggable frames follow the drag delta.
	local dragger = Instance.new('Frame')
	dragger.Size = UDim2.new(0, 40, 0, 40)
	dragger.Position = UDim2.new(0, 900, 0, 300)
	dragger.Draggable = true
	dragger.Parent = screen
	check('Draggable round-trip', dragger.Draggable == true)

	local dragged = __test.drag(910, 310, 25, 15)
	check('drag hook finds a draggable frame', dragged ~= 0, tostring(dragged))
	check(
		'drag moves the frame',
		dragger.Position.X.Offset == 925 and dragger.Position.Y.Offset == 315,
		dragger.Position.X.Offset .. ',' .. dragger.Position.Y.Offset
	)
	check('non-draggable frames ignore drag', __test.drag(1010, 210, 5, 5) == 0)

	-- Instance-level input chain (what IY's dragMain subscribes to).
	local handle = Instance.new('Frame')
	handle.Size = UDim2.new(0, 200, 0, 30)
	handle.Position = UDim2.new(0, 700, 0, 300)
	handle.BackgroundColor3 = Color3.fromRGB(80, 80, 80)
	handle.Parent = screen

	local seen = {}
	handle.InputBegan:Connect(function(input)
		seen.began = input.UserInputType.Name .. '/' .. input.UserInputState.Name
		seen.buttonInput = input
		input.Changed:Connect(function(property)
			if property == 'UserInputState' then
				seen.buttonState = input.UserInputState.Name
			end
		end)
	end)
	local dragging, drag_input, drag_start, drag_start_position = false, nil, nil, nil
	handle.InputBegan:Connect(function(input)
		dragging = true
		drag_start = input.Position
		drag_start_position = handle.Position
		input.Changed:Connect(function()
			if input.UserInputState == Enum.UserInputState.End then
				dragging = false
			end
		end)
	end)
	handle.InputChanged:Connect(function(input)
		seen.changed = input.UserInputType.Name .. '/' .. input.UserInputState.Name
		seen.movementInput = input
		if input.UserInputType == Enum.UserInputType.MouseMovement then
			drag_input = input
		end
	end)
	handle.InputEnded:Connect(function(input)
		seen.ended = input.UserInputType.Name .. '/' .. input.UserInputState.Name
	end)
	game:GetService('UserInputService').InputChanged:Connect(function(input)
		seen.serviceInput = input
		if input == drag_input and dragging then
			local delta = input.Position - drag_start
			if -workspace.CurrentCamera.ViewportSize.X <= drag_start_position.X.Offset + delta.X then
				handle.Position = UDim2.new(
					drag_start_position.X.Scale,
					drag_start_position.X.Offset + delta.X,
					drag_start_position.Y.Scale,
					drag_start_position.Y.Offset + delta.Y
				)
			end
		end
	end)

	check('InputBegan reaches the instance', __test.input(800, 310, 'begin') >= 1)
	check('InputChanged reaches the instance', __test.input(806, 314, 'change') >= 1)
	check('InputEnded reaches the instance', __test.input(806, 314, 'end') >= 1)
	check('InputBegan carries type/state', seen.began == 'MouseButton1/Begin', tostring(seen.began))
	check('InputChanged carries type/state', seen.changed == 'MouseMovement/Change', tostring(seen.changed))
	check('InputEnded carries type/state', seen.ended == 'MouseButton1/End', tostring(seen.ended))
	check('movement input is distinct from button input', seen.buttonInput ~= seen.movementInput)
	check('instance and service share movement input', seen.movementInput == seen.serviceInput)
	check('input Changed fires when the button ends', seen.buttonState == 'End', tostring(seen.buttonState))
	check(
		'GUI drag handler moves the frame',
		handle.Position.X.Offset == 706 and handle.Position.Y.Offset == 304,
		tostring(handle.Position.X.Offset) .. ',' .. tostring(handle.Position.Y.Offset)
	)
	check('input Changed stops dragging', dragging == false)
end)

if not ok then
	fail(tostring(err))
end

print('host-test: ok')
