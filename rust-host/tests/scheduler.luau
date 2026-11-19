local tweenService = game:GetService('TweenService')
local frame = Instance.new('Frame')
frame.BackgroundTransparency = 0

local tween = tweenService:Create(
	frame,
	TweenInfo.new(0.06, Enum.EasingStyle.Linear, Enum.EasingDirection.Out, 1, true),
	{ BackgroundTransparency = 1 }
)

local completed = 0
local renderArgsValid = false
local heartbeatArgsValid = false
local steppedArgsValid = false
tween.Completed:Connect(function(state)
	assert(state.Name == 'Completed', 'tween completed with wrong state')
	completed += 1
	local runService = game:GetService('RunService')
	local renderCount = 0
	runService.Heartbeat:Connect(function(...)
		local args = {...}
		heartbeatArgsValid = #args == 1 and type(args[1]) == 'number'
	end)
	runService.Stepped:Connect(function(...)
		local args = {...}
		steppedArgsValid = #args == 2 and type(args[1]) == 'number'
			and type(args[2]) == 'number'
	end)
	runService.RenderStepped:Connect(function(...)
		local args = {...}
		renderArgsValid = #args == 1 and type(args[1]) == 'number'
		renderCount += 1
		if renderCount == 12 then
			local status = tween.PlaybackState.Name
			local transparency = frame.BackgroundTransparency
			requestexit()
			assert(completed == 1, 'Tween.Completed did not fire exactly once')
			assert(status == 'Completed', 'tween state was not completed')
			assert(math.abs(transparency) < 0.001, 'reverse tween missed its start')
			assert(renderArgsValid, 'RenderStepped should receive one delta argument')
			assert(heartbeatArgsValid, 'Heartbeat should receive one delta argument')
			assert(steppedArgsValid, 'Stepped should receive time and delta arguments')
			print('scheduler tests: ok')
		end
	end)
end)
tween:Play()
