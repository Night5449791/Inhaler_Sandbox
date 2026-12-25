-- Simulated Drawing API: objects are Lua tables registered in DrawingObjects so
-- isrenderobj / getrenderproperty / setrenderproperty work on them.

local DrawingObjects = InhalerExecutor.DrawingObjects
if type(DrawingObjects) ~= 'table' then
	DrawingObjects = setmetatable({}, {__mode = 'k'})
	InhalerExecutor.DrawingObjects = DrawingObjects
end

local Fonts = {
	UI = 0,
	System = 1,
	Plex = 2,
	Monospace = 3,
	SystemBold = 4,
	Gotham = 5,
	GothamBold = 6,
	GothamBlack = 7,
	Arial = 8,
	ArialBold = 9,
	SourceSans = 10,
	SourceSansBold = 11,
	SourceSansSemibold = 12,
	SourceSansLight = 13,
	SourceSansItalic = 14,
	Bodoni = 15,
	Garamond = 16,
	Cartoon = 17,
	Code = 18,
	Highway = 19,
	SciFi = 20,
	Arcade = 21,
	Fantasy = 22,
	Antique = 23
}

local Color3 = function(r, g, b)
	return InhalerExecutor.color3(r, g, b)
end

local Vector2 = function(x, y)
	return InhalerExecutor.vector2(x, y)
end

local Object3D = {
	Visible = true,
	ZIndex = 1,
	Transparency = 1,
	Color = Color3(1, 1, 1),
	Thickness = 1,
	Filled = false,
	Position = Vector2(0, 0),
	Size = Vector2(100, 100),
	Text = '',
	Font = Fonts.UI,
	Center = false,
	Outline = false,
	OutlineColor = Color3(0, 0, 0),
	From = Vector2(0, 0),
	To = Vector2(100, 100),
	PointA = Vector2(0, 0),
	PointB = Vector2(100, 0),
	PointC = Vector2(50, 100),
	PointD = Vector2(0, 100),
	Radius = 50,
	Angle = 360,
	NumSides = 32,
	Rotation = 0,
	Corner = Vector2(0, 0),
	Data = '',
	Removed = false
}

local Defaults = {
	Line = {From = Object3D.From, To = Object3D.To},
	Text = {Text = '', Size = Object3D.Size, Center = false, Outline = false, Font = Fonts.UI},
	Image = {Data = '', Size = Object3D.Size, Position = Object3D.Position},
	Circle = {Radius = 50, Filled = false, NumSides = 32},
	Square = {Size = Object3D.Size, Position = Object3D.Position, Filled = false},
	Triangle = {PointA = Object3D.PointA, PointB = Object3D.PointB, PointC = Object3D.PointC},
	Quad = {PointA = Object3D.PointA, PointB = Object3D.PointB, PointC = Object3D.PointC, PointD = Object3D.PointD},
	Polygon = {Filled = true, Thickness = 1},
	Arc = {Radius = 50, Angle = 360, Position = Object3D.Position}
}

local ObjectMetatable = {}
ObjectMetatable.__index = function(self, key)
	local defaults = rawget(self, '__defaults')
	if defaults and defaults[key] ~= nil then
		return defaults[key]
	end
	return Object3D[key]
end

ObjectMetatable.__newindex = function(self, key, value)
	rawset(self, key, value)
end

ObjectMetatable.__tostring = function(self)
	return 'Drawing('..tostring(rawget(self, '__type'))..')'
end

local function newObject(objectType)
	objectType = tostring(objectType)

	local defaults = Defaults[objectType]
	if not defaults then
		error('Inhaler_Executor: unsupported Drawing type '..objectType, 2)
	end

	local object = setmetatable({
		__type = objectType,
		__defaults = defaults,
		Visible = true,
		ZIndex = 1,
		Transparency = 1,
		Color = Object3D.Color,
		Thickness = 1
	}, ObjectMetatable)

	function object:Remove()
		self.Visible = false
		self.Removed = true
		DrawingObjects[self] = nil
	end

	function object:Destroy()
		self:Remove()
	end

	DrawingObjects[object] = true
	return object
end

local Drawing = {
	Fonts = Fonts,
	new = function(objectType)
		return newObject(objectType)
	end,
	clear = function()
		for object in DrawingObjects do
			pcall(function()
				object.Visible = false
				object.Removed = true
			end)
		end
		table.clear(DrawingObjects)
	end
}

InhalerExecutor.Drawing = Drawing

local function define(name, provider, kind)
	InhalerExecutor.define(name, provider, kind)
end

define('Drawing', function(context)
	return Drawing
end, 'table')

define('cleardrawcache', function(context)
	return function()
		Drawing.clear()
	end
end)
