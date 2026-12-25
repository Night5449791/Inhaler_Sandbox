-- BetterUNC environment-check runner. Pure Lune: run with
-- `lune run test/unc_runner.luau`.
-- Builds a pure-Luau Roblox-like environment, installs the simulator into it,
-- then runs test/BetterUNCCheckEnv.lua.

local fs = require("@lune/fs")
local luau = require("@lune/luau")
local roblox = require("@lune/roblox")
local luneTask = require("@lune/task")
local serde = require("@lune/serde")
local process = require("@lune/process")

local scriptPath = debug.info(1, "s")
local root = scriptPath:match("^(.*)/test/[^/]+$") or ".."

local G = getfenv(0)
G._G = G
local nativeType = type
local nativeTypeof = typeof
local nativeSetmetatable = setmetatable
local nativeGetmetatable = getmetatable
local nativeRawget = rawget
local nativeRawset = rawset
local nativePcall = pcall
local nativeXpcall = xpcall
local nativePrint = print
local nativeClock = os.clock
local nativeLoadstring = loadstring

local function warnf(...)
	local parts = {}
	for i = 1, select("#", ...) do
		parts[i] = tostring(select(i, ...))
	end
	nativePrint("[unc_runner] " .. table.concat(parts, " "))
end

-- ---------------------------------------------------------------------------
-- Datatypes
-- ---------------------------------------------------------------------------
local Vector2 = roblox.Vector2
local Vector3 = roblox.Vector3
local CFrame = roblox.CFrame
local Color3 = roblox.Color3
local BrickColor = roblox.BrickColor
local UDim = roblox.UDim
local UDim2 = roblox.UDim2
local Enum = roblox.Enum
local Ray = roblox.Ray
local Region3 = roblox.Region3
local NumberRange = roblox.NumberRange
local ColorSequence = roblox.ColorSequence
local NumberSequence = roblox.NumberSequence
local Font = roblox.Font
local PhysicalProperties = roblox.PhysicalProperties
local Rect = roblox.Rect
local Faces = roblox.Faces
local Axes = roblox.Axes
local TweenInfo = {
	new = function(...)
		return { Time = 1, EasingStyle = Enum.EasingStyle.Quad, EasingDirection = Enum.EasingDirection.Out, RepeatCount = 0, Reverses = false, DelayTime = 0, ... }
	end
}

G.Vector2 = Vector2
G.Vector3 = Vector3
G.CFrame = CFrame
G.Color3 = Color3
G.BrickColor = BrickColor
G.UDim = UDim
G.UDim2 = UDim2
G.Enum = Enum
G.Ray = Ray
G.Region3 = Region3
G.NumberRange = NumberRange
G.ColorSequence = ColorSequence
G.NumberSequence = NumberSequence
G.Font = Font
G.PhysicalProperties = PhysicalProperties
G.Rect = Rect
G.Faces = Faces
G.Axes = Axes
G.TweenInfo = TweenInfo
G.Random = { new = function(seed)
	local rng = { _seed = seed or 0 }
	function rng:NextInteger(min, max)
		return min
	end
	function rng:NextNumber(min, max)
		return min or 0
	end
	function rng:NextUnitVector() return Vector3.new(0, 0, 1) end
	rng.Shuffle = function(_, t) return t end
	rng.Clone = function() return G.Random.new(rng._seed) end
	return rng
end }

-- ---------------------------------------------------------------------------
-- Signals
-- ---------------------------------------------------------------------------
local allSignals = {}

