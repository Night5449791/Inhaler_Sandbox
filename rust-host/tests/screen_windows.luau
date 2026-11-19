local core_gui = game:GetService('CoreGui')

for _, name in {'FirstScreen', 'SecondScreen'} do
	local screen = Instance.new('ScreenGui')
	screen.Name = name
	screen.Parent = core_gui

	local frame = Instance.new('Frame')
	frame.Size = UDim2.fromOffset(160, 90)
	frame.Position = UDim2.fromOffset(40, 40)
	frame.Parent = screen
end

task.delay(0.1, function()
	requestexit()
end)