local function newSignal(name)
	local sig = {
		__signal = true,
		_name = name or "Signal",
		_connections = {},
		_waiters = {},
	}

	function sig:Connect(fn)
		if type(fn) ~= "function" then
			error("Connect expects a function", 2)
		end
		local conn = {
			_isConnection = true,
			Connected = true,
			Enabled = true,
			ForeignState = false,
			LuaConnection = true,
			Function = fn,
			Thread = coroutine.running(),
			Signal = self,
		}
		function conn:Disconnect()
			conn.Connected = false
			for i, c in self.Signal._connections do
				if c == conn then
					table.remove(self.Signal._connections, i)
					break
				end
			end
		end
		function conn:Fire(...)
			if conn.Connected then
				return fn(...)
			end
		end
		function conn:Defer(...)
			if conn.Connected then
				luneTask.spawn(fn, ...)
			end
		end
		function conn:Enable()
			conn.Connected = true
		end
		function conn:Disable()
			conn.Connected = false
		end
		sig._connections[#sig._connections + 1] = conn
		return conn
	end

	function sig:Once(fn)
		local conn
		conn = self:Connect(function(...)
			if conn then conn:Disconnect() end
			return fn(...)
		end)
		return conn
	end

	function sig:Wait()
		if self._name == "RenderStepped" then
			return 1 / 60
		end
		local args = self.LastArgs
		if args ~= nil then
			return table.unpack(args, 1, args.n or #args)
		end
		return nil
	end

	function sig:Fire(...)
		self.LastArgs = table.pack(...)
		local snapshot = table.clone(self._connections)
		for _, conn in snapshot do
			if conn.Connected then
				nativePcall(conn.Function, ...)
			end
		end
		local waiters = self._waiters
		self._waiters = {}
		for _, entry in waiters do
			if coroutine.status(entry.thread) == "suspended" then
				luneTask.spawn(function(...)
					coroutine.resume(entry.thread, ...)
				end, ...)
			end
		end
	end

	allSignals[#allSignals + 1] = sig
	return sig
end

-- ---------------------------------------------------------------------------
-- Fake Roblox instances
-- ---------------------------------------------------------------------------
local classParents = {
	Instance = nil,
	PVInstance = "Instance",
	WorldRoot = "Instance",
	Workspace = "WorldRoot",
	Model = "PVInstance",
	BasePart = "PVInstance",
	Part = "BasePart",
	MeshPart = "BasePart",
	WedgePart = "BasePart",
	CornerWedgePart = "BasePart",
	TrussPart = "BasePart",
	UnionOperation = "BasePart",
	IntersectOperation = "BasePart",
	SpawnLocation = "Part",
	Seat = "Part",
	VehicleSeat = "BasePart",
	Terrain = "BasePart",
	Folder = "Instance",
	Configuration = "Instance",
	LuaSourceContainer = "Instance",
	BaseScript = "LuaSourceContainer",
	Script = "BaseScript",
	LocalScript = "BaseScript",
	ModuleScript = "LuaSourceContainer",
	ValueBase = "Instance",
	NumberValue = "ValueBase",
	StringValue = "ValueBase",
	BoolValue = "ValueBase",
	IntValue = "ValueBase",
	ObjectValue = "ValueBase",
	Color3Value = "ValueBase",
	Vector3Value = "ValueBase",
	CFrameValue = "ValueBase",
	BrickColorValue = "ValueBase",
	BindableEvent = "Instance",
	BindableFunction = "Instance",
	RemoteEvent = "Instance",
	RemoteFunction = "Instance",
	ClickDetector = "Instance",
	ProximityPrompt = "Instance",
	Player = "Instance",
	Backpack = "Instance",
	BackpackItem = "Instance",
	Tool = "BackpackItem",
	Accessory = "Instance",
	Accoutrement = "Instance",
	Decal = "Instance",
	Texture = "Decal",
	Attachment = "Instance",
	GuiBase2d = "Instance",
	GuiBase = "GuiBase2d",
	LayerCollector = "GuiBase2d",
	ScreenGui = "LayerCollector",
	BillboardGui = "LayerCollector",
	SurfaceGui = "LayerCollector",
	GuiObject = "GuiBase2d",
	GuiButton = "GuiObject",
	Frame = "GuiObject",
	ScrollingFrame = "GuiObject",
	CanvasGroup = "GuiObject",
	TextLabel = "GuiObject",
	TextButton = "GuiButton",
	TextBox = "GuiObject",
	ImageLabel = "GuiObject",
	ImageButton = "GuiButton",
	ViewportFrame = "GuiObject",
	VideoFrame = "GuiObject",
	UIStroke = "Instance",
	UICorner = "Instance",
	UIGradient = "Instance",
	UIPadding = "Instance",
	UIListLayout = "Instance",
	UIGridLayout = "Instance",
	UITableLayout = "Instance",
	UIScale = "Instance",
	UIAspectRatioConstraint = "Instance",
	UISizeConstraint = "Instance",
	UITextSizeConstraint = "Instance",
	Humanoid = "Instance",
	Animator = "Instance",
	Animation = "Instance",
	Camera = "Instance",
	Sound = "Instance",
	Light = "Instance",
	PointLight = "Light",
	SpotLight = "Light",
	SurfaceLight = "Light",
	Fire = "Instance",
	Smoke = "Instance",
	ParticleEmitter = "Instance",
	Beam = "Instance",
	Trail = "Instance",
	Highlight = "Instance",
	Weld = "Instance",
	Motor6D = "Instance",
	HingeConstraint = "Instance",
	BallSocketConstraint = "Instance",
	BodyMover = "Instance",
	BodyVelocity = "BodyMover",
	BodyGyro = "BodyMover",
	BodyPosition = "BodyMover",
	BodyForce = "BodyMover",
	VectorForce = "Instance",
	LinearVelocity = "Instance",
	AlignPosition = "Instance",
	AlignOrientation = "Instance",
	RopeConstraint = "Instance",
	RodConstraint = "Instance",
	SpringConstraint = "Instance",
	CharacterMesh = "Instance",
	Shirt = "Instance",
	Pants = "Instance",
	ShirtGraphic = "Instance",
	BodyColors = "Instance",
	DataModel = "Instance",
	Terrain = "Instance",
	HttpService = "Instance",
	DataStoreService = "Instance",
	MemoryStoreService = "Instance",
	RunService = "Instance",
	UserInputService = "Instance",
	GuiService = "Instance",
	Players = "Instance",
	Lighting = "Instance",
	ReplicatedStorage = "Instance",
	ReplicatedFirst = "Instance",
	ServerStorage = "Instance",
	ServerScriptService = "Instance",
	StarterGui = "Instance",
	StarterPack = "Instance",
	StarterPlayer = "Instance",
	StarterCharacterScripts = "Instance",
	StarterPlayerScripts = "Instance",
	CoreGui = "Instance",
	Chat = "Instance",
	TextChatService = "Instance",
	Teams = "Instance",
	SoundService = "Instance",
	TeleportService = "Instance",
	TweenService = "Instance",
	Debris = "Instance",
	CollectionService = "Instance",
	ContentProvider = "Instance",
	MarketplaceService = "Instance",
	GroupService = "Instance",
	BadgeService = "Instance",
	SocialService = "Instance",
	LogService = "Instance",
	ScriptContext = "Instance",
	ContextActionService = "Instance",
	VRService = "Instance",
	PathfindingService = "Instance",
	PhysicsService = "Instance",
	NetworkClient = "Instance",
	NetworkServer = "Instance",
	Stats = "Instance",
	PolicyService = "Instance",
	ProximityPromptService = "Instance",
	HapticService = "Instance",
	LocalizationService = "Instance",
}

local function isAClass(className, wanted)
	local cur = className
	while cur do
		if cur == wanted then
			return true
		end
		cur = classParents[cur]
	end
	return false
end

local instanceMeta = {}
instanceMeta.__metatable = "The metatable is locked"
instanceMeta.__rbxType = "Instance"

local instanceMethods = {}

local function touchSignal(instance, name)
	local sig = instance._signals[name]
	if not sig then
		sig = newSignal(name)
		instance._signals[name] = sig
	end
	return sig
end

local function fireChanged(instance, key, value)
	local propSig = instance._propSignals[key]
	if propSig then
		propSig:Fire(value)
	end
	local changed = instance._signals.Changed
	if changed then
		if isAClass(instance._class, "ValueBase") then
			changed:Fire(value)
		else
			changed:Fire(key)
		end
	end
end

local function detachChild(parent, child)
	for i, c in parent._children do
		if c == child then
			table.remove(parent._children, i)
			break
		end
	end
end

local function setParent(instance, parent)
	local old = instance._parent
	if old == parent then
		return
	end
	if old then
		detachChild(old, instance)
		if old._signals.ChildRemoved then
			old._signals.ChildRemoved:Fire(instance)
		end
		-- descendant removal events
		local cur = old
		while cur do
			if cur._signals.DescendantRemoving then
				cur._signals.DescendantRemoving:Fire(instance)
			end
			cur = cur._parent
		end
	end
	instance._parent = parent
	if parent then
		parent._children[#parent._children + 1] = instance
		if parent._signals.ChildAdded then
			parent._signals.ChildAdded:Fire(instance)
		end
		local cur = parent
		while cur do
			if cur._signals.DescendantAdded then
				cur._signals.DescendantAdded:Fire(instance)
			end
			cur = cur._parent
		end
		local anc = parent
		while anc do
			local ancSignal = anc._signals.AncestryChanged
			if ancSignal then
				ancSignal:Fire(instance, parent)
			end
			anc = anc._parent
		end
	end
	if instance._signals.AncestryChanged then
		instance._signals.AncestryChanged:Fire(instance, parent)
	end
end

local function makeDefaultProps(className)
	local props = {
		Name = className,
		Archivable = true,
	}

	if isAClass(className, "BasePart") then
		props.Position = Vector3.new(0, 5, 0)
		props.Size = Vector3.new(4, 1, 2)
		props.CFrame = CFrame.new(0, 5, 0)
		props.Anchored = false
		props.CanCollide = true
		props.CanTouch = true
		props.CanQuery = true
		props.Transparency = 0
		props.Reflectance = 0
		props.Color = Color3.fromRGB(163, 162, 165)
		props.BrickColor = BrickColor.new("Medium stone grey")
		props.Material = Enum.Material.Plastic
		props.Shape = Enum.PartType.Block
		props.CastShadow = true
		props.Massless = false
		props.Locked = false
		props.TopSurface = Enum.SurfaceType.Smooth
		props.BottomSurface = Enum.SurfaceType.Smooth
		props.LeftSurface = Enum.SurfaceType.Smooth
		props.RightSurface = Enum.SurfaceType.Smooth
		props.FrontSurface = Enum.SurfaceType.Smooth
		props.BackSurface = Enum.SurfaceType.Smooth
		props.Velocity = Vector3.new()
		props.AssemblyLinearVelocity = Vector3.new()
		props.AssemblyAngularVelocity = Vector3.new()
		props.RotVelocity = Vector3.new()
		props.CustomPhysicalProperties = nil
	end

	if isAClass(className, "GuiObject") then
		props.Size = UDim2.new(0, 100, 0, 100)
		props.Position = UDim2.new(0, 0, 0, 0)
		props.AnchorPoint = Vector2.new(0, 0)
		props.Visible = true
		props.BackgroundColor3 = Color3.fromRGB(255, 255, 255)
		props.BackgroundTransparency = 0
		props.BorderColor3 = Color3.fromRGB(27, 42, 53)
		props.BorderSizePixel = 1
		props.TextColor3 = Color3.fromRGB(0, 0, 0)
		props.TextTransparency = 0
		props.TextStrokeColor3 = Color3.fromRGB(0, 0, 0)
		props.TextStrokeTransparency = 1
		props.Text = ""
		props.TextSize = 14
		props.TextScaled = false
		props.TextWrapped = false
		props.Font = Enum.Font.Legacy
		props.ZIndex = 1
		props.LayoutOrder = 0
		props.Active = false
		props.AutoButtonColor = true
		props.ClipsDescendants = false
		props.Rotation = 0
		props.Transparency = 0
		props.Image = ""
		props.ImageColor3 = Color3.fromRGB(255, 255, 255)
		props.ImageTransparency = 0
		props.AbsolutePosition = Vector2.new(0, 0)
		props.AbsoluteSize = Vector2.new(100, 100)
		props.SelectionImageObject = nil
		props.Selectable = false
		props.SizeConstraint = Enum.SizeConstraint.RelativeXY
	end

	if isAClass(className, "LayerCollector") then
		props.Enabled = true
		props.DisplayOrder = 0
		props.IgnoreGuiInset = false
		props.ResetOnSpawn = true
		props.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
		props.AbsoluteSize = Vector2.new(800, 600)
	end

	if isAClass(className, "LuaSourceContainer") then
		props.Source = ""
		props.Disabled = false
	end

	if className == "Player" then
		props.UserId = 1
		props.DisplayName = "Player"
		props.AccountAge = 0
		props.Character = nil
		props.Team = nil
		props.CameraMode = Enum.CameraMode.Classic
		props.CameraMaxZoomDistance = 400
		props.CameraMinZoomDistance = 0.5
		props.MembershipType = Enum.MembershipType.None
		props.TeamColor = BrickColor.new("White")
		props.Neutral = true
		props.CanLoadCharacterAppearance = true
		props.DevEnableMouseLock = true
		props.DevCameraOcclusionMode = Enum.DevCameraOcclusionMode.Zoom
	end

	if className == "Humanoid" then
		props.Health = 100
		props.MaxHealth = 100
		props.WalkSpeed = 16
		props.JumpPower = 50
		props.JumpHeight = 7.2
		props.HipHeight = 2
		props.MoveDirection = Vector3.new()
		props.RootPart = nil
		props.AutoRotate = true
		props.PlatformStand = false
		props.Sit = false
		props.UseJumpPower = true
		props.MaxSlopeAngle = 89
		props.NameDisplayDistance = 100
		props.HealthDisplayDistance = 100
		props.DisplayDistanceType = Enum.HumanoidDisplayDistanceType.Viewer
		props.HealthDisplayType = Enum.HumanoidHealthDisplayType.DisplayWhenDamaged
		props.NameOcclusion = Enum.NameOcclusion.OccludeAll
		props.RequiresNeck = true
		props.BreakJointsOnDeath = true
		props.EvaluateStateMachine = true
	end

	if className == "Camera" then
		props.CFrame = CFrame.new(0, 5, 10)
		props.Focus = CFrame.new(0, 0, 0)
		props.CameraType = Enum.CameraType.Custom
		props.CameraSubject = nil
		props.FieldOfView = 70
		props.DiagonalFieldOfView = 70
		props.ViewportSize = Vector2.new(800, 600)
		props.NearPlaneZ = -0.1
	end

	if className == "Mouse" then
		props.X = 0
		props.Y = 0
		props.Hit = CFrame.new()
		props.Target = nil
		props.Icon = ""
		props.Origin = CFrame.new()
		props.UnitRay = Ray.new(Vector3.new(), Vector3.new(1, 0, 0))
		props.ViewSizeX = 800
		props.ViewSizeY = 600
		props.TargetFilter = nil
	end

	if className == "ClickDetector" then
		props.MaxActivationDistance = 32
		props.CursorIcon = ""
		props.ClickMouseButton = Enum.UserInputType.MouseButton1
	end

	if className == "ProximityPrompt" then
		props.Enabled = true
		props.HoldDuration = 0
		props.MaxActivationDistance = 10
		props.ActionText = "Interact"
		props.ObjectText = ""
		props.KeyboardKeyCode = Enum.KeyCode.E
		props.GamepadKeyCode = Enum.KeyCode.ButtonX
		props.RequiresLineOfSight = true
		props.UIOffset = Vector2.new(0, 0)
		props.Style = Enum.ProximityPromptStyle.Default
		props.Exclusivity = Enum.ProximityPromptExclusivity.OneGloballyPerInput
	end

	if className == "NumberValue" or className == "IntValue" then
		props.Value = 0
	elseif className == "StringValue" then
		props.Value = ""
	elseif className == "BoolValue" then
		props.Value = false
	elseif className == "ObjectValue" then
		props.Value = nil
	elseif className == "Color3Value" then
		props.Value = Color3.fromRGB(0, 0, 0)
	elseif className == "Vector3Value" then
		props.Value = Vector3.new()
	elseif className == "CFrameValue" then
		props.Value = CFrame.new()
	elseif className == "BrickColorValue" then
		props.Value = BrickColor.new("Medium stone grey")
	end

	if className == "Sound" then
		props.SoundId = ""
		props.Volume = 0.5
		props.Playing = false
		props.Looped = false
		props.TimePosition = 0
		props.Speed = 1
		props.PlaybackSpeed = 1
		props.PlayOnRemove = false
	end

	if className == "Highlight" then
		props.Adornee = nil
		props.FillColor = Color3.fromRGB(255, 255, 255)
		props.OutlineColor = Color3.fromRGB(255, 255, 255)
		props.FillTransparency = 0.5
		props.OutlineTransparency = 0
		props.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
		props.Enabled = true
	end

	if className == "Attachment" then
		props.CFrame = CFrame.new()
		props.Position = Vector3.new()
		props.WorldPosition = Vector3.new()
		props.Orientation = Vector3.new()
		props.Axis = Vector3.new(0, 1, 0)
		props.SecondaryAxis = Vector3.new(1, 0, 0)
		props.Visible = false
	end

	if className == "Terrain" then
		props.WaterColor = Color3.fromRGB(12, 84, 92)
		props.WaterReflectance = 0
		props.WaterTransparency = 0
		props.WaterWaveSize = 0
		props.WaterWaveSpeed = 0
	end

	if isAClass(className, "Light") then
		props.Brightness = 1
		props.Color = Color3.fromRGB(255, 255, 255)
		props.Enabled = true
		props.Range = 8
		props.Shadows = false
		props.Angle = 90
		props.Face = Enum.NormalId.Front
	end

	if className == "Fire" then
		props.Enabled = true
		props.Color = Color3.fromRGB(255, 255, 255)
		props.SecondaryColor = Color3.fromRGB(255, 255, 255)
		props.Heat = 5
		props.Size = 5
	end

	if className == "Smoke" then
		props.Enabled = true
		props.Color = Color3.fromRGB(255, 255, 255)
		props.Opacity = 0.25
		props.RiseVelocity = 1
		props.Size = 1
	end

	if className == "Beam" then
		props.Enabled = true
		props.Color = ColorSequence.new(Color3.fromRGB(255, 255, 255))
		props.Width0 = 1
		props.Width1 = 1
		props.Segments = 10
		props.FaceCamera = true
		props.LightEmission = 0
		props.LightInfluence = 1
		props.Texture = ""
		props.TextureLength = 1
		props.TextureSpeed = 1
		props.Transparency = NumberSequence.new(0)
	end

	if className == "Trail" then
		props.Enabled = true
		props.Color = ColorSequence.new(Color3.fromRGB(255, 255, 255))
		props.WidthScale = NumberSequence.new(1)
		props.Lifetime = 0.3
		props.MinLength = 0
		props.FaceCamera = true
		props.LightEmission = 0
		props.MaxLength = 0
		props.Texture = ""
		props.TextureLength = 1
	end

	if className == "ParticleEmitter" then
		props.Enabled = true
		props.Rate = 20
		props.Lifetime = NumberRange.new(1)
		props.Speed = NumberRange.new(5)
		props.Size = NumberSequence.new(1)
		props.Transparency = NumberSequence.new(1)
		props.Color = ColorSequence.new(Color3.fromRGB(255, 255, 255))
		props.Texture = ""
		props.LightEmission = 0
		props.LightInfluence = 1
		props.RotSpeed = NumberRange.new(0)
		props.Rotation = NumberRange.new(0)
		props.SpreadAngle = Vector2.new(0, 0)
		props.EmissionDirection = Enum.NormalId.Top
	end

	if className == "ModuleScript" then
		props.Source = ""
	end

	return props
end

local knownSignals = {
	Changed = true,
	ChildAdded = true,
	ChildRemoved = true,
	DescendantAdded = true,
	DescendantRemoving = true,
	AncestryChanged = true,
	Destroying = true,
	Touched = true,
	TouchEnded = true,
	Activated = true,
	MouseButton1Click = true,
	MouseButton1Down = true,
	MouseButton1Up = true,
	MouseButton2Click = true,
	MouseButton2Down = true,
	MouseButton2Up = true,
	MouseEnter = true,
	MouseLeave = true,
	MouseMoved = true,
	MouseWheelForward = true,
	MouseWheelBackward = true,
	InputBegan = true,
	InputEnded = true,
	InputChanged = true,
	MouseClick = true,
	MouseHoverEnter = true,
	MouseHoverLeave = true,
	Triggered = true,
	TriggerEnded = true,
	PromptButtonHoldBegan = true,
	PromptButtonHoldEnded = true,
	Died = true,
	HealthChanged = true,
	CharacterAdded = true,
	CharacterRemoving = true,
	PlayerAdded = true,
	PlayerRemoving = true,
	Heartbeat = true,
	RenderStepped = true,
	Stepped = true,
	PreRender = true,
	PreSimulation = true,
	PostSimulation = true,
	Event = true,
	OnServerEvent = true,
	OnClientEvent = true,
	OnInvoke = true,
	OnServerInvoke = true,
	OnClientInvoke = true,
	FocusLost = true,
	FocusGained = true,
	TextChanged = true,
	TextFocusLost = true,
	TextFocusGained = true,
	Completed = true,
	Played = true,
	Ended = true,
	Paused = true,
	Resumed = true,
	Stopped = true,
	Destroyed = true,
	OnMessage = true,
	OnMessageReceived = true,
	OnPlayerAdded = true,
	OnPlayerRemoving = true,
	OnOpen = true,
	OnClose = true,
	OnUpdate = true,
}

local cacheCached = nativeSetmetatable({}, { __mode = "k" })
local cacheInvalid = nativeSetmetatable({}, { __mode = "k" })
local cacheReplaced = nativeSetmetatable({}, { __mode = "k" })
local cacheProxyOf = nativeSetmetatable({}, { __mode = "k" })

local function wrapCacheRef(target)
	local proxy = cacheProxyOf[target]
	if proxy then
		return proxy
	end
	proxy = { __instance = true }
	nativeSetmetatable(proxy, {
		__index = target,
		__newindex = function(_, key, value)
			target[key] = value
		end,
	})
	cacheProxyOf[target] = proxy
	return proxy
end

local function newInstance(className, parent)
	className = tostring(className)
	local obj = {
		__instance = true,
		_class = className,
		_props = makeDefaultProps(className),
		_children = {},
		_signals = {},
		_propSignals = {},
		_attributes = {},
		_attributeSignals = {},
		_tags = {},
		_parent = nil,
		_destroyed = false,
	}

	if className == "BindableEvent" or className == "RemoteEvent" then
		obj._signals.Event = newSignal("Event")
		if className == "RemoteEvent" then
			obj._signals.OnServerEvent = newSignal("OnServerEvent")
			obj._signals.OnClientEvent = newSignal("OnClientEvent")
		end
	elseif className == "RemoteFunction" then
		obj._signals.OnServerInvoke = newSignal("OnServerInvoke")
		obj._signals.OnClientInvoke = newSignal("OnClientInvoke")
	end

	nativeSetmetatable(obj, instanceMeta)
	cacheCached[obj] = true

	if parent ~= nil then
		setParent(obj, parent)
	end
	return obj
end

local classMethodTables = {}

local function method(className, name, fn)
	if not classMethodTables[className] then
		classMethodTables[className] = {}
	end
	classMethodTables[className][name] = fn
end

-- Shared Instance methods
method("Instance", "IsA", function(self, className)
	return isAClass(self._class, className)
end)

method("Instance", "GetFullName", function(self)
	local parts = { self._props.Name }
	local p = self._parent
	while p do
		table.insert(parts, 1, p._props.Name)
		p = p._parent
	end
	return table.concat(parts, ".")
end)

method("Instance", "GetChildren", function(self)
	return table.clone(self._children)
end)

method("Instance", "GetDescendants", function(self)
	local out = {}
	local function walk(node)
		for _, c in node._children do
			out[#out + 1] = c
			walk(c)
		end
	end
	walk(self)
	return out
end)

method("Instance", "GetChildrenOfClass", function(self, className)
	local out = {}
	for _, c in self._children do
		if c._class == className then
			out[#out + 1] = c
		end
	end
	return out
end)

method("Instance", "FindFirstChild", function(self, name, recursive)
	for _, c in self._children do
		if c._props.Name == name then
			if cacheInvalid[c] then
				return wrapCacheRef(c)
			end
			return c
		end
	end
	if recursive then
		for _, c in self._children do
			local found = c:FindFirstChild(name, true)
			if found then
				return found
			end
		end
	end
	return nil
end)

method("Instance", "FindFirstChildOfClass", function(self, className)
	for _, c in self._children do
		if c._class == className then
			if cacheReplaced[c] then return cacheReplaced[c] end
			if cacheInvalid[c] then return wrapCacheRef(c) end
			return c
		end
	end
	return nil
end)

method("Instance", "FindFirstChildWhichIsA", function(self, className, recursive)
	for _, c in self._children do
		if c:IsA(className) then
			if cacheReplaced[c] then return cacheReplaced[c] end
			if cacheInvalid[c] then return wrapCacheRef(c) end
			return c
		end
	end
	if recursive then
		for _, c in self._children do
			local found = c:FindFirstChildWhichIsA(className, true)
			if found then
				return found
			end
		end
	end
	return nil
end)

method("Instance", "FindFirstAncestor", function(self, name)
	local p = self._parent
	while p do
		if p._props.Name == name then
			return p
		end
		p = p._parent
	end
	return nil
end)

method("Instance", "FindFirstAncestorOfClass", function(self, className)
	local p = self._parent
	while p do
		if p._class == className then
			return p
		end
		p = p._parent
	end
	return nil
end)

method("Instance", "FindFirstAncestorWhichIsA", function(self, className)
	local p = self._parent
	while p do
		if p:IsA(className) then
			return p
		end
		p = p._parent
	end
	return nil
end)

method("Instance", "IsDescendantOf", function(self, ancestor)
	local p = self._parent
	while p do
		if p == ancestor then
			return true
		end
		p = p._parent
	end
	return false
end)

method("Instance", "WaitForChild", function(self, name, timeout)
	local elapsed = 0
	while true do
		local found = self:FindFirstChild(name)
		if found then
			return found
		end
		local limit = tonumber(timeout) or 1
		if elapsed >= limit then
			return nil
		end
		luneTask.wait(0.01)
		elapsed += 0.01
	end
end)

method("Instance", "GetAttribute", function(self, name)
	return self._attributes[name]
end)

method("Instance", "SetAttribute", function(self, name, value)
	self._attributes[name] = value
	local sig = self._attributeSignals[name]
	if sig then
		sig:Fire(value)
	end
end)

method("Instance", "GetAttributes", function(self)
	return table.clone(self._attributes)
end)

method("Instance", "GetAttributeChangedSignal", function(self, name)
	local sig = self._attributeSignals[name]
	if not sig then
		sig = newSignal("AttributeChanged:" .. tostring(name))
		self._attributeSignals[name] = sig
	end
	return sig
end)

method("Instance", "GetAttributeChangedSignal", function(self, name)
	local sig = self._attributeSignals[name]
	if not sig then
		sig = newSignal("AttributeChanged:" .. tostring(name))
		self._attributeSignals[name] = sig
	end
	return sig
end)

method("Instance", "GetPropertyChangedSignal", function(self, property)
	local sig = self._propSignals[property]
	if not sig then
		sig = newSignal("PropertyChanged:" .. tostring(property))
		self._propSignals[property] = sig
	end
	return sig
end)

method("Instance", "AddTag", function(self, tag)
	self._tags[tag] = true
end)

method("Instance", "RemoveTag", function(self, tag)
	self._tags[tag] = nil
end)

method("Instance", "HasTag", function(self, tag)
	return self._tags[tag] == true
end)

method("Instance", "GetTags", function(self)
	local out = {}
	for tag in self._tags do
		out[#out + 1] = tag
	end
	return out
end)

method("Instance", "ClearAllChildren", function(self)
	for _, c in table.clone(self._children) do
		c:Destroy()
	end
end)

method("Instance", "Destroy", function(self)
	if self._destroyed then
		return
	end
	self._destroyed = true
	local sig = self._signals.Destroying
	if sig then
		sig:Fire()
	end
	setParent(self, nil)
	for _, c in table.clone(self._children) do
		c:Destroy()
	end
end)

method("Instance", "Clone", function(self)
	local copy = newInstance(self._class)
	for k, v in self._props do
		copy._props[k] = v
	end
	copy._props.Name = self._props.Name
	for k, v in self._attributes do
		copy._attributes[k] = v
	end
	for k, v in self._tags do
		copy._tags[k] = v
	end
	for _, c in self._children do
		local cc = c:Clone()
		cc.Parent = copy
	end
	return copy
end)

method("Instance", "GetPivot", function(self)
	local cf = self._props.CFrame
	if cf ~= nil then
		return cf
	end
	local pos = self._props.Position
	if pos ~= nil then
		return CFrame.new(pos)
	end
	return CFrame.new()
end)

method("Instance", "SetPivot", function(self, cf)
	self._props.CFrame = cf
	if cf ~= nil and cf.Position ~= nil then
		self._props.Position = cf.Position
	end
end)

method("Instance", "PivotTo", function(self, cf)
	self:SetPivot(cf)
end)

method("Instance", "GetExtentsSize", function(self)
	return Vector3.new(4, 4, 4)
end)

method("Instance", "GetBoundingBox", function(self)
	return self:GetPivot(), self:GetExtentsSize()
end)

method("Instance", "GetMass", function(self)
	return 1
end)

method("Instance", "GetNetworkOwner", function(self)
	return nil
end)

method("Instance", "SetNetworkOwner", function(self)
	return true
end)

method("Instance", "GetNetworkOwnershipAuto", function(self)
	return true
end)

method("Instance", "SetNetworkOwnershipAuto", function(self)
end)

method("Instance", "GetJoints", function(self)
	return {}
end)

method("Instance", "GetConnectedParts", function(self, recursive)
	return {}
end)

method("Instance", "GetTouchingParts", function(self)
	return {}
end)

method("Instance", "BreakJoints", function(self)
end)

method("Instance", "MakeJoints", function(self)
end)

method("Instance", "MoveTo", function(self, position)
	self._props.Position = position
	self._props.CFrame = CFrame.new(position)
end)

method("Instance", "GetMassOf", function(self)
	return 1
end)

method("Instance", "GetPcd", function(self)
	return nil
end)

-- ValueBase Changed fires with value (handled in __newindex)
-- BindableEvent / RemoteEvent firing helpers
method("BindableEvent", "Fire", function(self, ...)
	local sig = self._signals.Event
	if sig then
		sig:Fire(...)
	end
end)

method("RemoteEvent", "FireServer", function(self, ...)
	local sig = self._signals.OnServerEvent
	if sig then
		sig:Fire(...)
	end
end)

method("RemoteEvent", "FireClient", function(self, player, ...)
	local sig = self._signals.OnClientEvent
	if sig then
		sig:Fire(...)
	end
end)

method("RemoteEvent", "FireAllClients", function(self, ...)
	local sig = self._signals.OnClientEvent
	if sig then
		sig:Fire(...)
	end
end)

method("BindableFunction", "Invoke", function(self, ...)
	local cb = self._props.OnInvoke
	if type(cb) == "function" then
		return cb(...)
	end
	return nil
end)

method("RemoteFunction", "InvokeServer", function(self, ...)
	local cb = self._props.OnServerInvoke
	if type(cb) == "function" then
		return cb(G.Players and G.Players.LocalPlayer, ...)
	end
	return nil
end)

method("ClickDetector", "Press", function(self)
	local sig = self._signals.MouseClick
	if sig then
		sig:Fire()
	end
end)

method("ProximityPrompt", "InputHoldBegin", function(self)
	local sig = self._signals.PromptButtonHoldBegan
	if sig then
		sig:Fire()
	end
end)

method("ProximityPrompt", "InputHoldEnd", function(self)
	local sig = self._signals.PromptButtonHoldEnded
	if sig then
		sig:Fire()
	end
	local trig = self._signals.Triggered
	if trig then
		trig:Fire()
	end
end)

method("Humanoid", "TakeDamage", function(self, amount)
	amount = tonumber(amount) or 0
	self._props.Health = math.max(0, (tonumber(self._props.Health) or 0) - amount)
	local hs = self._signals.HealthChanged
	if hs then
		hs:Fire(self._props.Health)
	end
	if self._props.Health <= 0 then
		local died = self._signals.Died
		if died then
			died:Fire()
		end
	end
end)

method("Humanoid", "Move", function(self, direction)
	self._props.MoveDirection = direction
end)

method("Humanoid", "MoveTo", function(self, position)
end)

method("Player", "GetMouse", function(self)
	if not self._mouse then
		local mouse = newInstance("Mouse")
		self._mouse = mouse
	end
	return self._mouse
end)

method("Player", "GetJoinData", function(self)
	return { SourcePlaceId = 0, SourceGameId = 0, MemberType = Enum.MemberType.None, UserId = self._props.UserId }
end)

method("Player", "IsFriendsWith", function(self, userId)
	return false
end)

method("Player", "GetRankInGroup", function(self, groupId)
	return 0
end)

method("Player", "GetRoleInGroup", function(self, groupId)
	return "Guest"
end)

method("Player", "GetNetworkPing", function(self)
	return 0
end)

method("Player", "GetUnderlyingCharacter", function(self)
	return self._props.Character
end)

method("Player", "LoadCharacter", function(self)
	return nil
end)

method("Player", "Kick", function(self, message)
	return nil
end)

method("DataModel", "GetService", function(self, name)
	local svc = self._services and self._services[name]
	if svc == nil then
		svc = newInstance(name, nil)
		if not self._services then
			self._services = {}
		end
		self._services[name] = svc
	end
	return svc
end)

method("DataModel", "FindService", function(self, name)
	return self._services and self._services[name] or nil
end)

method("DataModel", "IsLoaded", function(self)
	return true
end)

method("DataModel", "GetObjects", function(self, url)
	return {}
end)

method("DataModel", "HttpGet", function(self, url, headers)
	return nil, "network disabled in offline runner"
end)

method("DataModel", "HttpPost", function(self, url, data, headers, contentType)
	return nil, "network disabled in offline runner"
end)

method("DataModel", "Shutdown", function(self)
end)

method("DataModel", "BindToClose", function(self, fn)
end)

-- Service methods
method("Players", "GetPlayers", function(self)
	local out = {}
	for _, c in self._children do
		if c._class == "Player" then
			out[#out + 1] = c
		end
	end
	return out
end)

method("Players", "GetPlayerFromCharacter", function(self, character)
	for _, c in self._children do
		if c._class == "Player" and c._props.Character == character then
			return c
		end
	end
	return nil
end)

method("RunService", "IsClient", function(self)
	return true
end)

method("RunService", "IsServer", function(self)
	return false
end)

method("RunService", "IsStudio", function(self)
	return false
end)

method("RunService", "IsRunning", function(self)
	return true
end)

method("RunService", "BindToRenderStep", function(self, name, priority, fn)
	self._renderSteps = self._renderSteps or {}
	self._renderSteps[name] = fn
end)

method("RunService", "UnbindFromRenderStep", function(self, name)
	if self._renderSteps then
		self._renderSteps[name] = nil
	end
end)

method("RunService", "BindToRenderStep", function(self, name, priority, fn)
	self._renderSteps = self._renderSteps or {}
	self._renderSteps[name] = fn
end)

method("HttpService", "JSONEncode", function(self, value)
	local ok, result = nativePcall(serde.encode, "json", value, false)
	if ok then
		return result
	end
	return "null"
end)

method("HttpService", "JSONDecode", function(self, value)
	local ok, result = nativePcall(serde.decode, "json", value)
	if ok then
		return result
	end
	error("JSONDecode failed", 2)
end)

method("HttpService", "GenerateGUID", function(self, wrapInBraces)
	local guid = string.format("%08x-%04x-%04x-%04x-%012x",
		math.random(0, 0xffffffff), math.random(0, 0xffff), math.random(0, 0xffff),
		math.random(0, 0xffff), math.random(0, 0xffffffffffff))
	if wrapInBraces then
		return "{" .. guid .. "}"
	end
	return guid
end)

method("HttpService", "UrlEncode", function(self, value)
	return tostring(value):gsub("[^%w%-_%.~]", function(c)
		return string.format("%%%02X", string.byte(c))
	end)
end)

method("UserInputService", "GetMouseLocation", function(self)
	return Vector2.new(0, 0)
end)

method("UserInputService", "GetFocusedTextBox", function(self)
	return nil
end)

method("UserInputService", "IsKeyDown", function(self, key)
	return false
end)

method("UserInputService", "GetKeysPressed", function(self)
	return {}
end)

method("GuiService", "GetGuiInset", function(self)
	return Vector2.new(0, 36), Vector2.new(0, 36)
end)

method("TweenService", "Create", function(self, instance, tweenInfo, goals)
	local tween = newInstance("Tween")
	tween._parent = nil
	tween.Play = function() return nil end
	tween.Cancel = function() end
	tween.Pause = function() end
	tween.Completed = newSignal("Completed")
	return tween
end)

method("Debris", "AddItem", function(self, item, lifetime)
end)

-- Instance metatable access
local hiddenProps = nativeSetmetatable({}, { __mode = "k" })
local rawMetas = nativeSetmetatable({}, { __mode = "k" })

instanceMeta.__index = function(self, key)
	if key == "Parent" then
		return self._parent
	end
	if key == "ClassName" then
		return self._class
	end

	-- declared property
	local props = self._props
	local value = props[key]
	if value ~= nil then
		return value
	end

	-- methods: walk class hierarchy
	local cls = self._class
	while cls do
		local table_ = classMethodTables[cls]
		if table_ and table_[key] then
			return table_[key]
		end
		cls = classParents[cls]
	end

	-- known signals
	if knownSignals[key] then
		return touchSignal(self, key)
	end

	-- class-specific implicit signals
	if self._class == "BindableFunction" and key == "OnInvoke" then
		return props.OnInvoke
	end

	-- child lookup
	for _, c in self._children do
		if c._props.Name == key then
			return c
		end
	end

	-- hidden props fallback
	if key == "size_xml" then
		return nil
	end

	return nil
end

instanceMeta.__newindex = function(self, key, value)
	if key == "Parent" then
		setParent(self, value)
		return
	end
	if key == "Name" then
		self._props.Name = value
		fireChanged(self, key, value)
		return
	end
	if key == "CFrame" and value ~= nil then
		self._props.CFrame = value
		if value.Position ~= nil then
			self._props.Position = value.Position
		end
		fireChanged(self, key, value)
		return
	end
	if key == "Position" and self._class ~= nil and isAClass(self._class, "BasePart") and value ~= nil then
		self._props.Position = value
		self._props.CFrame = CFrame.new(value)
		fireChanged(self, key, value)
		return
	end
	if key == "Value" then
		self._props.Value = value
		fireChanged(self, "Value", value)
		return
	end

	-- setting an existing child by name reparents that child
	for _, c in self._children do
		if c._props.Name == key then
			if value == nil then
				c:Destroy()
			elseif type(value) == "table" and value.__instance then
				value.Parent = self
			end
			return
		end
	end

	self._props[key] = value
	fireChanged(self, key, value)
end

instanceMeta.__tostring = function(self)
	return self._props.Name or self._class
end

-- ---------------------------------------------------------------------------
-- Game / services fixtures
-- ---------------------------------------------------------------------------
local game = newInstance("DataModel")
game._props.Name = "Game"
game._props.PlaceId = 0
game._props.GameId = 0
game._props.JobId = "offline-lune-runner"
game._props.CreatorId = 0
game._props.GamePlaceVersion = 1
game._props.CreatorType = Enum.CreatorType.User
game._services = {}

local function service(className)
	local svc = game:GetService(className)
	return svc
end

local workspace = service("Workspace")
local shared = {}
G.game = game
G.workspace = workspace
G.Workspace = workspace
G.workspaceService = nil

-- CoreGui fixtures (used by getsenv/getloadedmodules tests)
local constantsFixture = nil
local animateFixture = nil
do
	local coreGui = service("CoreGui")
	local robloxGui = newInstance("Folder")
	robloxGui._props.Name = "RobloxGui"
	robloxGui.Parent = coreGui
	local modules = newInstance("Folder")
	modules._props.Name = "Modules"
	modules.Parent = robloxGui
	local common = newInstance("Folder")
	common._props.Name = "Common"
	common.Parent = modules
	local constants = newInstance("ModuleScript")
	constants._props.Name = "Constants"
	constants._props.Source = 'return { Answer = 42, Name = "Constants" }'
	constants.Parent = common
	constantsFixture = constants
end

-- Players / LocalPlayer fixtures
do
	local players = service("Players")
	local localPlayer = newInstance("Player")
	localPlayer._props.Name = "LocalPlayer"
	localPlayer._props.DisplayName = "LocalPlayer"
	localPlayer._props.UserId = 1
	localPlayer.Parent = players

	local character = newInstance("Model")
	character._props.Name = "LocalPlayer"
	character.Parent = workspace
	local root = newInstance("Part")
	root._props.Name = "HumanoidRootPart"
	root.Parent = character
	local head = newInstance("Part")
	head._props.Name = "Head"
	head.Parent = character
	local humanoid = newInstance("Humanoid")
	humanoid._props.Name = "Humanoid"
	humanoid.Parent = character
	local animate = newInstance("LocalScript")
	animate._props.Name = "Animate"
	animate._props.Source = "return true"
	animate.Parent = character
	animateFixture = animate
	character._props.PrimaryPart = root
	localPlayer._props.Character = character

	players._props.LocalPlayer = localPlayer
	players._props.PlayerAdded = newSignal("PlayerAdded")
	players._props.PlayerRemoving = newSignal("PlayerRemoving")

	local camera = newInstance("Camera")
	camera._props.Name = "Camera"
	camera._props.CameraSubject = humanoid
	camera.Parent = workspace
	workspace._props.CurrentCamera = camera
end

-- Misc service fixtures
do
	local runService = service("RunService")
	runService._props.Heartbeat = newSignal("Heartbeat")
	runService._props.RenderStepped = newSignal("RenderStepped")
	runService._props.Stepped = newSignal("Stepped")
	runService._props.PreRender = newSignal("PreRender")
	runService._props.PreSimulation = newSignal("PreSimulation")
	runService._props.PostSimulation = newSignal("PostSimulation")

	local uis = service("UserInputService")
	uis._props.InputBegan = newSignal("InputBegan")
	uis._props.InputEnded = newSignal("InputEnded")
	uis._props.InputChanged = newSignal("InputChanged")

	local replicatedStorage = service("ReplicatedStorage")
	local module = newInstance("ModuleScript")
	module._props.Name = "Shared"
	module._props.Source = "return {}"
	module.Parent = replicatedStorage
end

-- Task library
local taskLib = {
	spawn = luneTask.spawn,
	defer = luneTask.defer,
	delay = luneTask.delay,
	wait = luneTask.wait,
	cancel = luneTask.cancel,
}
G.task = taskLib
G.shared = shared
G.Instance = {
	new = function(className, parent)
		return newInstance(className, parent)
	end,
}
G.Game = game

-- Separate game environment (getrenv) with Roblox-style globals.
local gameEnv = {}
gameEnv._G = {}
gameEnv.delay = taskLib.delay
gameEnv.elapsedTime = function() return os.clock() end
gameEnv.printidentity = function() return nil end
gameEnv.settings = function() return {} end
gameEnv.spawn = taskLib.spawn
gameEnv.stats = function() return {} end
gameEnv.tick = function() return os.clock() end
gameEnv.time = function() return os.clock() end
gameEnv.typeof = function(value) return G.typeof(value) end
gameEnv.UserSettings = {}
gameEnv.version = function() return "0.0.0" end
gameEnv.wait = function(seconds) return taskLib.wait(seconds or 0) end
gameEnv.warn = function(...) end
gameEnv.ypcall = pcall
gameEnv.Enum = Enum
gameEnv.game = game
gameEnv.shared = shared
gameEnv.workspace = workspace
gameEnv.Workspace = workspace
local moduleRequireCache = nativeSetmetatable({}, { __mode = "k" })
gameEnv.require = function(module)
	if moduleRequireCache[module] ~= nil then
		return moduleRequireCache[module]
	end
	local source = type(module) == "table" and module.Source or ""
	local name = type(module) == "table" and module.Name or "ModuleScript"
	local fn = luau.load(source, { debugName = name })
	local result = fn()
	moduleRequireCache[module] = result
	return result
end

-- Getfenv / getgenv surface before loading the simulator
local nativeGetfenv = getfenv
local nativeSetfenv = setfenv
G.getgenv = function()
	return G
end
G.getrenv = function()
	return gameEnv
end
G.getfenv = function(target)
	if target == nil or target == 0 then
		return G
	end
	return nativeGetfenv(target)
end
G.setfenv = function(target, env)
	if type(target) == "function" or type(target) == "number" then
		return nativeSetfenv(target, env)
	end
	return target
end

G.getinstances = function()
	local list = { game }
	for _, d in game:GetDescendants() do
		list[#list + 1] = d
	end
	return list
end
G.getnilinstances = function()
	return {}
end
G.getscripts = function()
	local list = {}
	for _, d in game:GetDescendants() do
		if d:IsA("LuaSourceContainer") then
			list[#list + 1] = d
		end
	end
	return list
end
G.getloadedmodules = function()
	local list = {}
	for _, d in game:GetDescendants() do
		if d:IsA("ModuleScript") then
			list[#list + 1] = d
		end
	end
	return list
end
G.getrunningscripts = function()
	local list = {}
	for _, d in game:GetDescendants() do
		if d:IsA("LuaSourceContainer") and not d:IsA("ModuleScript") then
			list[#list + 1] = d
		end
	end
	return list
end
G.gethui = function()
	local folder = newInstance("Folder")
	folder._props.Name = "Inhaler_Hui"
	return folder
end
G.gethiddenprops = function(object)
	local out = {}
	if type(object) == "table" and object._props then
		for k, v in object._props do
			out[k] = v
		end
	end
	return out
end
G.gethiddenproperty = function(object, name)
	if name == "size_xml" then
		local value = hiddenProps[object]
		return value == nil and 5 or value, true
	end
	local ok, value = nativePcall(function()
		return object[name]
	end)
	return ok and value or nil, false
end
G.sethiddenproperty = function(object, name, value)
	if name == "size_xml" then
		hiddenProps[object] = value
		return true
	end
	local ok = nativePcall(function()
		object[name] = value
	end)
	return ok
end
G.isscriptable = function(object, name)
	if name == "size_xml" then
		return hiddenProps[object] == nil
	end
	return true
end
G.setscriptable = function(object, name, value)
	return true
end

-- typeof wrapper for pure-Lua instances and Drawing objects
local drawingObjects = nil
G.typeof = function(value)
	if nativeType(value) == "table" then
		if nativeRawget(value, "__instance") then
			return "Instance"
		end
		if nativeRawget(value, "__signal") then
			return "RBXScriptSignal"
		end
		if nativeRawget(value, "_isConnection") then
			return "RBXScriptConnection"
		end
		if drawingObjects and drawingObjects[value] then
			return "Drawing"
		end
		local ok, class = nativePcall(function()
			return value.ClassName
		end)
		if ok and class ~= nil then
			return "Instance"
		end
		if ok and value.Visible ~= nil and value.ZIndex ~= nil and value.Transparency ~= nil then
			return "Drawing"
		end
	end
	return nativeTypeof(value)
end

-- ---------------------------------------------------------------------------
-- Load simulator into this environment
-- ---------------------------------------------------------------------------
local executor = require("../dist/Inhaler_Executor")
local executorEnv, caps = executor.new({ native = false })
drawingObjects = executor.DrawingObjects

for name, value in executorEnv do
	if name ~= "_G" and name ~= "debug" and nativeRawget(G, name) == nil then
		G[name] = value
	end
end

-- Functions the simulator context looks up through env need to be present.
G.debug = executorEnv.debug or G.debug
G.getgenv = function()
	return G
end
G.getrenv = function()
	return gameEnv
end
G.getreg = executorEnv.getreg
G.getgc = executorEnv.getgc
G.getallthreads = executorEnv.getallthreads
G.filtergc = executorEnv.filtergc
G.getconnections = function(signal)
	if nativeType(signal) == "table" and nativeType(signal._connections) == "table" then
		return table.clone(signal._connections)
	end
	return {}
end
G.getcallbackvalue = function(object, property)
	local ok, value = nativePcall(function()
		return object[property]
	end)
	return ok and value or nil
end
G.getcallbackmember = G.getcallbackvalue
G.getsignalarguments = function(signal)
	if nativeType(signal) == "table" and nativeType(signal.LastArgs) == "table" then
		local out = {}
		for i = 1, signal.LastArgs.n or #signal.LastArgs do
			out[i] = signal.LastArgs[i]
		end
		return out
	end
	return {}
end
G.firesignal = function(signal, ...)
	if nativeType(signal) == "table" and nativeType(signal.Fire) == "function" then
		signal:Fire(...)
		return true
	end
	return false
end
G.getsignalargumentsinfo = function(signal)
	local args = G.getsignalarguments(signal)
	local info = {}
	for i = 1, #args do
		info[i] = { type = nativeTypeof(args[i]) }
	end
	return info
end

-- Metatable bookkeeping (matching the old host runner overrides)
local realSetMetatable = nativeSetmetatable
G.getmetatable = function(object)
	return nativeGetmetatable(object)
end
G.setmetatable = function(object, meta)
	rawMetas[object] = meta
	if nativeType(meta) == "table" and meta.__metatable ~= nil then
		local plain = {}
		for key, value in meta do
			if key ~= "__metatable" then
				plain[key] = value
			end
		end
		return realSetMetatable(object, plain)
	end
	return realSetMetatable(object, meta)
end
G.getrawmetatable = function(object)
	return rawMetas[object] ~= nil and rawMetas[object] or nativeGetmetatable(object)
end
G.setrawmetatable = function(object, meta)
	rawMetas[object] = meta
	nativePcall(realSetMetatable, object, meta)
	return object
end
local namecallHooks = setmetatable({}, { __mode = "k" })
local activeNamecallHook = nil
local activeNamecallRef = nil
local runnerNamecallMethod = nil
G.getnamecallmethod = function()
	return runnerNamecallMethod
end
G.setnamecallmethod = function(name)
	runnerNamecallMethod = name
	return true
end
G.hookmetamethod = function(object, method, hook)
	if method == "__namecall" and nativeType(object) == "table" and nativeRawget(object, "__instance") then
		if activeNamecallRef ~= nil and hook == activeNamecallRef then
			activeNamecallHook = nil
			activeNamecallRef = nil
			object._props.GetService = nil
			return hook
		end
		local base = classMethodTables.DataModel and classMethodTables.DataModel.GetService
		if base == nil then
			return nil
		end
		local originalRef = function(self, ...)
			return base(self, ...)
		end
		activeNamecallHook = hook
		activeNamecallRef = originalRef
		object._props.GetService = function(self, arg)
			runnerNamecallMethod = "GetService"
			if activeNamecallHook ~= nil then
				return activeNamecallHook(self, arg)
			end
			return originalRef(self, arg)
		end
		return originalRef
	end
	if method == "__namecall" then
		namecallHooks[object] = hook
		return function(...)
			return ...
		end
	end
	local meta = G.getrawmetatable(object)
	if nativeType(meta) ~= "table" then
		return nil
	end
	local original = meta[method]
	meta[method] = hook
	G.setmetatable(object, meta)
	return original
end

local frozen = nativeSetmetatable({}, { __mode = "k" })
local origIsReadonly = G.isreadonly
local origSetReadonly = G.setreadonly
local tableLib = {}
for key, value in table do
	tableLib[key] = value
end
tableLib.freeze = function(object)
	frozen[object] = true
	if origSetReadonly ~= nil then
		nativePcall(origSetReadonly, object, true)
	end
	return object
end
G.table = tableLib
G.isreadonly = function(object)
	return frozen[object] == true or (origIsReadonly ~= nil and origIsReadonly(object) == true)
end
G.setreadonly = function(object, value)
	frozen[object] = value == true
	if origSetReadonly ~= nil then
		nativePcall(origSetReadonly, object, value)
	end
	return object
end
G.makereadonly = function(object)
	G.setreadonly(object, true)
	return true
end
G.makewritable = function(object)
	G.setreadonly(object, false)
	return true
end

-- Script-grounded loader shims (Lune has no bytecode loader).
G.loadstring = function(source, chunkname)
	if nativeType(source) == "string" and source:byte(1) ~= nil and source:byte(1) < 32 then
		return nil, "Luau bytecode is not loadable in the simulator"
	end
	local ok, fn, err = nativePcall(nativeLoadstring, source, chunkname)
	if not ok then
		return nil, tostring(fn)
	end
	return fn, err
end
G.loadfile = function(path)
	local ok, content = nativePcall(G.readfile, path)
	if not ok or nativeType(content) ~= "string" then
		return nil, "no such file: " .. tostring(path)
	end
	return G.loadstring(content, "=" .. path)
end

local scriptableProps = nativeSetmetatable({}, { __mode = "k" })
G.isscriptable = function(object, name)
	if name == "size_xml" then
		return scriptableProps[object] == true
	end
	return true
end
G.setscriptable = function(object, name, value)
	if name == "size_xml" then
		local previous = scriptableProps[object] == true
		scriptableProps[object] = value == true
		return previous
	end
	return true
end

G.getnilinstances = function()
	return { newInstance("Folder") }
end
G.getloadedmodules = function()
	return { constantsFixture }
end
G.getrunningscripts = function()
	return { animateFixture }
end
G.getscripts = function()
	return { constantsFixture, animateFixture }
end
local scriptEnvCache = nativeSetmetatable({}, { __mode = "k" })
G.getsenv = function(script)
	if script == nil then
		return {}
	end
	local env = scriptEnvCache[script]
	if env == nil then
		env = { script = script }
		scriptEnvCache[script] = env
	end
	return env
end

G.cache = G.cache or {}
G.cache.iscached = function(object)
	return cacheCached[object] == true and cacheInvalid[object] ~= true
end
G.cache.invalidate = function(object)
	cacheInvalid[object] = true
	cacheCached[object] = false
end
G.cache.replace = function(object, replacement)
	cacheReplaced[object] = replacement
	cacheCached[object] = false
	return replacement
end

G.firetouchinterest = function(part, transmitter, toggle)
	if nativeType(part) == "table" and toggle == 0 then
		local signal = part._signals and part._signals.Touched
		if signal == nil then
			signal = touchSignal(part, "Touched")
		end
		if signal ~= nil then
			signal:Fire(part, transmitter)
		end
	end
	return true
end

-- Injection of current simulator env into the global table for inline tests
for name, value in executorEnv do
	if name ~= "_G" and name ~= "debug" then
		if nativeRawget(G, name) == nil then
			G[name] = value
		end
	end
end

-- ---------------------------------------------------------------------------
-- Run BetterUNCCheckEnv.lua
-- ---------------------------------------------------------------------------
local source = fs.readFile(root .. "/test/BetterUNCCheckEnv.lua")
local ok, fn = nativePcall(luau.load, source, { debugName = "BetterUNCCheckEnv" })
if not ok then
	warnf("failed to load BetterUNCCheckEnv:", fn)
	process.exit(1)
end

local called, err = nativeXpcall(fn, function(e)
	return tostring(e) .. "\n" .. debug.traceback()
end)
if not called then
	warnf("BetterUNCCheckEnv crashed:", err)
	process.exit(1)
end
