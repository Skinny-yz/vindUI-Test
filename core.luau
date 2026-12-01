--!nonstrict
local TweenService      = game:GetService("TweenService")
local Players           = game:GetService("Players")
local UserInputService  = game:GetService("UserInputService")
local RunService        = game:GetService("RunService")
local TextService       = game:GetService("TextService")
local Lighting          = game:GetService("Lighting")
local HttpService       = game:GetService("HttpService")
local GuiService        = game:GetService("GuiService")

local LocalPlayer = Players.LocalPlayer
local PlayerGui   = LocalPlayer:WaitForChild("PlayerGui")

local IsMobileDevice = UserInputService.TouchEnabled and not UserInputService.MouseEnabled

local NullUI = {}
NullUI.__index = NullUI
NullUI.Version = "2.9.0-modular"
NullUI.Flags = {}
NullUI._Windows = {}
NullUI._InteractionActive = false

local function GetGlobalTable()
	local ok, g = pcall(function()
		if getgenv then return getgenv() end
		return _G
	end)
	return (ok and g) or _G
end

do
	local globalTable = GetGlobalTable()
	local previousUnload = globalTable.__NullUI_Unload
	globalTable.__NullUI_Unload = nil
	if type(previousUnload) == "function" then
		pcall(previousUnload)
	end
end

local Janitor = {}
Janitor.__index = Janitor

function Janitor.new()
	return setmetatable({ _items = {}, _dead = false }, Janitor)
end

function Janitor:Add(item)
	if self._dead then
		if typeof(item) == "RBXScriptConnection" then
			item:Disconnect()
		elseif typeof(item) == "Instance" then
			item:Destroy()
		end
		return item
	end
	table.insert(self._items, item)
	return item
end

function Janitor:Destroy()
	if self._dead then return end
	self._dead = true
	for i = #self._items, 1, -1 do
		local item = self._items[i]
		self._items[i] = nil
		local t = typeof(item)
		if t == "RBXScriptConnection" then
			pcall(function() item:Disconnect() end)
		elseif t == "Instance" then
			pcall(function() item:Destroy() end)
		elseif t == "function" then
			pcall(item)
		elseif t == "table" and type(item.Destroy) == "function" then
			pcall(function() item:Destroy() end)
		end
	end
end

local LibJanitor = Janitor.new()

local UIJobs = {}
local function ScheduleUI(key, callback) UIJobs[key] = callback end
LibJanitor:Add(RunService.Heartbeat:Connect(function()
	local batch = UIJobs
	UIJobs = {}
	for _, callback in pairs(batch) do
		local ok, err = pcall(callback)
		if not ok then warn("VindUI layout: " .. tostring(err)) end
	end
end))
LibJanitor:Add(function() table.clear(UIJobs) end)

-- Keep user callbacks asynchronous, but report failures inside the UI.
-- The protected call must run inside the spawned thread to catch its errors.
local function SpawnCallback(callback, ...)
	if callback == nil then return end
	return task.spawn(function(...)
		local message
		local ok, traceback = xpcall(function(...)
			callback(...)
		end, function(err)
			local converted, text = pcall(tostring, err)
			message = converted and text or "Unknown callback error"
			return debug.traceback(message, 2)
		end, ...)
		if ok then return end
		warn("[VindUI] Callback Error: " .. tostring(traceback))
		-- A broken notification renderer must not cause another callback error.
		local notified, notifyError = pcall(function()
			NullUI:Notify({
				Title = "Callback Error",
				Text = message,
				Type = "error",
				Duration = 5,
			})
		end)
		if not notified then warn("[VindUI] Could not show callback error: " .. tostring(notifyError)) end
	end, ...)
end

local function MakeSignal()
	local listeners = {}
	return {
		Fire = function(...)
			for _, fn in ipairs(table.clone(listeners)) do
				SpawnCallback(fn, ...)
			end
		end,
		Connect = function(fn)
			table.insert(listeners, fn)
			return {
				Disconnect = function()
					local i = table.find(listeners, fn)
					if i then table.remove(listeners, i) end
				end,
			}
		end,
		Clear = function()
			table.clear(listeners)
		end,
	}
end

local function SafeClamp(value, lo, hi)
	if hi < lo then return lo end
	return math.clamp(value, lo, hi)
end

local function SafeAlpha(value, min, max)
	local range = max - min
	if range == 0 then return 0 end
	return math.clamp((value - min) / range, 0, 1)
end

local function SnapToIncrement(raw, min, max, increment)
	if increment <= 0 then increment = 1 end
	local snapped = math.floor((raw - min) / increment + 0.5) * increment + min
	snapped = math.clamp(snapped, min, max)
	local decimals = 0
	local probe = increment
	while decimals < 6 and math.abs(probe - math.floor(probe + 0.5)) > 1e-9 do
		probe = probe * 10
		decimals = decimals + 1
	end
	local factor = 10 ^ decimals
	return math.floor(snapped * factor + (snapped >= 0 and 0.5 or -0.5)) / factor
end

local function FormatNumber(v)
	if math.abs(v - math.floor(v + 0.5)) < 1e-9 then
		return tostring(math.floor(v + 0.5))
	end
	return string.format("%.4g", v)
end

local ACRYLIC_DOF_NAME = "NullUI_AcrylicDOF"
local ACRYLIC_DISTANCE = 0.001
local ACRYLIC_TRANSPARENCY = 0.98
local AcrylicDOF = nil
local AcrylicControllers = {}
local CameraConnections = {}
local AcrylicShuttingDown = false

NullUI.Config = { Blur = true, MaxNotifications = 5 }

local function DisconnectCameraSignals()
	for i = #CameraConnections, 1, -1 do
		CameraConnections[i]:Disconnect()
		CameraConnections[i] = nil
	end
end

local function EnsureAcrylicDOF()
	if AcrylicDOF and AcrylicDOF.Parent then return AcrylicDOF end
	local stale = Lighting:FindFirstChild(ACRYLIC_DOF_NAME)
	if stale then stale:Destroy() end

	local dof = Instance.new("DepthOfFieldEffect")
	dof.Name = ACRYLIC_DOF_NAME
	dof.FarIntensity = 0
	dof.FocusDistance = 0.05
	dof.InFocusRadius = 0.1
	dof.NearIntensity = 1
	dof.Enabled = false
	dof.Parent = Lighting
	AcrylicDOF = dof
	LibJanitor:Add(dof)
	return dof
end

local function RefreshAcrylicEffect()
	if AcrylicShuttingDown then return end
	local dof = EnsureAcrylicDOF()
	dof.Enabled = NullUI.Config.Blur ~= false and #AcrylicControllers > 0
end

local function UpdateAllAcrylic()
	for index = #AcrylicControllers, 1, -1 do
		local controller = AcrylicControllers[index]
		if controller.Destroyed then
			table.remove(AcrylicControllers, index)
		else
			controller:Update()
		end
	end
end

local function BindAcrylicCamera(camera)
	DisconnectCameraSignals()
	if not camera then return end

	local function connect(property)
		table.insert(CameraConnections,
			camera:GetPropertyChangedSignal(property):Connect(UpdateAllAcrylic))
	end
	connect("CFrame")
	connect("ViewportSize")
	connect("FieldOfView")
	UpdateAllAcrylic()
end

local function CreateWindowAcrylic(guiObject)
	local folder = Instance.new("Folder")
	folder.Name = "NullUI_AcrylicWindow"

	local part = Instance.new("Part")
	part.Name = "Glass"
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.CastShadow = false
	part.Locked = true
	part.Material = Enum.Material.Glass
	part.Color = Color3.new(0, 0, 0)
	part.Reflectance = 0
	part.Size = Vector3.new(1, 1, 0.001)
	part.Transparency = 1
	part.Parent = folder

	local mesh = Instance.new("SpecialMesh")
	mesh.Name = "AcrylicMesh"
	mesh.MeshType = Enum.MeshType.Brick
	mesh.Offset = Vector3.new(0, 0, -0.000001)
	mesh.Scale = Vector3.new(1, 1, 0.001)
	mesh.Parent = part

	local controller = {
		Gui = guiObject,
		Folder = folder,
		Part = part,
		Mesh = mesh,
		Connections = {},
		Destroyed = false,
	}

	function controller:Update()
		if self.Destroyed then return end
		if self.Suspended then
			self.Part.Transparency = 1
			return
		end
		local camera = workspace.CurrentCamera
		local gui = self.Gui
		if not camera or not gui or not gui.Parent then
			self.Part.Transparency = 1
			return
		end

		if self.Folder.Parent ~= camera then
			self.Folder.Parent = camera
		end

		local size = gui.AbsoluteSize
		local visible = NullUI.Config.Blur ~= false
			and gui.Visible and size.X > 2 and size.Y > 2
		local transparency = visible and ACRYLIC_TRANSPARENCY or 1
  if self.Part.Transparency ~= transparency then self.Part.Transparency = transparency end
		if not visible then self._lastGeometry = nil; return end
  local renderPose = camera:GetRenderCFrame()
  local last = self._lastGeometry
  if last and last.Camera == camera and last.Pose == renderPose
   and last.Size == size and last.Position == gui.AbsolutePosition
   and last.Viewport == camera.ViewportSize and last.Fov == camera.FieldOfView then return end
  self._lastGeometry = {Camera = camera, Pose = renderPose, Size = size,
   Position = gui.AbsolutePosition, Viewport = camera.ViewportSize, Fov = camera.FieldOfView}

		local edgeInset = math.clamp(camera.ViewportSize.Y * 0.012, 8, 18)
		local position = gui.AbsolutePosition + Vector2.new(edgeInset, edgeInset)
		local panelSize = Vector2.new(
			math.max(1, size.X - edgeInset * 2),
			math.max(1, size.Y - edgeInset * 2)
		)

		if self._projection and self._projection.Size == size and self._projection.Position == gui.AbsolutePosition
   and self._projection.Viewport == camera.ViewportSize and self._projection.Fov == camera.FieldOfView
   and self._projection.Camera == camera then
   self.Part.CFrame = renderPose * self._projection.LocalFrame
   return
  end
  local function ScreenToWorld(point)
			local ray = camera:ScreenPointToRay(point.X, point.Y)
			return ray.Origin + ray.Direction * ACRYLIC_DISTANCE
		end

		local topLeft3D = ScreenToWorld(position)
		local topRight3D = ScreenToWorld(position + Vector2.new(panelSize.X, 0))
		local bottomRight3D = ScreenToWorld(position + panelSize)
		local width = (topRight3D - topLeft3D).Magnitude
		local height = (bottomRight3D - topRight3D).Magnitude
		local renderCFrame = renderPose

		self.Part.CFrame = CFrame.fromMatrix(
			(topLeft3D + bottomRight3D) / 2,
			renderCFrame.XVector,
			renderCFrame.YVector,
			renderCFrame.ZVector
		)
		self.Mesh.Scale = Vector3.new(width, height, 0.001)
  self._projection = {Camera = camera, Size = size, Position = gui.AbsolutePosition,
   Viewport = camera.ViewportSize, Fov = camera.FieldOfView,
   LocalFrame = renderPose:ToObjectSpace(self.Part.CFrame)}
	end

	function controller:SetSuspended(suspended)
		if self.Destroyed then return end
		self.Suspended = suspended == true
		if self.Suspended then
			self._lastGeometry = nil
			self._projection = nil
			self.Part.Transparency = 1
		else
			self:Update()
		end
	end

	function controller:Destroy()
		if self.Destroyed then return end
		self.Destroyed = true
		for _, connection in ipairs(self.Connections) do
			connection:Disconnect()
		end
		table.clear(self.Connections)
		local index = table.find(AcrylicControllers, self)
		if index then table.remove(AcrylicControllers, index) end
		if self.Folder then self.Folder:Destroy() end
		RefreshAcrylicEffect()
	end

	for _, property in ipairs({ "AbsolutePosition", "AbsoluteSize", "Visible" }) do
		table.insert(controller.Connections,
			guiObject:GetPropertyChangedSignal(property):Connect(function()
				controller:Update()
			end))
	end
	table.insert(controller.Connections, guiObject.AncestryChanged:Connect(function()
		if not guiObject.Parent then controller:Destroy() end
	end))

	table.insert(AcrylicControllers, controller)
	RefreshAcrylicEffect()
	controller:Update()
	return controller
end

BindAcrylicCamera(workspace.CurrentCamera)
LibJanitor:Add(workspace:GetPropertyChangedSignal("CurrentCamera"):Connect(function()
	BindAcrylicCamera(workspace.CurrentCamera)
end))
LibJanitor:Add(function()
	DisconnectCameraSignals()
end)

function NullUI:SetBlurEnabled(enabled)
	NullUI.Config.Blur = enabled and true or false
	RefreshAcrylicEffect()
	UpdateAllAcrylic()
end

local function DestroyAllAcrylicControllers()
	for index = #AcrylicControllers, 1, -1 do
		AcrylicControllers[index]:Destroy()
	end
	table.clear(AcrylicControllers)
end

local ASSETS_FOLDER = "NullUI/Assets"

local function hasFn(name)
	local ok, fn = pcall(function()
		if getgenv then
			local v = getgenv()[name]
			if type(v) == "function" then return v end
		end
		if getfenv then
			local v = getfenv(1)[name]
			if type(v) == "function" then return v end
		end
		return _G[name]
	end)
	if ok and type(fn) == "function" then return fn end
	return nil
end

local fn_isfolder    = hasFn("isfolder")
local fn_makefolder  = hasFn("makefolder")
local fn_isfile      = hasFn("isfile")
local fn_writefile   = hasFn("writefile")
local fn_readfile    = hasFn("readfile")
local fn_delfile     = hasFn("delfile")
local fn_listfiles   = hasFn("listfiles")
local fn_customasset = hasFn("getcustomasset") or hasFn("getsynasset")
local fn_http_request = hasFn("request") or hasFn("http_request")

local function EnsureAssetsFolder()
	if not (fn_isfolder and fn_makefolder) then return false end
	local ok = pcall(function()
		if not fn_isfolder("NullUI") then fn_makefolder("NullUI") end
		if not fn_isfolder(ASSETS_FOLDER) then fn_makefolder(ASSETS_FOLDER) end
	end)
	return ok
end

local function PrivateTabFlagPath(name)
	local safe = tostring(name or ""):gsub("[^%w_%-]", "_")
	return "NullUI/PrivateTab_" .. safe .. ".remember"
end

local function IsPrivateTabRemembered(name)
	if not fn_isfile then return false end
	local ok, exists = pcall(fn_isfile, PrivateTabFlagPath(name))
	return ok and exists == true
end

local function SetPrivateTabRemembered(name, remember)
	local path = PrivateTabFlagPath(name)
	if remember then
		if not fn_writefile then return end
		EnsureAssetsFolder()
		pcall(fn_writefile, path, "1")
	else
		if not (fn_isfile and fn_delfile) then return end
		local ok, exists = pcall(fn_isfile, path)
		if ok and exists then pcall(fn_delfile, path) end
	end
end

local RunCountPath = "NullUI/RunCount.txt"

local function BumpRunCount()
	local count = 1
	if fn_isfile and fn_readfile and fn_isfile(RunCountPath) then
		local ok, data = pcall(fn_readfile, RunCountPath)
		local n = ok and tonumber(data)
		if n then count = math.floor(n) + 1 end
	end
	if fn_writefile then
		EnsureAssetsFolder()
		pcall(fn_writefile, RunCountPath, tostring(count))
	end
	return count
end

local function GetExecutorName()
	local ok, name, version = pcall(function()
		if identifyexecutor then return identifyexecutor() end
		if getexecutorname then return getexecutorname() end
		if syn and syn.get_executor_name then return syn.get_executor_name() end
		return nil
	end)
	if ok and name and name ~= "" then
		return version and version ~= "" and (tostring(name) .. " " .. tostring(version)) or tostring(name)
	end
	return "Unknown"
end

local function FormatClock(minutesAfterMidnight)
	minutesAfterMidnight = minutesAfterMidnight or 0
	local h = math.floor(minutesAfterMidnight / 60) % 24
	local m = math.floor(minutesAfterMidnight % 60)
	local suffix = h >= 12 and "PM" or "AM"
	local h12 = h % 12
	if h12 == 0 then h12 = 12 end
	return string.format("%02d:%02d %s", h12, m, suffix)
end

local function LooksLikeFontFile(data)
	if type(data) ~= "string" or #data < 4096 then return false end
	local sig = data:sub(1, 4)
	return sig == "\0\1\0\0"
		or sig == "OTTO"
		or sig == "true"
		or sig == "ttcf"
		or sig == "wOFF"
		or sig == "wOF2"
end

local function DownloadFontFile(path, url)
	if not (fn_isfile and fn_writefile) then return false end

	local cached = nil
	if fn_isfile(path) and fn_readfile then
		local ok, data = pcall(fn_readfile, path)
		if ok and LooksLikeFontFile(data) then
			return true
		end
		cached = ok and data or nil
	end

	if cached ~= nil and fn_delfile then
		pcall(fn_delfile, path)
	end

	local ok, body = pcall(function() return game:HttpGet(url) end)
	if not ok or not LooksLikeFontFile(body) then
		return false
	end

	local wrote = pcall(fn_writefile, path, body)
	return wrote
end

local function LoadCustomFigtree()
	if not (fn_customasset and fn_writefile) then return nil end

	local okFolder = EnsureAssetsFolder()
	if not okFolder then return nil end

	local base = "https://raw.githubusercontent.com/Skinny-yz/NullUI-Assets/main/fonts/"
	local semiPath = ASSETS_FOLDER .. "/Figtree-SemiBold.ttf"
	local regPath  = ASSETS_FOLDER .. "/Figtree-Medium.ttf"

	if not DownloadFontFile(semiPath, base .. "Figtree-SemiBold.ttf") then
		return nil
	end
	local hasRegular = DownloadFontFile(regPath, base .. "Figtree-Medium.ttf")
	if not hasRegular then regPath = semiPath end

	local result = nil
	pcall(function()
		local family = {
			name = "Figtree",
			faces = {
				{ name = "Regular",  weight = 400, style = "normal", assetId = fn_customasset(regPath) },
				{ name = "SemiBold", weight = 600, style = "normal", assetId = fn_customasset(semiPath) },
			},
		}
		local familyPath = ASSETS_FOLDER .. "/Figtree.font"
		fn_writefile(familyPath, HttpService:JSONEncode(family))

		local asset = fn_customasset(familyPath)
		result = {
			Regular  = Font.new(asset, Enum.FontWeight.Regular,  Enum.FontStyle.Normal),
			SemiBold = Font.new(asset, Enum.FontWeight.SemiBold, Enum.FontStyle.Normal),
		}
	end)

	return result
end

local function LoadFonts()
	local custom = LoadCustomFigtree()
	if custom and custom.Regular and custom.SemiBold then
		return custom
	end

	local ok, native = pcall(function()
		return {
			Regular  = Font.new("rbxasset://fonts/families/Figtree.json", Enum.FontWeight.Regular,  Enum.FontStyle.Normal),
			SemiBold = Font.new("rbxasset://fonts/families/Figtree.json", Enum.FontWeight.SemiBold, Enum.FontStyle.Normal),
		}
	end)
	if ok and native then return native end

	return {
		Regular  = Font.fromEnum(Enum.Font.Gotham),
		SemiBold = Font.fromEnum(Enum.Font.GothamSemibold),
	}
end

local Fonts = LoadFonts()
local FontPresetNames = {"Figtree"}
local FontPresets = {
	Figtree = {Regular = Fonts.Regular, SemiBold = Fonts.SemiBold, Measure = Enum.Font.GothamSemibold},
}

local function AddFontPreset(displayName, regularFont, measureFont)
	if not regularFont then return end
	local ok, semibold = pcall(function()
		return Font.new(regularFont.Family, Enum.FontWeight.SemiBold, Enum.FontStyle.Normal)
	end)
	if not ok then semibold = regularFont end
	FontPresets[displayName] = {
		Regular = regularFont,
		SemiBold = semibold,
		Measure = measureFont,
	}
	table.insert(FontPresetNames, displayName)
end

local function AddEnumFontPreset(displayName, enumName, measureEnumName)
	local ok, regularFont = pcall(function()
		return Font.fromEnum(Enum.Font[enumName])
	end)
	if not ok then return end
	local measureFont = Enum.Font[measureEnumName or enumName] or Enum.Font.GothamSemibold
	AddFontPreset(displayName, regularFont, measureFont)
end

local function AddNamedFontPreset(displayName, familyName, measureEnumName)
	local ok, regularFont = pcall(function()
		return Font.fromName(familyName, Enum.FontWeight.Regular, Enum.FontStyle.Normal)
	end)
	if not ok then return end
	local measureFont = Enum.Font[measureEnumName or "Roboto"] or Enum.Font.GothamSemibold
	AddFontPreset(displayName, regularFont, measureFont)
end

-- Inter is included when the Roblox client has that built-in family available.
AddNamedFontPreset("Inter", "Inter", "Roboto")
AddEnumFontPreset("Gotham", "Gotham", "GothamSemibold")
AddEnumFontPreset("Roboto", "Roboto")
AddEnumFontPreset("Nunito", "Nunito")
AddEnumFontPreset("Source Sans", "SourceSans", "SourceSansSemibold")
AddEnumFontPreset("Ubuntu", "Ubuntu")
AddEnumFontPreset("Roboto Condensed", "RobotoCondensed")
AddEnumFontPreset("Builder Sans", "BuilderSans", "BuilderSansMedium")
AddEnumFontPreset("Merriweather", "Merriweather")
AddEnumFontPreset("Arial", "Arial")
AddEnumFontPreset("Code", "Code")

NullUI.Theme = {
	Background     = Color3.fromRGB(18, 20, 27),
	Surface        = Color3.fromRGB(30, 34, 44),
	Text           = Color3.fromRGB(241, 243, 248),
	TextDim        = Color3.fromRGB(165, 173, 188),
	Accent         = Color3.fromRGB(143, 159, 225),
	Danger         = Color3.fromRGB(221, 128, 145),

	Font           = Fonts.SemiBold,
	FontRegular    = Fonts.Regular,

	MeasureFont    = Enum.Font.GothamSemibold,

	CornerRadius   = 16,
	CornerRadiusSm = 8,
	Margin         = 14,
	AnimFast       = 0.15,
	AnimSlow       = 0.32,
}
NullUI._FontName = "Figtree"

local ThemeBindings = setmetatable({}, {__mode = "k"})
local ThemeTweens = setmetatable({}, {__mode = "k"})
local ThemePresets = {
 Dark = {{18,20,27},{30,34,44},{241,243,248},{165,173,188},{143,159,225}},
 Light = {{247,246,243},{235,233,227},{43,48,59},{116,122,136},{98,118,194}},
 Midnight = {{14,20,31},{25,34,50},{233,239,249},{151,165,188},{123,165,222}},
 Forest = {{17,27,23},{29,43,35},{233,241,235},{151,173,158},{125,191,147}},
 Ocean = {{15,25,33},{25,39,49},{233,243,247},{151,177,187},{104,190,208}},
 Sakura = {{31,23,32},{46,34,48},{248,239,246},{185,158,180},{218,142,183}},
 Amethyst = {{23,20,34},{36,31,52},{243,239,252},{171,160,194},{165,139,224}},
 Amber = {{31,25,19},{46,38,29},{249,243,233},{181,164,141},{217,165,99}},
 Nord = {{28,32,39},{40,46,56},{236,239,244},{167,176,190},{136,192,208}},
 Mint = {{19,29,28},{29,44,42},{232,244,240},{154,180,173},{116,196,169}},
}
local ThemePresetNames = {"Dark", "Light", "Midnight", "Forest", "Ocean", "Sakura", "Amethyst", "Amber", "Nord", "Mint"}
local CustomThemes = {}
function NullUI:GetThemes()
	local names = table.clone(ThemePresetNames)
	for name in pairs(CustomThemes) do table.insert(names, name) end
	table.sort(names, function(a, b)
		local ai, bi = table.find(ThemePresetNames, a), table.find(ThemePresetNames, b)
		if ai and bi then return ai < bi end
		if ai then return true end
		if bi then return false end
		return string.lower(a) < string.lower(b)
	end)
	return names
end
local BaseThemeTokens = {"Background", "Surface", "Text", "TextDim", "Accent"}
local CustomThemePath = ASSETS_FOLDER .. "/themes.json"
local function CompletePalette(base)
 local light = base.Background.R*.2126 + base.Background.G*.7152 + base.Background.B*.0722 > .5
 local accentLight = base.Accent.R*.2126 + base.Accent.G*.7152 + base.Accent.B*.0722 > .55
 local result = table.clone(base)
 result.Border = base.TextDim:Lerp(base.Surface, .68)
 result.Card = base.Surface:Lerp(base.Text, light and .12 or .18)
 result.ToggleOn = base.Accent
 result.ToggleOff = base.Surface:Lerp(base.TextDim, .19)
 result.ToggleKnob = base.Text
 result.OnAccent = accentLight and Color3.fromRGB(18,22,28) or Color3.fromRGB(250,251,255)
 result.ToggleKnobOn = result.OnAccent
 result.SliderFill = base.Accent
 result.SliderKnob = base.Accent
 result.Info = light and Color3.fromRGB(65,98,164) or Color3.fromRGB(135,178,224)
 result.Success = light and Color3.fromRGB(51,119,85) or Color3.fromRGB(123,190,144)
 result.Warning = light and Color3.fromRGB(141,100,48) or Color3.fromRGB(218,181,111)
 result.Danger = light and Color3.fromRGB(170,76,93) or Color3.fromRGB(221,128,145)
 return result
end
for token, color in pairs(CompletePalette(NullUI.Theme)) do NullUI.Theme[token] = color end
local function ColorToRGB(color)
	return {math.floor(color.R * 255 + 0.5), math.floor(color.G * 255 + 0.5), math.floor(color.B * 255 + 0.5)}
end
local function RGBToColor(value)
	if type(value) ~= "table" or #value < 3 then return nil end
	local r, g, b = tonumber(value[1]), tonumber(value[2]), tonumber(value[3])
	if not (r and g and b) then return nil end
	return Color3.fromRGB(math.clamp(r, 0, 255), math.clamp(g, 0, 255), math.clamp(b, 0, 255))
end
local function LoadCustomThemes()
	if not fn_readfile then return end
	local ok, raw = pcall(fn_readfile, CustomThemePath)
	if not ok or type(raw) ~= "string" then return end
	local decodedOk, decoded = pcall(function() return HttpService:JSONDecode(raw) end)
	if not decodedOk or type(decoded) ~= "table" then return end
	for name, palette in pairs(decoded) do
		if type(name) == "string" and name ~= "" and type(palette) == "table" and not ThemePresets[name] then
			local clean = {}
			for token, rgb in pairs(palette) do
				if typeof(NullUI.Theme[token]) == "Color3" then
					local color = RGBToColor(rgb)
					if color then clean[token] = color end
				end
			end
			if next(clean) then CustomThemes[name] = clean end
		end
	end
end
local function PersistCustomThemes()
	if not fn_writefile then return false end
	local encoded = {}
	for name, palette in pairs(CustomThemes) do
		encoded[name] = {}
		for token, color in pairs(palette) do encoded[name][token] = ColorToRGB(color) end
	end
	local ok = pcall(function()
		EnsureAssetsFolder()
		fn_writefile(CustomThemePath, HttpService:JSONEncode(encoded))
	end)
	return ok
end
LoadCustomThemes()
function NullUI:SaveTheme(name)
	name = tostring(name or ""):match("^%s*(.-)%s*$")
	assert(name ~= "", "Theme name cannot be empty")
	assert(#name <= 32, "Theme name must be 32 characters or less")
	assert(not ThemePresets[name], "Choose a different name; this preset already exists")
	local palette = {}
	for token, color in pairs(self.Theme) do
		if typeof(color) == "Color3" then palette[token] = color end
	end
	CustomThemes[name] = palette
	local saved = PersistCustomThemes()
	self._ThemeName = name
	return saved, saved and "Theme saved" or "Theme is available until this session ends; file saving is unavailable", name
end
function NullUI:DeleteTheme(name)
	if not CustomThemes[name] then return false end
	CustomThemes[name] = nil
	PersistCustomThemes()
	if self._ThemeName == name then self:SetTheme("Dark") end
	return true
end
local function ThemeValue(token)
 return {_ThemeToken = token}
end
local function ResolveTheme(binding)
 if type(binding) == "function" then return binding(NullUI.Theme) end
 return NullUI.Theme[binding]
end
local function BindTheme(instance, property, token)
 local bindings = ThemeBindings[instance] or {}
 ThemeBindings[instance] = bindings
 bindings[property] = token
 instance[property] = ResolveTheme(token)
end
function NullUI:SetTheme(value)
 local colors
 if type(value) == "string" then
  if ThemePresets[value] then
   local base = {}
   for i, token in ipairs(BaseThemeTokens) do base[token] = Color3.fromRGB(table.unpack(ThemePresets[value][i])) end
   colors = CompletePalette(base)
  elseif CustomThemes[value] then
   local saved = CustomThemes[value]
   local base = {}
   for _, token in ipairs(BaseThemeTokens) do base[token] = saved[token] or self.Theme[token] end
   colors = CompletePalette(base)
   for token, color in pairs(saved) do colors[token] = color end
  else
   error("Unknown theme: " .. value, 2)
  end
  self._ThemeName = value
 else
  assert(type(value) == "table", "Theme must be a name or color table")
  colors = table.clone(value)
  local baseChanged = false
  local base = {}
  for _, token in ipairs(BaseThemeTokens) do
   base[token] = typeof(value[token]) == "Color3" and value[token] or self.Theme[token]
   if typeof(value[token]) == "Color3" then baseChanged = true end
  end
  if baseChanged then
   colors = CompletePalette(base)
   for token, color in pairs(value) do colors[token] = color end
  end
  self._ThemeName = "Custom"
 end
 for token, color in pairs(colors) do
  if typeof(self.Theme[token]) == "Color3" and typeof(color) == "Color3" then self.Theme[token] = color end
 end
 for instance, bindings in pairs(ThemeBindings) do
  if instance.Parent then
   if ThemeTweens[instance] then ThemeTweens[instance]:Cancel(); ThemeTweens[instance] = nil end
   for property, binding in pairs(bindings) do instance[property] = ResolveTheme(binding) end
  else
   ThemeBindings[instance] = nil
  end
 end
 for _, window in ipairs(self._Windows) do
  if window._tabIndicator and window._tabIndicator.Parent then
   window._tabIndicator.BackgroundColor3 = self.Theme.Accent
  end
  if window._tabIndicatorAccent and window._tabIndicatorAccent.Parent then
   window._tabIndicatorAccent.BackgroundColor3 = self.Theme.Accent
  end
  local selected = window._currentTab
  if selected and selected._icon and selected._icon.Parent then
   selected._icon.ImageColor3 = self.Theme.Accent
  end
 end
 return self
end

local Z = {
	Glass    = 0,
	Window   = 1,
	Content  = 2,
	Backdrop = 390,
	Popup    = 400,
	PopupTop = 410,
	Toast    = 600,
	Modal    = 800,
	ModalTop = 810,
}

local function Tween(instance, props, duration, style, direction)
 local themed = false
 for property, value in pairs(props) do
  if type(value) == "table" and value._ThemeToken then
   local bindings = ThemeBindings[instance] or {}
   ThemeBindings[instance] = bindings
   bindings[property] = value._ThemeToken
   props[property] = ResolveTheme(value._ThemeToken)
   themed = true
  end
 end
	local t = TweenService:Create(
		instance,
		TweenInfo.new(
			math.max(duration or 0.25, 0),
			style or Enum.EasingStyle.Quint,
			direction or Enum.EasingDirection.Out
		),
		props
	)
	t:Play()
	return t
end

local function Corner(parent, radius)
	local c = Instance.new("UICorner")
	c.CornerRadius = UDim.new(0, radius or NullUI.Theme.CornerRadius)
	c.Parent = parent
	return c
end

local function Stroke(parent, color, thickness, transparency)
	local s = Instance.new("UIStroke")
	if color == nil or color == Color3.new(1, 1, 1) then BindTheme(s, "Color", "Border") else s.Color = color end
	s.Thickness = thickness or 1
	s.Transparency = transparency or 0.9
	s.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	s.Parent = parent
	return s
end

local function GlassLayer(parent, radius, transparency)
	local glass = Instance.new("Frame")
	glass.Name = "Glass"
	glass.Size = UDim2.fromScale(1, 1)
	BindTheme(glass, "BackgroundColor3", "Card")
	glass.BackgroundTransparency = transparency or 0.985
	glass.BorderSizePixel = 0
	glass.ZIndex = Z.Glass
	glass.Parent = parent
	Corner(glass, radius)
	return glass
end

local PropertyObservers = setmetatable({}, {__mode = "k"})
local function FlushInteractionObservers()
	for owner in pairs(PropertyObservers) do
		if not owner._dead and owner._ResizePending then
			owner._ResizePending = nil
			ScheduleUI(owner, function()
				if not owner._dead then owner._ResizeCallback() end
			end)
		end
	end
end

local function ObserveProperties(targets, callback)
	local owner = Janitor.new()
	owner._ResizeCallback = callback
	PropertyObservers[owner] = true
	local function schedule()
		if owner._dead then return end
		if NullUI._InteractionActive then
			owner._ResizePending = true
			return
		end
		ScheduleUI(owner, function() if not owner._dead then callback() end end)
	end
	for _, target in ipairs(targets) do
		for i = 2, #target do owner:Add(target[1]:GetPropertyChangedSignal(target[i]):Connect(schedule)) end
	end
	owner:Add(function()
		UIJobs[owner] = nil
		PropertyObservers[owner] = nil
	end)
	owner.Disconnect = owner.Destroy
	schedule()
	return owner
end

local function BindWidthLayout(gui, callback)
	local previousWidth = nil
	local targets = {{gui, "AbsoluteSize", "Visible"}}
	local current = gui.Parent
	while current and current:IsA("GuiObject") do
		table.insert(targets, {current, "Visible"})
		current = current.Parent
	end
	local owner = ObserveProperties(targets, function()
		if not gui.Parent then return end
		local ancestor = gui
		while ancestor and ancestor:IsA("GuiObject") do
			if not ancestor.Visible then return end
			ancestor = ancestor.Parent
		end
		local width = gui.AbsoluteSize.X
		if width <= 0 or width == previousWidth then return end
		previousWidth = width
		callback()
	end)
	owner:Add(gui.Destroying:Connect(function() owner:Destroy() end))
	LibJanitor:Add(owner)
	return owner
end

local function AddScrollbar(scroll)
	scroll.ScrollBarThickness = 0
	scroll.ScrollBarImageTransparency = 1
	scroll.VerticalScrollBarInset = Enum.ScrollBarInset.None
	scroll.HorizontalScrollBarInset = Enum.ScrollBarInset.None
end

local function AddContentScrollThumb(scroll, listLayout, thumbParent, janitor, rightInset, thickness)
	local thumb = Instance.new("Frame")
	thumb.Name = "ContentScrollThumb"
	BindTheme(thumb, "BackgroundColor3", "TextDim")
	thumb.BackgroundTransparency = 0.35
	thumb.BorderSizePixel = 0
	thumb.AnchorPoint = Vector2.new(1, 0)
	thumb.Size = UDim2.new(0, 3, 0, 40)
	thumb.Visible = false
	thumb.ZIndex = (scroll.ZIndex or 0) + 6
	thumb.Parent = thumbParent
	Corner(thumb, 2)

	local MARGIN = 4

	janitor:Add(ObserveProperties({
		{scroll, "AbsoluteWindowSize", "AbsoluteCanvasSize", "CanvasPosition", "AbsolutePosition", "AbsoluteSize", "Visible"},
		{thumbParent, "AbsolutePosition", "AbsoluteSize", "Visible"},
	}, function()
		if not thumbParent.Visible then
			thumb.Visible = false
			return
		end
		local windowH = scroll.AbsoluteWindowSize.Y
		local canvasH = scroll.AbsoluteCanvasSize.Y
		local overflow = canvasH - windowH
		if overflow <= 8 or windowH <= 0 then
			thumb.Visible = false
			return
		end
		local trackH = windowH - MARGIN * 2
		if trackH <= 0 then
			thumb.Visible = false
			return
		end
		local parentPos, parentSize = thumbParent.AbsolutePosition, thumbParent.AbsoluteSize
		if parentSize.X <= 0 or parentSize.Y <= 0 then
			thumb.Visible = false
			return
		end
		local thumbH = math.min(trackH, math.max(30, trackH * (windowH / canvasH)))
		local maxThumbY = trackH - thumbH
		local ratio = math.clamp(scroll.CanvasPosition.Y / overflow, 0, 1)
		local topY = (scroll.AbsolutePosition.Y - parentPos.Y) + MARGIN + maxThumbY * ratio
		local rightX = (scroll.AbsolutePosition.X + scroll.AbsoluteSize.X) - parentPos.X - (rightInset or MARGIN)
		thumb.Visible = true
		thumb.Size = UDim2.new(0, thickness or 3, thumbH / parentSize.Y, 0)
		thumb.Position = UDim2.new(rightX / parentSize.X, 0, topY / parentSize.Y, 0)
	end))

	return thumb
end

local MEASURE_FUDGE = 1.06
local MeasureCache = {}

local function MeasureText(text, size, maxWidth)
	text = tostring(text or "")
	maxWidth = maxWidth or 10000
	local key = text .. "\1" .. size .. "\1" .. math.floor(maxWidth)
	local cached = MeasureCache[key]
	if cached then return cached.X, cached.Y end

	local ok, bounds = pcall(function()
		return TextService:GetTextSize(
			text, size, NullUI.Theme.MeasureFont,
			Vector2.new(maxWidth, 100000)
		)
	end)
	local w, h
	if ok and bounds then
		w = math.ceil(bounds.X * MEASURE_FUDGE)
		h = math.ceil(bounds.Y)
	else
		w = math.ceil(#text * size * 0.55)
		h = size + 2
	end
	MeasureCache[key] = Vector2.new(w, h)
	return w, h
end

function NullUI:GetFonts()
	return table.clone(FontPresetNames)
end

function NullUI:SetFont(name)
	local preset = FontPresets[name]
	assert(preset, "Unknown font: " .. tostring(name))
	local oldRegular, oldSemiBold = self.Theme.FontRegular, self.Theme.Font
	self.Theme.FontRegular = preset.Regular
	self.Theme.Font = preset.SemiBold
	self.Theme.MeasureFont = preset.Measure
	self._FontName = name
	table.clear(MeasureCache)

	local root = self._Root
	if root then
		for _, item in ipairs(root:GetDescendants()) do
			if item:IsA("TextLabel") or item:IsA("TextButton") or item:IsA("TextBox") then
				if item.FontFace == oldRegular then item.FontFace = preset.Regular
				elseif item.FontFace == oldSemiBold then item.FontFace = preset.SemiBold end
			end
		end
	end
	for _, window in ipairs(self._Windows) do
		for _, tab in ipairs(window._tabs or {}) do
			if tab._updateTabHeight then tab:_updateTabHeight() end
		end
	end
	return self
end

local IconSources = {
	Material = "https://raw.githubusercontent.com/Skinny-yz/NullUI-Assets/main/icons/MaterialIcons.luau",
	Lucide   = "https://raw.githubusercontent.com/Skinny-yz/NullUI-Assets/main/icons/LucideIcons.luau",
	Phosphor = "https://raw.githubusercontent.com/Skinny-yz/NullUI-Assets/main/icons/Phosphor.luau",
	["Phosphor-Filled"] = "https://raw.githubusercontent.com/Skinny-yz/NullUI-Assets/main/icons/Phosphor%20Filled.luau",
	SF       = "https://raw.githubusercontent.com/Skinny-yz/NullUI-Assets/main/icons/SFSymbols.luau",
}

local IconCache = {}
local IconLoading = {}

local function LoadIconSource(source)
	if IconCache[source] ~= nil then
		return IconCache[source] or nil
	end

	if IconLoading[source] then
		local t0 = os.clock()
		while IconLoading[source] and os.clock() - t0 < 10 do
			task.wait()
		end
		return IconCache[source] or nil
	end

	local url = IconSources[source]
	if not url then
		IconCache[source] = false
		return nil
	end

	IconLoading[source] = true
	local ok, data = pcall(function()
		return loadstring(game:HttpGet(url))()
	end)
	IconLoading[source] = nil

	if ok and type(data) == "table" then
		IconCache[source] = data
		return data
	end

	IconCache[source] = false
	return nil
end

function NullUI:GetIcon(name, source)
	source = source or "Lucide"
	local set = LoadIconSource(source)
	local iconId = set and set[name]
	if not iconId then return "" end
	return "rbxassetid://" .. tostring(iconId)
end

local function ResolveIcon(icon)
	if icon == nil or icon == "" then return "" end
	if type(icon) ~= "string" then return icon end
	if icon:match("^%a[%w%+%-%.]*://") then return icon end
	if icon:match("^%d+$") then return "rbxassetid://" .. icon end
	local source, name = icon:match("^(%a[%w%-]*):(.+)$")
	if source and name then
		return NullUI:GetIcon(name, source)
	end
	return NullUI:GetIcon(icon, "Lucide")
end

function NullUI:PreloadIcons(sources)
	for _, src in ipairs(sources or { "Lucide" }) do
		task.spawn(LoadIconSource, src)
	end
end

local function GetRoot()
	local parent = PlayerGui
	local hidden = hasFn("gethui")
	if hidden then
		local ok, container = pcall(hidden)
		if ok and container then parent = container end
	end

	local stale = parent:FindFirstChild("NullUI")
	if stale then stale:Destroy() end

	local screenGui = Instance.new("ScreenGui")
	screenGui.Name = "NullUI"
	screenGui.ResetOnSpawn = false
	screenGui.IgnoreGuiInset = false
	screenGui.DisplayOrder = 9999
	screenGui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	screenGui.Parent = parent
	return screenGui
end

NullUI._Root = GetRoot()

local function ViewportSize()
	local root = NullUI._Root
	if root and root.AbsoluteSize.X > 0 then
		return root.AbsoluteSize
	end
	local cam = workspace.CurrentCamera
	return cam and cam.ViewportSize or Vector2.new(1280, 720)
end

local UI_SCALE_BASELINE = IsMobileDevice and 380 or 720
local UI_SCALE_MIN = IsMobileDevice and 1.0 or 0.75
local UI_SCALE_MAX = IsMobileDevice and 1.5 or 1.35

local function ComputeUIScale()
	local view = ViewportSize()
	if IsMobileDevice then
		local width = NullUI._MobileDesignWidth or 605
		local height = NullUI._MobileDesignHeight or 405
		local reference = math.max(NullUI._MobileReferenceHeight or 450, height + 24)
		return math.max(0.05, math.min(view.Y / reference, math.max(1, view.X - 32) / width, math.max(1, view.Y - 24) / height))
	end
	return SafeClamp(view.Y / UI_SCALE_BASELINE, UI_SCALE_MIN, UI_SCALE_MAX)
end

local GlobalScale = Instance.new("UIScale")
GlobalScale.Name = "GlobalScale"
GlobalScale.Scale = ComputeUIScale() * (NullUI._DensityFactor or 1)
GlobalScale.Parent = NullUI._Root

local function GetUIScale()
	return GlobalScale.Scale
end

function NullUI:SetDensity(mode)
	assert(mode == "comfortable" or mode == "compact", "Density must be comfortable or compact")
	self._Density = mode
	self._DensityFactor = mode == "compact" and 0.85 or 1
	GlobalScale.Scale = ComputeUIScale() * self._DensityFactor
	if fn_writefile then
		pcall(function() EnsureAssetsFolder(); fn_writefile(ASSETS_FOLDER .. "/density.txt", mode) end)
	end
	return self
end
function NullUI:GetDensity() return self._Density or "comfortable" end
do
	if fn_readfile then
		local ok, mode = pcall(fn_readfile, ASSETS_FOLDER .. "/density.txt")
		if ok and (mode == "compact" or mode == "comfortable") then NullUI:SetDensity(mode) end
	end
end

local function RefreshUIScale()
	GlobalScale.Scale = ComputeUIScale() * (NullUI._DensityFactor or 1)
end

local function WatchCamera(cam)
	if not cam then return end
	LibJanitor:Add(cam:GetPropertyChangedSignal("ViewportSize"):Connect(RefreshUIScale))
end

WatchCamera(workspace.CurrentCamera)
LibJanitor:Add(workspace:GetPropertyChangedSignal("CurrentCamera"):Connect(function()
	WatchCamera(workspace.CurrentCamera)
	RefreshUIScale()
end))

function NullUI:SetMobileScaleReference(height)
	self._MobileReferenceHeight = math.clamp(tonumber(height) or 450, 300, 2000)
	RefreshUIScale()
	return self
end

function NullUI:SetScaleRange(minScale, maxScale)
	UI_SCALE_MIN = minScale or UI_SCALE_MIN
	UI_SCALE_MAX = maxScale or UI_SCALE_MAX
	RefreshUIScale()
end

local ActivePopupClose = nil

-- Optional, independently scaled startup overlay. No intro is created by default.
function NullUI:ShowIntro(options)
 local opts = options or {}
 if self._ActiveIntro then self._ActiveIntro:Destroy() end
 local api = {Instance = nil}
 local finished, closing, elapsed = opts.Enabled == false, false, 0
 local progress = 0
 local jan = Janitor.new()
 local duration = math.clamp(tonumber(opts.Duration) or 2.6, 0.2, 60)
 local motion = opts.ReducedMotion ~= true
 local accent = opts.Accent or self.Theme.Accent
 local background = opts.BackgroundColor or self.Theme.Background
 local foreground = opts.TextColor or self.Theme.Text
 local muted = opts.SubtitleColor or self.Theme.TextDim
 local width = math.clamp(tonumber(opts.Width) or 360, 300, 760)
 local height = math.clamp(tonumber(opts.Height) or 174, 174, 440)
 local radius = math.clamp(tonumber(opts.CornerRadius) or self.Theme.CornerRadius, 0, 64)
 local tweens = {}
 local function animate(object, props, seconds)
  if tweens[object] then tweens[object]:Cancel(); tweens[object] = nil end
  if not motion then for key, value in pairs(props) do object[key] = value end; return end
  tweens[object] = Tween(object, props, seconds)
 end
 local function finish(reason, callback)
  if finished then return end
  finished = true
  for _, tween in pairs(tweens) do tween:Cancel() end
  table.clear(tweens)
  jan:Destroy()
  if self._ActiveIntro == api then self._ActiveIntro = nil end
  if api.Instance then api.Instance:Destroy() end
  if callback then SpawnCallback(opts.OnComplete, reason) end
 end
 function api:IsFinished() return finished end
 function api:GetProgress() return progress end
 function api:Wait()
  while not finished do RunService.Heartbeat:Wait() end
  return self
 end
 function api:Destroy() finish("destroyed", false) end
 if finished then
  function api:SetProgress() return self end
  function api:SetStatus() return self end
  function api:Complete() return self end
  return api
 end
 local gui = Instance.new("ScreenGui")
 gui.Name = "VindIntro"
 gui.IgnoreGuiInset = false
 gui.ResetOnSpawn = false
 gui.DisplayOrder = (self._Root.DisplayOrder or 9999) + 1
 gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
 gui.Parent = self._Root.Parent
 api.Instance = gui
 self._ActiveIntro = api
 jan:Add(self._Root.Destroying:Connect(function() api:Destroy() end))
 jan:Add(gui.Destroying:Connect(function() finish("destroyed", false) end))
 local function frame(parent, name, color, transparency, position, size, z)
  local item = Instance.new("Frame")
  item.Name = name; item.BackgroundColor3 = color; item.BackgroundTransparency = transparency
  item.BorderSizePixel = 0; item.Position = position; item.Size = size; item.ZIndex = z or 1; item.Parent = parent
  return item
 end
 local dim = frame(gui, "Backdrop", Color3.new(0,0,0), 1, UDim2.new(), UDim2.fromScale(1,1))
 dim.Active = opts.BlockInput ~= false
 animate(dim, {BackgroundTransparency = 1 - math.clamp(tonumber(opts.Dim) or 0.12, 0, 1)}, .35)
 local anchor = frame(gui, "Anchor", background, 1, UDim2.fromScale(.5,.5), UDim2.fromOffset(width,height), 2)
 anchor.AnchorPoint = Vector2.new(.5,.5)
 local fit = Instance.new("UIScale"); fit.Parent = anchor
 local function resize()
  local camera = workspace.CurrentCamera
  local viewport = camera and camera.ViewportSize or Vector2.new(1280,720)
  fit.Scale = math.min(math.clamp(tonumber(opts.Scale) or 1, .25, 2), math.max(.05,(viewport.X-32)/width), math.max(.05,(viewport.Y-32)/height))
 end
 resize()
 -- Layered shadows stay outside the clipped glass card.
 local shadow = frame(anchor,"SoftShadow",Color3.new(0,0,0),.94,UDim2.fromOffset(-10,-4),UDim2.new(1,20,1,20),1)
 Corner(shadow,radius+10)
 local shadowInner = frame(anchor,"ContactShadow",Color3.new(0,0,0),.9,UDim2.fromOffset(-3,3),UDim2.new(1,6,1,6),1)
 Corner(shadowInner,radius+3)
 local group = Instance.new("CanvasGroup")
 group.Name = "IntroCard"; group.BackgroundColor3 = background
 group.BackgroundTransparency = math.clamp(tonumber(opts.Transparency) or .22,0,1)
 group.BorderSizePixel = 0; group.Size = UDim2.fromScale(1,1); group.ZIndex = 2
 group.GroupTransparency = motion and 1 or 0; group.Parent = anchor
 Corner(group,radius)
 local outline = Stroke(group,foreground,1,.78)
 local outlineGradient = Instance.new("UIGradient")
 outlineGradient.Transparency = NumberSequence.new({NumberSequenceKeypoint.new(0,.05),NumberSequenceKeypoint.new(.5,.65),NumberSequenceKeypoint.new(1,.35)})
 outlineGradient.Rotation = 65; outlineGradient.Parent = outline
 local acrylic
 if opts.UseBlur ~= false then
  acrylic = CreateWindowAcrylic(group)
  jan:Add(acrylic)
 end
 local scale = Instance.new("UIScale"); scale.Scale = motion and .94 or 1; scale.Parent = group
 group.AnchorPoint = Vector2.new(.5,.5); group.Position = UDim2.fromScale(.5,.5)
 -- Keep decoration in its own layer: a gradient on CanvasGroup tints all text.
 local surface = frame(group,"SurfaceWash",self.Theme.Surface,.82,UDim2.new(),UDim2.fromScale(1,1),2)
 Corner(surface,radius)
 local wash = Instance.new("UIGradient")
 wash.Transparency = NumberSequence.new({NumberSequenceKeypoint.new(0,.15),NumberSequenceKeypoint.new(1,1)})
 wash.Rotation = 90; wash.Parent = surface
 local highlight = frame(group,"GlassHighlight",foreground,.78,UDim2.new(0,radius,0,0),UDim2.new(1,-radius*2,0,1),3)
 local highlightGradient = Instance.new("UIGradient")
 highlightGradient.Transparency = NumberSequence.new({NumberSequenceKeypoint.new(0,1),NumberSequenceKeypoint.new(.35,.1),NumberSequenceKeypoint.new(1,1)})
 highlightGradient.Parent = highlight
 local function label(name, text, size, color, y, h)
  local l = Instance.new("TextLabel"); l.Name = name; l.BackgroundTransparency = 1
  l.Text = tostring(text); l.FontFace = opts.Font or NullUI.Theme.Font; l.TextSize = size; l.TextColor3 = color
  l.TextWrapped = true; l.TextTruncate = Enum.TextTruncate.AtEnd
  l.Position = UDim2.fromOffset(28,y); l.Size = UDim2.new(1,-56,0,h); l.ZIndex = 5; l.Parent = group
  return l
 end
 local logo = frame(group,"LogoTile",foreground,0,UDim2.fromOffset(24,28),UDim2.fromOffset(46,46),4)
 Corner(logo,14); Stroke(logo,foreground,1,.7)
 local icon = Instance.new("ImageLabel"); icon.Name = "Logo"; icon.BackgroundTransparency = 1
 icon.Image = ResolveIcon(opts.Logo or opts.Icon or "Lucide:sparkles")
 icon.ImageColor3 = opts.LogoColor or background; icon.ScaleType = Enum.ScaleType.Fit
 icon.Position = UDim2.fromOffset(10,10); icon.Size = UDim2.fromOffset(26,26); icon.ZIndex = 5; icon.Parent = logo
 local eyebrow = label("Eyebrow",opts.Eyebrow or "WELCOME BACK",10,muted,24,14)
 eyebrow.Position = UDim2.fromOffset(84,24); eyebrow.Size = UDim2.new(1,-150,0,14); eyebrow.TextXAlignment = Enum.TextXAlignment.Left
 local title = label("Title",opts.Title or "Vind UI",math.clamp(tonumber(opts.TitleSize) or 19,14,32),foreground,42,28)
 title.Position = UDim2.fromOffset(84,42); title.Size = UDim2.new(1,-108,0,28); title.TextXAlignment = Enum.TextXAlignment.Left
 local subtitle = label("Subtitle",opts.Subtitle or "Everything is right where you left it.",12,muted,86,32)
 subtitle.Position = UDim2.fromOffset(24,84); subtitle.Size = UDim2.new(1,-48,0,32); subtitle.TextXAlignment = Enum.TextXAlignment.Left
 subtitle.FontFace = opts.Font or NullUI.Theme.FontRegular
 local track = frame(group,"ProgressTrack",foreground,.92,UDim2.new(0,24,1,-18),UDim2.new(1,-48,0,2),4)
 Corner(track,2); track.Visible = opts.ShowProgress ~= false
 local fill = frame(track,"ProgressFill",accent,0,UDim2.new(),UDim2.fromScale(0,1),5); Corner(fill,2)
 fill.ClipsDescendants = true
 local sheen = frame(fill,"ProgressSheen",Color3.new(1,1,1),.25,UDim2.fromScale(-.4,0),UDim2.fromScale(.35,1),6)
 local sheenGradient = Instance.new("UIGradient")
 sheenGradient.Transparency = NumberSequence.new({NumberSequenceKeypoint.new(0,1),NumberSequenceKeypoint.new(.5,.15),NumberSequenceKeypoint.new(1,1)})
 sheenGradient.Parent = sheen
 sheen.Visible = motion and opts.Shimmer ~= false
 local status = label("Status",opts.Status or "Getting things ready",11,muted,height-46,17)
 status.Position = UDim2.fromOffset(24,height-46); status.TextXAlignment = Enum.TextXAlignment.Left; status.Size = UDim2.new(1,-90,0,17)
 status.FontFace = opts.Font or NullUI.Theme.FontRegular
 local percent = label("Percent","0%",11,foreground,height-46,17)
 percent.Position = UDim2.new(1,-60,0,height-46); percent.Size = UDim2.fromOffset(36,17)
 percent.TextXAlignment = Enum.TextXAlignment.Right; percent.Visible = opts.ShowProgress ~= false
 function api:SetStatus(text)
  if not finished then status.Text = tostring(text) end
  return self
 end
 function api:SetProgress(value, text)
  if finished or closing then return self end
  local n = tonumber(value)
  if not n or n ~= n then return self end
  progress = math.clamp(n,0,1)
  fill.Size = UDim2.fromScale(progress,1)
  percent.Text = tostring(math.floor(progress*100+.5)).."%"
  if text ~= nil then self:SetStatus(text) end
  return self
 end
 local shimmerTime = 0
 local exitElapsed = 0
 local exitReason = "completed"
 function api:Complete(text, reason)
  if finished or closing then return self end
  self:SetProgress(1,text or opts.CompleteText or "Ready")
  closing = true; exitReason = reason or "completed"
  if not motion then finish(exitReason,true); return self end
  return self
 end
 if opts.Skippable == true then
  local skip = Instance.new("TextButton"); skip.Name = "Skip"; skip.Text = opts.SkipText or "Skip"
  skip.FontFace = opts.Font or self.Theme.FontRegular; skip.TextSize = 11; skip.TextColor3 = muted
  skip.BackgroundTransparency = 1; skip.Size = UDim2.fromOffset(44,28); skip.Position = UDim2.new(1,-60,0,16)
  skip.ZIndex = 6; skip.Parent = group
  jan:Add(skip.Activated:Connect(function() api:Complete(opts.CompleteText,"skipped") end))
 end
 local function inherit(object, property, option, token)
  if opts[option] == nil then BindTheme(object, property, token) end
 end
 inherit(group,"BackgroundColor3","BackgroundColor","Background")
 BindTheme(surface,"BackgroundColor3","Surface")
 inherit(outline,"Color","TextColor","Text")
 inherit(highlight,"BackgroundColor3","TextColor","Text")
 inherit(logo,"BackgroundColor3","TextColor","Text")
 inherit(icon,"ImageColor3","LogoColor",function(theme) return opts.BackgroundColor or theme.Background end)
 inherit(title,"TextColor3","TextColor","Text")
 inherit(subtitle,"TextColor3","SubtitleColor","TextDim")
 inherit(eyebrow,"TextColor3","SubtitleColor","TextDim")
 inherit(status,"TextColor3","SubtitleColor","TextDim")
 inherit(percent,"TextColor3","TextColor","Text")
 inherit(track,"BackgroundColor3","TextColor","Text")
 inherit(fill,"BackgroundColor3","Accent","Accent")
 local skipButton = group:FindFirstChild("Skip")
 if skipButton then inherit(skipButton,"TextColor3","SubtitleColor","TextDim") end
 animate(group,{GroupTransparency=0},.4); animate(scale,{Scale=1},.5)
 local exiting = false
 jan:Add(RunService.Heartbeat:Connect(function(dt)
  if finished then return end
  resize()
  if closing then
   exitElapsed += dt
   if exitElapsed >= .15 and not exiting then
    exiting = true
    if acrylic then acrylic:Destroy() end
    animate(shadow,{BackgroundTransparency=1},.28); animate(shadowInner,{BackgroundTransparency=1},.28)
    animate(group,{GroupTransparency=1},.28); animate(scale,{Scale=.97},.28); animate(dim,{BackgroundTransparency=1},.28)
   end
   if exitElapsed >= .45 then finish(exitReason,true) end
  elseif opts.AutoClose ~= false then
   elapsed += dt
   api:SetProgress(elapsed/duration)
   if elapsed >= duration then api:Complete() end
  end
 end))
 return api
end



local function RegisterPopupOpen(closeFn)
	if ActivePopupClose and ActivePopupClose ~= closeFn then
		local previous = ActivePopupClose
		ActivePopupClose = nil
		previous()
	end
	ActivePopupClose = closeFn
end

local function RegisterPopupClose(closeFn)
	if ActivePopupClose == closeFn then
		ActivePopupClose = nil
	end
end

local function CloseAnyOpenPopup()
	if ActivePopupClose then
		local fn = ActivePopupClose
		ActivePopupClose = nil
		fn()
	end
end

local function MakePopupBackdrop(onClose)
	local backdrop = Instance.new("TextButton")
	backdrop.Name = "PopupBackdrop"
	backdrop.Text = ""
	backdrop.AutoButtonColor = false
	backdrop.BackgroundTransparency = 1
	backdrop.BorderSizePixel = 0
	backdrop.Size = UDim2.fromScale(1, 1)
	backdrop.ZIndex = Z.Backdrop
	backdrop.Parent = NullUI._Root
	backdrop.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1
			or input.UserInputType == Enum.UserInputType.Touch then
			onClose()
		end
	end)
	return backdrop
end

LibJanitor:Add(UserInputService.InputBegan:Connect(function(input, gameProcessed)
	if gameProcessed then return end
	if input.KeyCode == Enum.KeyCode.Escape and ActivePopupClose then
		CloseAnyOpenPopup()
	end
end))

local KeybindCapturing = false

local NotificationQueue = {}
local NotificationHistory = {}
function NullUI:GetNotificationHistory()
	local result = {}
	for i, item in ipairs(NotificationHistory) do result[i] = table.clone(item) end
	return result
end
function NullUI:ClearNotificationHistory() table.clear(NotificationHistory) end

local function GetNotifyHolder()
	local root = NullUI._Root
	local holder = root:FindFirstChild("NotificationHolder")
	if holder then return holder end

	holder = Instance.new("Frame")
	holder.Name = "NotificationHolder"
	holder.AnchorPoint = Vector2.new(1, 1)
	holder.Position = UDim2.new(1, -20, 1, -20)
	holder.Size = UDim2.new(0, 308, 1, -40)
	holder.BackgroundTransparency = 1
	holder.ZIndex = Z.Toast
	holder.Parent = root
	local notificationScale = Instance.new("UIScale")
	notificationScale.Name = "NotificationScreenScale"
	notificationScale.Scale = 1 / math.max(GetUIScale(), 0.01)
	notificationScale.Parent = holder

	local layout = Instance.new("UIListLayout")
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.VerticalAlignment = Enum.VerticalAlignment.Bottom
	layout.HorizontalAlignment = Enum.HorizontalAlignment.Right
	layout.Padding = UDim.new(0, 10)
	layout.Parent = holder
	holder.ClipsDescendants = false
	-- Reserve room for the outside half of rounded strokes on every edge.
	local safePadding = Instance.new("UIPadding")
	safePadding.PaddingLeft = UDim.new(0, 4)
	safePadding.PaddingRight = UDim.new(0, 4)
	safePadding.PaddingTop = UDim.new(0, 4)
	safePadding.PaddingBottom = UDim.new(0, 4)
	safePadding.Parent = holder

	local layoutElapsed = 0
	LibJanitor:Add(RunService.Heartbeat:Connect(function(dt)
		if not holder.Parent then return end
		layoutElapsed += dt
		if layoutElapsed < 0.1 then return end
		layoutElapsed = 0
		if #NotificationQueue == 0 then
			local hasVisibleToast = false
			for _, child in ipairs(holder:GetChildren()) do
				if child:IsA("GuiObject") and child.Visible then hasVisibleToast = true; break end
			end
			if not hasVisibleToast then return end
		end
		local rootScale = math.max(GetUIScale(), 0.01)
		notificationScale.Scale = 1 / rootScale
		holder.Position = UDim2.new(1, -20 / rootScale, 1, -20 / rootScale)
		local s = 1
		local view = ViewportSize()
		holder.Size = UDim2.fromOffset(math.max(1, math.min(308, view.X / s - 40)), math.max(1, view.Y / s - 40))
		local used, count = 0, 0
		local function fullHeight(card)
			local anim = card:FindFirstChildOfClass("UIScale")
			return card.AbsoluteSize.Y / (anim and math.max(anim.Scale, 0.01) or 1)
		end
		for _, child in ipairs(holder:GetChildren()) do
			if child:IsA("GuiObject") and child.Visible then
				used += fullHeight(child) + (count > 0 and 10 * s or 0)
				count += 1
			end
		end
		while #NotificationQueue > 0 do
			local entry = NotificationQueue[1]
			if not entry.Card.Parent then
				table.remove(NotificationQueue, 1)
			else
				local h = fullHeight(entry.Card)
				if h <= 0 then break end
				local needed = h + (count > 0 and 10 * s or 0)
				if used + needed > holder.AbsoluteSize.Y - 8 * s then break end
				table.remove(NotificationQueue, 1)
				entry.Start()
				used += needed
				count += 1
			end
		end
	end))

	return holder
end

NullUI._NotifyCounter = 0

local NotifyIcons = {
	info    = "info",
	success = "check",
	warning = "triangle-alert",
	error   = "circle-x",
}

local NotifyColors = {info="Info", success="Success", warning="Warning", error="Danger"}

function NullUI:Notify(opts)
	opts = opts or {}
	local title      = opts.Title or "Notification"
	local text       = opts.Text or ""
	local duration   = math.max(0.1, tonumber(opts.Duration) or 4)
	local notifyType = opts.Type or "info"
	local colorToken = NotifyColors[notifyType] or "Accent"
	local color = opts.Color or NullUI.Theme[colorToken]
	local iconName   = opts.Icon or NotifyIcons[notifyType] or NotifyIcons.info

	local holder = GetNotifyHolder()
	NullUI._NotifyCounter = NullUI._NotifyCounter + 1

	local dismiss

	local card = Instance.new("Frame")
	card.Name = "Notification"
	BindTheme(card, "BackgroundColor3", "Surface")
	card.BackgroundTransparency = 1
	card.BorderSizePixel = 0
	card.ClipsDescendants = false
	card.AutomaticSize = Enum.AutomaticSize.Y
	card.Size = UDim2.new(1, 0, 0, 0)
	card.LayoutOrder = NullUI._NotifyCounter
	card.ZIndex = Z.Toast
	card.Visible = false
	card.Parent = holder
	Corner(card, 12)
	local stroke = Stroke(card, Color3.new(1, 1, 1), 1, 1)
	local notificationAcrylic = nil
	local scale = Instance.new("UIScale")
	scale.Scale = 0.97
	scale.Parent = card

	local padding = Instance.new("UIPadding")
	padding.PaddingTop = UDim.new(0, 10)
	padding.PaddingBottom = UDim.new(0, 10)
	padding.PaddingLeft = UDim.new(0, 10)
	padding.PaddingRight = UDim.new(0, 10)
	padding.Parent = card

	local layout = Instance.new("UIListLayout")
	layout.Padding = UDim.new(0, 6)
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.Parent = card

	local headerRow = Instance.new("Frame")
	headerRow.BackgroundTransparency = 1
	headerRow.AutomaticSize = Enum.AutomaticSize.Y
	headerRow.Size = UDim2.new(1, 0, 0, 18)
	headerRow.LayoutOrder = 1
	headerRow.ZIndex = Z.Toast + 1
	headerRow.Parent = card

	local headerLayout = Instance.new("UIListLayout")
	headerLayout.FillDirection = Enum.FillDirection.Horizontal
	headerLayout.VerticalAlignment = Enum.VerticalAlignment.Center
	headerLayout.Padding = UDim.new(0, 7)
	headerLayout.SortOrder = Enum.SortOrder.LayoutOrder
	headerLayout.Parent = headerRow

	local icon = Instance.new("ImageLabel")
	icon.BackgroundTransparency = 1
	icon.Image = ResolveIcon(iconName)
	if opts.Color then icon.ImageColor3 = color else BindTheme(icon, "ImageColor3", colorToken) end
	icon.ImageTransparency = 1
	icon.Size = UDim2.fromOffset(16, 16)
	icon.LayoutOrder = 1
	icon.ZIndex = Z.Toast + 1
	icon.Parent = headerRow

	local titleLabel = Instance.new("TextLabel")
	titleLabel.BackgroundTransparency = 1
	titleLabel.FontFace = NullUI.Theme.Font
	titleLabel.Text = title
	BindTheme(titleLabel, "TextColor3", "Text")
	titleLabel.TextTransparency = 1
	titleLabel.TextSize = 15
	titleLabel.TextXAlignment = Enum.TextXAlignment.Left
	titleLabel.AutomaticSize = Enum.AutomaticSize.Y
	titleLabel.TextWrapped = true
	titleLabel.Size = UDim2.new(1, -23, 0, 18)
	titleLabel.LayoutOrder = 2
	titleLabel.ZIndex = Z.Toast + 1
	titleLabel.Parent = headerRow

	local textLabel
	if text ~= "" then
		textLabel = Instance.new("TextLabel")
		textLabel.BackgroundTransparency = 1
		textLabel.FontFace = NullUI.Theme.FontRegular
		textLabel.Text = text
		BindTheme(textLabel, "TextColor3", "TextDim")
		textLabel.TextTransparency = 1
		textLabel.TextSize = 13
		textLabel.TextWrapped = true
		textLabel.TextXAlignment = Enum.TextXAlignment.Left
		textLabel.AutomaticSize = Enum.AutomaticSize.Y
		textLabel.LayoutOrder = 2
		textLabel.Size = UDim2.new(1, 0, 0, 14)
		textLabel.ZIndex = Z.Toast + 1
		textLabel.Parent = card
	end

	local actionButtons = {}
	if type(opts.Actions) == "table" and #opts.Actions > 0 then
		local actionsRow = Instance.new("Frame")
		actionsRow.Name = "Actions"
		actionsRow.BackgroundTransparency = 1
		actionsRow.AutomaticSize = Enum.AutomaticSize.Y
		actionsRow.Size = UDim2.new(1, 0, 0, 0)
		actionsRow.LayoutOrder = 3
		actionsRow.ZIndex = Z.Toast + 1
		actionsRow.Parent = card

		local actionsLayout = Instance.new("UIListLayout")
		actionsLayout.FillDirection = Enum.FillDirection.Vertical
		actionsLayout.Padding = UDim.new(0, 6)
		actionsLayout.SortOrder = Enum.SortOrder.LayoutOrder
		actionsLayout.Parent = actionsRow

		for i, action in ipairs(opts.Actions) do
			local btn = Instance.new("TextButton")
			btn.AutoButtonColor = false
			if opts.Color then btn.BackgroundColor3 = color else BindTheme(btn, "BackgroundColor3", colorToken) end
			btn.BackgroundTransparency = 1
			btn.BorderSizePixel = 0
			btn.Text = ""
			btn.AutomaticSize = Enum.AutomaticSize.None
			btn.Size = UDim2.new(1, 0, 0, 28)
			btn.LayoutOrder = i
			btn.ZIndex = Z.Toast + 1
			btn.Parent = actionsRow
			Corner(btn, 6)
			local btnStroke = Stroke(btn, color, 1, 1)

			local btnPad = Instance.new("UIPadding")
			btnPad.PaddingLeft = UDim.new(0, 8)
			btnPad.PaddingRight = UDim.new(0, 8)
			btnPad.Parent = btn

			local lbl = Instance.new("TextLabel")
			lbl.BackgroundTransparency = 1
			lbl.FontFace = NullUI.Theme.Font
			lbl.Text = action.Text or "Action"
			if opts.Color then lbl.TextColor3 = color else BindTheme(lbl, "TextColor3", colorToken) end
			lbl.TextTransparency = 1
			lbl.TextSize = 12
			lbl.AutomaticSize = Enum.AutomaticSize.None
			lbl.TextTruncate = Enum.TextTruncate.AtEnd
			lbl.Size = UDim2.new(1, 0, 1, 0)
			lbl.ZIndex = Z.Toast + 2
			lbl.Parent = btn

			Tween(btn, { BackgroundTransparency = 0.85 }, 0.28)
			Tween(btnStroke, { Transparency = 0.6 }, 0.28)
			Tween(lbl, { TextTransparency = 0 }, 0.28)

			btn.MouseEnter:Connect(function() Tween(btn, { BackgroundTransparency = 0.7 }, 0.12) end)
			btn.MouseLeave:Connect(function() Tween(btn, { BackgroundTransparency = 0.85 }, 0.12) end)
			btn.MouseButton1Click:Connect(function()
				if action.Callback then SpawnCallback(action.Callback) end
				if action.DismissOnClick ~= false then dismiss() end
			end)

			table.insert(actionButtons, { Button = btn, Stroke = btnStroke, Label = lbl })
		end
	end

	local barHolder = Instance.new("Frame")
	BindTheme(barHolder, "BackgroundColor3", "Card")
	barHolder.BackgroundTransparency = 1
	barHolder.BorderSizePixel = 0
	barHolder.Size = UDim2.new(1, 0, 0, 3)
	barHolder.LayoutOrder = 4
	barHolder.ZIndex = Z.Toast + 1
	barHolder.Parent = card
	Corner(barHolder, 2)

	local bar = Instance.new("Frame")
	if opts.Color then bar.BackgroundColor3 = color else BindTheme(bar, "BackgroundColor3", colorToken) end
	bar.BackgroundTransparency = 1
	bar.BorderSizePixel = 0
	bar.AnchorPoint = Vector2.new(0, 0.5)
	bar.Position = UDim2.new(0, 0, 0.5, 0)
	bar.Size = UDim2.fromScale(1, 1)
	bar.ZIndex = Z.Toast + 2
	bar.Parent = barHolder
	Corner(bar, 2)

	local barGradient = Instance.new("UIGradient")
	barGradient.Color = ColorSequence.new(Color3.new(1,1,1), Color3.fromRGB(225,225,225))
	barGradient.Parent = bar


	local dismissed = false
	function dismiss()
		if dismissed or not card.Parent then return end
		dismissed = true
		if not card.Visible then card:Destroy(); return end

		local currentHeight = card.AbsoluteSize.Y / math.max(scale.Scale, 0.01)
		card.AutomaticSize = Enum.AutomaticSize.None
		card.Size = UDim2.new(1, 0, 0, currentHeight)

		Tween(card, { BackgroundTransparency = 1 }, 0.16)
		Tween(stroke, { Transparency = 1 }, 0.16)
		Tween(scale, { Scale = 0.97 }, 0.18, Enum.EasingStyle.Quint, Enum.EasingDirection.In)
		Tween(icon, { ImageTransparency = 1 }, 0.16)
		Tween(titleLabel, { TextTransparency = 1 }, 0.16)
		if textLabel then Tween(textLabel, { TextTransparency = 1 }, 0.16) end

		Tween(barHolder, { BackgroundTransparency = 1 }, 0.16)
		Tween(bar, { BackgroundTransparency = 1 }, 0.16)
		for _, action in ipairs(actionButtons) do
			Tween(action.Button, { BackgroundTransparency = 1 }, 0.16)
			Tween(action.Stroke, { Transparency = 1 }, 0.16)
			Tween(action.Label, { TextTransparency = 1 }, 0.16)
		end

		task.delay(0.34, function()
			if notificationAcrylic then
				notificationAcrylic:Destroy()
				notificationAcrylic = nil
			end
			if card then card:Destroy() end
		end)
	end

	local function startNotification()
		if dismissed or not card.Parent then return end
		table.insert(NotificationHistory, { Title = tostring(title), Text = tostring(text), Type = notifyType, Time = os.time() })
		if #NotificationHistory > 100 then table.remove(NotificationHistory, 1) end
		card.Visible = true
		notificationAcrylic = CreateWindowAcrylic(card)
	Tween(card, { BackgroundTransparency = 0.08 }, 0.28)
	Tween(stroke, { Transparency = 0.65 }, 0.28)
	Tween(scale, { Scale = 1 }, 0.3, Enum.EasingStyle.Quint, Enum.EasingDirection.Out)
	Tween(icon, { ImageTransparency = 0 }, 0.28)
	Tween(titleLabel, { TextTransparency = 0 }, 0.28)
	Tween(barHolder, { BackgroundTransparency = 0.88 }, 0.28)
	Tween(bar, { BackgroundTransparency = 0 }, 0.28)
	if textLabel then
		Tween(textLabel, { TextTransparency = 0 }, 0.28)
	end

	task.delay(0.05, function()
		if bar and bar.Parent then
			Tween(bar, { Size = UDim2.new(0, 0, 1, 0) }, duration - 0.05,
				Enum.EasingStyle.Linear, Enum.EasingDirection.Out)
		end
	end)

		task.delay(duration, dismiss)
	end
	table.insert(NotificationQueue, { Card = card, Start = startNotification })

	return {
		Instance = card,
		Dismiss = dismiss,
	}
end

local function ComputeDialogCenter(anchorFrame)
	local view = ViewportSize()
	if not anchorFrame or anchorFrame.AbsoluteSize.X <= 0 then
		return view.X / 2, view.Y / 2
	end
	local pos, size = anchorFrame.AbsolutePosition, anchorFrame.AbsoluteSize
	local cx = SafeClamp(pos.X + size.X / 2, 190, math.max(190, view.X - 190))
	local cy = SafeClamp(pos.Y + size.Y / 2, 110, math.max(110, view.Y - 110))
	return cx, cy
end

function NullUI:Confirm(opts)
	opts = opts or {}
	local title       = opts.Title or "Confirm"
	local text        = opts.Text or ""
	local confirmText = opts.ConfirmText or "Confirm"
	local cancelText  = opts.CancelText or "Cancel"
	local danger      = opts.Danger == true
	local anchorFrame = opts.Window
	if type(anchorFrame) == "table" then
		anchorFrame = anchorFrame._gui
	end

	local root = NullUI._Root
	local jan = Janitor.new()

	local backdrop = Instance.new("TextButton")
	backdrop.Name = "ConfirmBackdrop"
	backdrop.Text = ""
	backdrop.AutoButtonColor = false
	backdrop.BackgroundColor3 = Color3.new(0, 0, 0)
	backdrop.BackgroundTransparency = 1
	backdrop.BorderSizePixel = 0
	backdrop.Size = UDim2.fromScale(1, 1)
	backdrop.ZIndex = Z.Modal
	backdrop.Parent = root

	local dialog = Instance.new("Frame")
	dialog.Name = "ConfirmDialog"
	dialog.AnchorPoint = Vector2.new(0.5, 0.5)
	do
		local cx, cy = ComputeDialogCenter(anchorFrame)
		local s = GetUIScale()
		dialog.Position = UDim2.fromOffset(math.round(cx / s), math.round(cy / s))
	end
	BindTheme(dialog, "BackgroundColor3", "Surface")
	dialog.BackgroundTransparency = 1
	dialog.BorderSizePixel = 0
	dialog.Active = true
	dialog.ClipsDescendants = true
	dialog.AutomaticSize = Enum.AutomaticSize.Y
	dialog.Size = UDim2.new(0, 340, 0, 0)
	dialog.ZIndex = Z.ModalTop
	dialog.Parent = backdrop
	Corner(dialog, 16)
	local dialogStroke = Stroke(dialog, Color3.new(1, 1, 1), 1, 1)

	local scale = Instance.new("UIScale")
	scale.Scale = 0.9
	scale.Parent = dialog

	local padding = Instance.new("UIPadding")
	padding.PaddingTop = UDim.new(0, 20)
	padding.PaddingBottom = UDim.new(0, 18)
	padding.PaddingLeft = UDim.new(0, 20)
	padding.PaddingRight = UDim.new(0, 20)
	padding.Parent = dialog

	local layout = Instance.new("UIListLayout")
	layout.Padding = UDim.new(0, 10)
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.Parent = dialog

	local titleLabel = Instance.new("TextLabel")
	titleLabel.BackgroundTransparency = 1
	titleLabel.FontFace = NullUI.Theme.Font
	titleLabel.Text = title
		BindTheme(titleLabel, "TextColor3", "Text")
	titleLabel.TextTransparency = 1
	titleLabel.TextSize = 18
	titleLabel.TextXAlignment = Enum.TextXAlignment.Left
	titleLabel.TextWrapped = true
	titleLabel.AutomaticSize = Enum.AutomaticSize.Y
	titleLabel.Size = UDim2.new(1, 0, 0, 20)
	titleLabel.LayoutOrder = 1
	titleLabel.ZIndex = Z.ModalTop + 1
	titleLabel.Parent = dialog

	local textLabel
	if text ~= "" then
		textLabel = Instance.new("TextLabel")
		textLabel.BackgroundTransparency = 1
		textLabel.FontFace = NullUI.Theme.FontRegular
		textLabel.Text = text
		BindTheme(textLabel, "TextColor3", "TextDim")
		textLabel.TextTransparency = 1
		textLabel.TextSize = 14
		textLabel.TextWrapped = true
		textLabel.TextXAlignment = Enum.TextXAlignment.Left
		textLabel.LineHeight = 1.25
		textLabel.AutomaticSize = Enum.AutomaticSize.Y
		textLabel.Size = UDim2.new(1, 0, 0, 14)
		textLabel.LayoutOrder = 2
		textLabel.ZIndex = Z.ModalTop + 1
		textLabel.Parent = dialog
	end

	local buttonsRow = Instance.new("Frame")
	buttonsRow.BackgroundTransparency = 1
	buttonsRow.Size = UDim2.new(1, 0, 0, 38)
	buttonsRow.LayoutOrder = 3
	buttonsRow.ZIndex = Z.ModalTop + 1
	buttonsRow.Parent = dialog

	local rowPad = Instance.new("UIPadding")
	rowPad.PaddingTop = UDim.new(0, 6)
	rowPad.Parent = buttonsRow

	local rowLayout = Instance.new("UIListLayout")
	rowLayout.FillDirection = Enum.FillDirection.Horizontal
	rowLayout.Padding = UDim.new(0, 8)
	rowLayout.SortOrder = Enum.SortOrder.LayoutOrder
	rowLayout.Parent = buttonsRow

	local function makeButton(text_, order, filled)
		local destructive = filled and danger

		local btn = Instance.new("TextButton")
		btn.Text = ""
		btn.AutoButtonColor = false
		BindTheme(btn, "BackgroundColor3", function(theme) return destructive and theme.Danger or theme.Card end)
		btn.BackgroundTransparency = destructive and 0.82 or (filled and 0.84 or 0.9)
		btn.BorderSizePixel = 0
		btn.Size = UDim2.new(0.5, -4, 1, 0)
		btn.LayoutOrder = order
		btn.ZIndex = Z.ModalTop + 1
		btn.Parent = buttonsRow
		Corner(btn, 10)
		local btnStroke = Stroke(btn, NullUI.Theme.Border, 1, 0.82)
		BindTheme(btnStroke, "Color", "Border")

		local lbl = Instance.new("TextLabel")
		lbl.BackgroundTransparency = 1
		lbl.FontFace = NullUI.Theme.Font
		lbl.Text = text_
		BindTheme(lbl, "TextColor3", function(theme) return destructive and theme.Danger or theme.Text end)
		lbl.TextSize = 14
		lbl.Size = UDim2.fromScale(1, 1)
		lbl.ZIndex = Z.ModalTop + 2
		lbl.Parent = btn

		local baseBg = btn.BackgroundTransparency

		jan:Add(btn.MouseEnter:Connect(function()
			Tween(btn, { BackgroundTransparency = math.max(baseBg - 0.1, 0) }, 0.12)
			Tween(btnStroke, { Transparency = 0.68 }, 0.12)
		end))
		jan:Add(btn.MouseLeave:Connect(function()
			Tween(btn, { BackgroundTransparency = baseBg }, 0.12)
			Tween(btnStroke, { Transparency = 0.82 }, 0.12)
		end))

		return btn
	end

	local cancelBtn  = makeButton(cancelText, 1, false)
	local confirmBtn = makeButton(confirmText, 2, true)

	local closed = false
	local function close(confirmed)
		if closed then return end
		closed = true

		Tween(scale, { Scale = 0.94 }, 0.15, Enum.EasingStyle.Quint, Enum.EasingDirection.In)
		Tween(dialog, { BackgroundTransparency = 1 }, 0.15)
		Tween(dialogStroke, { Transparency = 1 }, 0.15)
		Tween(backdrop, { BackgroundTransparency = 1 }, 0.15)
		Tween(titleLabel, { TextTransparency = 1 }, 0.12)
		if textLabel then Tween(textLabel, { TextTransparency = 1 }, 0.12) end

		task.delay(0.18, function()
			jan:Destroy()
			if backdrop then backdrop:Destroy() end
		end)

		if opts.Callback then SpawnCallback(opts.Callback, confirmed) end
	end

	jan:Add(backdrop.MouseButton1Click:Connect(function() close(false) end))
	jan:Add(cancelBtn.MouseButton1Click:Connect(function() close(false) end))
	jan:Add(confirmBtn.MouseButton1Click:Connect(function() close(true) end))

	jan:Add(UserInputService.InputBegan:Connect(function(input, gameProcessed)
		if gameProcessed or closed then return end
		if input.KeyCode == Enum.KeyCode.Return or input.KeyCode == Enum.KeyCode.KeypadEnter then
			close(true)
		elseif input.KeyCode == Enum.KeyCode.Escape then
			close(false)
		end
	end))

	Tween(backdrop, { BackgroundTransparency = 0.5 }, 0.18)
	Tween(dialog, { BackgroundTransparency = 0 }, 0.18)
	Tween(dialogStroke, { Transparency = 0.8 }, 0.18)
	Tween(titleLabel, { TextTransparency = 0 }, 0.2)
	if textLabel then Tween(textLabel, { TextTransparency = 0 }, 0.2) end
	Tween(scale, { Scale = 1 }, 0.24, Enum.EasingStyle.Quint, Enum.EasingDirection.Out)

	return { Close = close }
end

function NullUI:Modal(opts)
	opts = opts or {}
	local title       = opts.Title or "Modal"
	local text        = opts.Text or ""
	local confirmText = opts.ConfirmText or "Confirm"
	local cancelText  = opts.CancelText or "Cancel"
	local danger      = opts.Danger == true
	local fields      = opts.Fields or {}
	local anchorFrame = opts.Window
	if type(anchorFrame) == "table" then
		anchorFrame = anchorFrame._gui
	end

	local root = NullUI._Root
	local jan = Janitor.new()

	local backdrop = Instance.new("TextButton")
	backdrop.Name = "ModalBackdrop"
	backdrop.Text = ""
	backdrop.AutoButtonColor = false
	backdrop.BackgroundColor3 = Color3.new(0, 0, 0)
	backdrop.BackgroundTransparency = 1
	backdrop.BorderSizePixel = 0
	backdrop.Size = UDim2.fromScale(1, 1)
	backdrop.ZIndex = Z.Modal
	backdrop.Parent = root

	local dialog = Instance.new("Frame")
	dialog.Name = "ModalDialog"
	dialog.AnchorPoint = Vector2.new(0.5, 0.5)
	do
		local cx, cy = ComputeDialogCenter(anchorFrame)
		local s = GetUIScale()
		dialog.Position = UDim2.fromOffset(math.round(cx / s), math.round(cy / s))
	end
	BindTheme(dialog, "BackgroundColor3", "Surface")
	dialog.BackgroundTransparency = 1
	dialog.BorderSizePixel = 0
	dialog.Active = true
	dialog.ClipsDescendants = true
	dialog.AutomaticSize = Enum.AutomaticSize.Y
	dialog.Size = UDim2.new(0, 360, 0, 0)
	dialog.ZIndex = Z.ModalTop
	dialog.Parent = backdrop
	Corner(dialog, 16)
	local dialogStroke = Stroke(dialog, Color3.new(1, 1, 1), 1, 1)

	local scale = Instance.new("UIScale")
	scale.Scale = 0.9
	scale.Parent = dialog

	local padding = Instance.new("UIPadding")
	padding.PaddingTop = UDim.new(0, 20)
	padding.PaddingBottom = UDim.new(0, 18)
	padding.PaddingLeft = UDim.new(0, 20)
	padding.PaddingRight = UDim.new(0, 20)
	padding.Parent = dialog

	local layout = Instance.new("UIListLayout")
	layout.Padding = UDim.new(0, 14)
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.Parent = dialog

	local titleLabel = Instance.new("TextLabel")
	titleLabel.BackgroundTransparency = 1
	titleLabel.FontFace = NullUI.Theme.Font
	titleLabel.Text = title
	BindTheme(titleLabel, "TextColor3", function(theme) return danger and theme.Danger or theme.Text end)
	titleLabel.TextTransparency = 1
	titleLabel.TextSize = 18
	titleLabel.TextXAlignment = Enum.TextXAlignment.Left
	titleLabel.TextWrapped = true
	titleLabel.AutomaticSize = Enum.AutomaticSize.Y
	titleLabel.Size = UDim2.new(1, 0, 0, 20)
	titleLabel.LayoutOrder = 1
	titleLabel.ZIndex = Z.ModalTop + 1
	titleLabel.Parent = dialog

	local textLabel
	if text ~= "" then
		textLabel = Instance.new("TextLabel")
		textLabel.BackgroundTransparency = 1
		textLabel.FontFace = NullUI.Theme.FontRegular
		textLabel.Text = text
		BindTheme(textLabel, "TextColor3", "TextDim")
		textLabel.TextTransparency = 1
		textLabel.TextSize = 13
		textLabel.TextWrapped = true
		textLabel.TextXAlignment = Enum.TextXAlignment.Left
		textLabel.LineHeight = 1.25
		textLabel.AutomaticSize = Enum.AutomaticSize.Y
		textLabel.Size = UDim2.new(1, 0, 0, 14)
		textLabel.LayoutOrder = 2
		textLabel.ZIndex = Z.ModalTop + 1
		textLabel.Parent = dialog
	end

	local fieldsHolder = Instance.new("Frame")
	fieldsHolder.BackgroundTransparency = 1
	fieldsHolder.AutomaticSize = Enum.AutomaticSize.Y
	fieldsHolder.Size = UDim2.new(1, 0, 0, 0)
	fieldsHolder.LayoutOrder = 3
	fieldsHolder.ZIndex = Z.ModalTop + 1
	fieldsHolder.Parent = dialog

	local fieldsLayout = Instance.new("UIListLayout")
	fieldsLayout.Padding = UDim.new(0, 10)
	fieldsLayout.SortOrder = Enum.SortOrder.LayoutOrder
	fieldsLayout.Parent = fieldsHolder

	local fieldBoxes = {}

	for i, field in ipairs(fields) do
		local isTextarea = field.Type == "textarea"
		local labelH = field.Label and field.Label ~= "" and 16 or 0
		local boxH = isTextarea and 60 or 34

		local holder = Instance.new("Frame")
		holder.BackgroundTransparency = 1
		holder.AutomaticSize = Enum.AutomaticSize.Y
		holder.Size = UDim2.new(1, 0, 0, 0)
		holder.LayoutOrder = i
		holder.ZIndex = Z.ModalTop + 1
		holder.Parent = fieldsHolder

		local holderLayout = Instance.new("UIListLayout")
		holderLayout.Padding = UDim.new(0, 4)
		holderLayout.SortOrder = Enum.SortOrder.LayoutOrder
		holderLayout.Parent = holder

		if labelH > 0 then
			local lbl = Instance.new("TextLabel")
			lbl.BackgroundTransparency = 1
			lbl.FontFace = NullUI.Theme.FontRegular
			lbl.Text = string.upper(field.Label)
			BindTheme(lbl, "TextColor3", function(theme) return danger and theme.Danger or theme.TextDim end)
			lbl.TextSize = 11
			lbl.TextXAlignment = Enum.TextXAlignment.Left
			lbl.Size = UDim2.new(1, 0, 0, labelH)
			lbl.LayoutOrder = 1
			lbl.ZIndex = Z.ModalTop + 2
			lbl.Parent = holder
		end

		local fieldFrame = Instance.new("Frame")
		BindTheme(fieldFrame, "BackgroundColor3", "Card")
		fieldFrame.BackgroundTransparency = 0.93
		fieldFrame.BorderSizePixel = 0
		fieldFrame.Size = UDim2.new(1, 0, 0, boxH)
		fieldFrame.LayoutOrder = 2
		fieldFrame.ZIndex = Z.ModalTop + 2
		fieldFrame.Parent = holder
		Corner(fieldFrame, 9)
		local fieldStroke = Stroke(fieldFrame, Color3.new(1, 1, 1), 1, 0.88)

		local fieldPad = Instance.new("UIPadding")
		fieldPad.PaddingLeft = UDim.new(0, 10)
		fieldPad.PaddingRight = UDim.new(0, 10)
		fieldPad.PaddingTop = UDim.new(0, isTextarea and 8 or 0)
		fieldPad.Parent = fieldFrame

		local box = Instance.new("TextBox")
		box.ClearTextOnFocus = false
		box.MultiLine = isTextarea
		box.FontFace = NullUI.Theme.FontRegular
		box.PlaceholderText = field.Placeholder or ""
		BindTheme(box, "PlaceholderColor3", "TextDim")
		box.Text = tostring(field.Default or "")
		BindTheme(box, "TextColor3", "Text")
		box.TextSize = 13
		box.TextXAlignment = Enum.TextXAlignment.Left
		box.TextYAlignment = isTextarea and Enum.TextYAlignment.Top or Enum.TextYAlignment.Center
		box.TextWrapped = isTextarea
		box.ClipsDescendants = true
		box.BackgroundTransparency = 1
		box.Size = UDim2.fromScale(1, 1)
		box.ZIndex = Z.ModalTop + 3
		box.Parent = fieldFrame

		if field.MaxLength then
			jan:Add(box:GetPropertyChangedSignal("Text"):Connect(function()
				if utf8.len(box.Text) and utf8.len(box.Text) > field.MaxLength then
					box.Text = string.sub(box.Text, 1, field.MaxLength)
				end
			end))
		end

		jan:Add(box.Focused:Connect(function()
			Tween(fieldStroke, { Color = ThemeValue("Accent"), Transparency = 0.3 }, 0.15)
			Tween(fieldFrame, { BackgroundTransparency = 0.85 }, 0.15)
		end))
		jan:Add(box.FocusLost:Connect(function()
			Tween(fieldStroke, { Color = ThemeValue("Border"), Transparency = 0.88 }, 0.15)
			Tween(fieldFrame, { BackgroundTransparency = 0.93 }, 0.15)
		end))

		fieldBoxes[field.Key or i] = { Type = field.Type, Box = box }
	end

	local buttonsRow = Instance.new("Frame")
	buttonsRow.BackgroundTransparency = 1
	buttonsRow.Size = UDim2.new(1, 0, 0, 38)
	buttonsRow.LayoutOrder = 4
	buttonsRow.ZIndex = Z.ModalTop + 1
	buttonsRow.Parent = dialog

	local rowPad = Instance.new("UIPadding")
	rowPad.PaddingTop = UDim.new(0, 4)
	rowPad.Parent = buttonsRow

	local rowLayout = Instance.new("UIListLayout")
	rowLayout.FillDirection = Enum.FillDirection.Horizontal
	rowLayout.Padding = UDim.new(0, 8)
	rowLayout.SortOrder = Enum.SortOrder.LayoutOrder
	rowLayout.Parent = buttonsRow

	local function makeButton(text_, order, filled)
		local tint = (filled and danger) and NullUI.Theme.Danger or Color3.new(1, 1, 1)

		local btn = Instance.new("TextButton")
		btn.Text = ""
		btn.AutoButtonColor = false
		btn.BackgroundColor3 = tint
		btn.BackgroundTransparency = filled and (danger and 0.55 or 0.82) or 1
		btn.BorderSizePixel = 0
		btn.Size = UDim2.new(0.5, -4, 1, 0)
		btn.LayoutOrder = order
		btn.ZIndex = Z.ModalTop + 1
		btn.Parent = buttonsRow
		Corner(btn, 10)
		local btnStroke = Stroke(btn, tint, 1, filled and 0.7 or 0.85)

		local lbl = Instance.new("TextLabel")
		lbl.BackgroundTransparency = 1
		lbl.FontFace = NullUI.Theme.Font
		lbl.Text = text_
		BindTheme(lbl, "TextColor3", function(theme) return (filled and danger) and theme.Danger or theme.Text end)
		lbl.TextSize = 14
		lbl.Size = UDim2.fromScale(1, 1)
		lbl.ZIndex = Z.ModalTop + 2
		lbl.Parent = btn

		local baseBg = btn.BackgroundTransparency
		local baseStroke = btnStroke.Transparency

		jan:Add(btn.MouseEnter:Connect(function()
			Tween(btn, { BackgroundTransparency = math.max(baseBg - 0.1, 0) }, 0.12)
			Tween(btnStroke, { Transparency = math.max(baseStroke - 0.15, 0) }, 0.12)
		end))
		jan:Add(btn.MouseLeave:Connect(function()
			Tween(btn, { BackgroundTransparency = baseBg }, 0.12)
			Tween(btnStroke, { Transparency = baseStroke }, 0.12)
		end))

		return btn
	end

	local cancelBtn  = makeButton(cancelText, 1, false)
	local confirmBtn = makeButton(confirmText, 2, true)

	local function collectValues()
		local values = {}
		for key, entry in pairs(fieldBoxes) do
			if entry.Type == "tags" then
				local list = {}
				for piece in string.gmatch(entry.Box.Text, "[^,]+") do
					local trimmed = piece:gsub("^%s+", ""):gsub("%s+$", "")
					if trimmed ~= "" then table.insert(list, trimmed) end
				end
				values[key] = list
			else
				values[key] = entry.Box.Text
			end
		end
		return values
	end

	local closed = false
	local function close(confirmed)
		if closed then return end
		closed = true

		Tween(scale, { Scale = 0.94 }, 0.15, Enum.EasingStyle.Quint, Enum.EasingDirection.In)
		Tween(dialog, { BackgroundTransparency = 1 }, 0.15)
		Tween(dialogStroke, { Transparency = 1 }, 0.15)
		Tween(backdrop, { BackgroundTransparency = 1 }, 0.15)
		Tween(titleLabel, { TextTransparency = 1 }, 0.12)
		if textLabel then Tween(textLabel, { TextTransparency = 1 }, 0.12) end

		task.delay(0.18, function()
			jan:Destroy()
			if backdrop then backdrop:Destroy() end
		end)

		if opts.Callback then
			SpawnCallback(opts.Callback, confirmed, confirmed and collectValues() or nil)
		end
	end

	jan:Add(backdrop.MouseButton1Click:Connect(function() close(false) end))
	jan:Add(cancelBtn.MouseButton1Click:Connect(function() close(false) end))
	jan:Add(confirmBtn.MouseButton1Click:Connect(function() close(true) end))

	jan:Add(UserInputService.InputBegan:Connect(function(input, gameProcessed)
		if gameProcessed or closed then return end
		if input.KeyCode == Enum.KeyCode.Escape then
			close(false)
		end
	end))

	Tween(backdrop, { BackgroundTransparency = 0.5 }, 0.18)
	Tween(dialog, { BackgroundTransparency = 0 }, 0.18)
	Tween(dialogStroke, { Transparency = 0.8 }, 0.18)
	Tween(titleLabel, { TextTransparency = 0 }, 0.2)
	if textLabel then Tween(textLabel, { TextTransparency = 0 }, 0.2) end
	Tween(scale, { Scale = 1 }, 0.24, Enum.EasingStyle.Quint, Enum.EasingDirection.Out)

	return { Close = close }
end

local DRAG_SMOOTH_SPEED = 48

local function SetupSmoothDrag(frame, handle, janitor, onInteraction)
	handle = handle or frame

	local detector = handle:FindFirstChildWhichIsA("UIDragDetector")
	if detector then detector.Enabled = false end

	local dragging = false
	local settling = false
	local mouseOffset = Vector2.zero
	local activeInput = nil
	local targetPosition
	local dragRenderConnection

	local function frameOffset()
		local pos = frame.Position
		local parentSize = ViewportSize()
		if frame.Parent and frame.Parent:IsA("GuiObject") and frame.Parent.AbsoluteSize.X > 0 then
			parentSize = frame.Parent.AbsoluteSize
		end
		local s = GetUIScale()
		return Vector2.new(
			pos.X.Scale * parentSize.X + pos.X.Offset * s,
			pos.Y.Scale * parentSize.Y + pos.Y.Offset * s
		)
	end

	local currentPosition = frameOffset()

	local function clampToScreen(pos)
		local view = ViewportSize()
		local size = frame.AbsoluteSize
		local anchor = frame.AnchorPoint
		local minVisible = 60
		local left = pos.X - size.X * anchor.X
		local top  = pos.Y - size.Y * anchor.Y
		left = SafeClamp(left, -size.X + minVisible, view.X - minVisible)
		-- A ScreenGui vive abaixo do inset do topo, entao travar em 0 era o teto invisivel
		-- que impedia arrastar a janela pra cima. -inset.Y libera ate a borda real da tela.
		top  = SafeClamp(top, -GuiService:GetGuiInset().Y, view.Y - minVisible)
		return Vector2.new(left + size.X * anchor.X, top + size.Y * anchor.Y)
	end

	local api = {}
	local function writePosition(position)
		local scale = GetUIScale()
		local value = UDim2.fromOffset(math.round(position.X / scale), math.round(position.Y / scale))
		if frame.Position ~= value then frame.Position = value end
	end

	local function stopDrag()
		if dragRenderConnection then dragRenderConnection:Disconnect(); dragRenderConnection = nil end
		NullUI._InteractionActive = false
		FlushInteractionObservers()
		if onInteraction then onInteraction(false) end
	end

	local function updateDrag(dt)
		if not frame.Parent then
			dragging = false
			settling = false
			stopDrag()
			return
		end
		local alpha = 1 - math.exp(-DRAG_SMOOTH_SPEED * dt)
		currentPosition = currentPosition:Lerp(targetPosition, alpha)
		if not dragging and (currentPosition - targetPosition).Magnitude < 0.5 then
			currentPosition = targetPosition
			settling = false
		end
		writePosition(currentPosition)
		if not dragging and not settling then stopDrag() end
	end

	function api.Sync()
		currentPosition = frameOffset()
		targetPosition = currentPosition
	end

	janitor:Add(handle.InputBegan:Connect(function(input)
		if input.UserInputType ~= Enum.UserInputType.MouseButton1
			and input.UserInputType ~= Enum.UserInputType.Touch then
			return
		end
		if dragging then return end
		dragging = true
		settling = false
		NullUI._InteractionActive = true
		activeInput = input
		currentPosition = frameOffset()
		targetPosition = currentPosition
		mouseOffset = Vector2.new(input.Position.X, input.Position.Y) - currentPosition
		if onInteraction then onInteraction(true) end
		if not dragRenderConnection then
			dragRenderConnection = RunService.RenderStepped:Connect(updateDrag)
		end
	end))

	janitor:Add(UserInputService.InputChanged:Connect(function(input)
		if not dragging then return end
		if input.UserInputType ~= Enum.UserInputType.MouseMovement
			and input.UserInputType ~= Enum.UserInputType.Touch then
			return
		end
		if input.UserInputType == Enum.UserInputType.Touch
			and activeInput and input ~= activeInput then
			return
		end
		targetPosition = clampToScreen(
			Vector2.new(input.Position.X, input.Position.Y) - mouseOffset
		)
	end))

	janitor:Add(UserInputService.InputEnded:Connect(function(input)
		if input == activeInput
			or (activeInput and activeInput.UserInputType == Enum.UserInputType.MouseButton1
				and input.UserInputType == Enum.UserInputType.MouseButton1) then
			dragging = false
			activeInput = nil
			settling = (currentPosition - targetPosition).Magnitude >= 0.5
			if not settling then stopDrag() end
		end
	end))
	janitor:Add(function()
		if dragRenderConnection then dragRenderConnection:Disconnect(); dragRenderConnection = nil end
	end)

	return api
end

local function SetupResize(frame, handle, janitor, opts, onInteraction)
	opts = opts or {}
	local minSize = opts.MinSize or Vector2.new(420, 300)
	local onResize = opts.OnResize

	local resizing = false
	local pendingPosition
	local startSize, startTopLeft, startInput, startAnchor, activeInput
	local resizeRenderConnection

	local function applyResize()
		if not pendingPosition or not frame.Parent then return end
		local position = pendingPosition
		pendingPosition = nil
		local view = ViewportSize()
		local delta = Vector2.new(position.X, position.Y) - startInput
		local maxW = math.max(view.X - startTopLeft.X - 8, 100)
		local maxH = math.max(view.Y - startTopLeft.Y - 8, 100)
		local newW = SafeClamp(startSize.X + delta.X, math.min(minSize.X * GetUIScale(), maxW), maxW)
		local newH = SafeClamp(startSize.Y + delta.Y, math.min(minSize.Y * GetUIScale(), maxH), maxH)

		local s = GetUIScale()
		frame.Size = UDim2.fromOffset(math.round(newW / s), math.round(newH / s))
	end

	janitor:Add(handle.InputBegan:Connect(function(input)
		if input.UserInputType ~= Enum.UserInputType.MouseButton1
			and input.UserInputType ~= Enum.UserInputType.Touch then
			return
		end
		if resizing then return end
		resizing = true
		NullUI._InteractionActive = true
		activeInput = input
		pendingPosition = nil
		startSize = frame.AbsoluteSize
		startTopLeft = frame.AbsolutePosition
		startInput = Vector2.new(input.Position.X, input.Position.Y)
		startAnchor = frame.AnchorPoint
		local scale = GetUIScale()
		if onInteraction then onInteraction(true) end
		frame.AnchorPoint = Vector2.zero
		frame.Position = UDim2.fromOffset(math.round(startTopLeft.X / scale), math.round(startTopLeft.Y / scale))
		resizeRenderConnection = RunService.RenderStepped:Connect(applyResize)
	end))
	janitor:Add(function()
		if resizeRenderConnection then resizeRenderConnection:Disconnect(); resizeRenderConnection = nil end
		if resizing then
			resizing = false
			if frame.Parent then
				local scale = GetUIScale()
				local size = frame.AbsoluteSize
				frame.AnchorPoint = startAnchor
				frame.Position = UDim2.fromOffset(
					math.round((startTopLeft.X + size.X * startAnchor.X) / scale),
					math.round((startTopLeft.Y + size.Y * startAnchor.Y) / scale)
				)
			end
			NullUI._InteractionActive = false
			FlushInteractionObservers()
			if onInteraction then onInteraction(false) end
		end
	end)

	janitor:Add(UserInputService.InputChanged:Connect(function(input)
		if not resizing then return end
		if input.UserInputType ~= Enum.UserInputType.MouseMovement and input.UserInputType ~= Enum.UserInputType.Touch then return end
		if input.UserInputType == Enum.UserInputType.Touch and input ~= activeInput then return end
		pendingPosition = input.Position
	end))

	janitor:Add(UserInputService.InputEnded:Connect(function(input)
		if not resizing then return end
		if input == activeInput
			or (activeInput and activeInput.UserInputType == Enum.UserInputType.MouseButton1
				and input.UserInputType == Enum.UserInputType.MouseButton1) then
			pendingPosition = input.Position
			applyResize()
			if resizeRenderConnection then resizeRenderConnection:Disconnect(); resizeRenderConnection = nil end
			local scale = GetUIScale()
			local size = frame.AbsoluteSize
			frame.AnchorPoint = startAnchor
			frame.Position = UDim2.fromOffset(
				math.round((startTopLeft.X + size.X * startAnchor.X) / scale),
				math.round((startTopLeft.Y + size.Y * startAnchor.Y) / scale)
			)
			resizing = false
			activeInput = nil
			NullUI._InteractionActive = false
			FlushInteractionObservers()
			if onInteraction then onInteraction(false) end
			if onResize then onResize(frame.Size, true) end
		end
	end))
end

local DRAG_THRESHOLD = 6

local function BaseCard(parent, height)
	local card = Instance.new("Frame")
	BindTheme(card, "BackgroundColor3", "Card")
	card.BackgroundTransparency = 0.94
	card.BorderSizePixel = 0
	card.Size = UDim2.new(1, 0, 0, height or 44)
	card.ZIndex = Z.Content
	card.Parent = parent
	Corner(card, NullUI.Theme.CornerRadiusSm)
	Stroke(card, Color3.new(1, 1, 1), 1, 0.95)
	return card
end

local function CreateInputPill(card, width)
	local pill = Instance.new("Frame")
	pill.AnchorPoint = Vector2.new(1, 0.5)
	pill.Position = UDim2.new(1, -14, 0.5, 0)
	pill.Size = UDim2.fromOffset(width, 26)
	BindTheme(pill, "BackgroundColor3", "Card")
	pill.BackgroundTransparency = 0.9
	pill.BorderSizePixel = 0
	pill.ZIndex = Z.Content + 2
	pill.Parent = card
	Corner(pill, 8)
	return pill, Stroke(pill, Color3.new(1, 1, 1), 1, 0.88)
end

local function AddLeadingIcon(card, icon, height)
	local asset = icon and ResolveIcon(icon) or ""
	if asset == "" then return 14, nil end

	local img = Instance.new("ImageLabel")
	img.Name = "LeadingIcon"
	img.BackgroundTransparency = 1
	img.Image = asset
	BindTheme(img, "ImageColor3", "TextDim")
	img.Size = UDim2.fromOffset(16, 16)
	img.AnchorPoint = Vector2.new(0, 0.5)
	img.Position = UDim2.new(0, 14, 0.5, 0)
	img.ZIndex = Z.Content + 1
	img.Parent = card
	return 14 + 16 + 10, img
end

local function AddTitleDesc(card, x, rightReserve, title, description, baseHeight, extraBottom)
	extraBottom = extraBottom or 0
	local hasDesc = description ~= nil and description ~= ""
	local titleH, descH, gap = 16, 14, 3

	local titleLabel = Instance.new("TextLabel")
	titleLabel.Name = "Title"
	titleLabel.BackgroundTransparency = 1
	titleLabel.FontFace = NullUI.Theme.Font
	titleLabel.Text = title
	BindTheme(titleLabel, "TextColor3", "Text")
	titleLabel.TextSize = 14
	titleLabel.TextXAlignment = Enum.TextXAlignment.Left
	titleLabel.TextYAlignment = Enum.TextYAlignment.Center
	titleLabel.TextTruncate = Enum.TextTruncate.AtEnd
	titleLabel.Size = UDim2.new(1, -(x + (type(rightReserve) == "function" and rightReserve() or rightReserve)), 0, titleH)
	titleLabel.Position = UDim2.fromOffset(x, 0)
	titleLabel.ZIndex = Z.Content + 1
	titleLabel.Parent = card

	local descLabel
	if hasDesc then
		descLabel = Instance.new("TextLabel")
		descLabel.Name = "Description"
		descLabel.BackgroundTransparency = 1
		descLabel.FontFace = NullUI.Theme.FontRegular
		descLabel.Text = description
		BindTheme(descLabel, "TextColor3", "TextDim")
		descLabel.TextSize = 12
		descLabel.TextWrapped = true
		descLabel.TextXAlignment = Enum.TextXAlignment.Left
		descLabel.TextYAlignment = Enum.TextYAlignment.Top
		descLabel.Size = UDim2.new(1, -(x + (type(rightReserve) == "function" and rightReserve() or rightReserve)), 0, descH)
		descLabel.Position = UDim2.fromOffset(x, titleH + gap)
		descLabel.ZIndex = Z.Content + 1
		descLabel.Parent = card
	end

	local lastWidth = -1
	local lastReserve = -1

	local function relayout()
		local cardW = card.AbsoluteSize.X / GetUIScale()
		if cardW <= 0 then return end
		local reserve = type(rightReserve) == "function" and rightReserve() or rightReserve
		if math.abs(cardW - lastWidth) < 1 and reserve == lastReserve then return end
		lastReserve = reserve
		titleLabel.Size = UDim2.new(1, -(x + reserve), 0, titleH)
		lastWidth = cardW

		local avail = math.max(cardW - x - reserve, 1)
		local realDescH = descH
		if hasDesc then
			local _, h = MeasureText(description, 12, avail)
			realDescH = math.max(descH, h)
			descLabel.Size = UDim2.new(1, -(x + (type(rightReserve) == "function" and rightReserve() or rightReserve)), 0, realDescH)
		end

		local blockH = hasDesc and (titleH + gap + realDescH) or titleH
		local topPortion = math.max(baseHeight, blockH + 18)
		card.Size = UDim2.new(1, 0, 0, topPortion + extraBottom)

		local top = math.floor((topPortion - blockH) / 2)
		titleLabel.Position = UDim2.fromOffset(x, top)
		if hasDesc then
			descLabel.Position = UDim2.fromOffset(x, top + titleH + gap)
		end
	end

	BindWidthLayout(card, relayout)
	task.defer(relayout)

	return titleLabel, descLabel, relayout
end

local function AddEmptyState(scroll, overlayParent, janitor)
	local emptyState = Instance.new("Frame")
	emptyState.Name = "EmptyState"
	emptyState.BackgroundTransparency = 1
	emptyState.Size = UDim2.fromScale(1, 1)
	emptyState.ZIndex = (scroll.ZIndex or 0) + 5
	emptyState.Parent = overlayParent

	local layout = Instance.new("UIListLayout")
	layout.FillDirection = Enum.FillDirection.Vertical
	layout.HorizontalAlignment = Enum.HorizontalAlignment.Center
	layout.VerticalAlignment = Enum.VerticalAlignment.Center
	layout.Padding = UDim.new(0, 6)
	layout.Parent = emptyState

	local icon = Instance.new("ImageLabel")
	icon.BackgroundTransparency = 1
	icon.Image = ResolveIcon("frown")
	BindTheme(icon, "ImageColor3", "TextDim")
	icon.Size = UDim2.fromOffset(26, 26)
	icon.LayoutOrder = 1
	icon.ZIndex = emptyState.ZIndex + 1
	icon.Parent = emptyState

	local label = Instance.new("TextLabel")
	label.BackgroundTransparency = 1
	label.FontFace = NullUI.Theme.FontRegular
	label.Text = "There's nothing here yet"
	BindTheme(label, "TextColor3", "TextDim")
	label.TextSize = 13
	label.AutomaticSize = Enum.AutomaticSize.XY
	label.Size = UDim2.fromOffset(0, 16)
	label.LayoutOrder = 2
	label.ZIndex = emptyState.ZIndex + 1
	label.Parent = emptyState

	local function update()
		local hasContent = false
		for _, child in ipairs(scroll:GetChildren()) do
			local cn = child.ClassName
			if cn ~= "UIListLayout" and cn ~= "UIPadding" then
				hasContent = true
				break
			end
		end
		emptyState.Visible = not hasContent
	end

	janitor:Add(scroll.ChildAdded:Connect(update))
	janitor:Add(scroll.ChildRemoved:Connect(update))
	update()

	return emptyState
end

local Window = {}
Window.__index = Window

local Tab = {}
Tab.__index = Tab

function NullUI:CreateWindow(opts)
	opts = opts or {}
	local size = opts.Size or UDim2.fromOffset(605, 405)

	if IsMobileDevice then
		local width = size.X.Offset > 0 and size.X.Offset or 605
		local height = size.Y.Offset > 0 and size.Y.Offset or 405
		NullUI._MobileDesignWidth = math.max(NullUI._MobileDesignWidth or 0, width)
		NullUI._MobileDesignHeight = math.max(NullUI._MobileDesignHeight or 0, height)
		RefreshUIScale()
		size = UDim2.fromOffset(width, height)
	end
	local margin = NullUI.Theme.Margin

	local root = NullUI._Root
	local jan = Janitor.new()

	local main = Instance.new("Frame")
	main.Name = "Window"
	main.AnchorPoint = Vector2.new(0.5, 0.5)
	main.Position = UDim2.fromScale(0.5, IsMobileDevice and 0.5 or 0.55)
	main.Size = size
	main:SetAttribute("InitialSize", size)
	main:SetAttribute("InitialPosition", main.Position)
	BindTheme(main, "BackgroundColor3", "Background")
	main.BackgroundTransparency = 1
	main.BorderSizePixel = 0
	main.ClipsDescendants = true
	main.ZIndex = Z.Window
	main.Parent = root
	Corner(main, NullUI.Theme.CornerRadius)
	Stroke(main, Color3.new(1, 1, 1), 1, 0.92)
	GlassLayer(main, NullUI.Theme.CornerRadius, 0.985)

	local topbar = Instance.new("Frame")
	topbar.Name = "TopBar"
	topbar.BackgroundTransparency = 1
	topbar.Size = UDim2.new(1, 0, 0, 52)
	topbar.ZIndex = Z.Content
	topbar.Parent = main

	local controlsHolder = Instance.new("Frame")
	controlsHolder.Name = "WindowControls"
	controlsHolder.AnchorPoint = Vector2.new(1, 0.5)
	controlsHolder.Position = UDim2.new(1, -margin, 0.5, 0)
	controlsHolder.Size = UDim2.fromOffset(120, 26)
	controlsHolder.BackgroundTransparency = 1
	controlsHolder.ZIndex = Z.Content + 1
	controlsHolder.Parent = topbar

	local controlsLayout = Instance.new("UIListLayout")
	controlsLayout.FillDirection = Enum.FillDirection.Horizontal
	controlsLayout.VerticalAlignment = Enum.VerticalAlignment.Center
	controlsLayout.HorizontalAlignment = Enum.HorizontalAlignment.Right
	controlsLayout.Padding = UDim.new(0, 4)
	controlsLayout.SortOrder = Enum.SortOrder.LayoutOrder
	controlsLayout.Parent = controlsHolder

	local function addControl(icon, name, order, hoverColor)
		local btn = Instance.new("TextButton")
		btn.Name = name
		btn.Text = ""
		btn.AutoButtonColor = false
		BindTheme(btn, "BackgroundColor3", "Card")
		btn.BackgroundTransparency = 1
		btn.BorderSizePixel = 0
		btn.Size = UDim2.fromOffset(26, 26)
		btn.LayoutOrder = order
		btn.ZIndex = Z.Content + 1
		btn.Parent = controlsHolder
		Corner(btn, 8)

		local ic = Instance.new("ImageLabel")
		ic.BackgroundTransparency = 1
		ic.Image = ResolveIcon(icon)
		BindTheme(ic, "ImageColor3", "TextDim")
		ic.Size = UDim2.fromOffset(14, 14)
		ic.AnchorPoint = Vector2.new(0.5, 0.5)
		ic.Position = UDim2.fromScale(0.5, 0.5)
		ic.ZIndex = Z.Content + 2
		ic.Parent = btn

		jan:Add(btn.MouseEnter:Connect(function()
			Tween(btn, { BackgroundTransparency = 0.9 }, 0.12)
			Tween(ic, { ImageColor3 = hoverColor or ThemeValue("Text") }, 0.12)
		end))
		jan:Add(btn.MouseLeave:Connect(function()
			Tween(btn, { BackgroundTransparency = 1 }, 0.12)
			Tween(ic, { ImageColor3 = ThemeValue("TextDim") }, 0.12)
		end))
		return btn
	end

	local searchBtn = addControl("search",   "SearchButton",     1)
	local minBtn    = addControl("minus",    "MinimizeButton",   2)
	local fullBtn
	if opts.ShowFullscreenButton ~= false then
		fullBtn = addControl("maximize", "FullscreenButton", 3)
	end
	local closeBtn  = addControl("x",        "CloseButton",      4)

	local titleStartX  = margin + 5
	local titleTextPad = 146

	local hasIcon = opts.Icon and opts.Icon ~= ""
	if hasIcon then
		local windowIcon = Instance.new("ImageLabel")
		windowIcon.Name = "WindowIcon"
		windowIcon.BackgroundTransparency = 1
		windowIcon.Image = ResolveIcon(opts.Icon)
		BindTheme(windowIcon, "ImageColor3", "Text")
		windowIcon.Size = UDim2.fromOffset(20, 20)
		windowIcon.AnchorPoint = Vector2.new(0, 0.5)
		windowIcon.Position = UDim2.new(0, titleStartX, 0.5, 0)
		windowIcon.ZIndex = Z.Content
		windowIcon.Parent = topbar
		titleStartX += 20 + 8
	end

	local titleLabel = Instance.new("TextLabel")
	titleLabel.Name = "Title"
	titleLabel.BackgroundTransparency = 1
	titleLabel.FontFace = NullUI.Theme.Font
	titleLabel.Text = opts.Title or "Window"
	BindTheme(titleLabel, "TextColor3", "Text")
	titleLabel.TextSize = 16
	titleLabel.TextXAlignment = Enum.TextXAlignment.Left
	titleLabel.TextYAlignment = Enum.TextYAlignment.Center
	titleLabel.TextTruncate = Enum.TextTruncate.AtEnd
	titleLabel.Position = UDim2.fromOffset(titleStartX, opts.Subtitle and 8 or 0)
	titleLabel.Size = UDim2.new(1, -titleStartX - titleTextPad, 0, 20)
	titleLabel.ZIndex = Z.Content
	titleLabel.Parent = topbar

	local subLabel
	if opts.Subtitle then
		subLabel = Instance.new("TextLabel")
		subLabel.Name = "Subtitle"
		subLabel.BackgroundTransparency = 1
		subLabel.FontFace = NullUI.Theme.FontRegular
		subLabel.Text = opts.Subtitle
		BindTheme(subLabel, "TextColor3", "TextDim")
		subLabel.TextSize = 13
		subLabel.TextXAlignment = Enum.TextXAlignment.Left
		subLabel.TextYAlignment = Enum.TextYAlignment.Center
		subLabel.TextTruncate = Enum.TextTruncate.AtEnd
		subLabel.Position = UDim2.fromOffset(titleStartX, 28)
		subLabel.Size = UDim2.new(1, -titleStartX - titleTextPad, 0, 14)
		subLabel.ZIndex = Z.Content
		subLabel.Parent = topbar
	end

	local tabBar = Instance.new("ScrollingFrame")
	tabBar.Name = "TabBar"
	tabBar.BackgroundTransparency = 1
	tabBar.BorderSizePixel = 0
	tabBar.Position = UDim2.fromOffset(margin, 58)
	tabBar.Size = UDim2.new(0, math.clamp(tonumber(opts.TabWidth) or 130, 110, 260), 1, -(58 + margin))
	tabBar.ScrollBarThickness = 0
	tabBar.ScrollingDirection = Enum.ScrollingDirection.Y
	tabBar.AutomaticCanvasSize = Enum.AutomaticSize.Y
	tabBar.CanvasSize = UDim2.new(0, 0, 0, 0)
	tabBar.ZIndex = Z.Content
	tabBar.Parent = main

	local tabBarLayout = Instance.new("UIListLayout")
	tabBarLayout.Padding = UDim.new(0, 4)
	tabBarLayout.SortOrder = Enum.SortOrder.LayoutOrder
	tabBarLayout.Parent = tabBar

	AddScrollbar(tabBar)
	if opts.TabScrollbar ~= false then
		local thumb = AddContentScrollThumb(tabBar, tabBarLayout, main, jan, -8, 2)
		thumb.Name = "SidebarScrollThumb"
		thumb.Active = true
		local dragInput, startY, startCanvas
		jan:Add(thumb.InputBegan:Connect(function(input)
			if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
				dragInput, startY, startCanvas = input, input.Position.Y, tabBar.CanvasPosition.Y
			end
		end))
		jan:Add(UserInputService.InputChanged:Connect(function(input)
			if not dragInput then return end
			if input ~= dragInput and not (dragInput.UserInputType == Enum.UserInputType.MouseButton1 and input.UserInputType == Enum.UserInputType.MouseMovement) then return end
			local overflow = math.max(0, tabBar.AbsoluteCanvasSize.Y - tabBar.AbsoluteWindowSize.Y)
			local travel = math.max(1, tabBar.AbsoluteWindowSize.Y - 8 - thumb.AbsoluteSize.Y)
			tabBar.CanvasPosition = Vector2.new(0, math.clamp(startCanvas + (input.Position.Y - startY) * overflow / travel, 0, overflow))
		end))
		jan:Add(UserInputService.InputEnded:Connect(function(input) if input == dragInput then dragInput = nil end end))
	end

	local tabIndicatorLayer = Instance.new("Frame")
	tabIndicatorLayer.Name = "TabIndicatorLayer"
	tabIndicatorLayer.BackgroundTransparency = 1
	tabIndicatorLayer.ClipsDescendants = true
	tabIndicatorLayer.ZIndex = Z.Window
	tabIndicatorLayer.Position = tabBar.Position
	tabIndicatorLayer.Size = tabBar.Size
	tabIndicatorLayer.Parent = main

	local tabIndicator = Instance.new("Frame")
	tabIndicator.Name = "Indicator"
	BindTheme(tabIndicator, "BackgroundColor3", "Accent")
	tabIndicator.BackgroundTransparency = 1
	tabIndicator.BorderSizePixel = 0
	tabIndicator.ZIndex = Z.Window
	tabIndicator.Size = UDim2.new(1, 0, 0, 34)
	tabIndicator.Position = UDim2.new(0, 0, 0, 0)
	tabIndicator.Parent = tabIndicatorLayer
	Corner(tabIndicator, 10)

	local tabIndicatorAccent = Instance.new("Frame")
	tabIndicatorAccent.Name = "SelectionAccent"
	tabIndicatorAccent.AnchorPoint = Vector2.new(0, 0.5)
	tabIndicatorAccent.Position = UDim2.new(0, 3, 0.5, 0)
	tabIndicatorAccent.Size = UDim2.fromOffset(3, 16)
	BindTheme(tabIndicatorAccent, "BackgroundColor3", "Accent")
	tabIndicatorAccent.BorderSizePixel = 0
	tabIndicatorAccent.ZIndex = Z.Content + 2
	tabIndicatorAccent.Parent = tabIndicator
	Corner(tabIndicatorAccent, 2)

	local divider = Instance.new("Frame")
	divider.Name = "Divider"
	BindTheme(divider, "BackgroundColor3", "Card")
	divider.BackgroundTransparency = 0.94
	divider.BorderSizePixel = 0
	divider.Position = UDim2.new(0, margin + math.clamp(tonumber(opts.TabWidth) or 130, 110, 260) + 14, 0, 58)
	divider.Size = UDim2.new(0, 1, 1, -(58 + margin))
	divider.ZIndex = Z.Content
	divider.Parent = main

	local contentX = margin + math.clamp(tonumber(opts.TabWidth) or 130, 110, 260) + 12
	local content = Instance.new("Frame")
	content.Name = "Content"
	content.BackgroundTransparency = 1
	content.Position = UDim2.new(0, contentX, 0, 54)
	content.Size = UDim2.new(1, -contentX - margin + 4, 1, -(54 + margin))
	content.ZIndex = Z.Content
	content.Parent = main

	local resizeHandle = Instance.new("ImageButton")
	resizeHandle.Name = "ResizeHandle"
	resizeHandle.BackgroundTransparency = 1
	resizeHandle.AutoButtonColor = false
	resizeHandle.Image = "rbxassetid://120997033468887"
	BindTheme(resizeHandle, "ImageColor3", "TextDim")
	resizeHandle.ImageTransparency = 0.35
	resizeHandle.AnchorPoint = Vector2.new(1, 1)
	resizeHandle.Position = UDim2.new(1, -4, 1, -4)
	resizeHandle.Size = UDim2.fromOffset(16, 16)
	resizeHandle.ZIndex = Z.Content + 4
	resizeHandle.Parent = main

	jan:Add(resizeHandle.MouseEnter:Connect(function()
		Tween(resizeHandle, { ImageTransparency = 0 }, 0.12)
	end))
	jan:Add(resizeHandle.MouseLeave:Connect(function()
		Tween(resizeHandle, { ImageTransparency = 0.35 }, 0.12)
	end))

	Tween(main, { BackgroundTransparency = 0.15 }, 0.6, Enum.EasingStyle.Exponential)

	local self = setmetatable({
		_gui            = main,
  _TabWidth = math.clamp(tonumber(opts.TabWidth) or 130, 110, 260),
  _sidebarDivider = divider,
		_content        = content,
		_tabBar         = tabBar,
		_tabIndicatorLayer = tabIndicatorLayer,
		_tabIndicator   = tabIndicator,
		_tabIndicatorAccent = tabIndicatorAccent,
		_titleLabel     = titleLabel,
		_subLabel       = subLabel,
		_tabs           = {},
		_currentTab     = nil,
		_normalSize     = size,
		_fullscreen     = false,
		_janitor        = jan,
		_state          = "open",
		_busy           = false,
		_destroyed      = false,
		_searchIndex    = {},
		_useBlur        = opts.UseBlur ~= false,
		_defaultTabName = opts.DefaultTab,
		_tabChangeListeners = {},
	}, Window)

	table.insert(NullUI._Windows, self)
	local function setManipulating(active)
		NullUI._InteractionActive = active
		if not active then FlushInteractionObservers() end
		if self._acrylic and self._acrylic.SetSuspended then
			self._acrylic:SetSuspended(active)
		end
	end

	if opts.Draggable ~= false then
		self._drag = SetupSmoothDrag(main, topbar, jan, setManipulating)
	end

	if opts.Resizable ~= false then
		SetupResize(main, resizeHandle, jan, {
			-- No mobile o minimo nao pode ser maior que a janela ja clampada, senao um
			-- resize devolve a janela pro tamanho cortado.
			MinSize = Vector2.new(
				math.min((opts.MinSize or Vector2.new(420, 300)).X, size.X.Offset),
				math.min((opts.MinSize or Vector2.new(420, 300)).Y, size.Y.Offset)
			),
			OnResize = function(newSize, finished)
				if self._fullscreen then return end
				if finished then
					self._normalSize = newSize
					self._sizeBeforeMinimize = newSize
				end
			end,
		}, setManipulating)
	else
		resizeHandle.Visible = false
	end

	if self._useBlur then
		self._acrylic = CreateWindowAcrylic(main)
		jan:Add(self._acrylic)
	end

	jan:Add(closeBtn.MouseButton1Click:Connect(function()
		NullUI:Confirm({
			Title = "Close Window",
			Text = "Do you want to close this window? You will not be able to open it again. "
				.. "If you just want to hide it, use the minimize button instead.",
			ConfirmText = "Close Window",
			CancelText = "Cancel",
			Danger = true,
			Window = self,
			Callback = function(confirmed)
				if confirmed then self:Destroy() end
			end,
		})
	end))

	jan:Add(minBtn.MouseButton1Click:Connect(function() self:Toggle() end))
	if fullBtn then
		jan:Add(fullBtn.MouseButton1Click:Connect(function() self:ToggleFullscreen() end))
	end
	jan:Add(searchBtn.MouseButton1Click:Connect(function() self:_OpenSearch() end))

	jan:Add(UserInputService.InputBegan:Connect(function(input, gameProcessed)
		if gameProcessed or KeybindCapturing then return end
		if self._state ~= "open" then return end
		local ctrlDown = UserInputService:IsKeyDown(Enum.KeyCode.LeftControl)
			or UserInputService:IsKeyDown(Enum.KeyCode.RightControl)
			or UserInputService:IsKeyDown(Enum.KeyCode.LeftMeta)
			or UserInputService:IsKeyDown(Enum.KeyCode.RightMeta)
		if ctrlDown and input.KeyCode == Enum.KeyCode.K then
			self:_OpenSearch()
		end
	end))

	local toggleKey = opts.ToggleKeybind
	if toggleKey == nil then
		toggleKey = Enum.KeyCode.RightShift
	end

	if toggleKey then
		jan:Add(UserInputService.InputBegan:Connect(function(input, gameProcessed)
			if gameProcessed or KeybindCapturing then return end
			if UserInputService:GetFocusedTextBox() then return end
			if input.UserInputType == Enum.UserInputType.Keyboard and input.KeyCode == toggleKey then
				self:Toggle()
			end
		end))
	end

	if IsMobileDevice then
		local mobileToggle = Instance.new("ImageButton")
		mobileToggle.Name = "MobileToggleButton"
		BindTheme(mobileToggle, "BackgroundColor3", "Background")
		mobileToggle.BackgroundTransparency = 1
		mobileToggle.BorderSizePixel = 0
		-- Alinhado com a barra do Roblox: a ScreenGui comeca abaixo do inset, entao
		-- subir inset.Y coloca o botao na mesma faixa das pilulas do topo.
		local topInset  = GuiService:GetGuiInset().Y
		local toggleSize = 45
		local bandY = -(topInset / GetUIScale()) + ((topInset / GetUIScale()) - toggleSize) / 2

		mobileToggle.AnchorPoint = Vector2.new(0, 0)
		mobileToggle.Position = opts.TogglePosition or UDim2.fromOffset(300, math.floor(bandY))
		mobileToggle.Size = UDim2.fromOffset(toggleSize, toggleSize)
		mobileToggle.Image = "rbxassetid://136834285051667"
		mobileToggle.ZIndex = Z.Toast
		mobileToggle.Parent = root

		local mobileToggleCorner = Instance.new("UICorner")
		mobileToggleCorner.CornerRadius = UDim.new(1, 0)
		mobileToggleCorner.Parent = mobileToggle

		-- Draggable is deprecated and swallows touch input (Activated never fires),
		-- so drive the drag by hand and treat a touch that barely moved as a tap.
		local DRAG_SLOP = 8
		local dragInput, dragStart, startPos, dragged

		jan:Add(mobileToggle.InputBegan:Connect(function(input)
			if input.UserInputType ~= Enum.UserInputType.Touch
				and input.UserInputType ~= Enum.UserInputType.MouseButton1 then
				return
			end
			if dragInput then return end
			dragInput = input
			dragStart = input.Position
			startPos  = mobileToggle.Position
			dragged   = false
		end))

		jan:Add(UserInputService.InputChanged:Connect(function(input)
			if input ~= dragInput or not dragStart then return end
			local delta = input.Position - dragStart
			if not dragged and delta.Magnitude > DRAG_SLOP then dragged = true end
			if not dragged then return end
			local s = GetUIScale()
			mobileToggle.Position = UDim2.new(
				startPos.X.Scale, startPos.X.Offset + delta.X / s,
				startPos.Y.Scale, startPos.Y.Offset + delta.Y / s
			)
		end))

		jan:Add(UserInputService.InputEnded:Connect(function(input)
			if input ~= dragInput then return end
			dragInput, dragStart = nil, nil
			if not dragged then
				self:Toggle()
			end
		end))

		jan:Add(mobileToggle)
	elseif toggleKey then
		NullUI:Notify({
			Title = "Minimize Keybind",
			Text  = "Press " .. toggleKey.Name .. " to minimize or open this panel.",
			Type  = "info",
			Duration = 15,
		})
	end

	return self
end

function Window:ResetLayout()
	if self._destroyed then return end
	CloseAnyOpenPopup()
	self._gui.Size = self._gui:GetAttribute("InitialSize")
	self._gui.Position = self._gui:GetAttribute("InitialPosition")
	self._normalSize = self._gui.Size
	self._sizeBeforeMinimize = self._gui.Size
	self._fullscreen = false
	if self._drag then self._drag.Sync() end
end

function Window:_RefreshFooter()
	if self._destroyed then return end
	local hasButtons = false
	if self._dock then
		for _, child in ipairs(self._dock:GetChildren()) do
			if child:IsA("GuiButton") and child.Visible then hasButtons = true; break end
		end
		self._dock.Visible = hasButtons
	end
	local reserve = hasButtons and 44 or 0
	local size = UDim2.new(0, self._TabWidth or 130, 1, -(58 + NullUI.Theme.Margin + reserve))
	self._tabBar.Size = size
	self._tabIndicatorLayer.Size = size
end

function Window:SetTabWidth(value)
 self._TabWidth = math.clamp(tonumber(value) or 130, 110, 260)
 local margin = NullUI.Theme.Margin
 local contentX = margin + self._TabWidth + 12
 self._sidebarDivider.Position = UDim2.fromOffset(margin + self._TabWidth + 14, 58)
 self._content.Position = UDim2.fromOffset(contentX, 54)
 self._content.Size = UDim2.new(1, -contentX - margin + 4, 1, -(54 + margin))
 if self._dock then self._dock.Size = UDim2.new(0, self._TabWidth, 0, self._dock.Size.Y.Offset) end
 self:_RefreshFooter()
 for _, tab in ipairs(self._tabs) do if tab._updateTabHeight then tab._updateTabHeight() end end
 return self
end

function Window:SetTitle(title, subtitle)
	if self._titleLabel then self._titleLabel.Text = title or self._titleLabel.Text end
	if subtitle and self._subLabel then self._subLabel.Text = subtitle end
end

function Window:IsOpen()
	return self._state == "open"
end

function Window:Destroy()
	if self._destroyed then return end
	self._destroyed = true

	local idx = table.find(NullUI._Windows, self)
	if idx then table.remove(NullUI._Windows, idx) end

	CloseAnyOpenPopup()

	local gui = self._gui

	Tween(gui, {
		Size = UDim2.new(gui.Size.X.Scale, gui.Size.X.Offset, 0, 0),
	}, 0.34, Enum.EasingStyle.Quint, Enum.EasingDirection.In)
	Tween(gui, { BackgroundTransparency = 1 }, 0.3, Enum.EasingStyle.Quint, Enum.EasingDirection.In)

	task.delay(0.34, function()
		self._janitor:Destroy()
		if gui then gui:Destroy() end
	end)
end

function Window:Toggle()
	if self._destroyed or self._busy then return end
	if self._state == "open" then
		self:Close()
	else
		self:Open()
	end
end

function Window:Close()
	if self._destroyed or self._busy or self._state ~= "open" then return end
	self._busy = true
	self._state = "closed"

	CloseAnyOpenPopup()

	local gui = self._gui
	self._sizeBeforeMinimize = self._fullscreen
		and UDim2.new(0.94, 0, 0.9, 0)
		or (self._normalSize or gui.Size)

	Tween(gui, {
		Size = UDim2.new(gui.Size.X.Scale, gui.Size.X.Offset, 0, 0),
	}, 0.28, Enum.EasingStyle.Quint, Enum.EasingDirection.In)
	Tween(gui, { BackgroundTransparency = 1 }, 0.24, Enum.EasingStyle.Quint, Enum.EasingDirection.In)

	task.delay(0.28, function()
		if self._destroyed then return end
		if self._state == "closed" and gui and gui.Parent then
			gui.Visible = false
		end
		self._busy = false
	end)

end

function Window:Open()
	if self._destroyed or self._busy or self._state ~= "closed" then return end
	self._busy = true
	self._state = "open"

	local gui = self._gui
	gui.Visible = true

	local targetSize = self._sizeBeforeMinimize or self._normalSize
	Tween(gui, {
		Size = targetSize,
		BackgroundTransparency = self._BackgroundTransparency or 0.15,
	}, 0.32, Enum.EasingStyle.Quint, Enum.EasingDirection.Out)

	task.delay(0.33, function()
		self._busy = false
		if self._drag then self._drag.Sync() end
	end)
end

function Window:ToggleFullscreen()
	if self._destroyed or self._fullscreenBusy or self._busy then return end
	self._fullscreenBusy = true
	local gui = self._gui
	self._fullscreen = not self._fullscreen

	CloseAnyOpenPopup()

	if self._fullscreen then
		self._preFullscreenPosition = gui.Position
		Tween(gui, {
			Size = UDim2.new(0.94, 0, 0.9, 0),
			Position = UDim2.fromScale(0.5, 0.5),
		}, 0.35, Enum.EasingStyle.Quint)
	else
		Tween(gui, {
			Size = self._normalSize,
			Position = self._preFullscreenPosition or UDim2.fromScale(0.5, 0.55),
		}, 0.35, Enum.EasingStyle.Quint)
	end

	task.delay(0.36, function()
		self._fullscreenBusy = false
		if self._drag then self._drag.Sync() end
	end)
end

function Window:AddTabLine()
	local holder = Instance.new("Frame")
	holder.Name = "TabLine"
	holder.BackgroundTransparency = 1
	holder.Size = UDim2.new(1, 0, 0, 9)
	holder.ZIndex = Z.Content
	holder.Parent = self._tabBar

	local line = Instance.new("Frame")
	line.AnchorPoint = Vector2.new(0, 0.5)
	line.Position = UDim2.new(0, 4, 0.5, 0)
	line.Size = UDim2.new(1, -8, 0, 1)
	BindTheme(line, "BackgroundColor3", "Card")
	line.BackgroundTransparency = 0.92
	line.BorderSizePixel = 0
	line.ZIndex = Z.Content
	line.Parent = holder

	return holder
end

local DOCK_ICON_SIZE = 28
local DOCK_HEIGHT    = 34

function Window:AddDockButton(opts)
	opts = opts or {}
	local jan = self._janitor
	local margin = NullUI.Theme.Margin

	if not self._dock then
		local shrunkSize = UDim2.new(0, self._TabWidth or 130, 1, -(58 + margin + DOCK_HEIGHT + 10))
		self._tabBar.Size = shrunkSize
		self._tabIndicatorLayer.Size = shrunkSize

		local dock = Instance.new("Frame")
		dock.Name = "Dock"
		dock.BackgroundTransparency = 1
		dock.BorderSizePixel = 0
		dock.AnchorPoint = Vector2.new(0, 1)
		dock.Position = UDim2.new(0, margin, 1, -margin)
		dock.Size = UDim2.new(0, self._TabWidth or 130, 0, DOCK_HEIGHT)
		dock.ZIndex = Z.Content
		dock.Parent = self._gui

		local dockLayout = Instance.new("UIListLayout")
		dockLayout.FillDirection = Enum.FillDirection.Horizontal
		dockLayout.HorizontalAlignment = Enum.HorizontalAlignment.Center
		dockLayout.Padding = UDim.new(0, 6)
		dockLayout.SortOrder = Enum.SortOrder.LayoutOrder
		dockLayout.Parent = dock

		self._dock = dock
		jan:Add(dock.ChildRemoved:Connect(function() self:_RefreshFooter() end))
	end

	local btn = Instance.new("TextButton")
	btn.Name = opts.Name or "DockButton"
	btn.Text = ""
	btn.AutoButtonColor = false
	BindTheme(btn, "BackgroundColor3", "Card")
	btn.BackgroundTransparency = 0.95
	btn.BorderSizePixel = 0
	btn.Size = UDim2.fromOffset(DOCK_ICON_SIZE, DOCK_ICON_SIZE)
	btn.LayoutOrder = #self._dock:GetChildren()
	btn.ZIndex = Z.Content + 1
	btn.Parent = self._dock
	self:_RefreshFooter()
	jan:Add(btn:GetPropertyChangedSignal("Visible"):Connect(function() self:_RefreshFooter() end))
	Corner(btn, 8)
	local btnStroke = Stroke(btn, NullUI.Theme.Border, 1, 0.72)
	BindTheme(btnStroke, "Color", "Border")
	btnStroke.Transparency = 0.72

	local icon = Instance.new("ImageLabel")
	icon.BackgroundTransparency = 1
	icon.Image = opts.Icon and ResolveIcon(opts.Icon) or ""
	BindTheme(icon, "ImageColor3", "TextDim")
	icon.Size = UDim2.fromOffset(15, 15)
	icon.AnchorPoint = Vector2.new(0.5, 0.5)
	icon.Position = UDim2.fromScale(0.5, 0.5)
	icon.ZIndex = Z.Content + 2
	icon.Parent = btn

	local active = false

	jan:Add(btn.MouseEnter:Connect(function()
		if active then return end
		Tween(btn, { BackgroundTransparency = 0.88 }, 0.12)
		Tween(btnStroke, { Transparency = 0.5 }, 0.12)
		Tween(icon, { ImageColor3 = ThemeValue("Text") }, 0.12)
	end))
	jan:Add(btn.MouseLeave:Connect(function()
		if active then return end
		Tween(btn, { BackgroundTransparency = 0.95 }, 0.12)
		Tween(btnStroke, { Transparency = 0.72 }, 0.12)
		Tween(icon, { ImageColor3 = ThemeValue("TextDim") }, 0.12)
	end))
	jan:Add(btn.MouseButton1Click:Connect(function()
		if opts.Callback then SpawnCallback(opts.Callback) end
	end))

	return {
		Instance = btn,
		Icon = icon,
		SetActive = function(_, isActive)
			active = isActive and true or false
			Tween(btn, { BackgroundTransparency = active and 0.88 or 0.95 }, 0.12)
			Tween(btnStroke, { Transparency = active and 0.48 or 0.72 }, 0.12)
			Tween(icon, { ImageColor3 = active and ThemeValue("Text") or ThemeValue("TextDim") }, 0.12)
		end,
	}
end

function Window:AddPanelTab(opts)
	opts = opts or {}
	local self_ = self
	local tabObj = self:AddTab({
		Name   = opts.Name,
		Icon   = opts.Icon,
		Hidden = opts.Hidden ~= false,
	})
	tabObj._page.Visible = false
	local staleEmptyState = tabObj._group:FindFirstChild("EmptyState")
	if staleEmptyState then staleEmptyState.Visible = false end

	if opts.OnToggle then
		table.insert(self._tabChangeListeners, function(selected)
			SpawnCallback(opts.OnToggle, selected == tabObj)
		end)
	end

	local lastRealTab = nil
	local function openPanel()
		if self_._currentTab == tabObj then return end
		if self_._currentTab and not self_._currentTab.Hidden then
			lastRealTab = self_._currentTab
		end
		tabObj._select()
	end
	local function closePanel()
		if self_._currentTab ~= tabObj then return end
		if lastRealTab and not lastRealTab.Hidden then
			lastRealTab._select()
		elseif self_._tabs[1] and self_._tabs[1] ~= tabObj then
			self_._tabs[1]._select()
		end
	end

	return {
		Instance = tabObj._group,
		Tab = tabObj,
		Open = openPanel,
		Close = closePanel,
		Toggle = function()
			if self_._currentTab == tabObj then closePanel() else openPanel() end
		end,
		IsOpen = function() return self_._currentTab == tabObj end,
	}
end

local TRANSITION_ENTER = 0.26

function Window:AddTab(nameOrOpts)
	local opts = type(nameOrOpts) == "table" and nameOrOpts or { Name = nameOrOpts }
	local name = opts.Name or opts.Title or "Tab"
	local iconAsset = opts.Icon and ResolveIcon(opts.Icon) or nil
	local hasIcon = iconAsset ~= nil and iconAsset ~= ""
	local jan = self._janitor

	local hidden = opts.Hidden == true

	local tabButton = Instance.new("TextButton")
	tabButton.Name = name
	tabButton.Text = ""
	tabButton.AutoButtonColor = false
	BindTheme(tabButton, "BackgroundColor3", "Card")
	tabButton.BackgroundTransparency = 1
	tabButton.BorderSizePixel = 0
	tabButton.Size = UDim2.new(1, 0, 0, 34)
	tabButton.ZIndex = Z.Content
	if not hidden then
		tabButton.Parent = self._tabBar
	end
	Corner(tabButton, 10)

	local isPrivate = opts.Password ~= nil and opts.Password ~= ""
	local remembered = isPrivate and IsPrivateTabRemembered(name)
	local unlocked = not isPrivate or remembered
	local glowColor = opts.GlowColor or NullUI.Theme.Accent
	local glowStroke, lockBadge, glowPulse

	if isPrivate then
		glowStroke = Stroke(tabButton, glowColor, 1, remembered and 0.9 or 0.82)

		if not remembered then
			glowPulse = TweenService:Create(
				glowStroke,
				TweenInfo.new(1.6, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut, -1, true),
				{ Transparency = 0.94 }
			)
			glowPulse:Play()
		end
	end

	if isPrivate and not remembered then
		lockBadge = Instance.new("Frame")
		lockBadge.Name = "LockBadge"
		BindTheme(lockBadge, "BackgroundColor3", "Background")
		lockBadge.BackgroundTransparency = 0
		lockBadge.BorderSizePixel = 0
		lockBadge.Size = UDim2.fromOffset(13, 13)
		lockBadge.AnchorPoint = Vector2.new(1, 0)
		lockBadge.Position = UDim2.new(1, -2, 0, -3)
		lockBadge.ZIndex = Z.Content + 3
		lockBadge.Parent = tabButton
		Corner(lockBadge, 7)
		Stroke(lockBadge, glowColor, 1, 0.7)

		local lockIcon = Instance.new("ImageLabel")
		lockIcon.BackgroundTransparency = 1
		lockIcon.Image = ResolveIcon("lock")
		if opts.GlowColor then lockIcon.ImageColor3 = glowColor else BindTheme(lockIcon, "ImageColor3", "Accent") end
		lockIcon.Size = UDim2.fromOffset(7, 7)
		lockIcon.AnchorPoint = Vector2.new(0.5, 0.5)
		lockIcon.Position = UDim2.fromScale(0.5, 0.5)
		lockIcon.ZIndex = Z.Content + 4
		lockIcon.Parent = lockBadge
	end

	local row = Instance.new("Frame")
	row.Name = "Row"
	row.BackgroundTransparency = 1
	row.Size = UDim2.fromScale(1, 1)
	row.ZIndex = Z.Content
	row.Parent = tabButton

	local rowPad = Instance.new("UIPadding")
	rowPad.PaddingLeft = UDim.new(0, 12)
	rowPad.PaddingRight = UDim.new(0, 12)
	rowPad.Parent = row

	local rowLayout = Instance.new("UIListLayout")
	rowLayout.FillDirection = Enum.FillDirection.Horizontal
	rowLayout.VerticalAlignment = Enum.VerticalAlignment.Center
	rowLayout.Padding = UDim.new(0, 10)
	rowLayout.SortOrder = Enum.SortOrder.LayoutOrder
	rowLayout.Parent = row

	local iconLabel
	if hasIcon then
		iconLabel = Instance.new("ImageLabel")
		iconLabel.Name = "Icon"
		iconLabel.BackgroundTransparency = 1
		iconLabel.Image = iconAsset
		BindTheme(iconLabel, "ImageColor3", "TextDim")
		iconLabel.Size = UDim2.fromOffset(16, 16)
		iconLabel.LayoutOrder = 1
		iconLabel.ZIndex = Z.Content + 1
		iconLabel.Parent = row
	end

	local textLabel = Instance.new("TextLabel")
	textLabel.Name = "Label"
	textLabel.BackgroundTransparency = 1
	textLabel.FontFace = NullUI.Theme.Font
	textLabel.Text = name
	BindTheme(textLabel, "TextColor3", "TextDim")
	textLabel.TextSize = 14
	textLabel.TextXAlignment = Enum.TextXAlignment.Left
	textLabel.TextTruncate = Enum.TextTruncate.None
 textLabel.TextWrapped = true
	textLabel.Size = UDim2.new(1, hasIcon and -26 or 0, 1, 0)
	textLabel.LayoutOrder = 2
	textLabel.ZIndex = Z.Content + 1
	textLabel.Parent = row

	local pageGroup = Instance.new("Frame")
	pageGroup.ClipsDescendants = true
	pageGroup.Name = name .. "Group"
	pageGroup.BackgroundTransparency = 1
	pageGroup.Size = UDim2.fromScale(1, 1)
	pageGroup.Visible = false
	pageGroup.ZIndex = Z.Content
	pageGroup.Parent = self._content

	local page = Instance.new("ScrollingFrame")
	page.Name = name .. "Page"
	page.BackgroundTransparency = 1
	page.BorderSizePixel = 0
	page.Position = UDim2.fromOffset(6, 2)
	page.Size = UDim2.new(1, -6, 1, -4)
	page.ScrollingDirection = Enum.ScrollingDirection.Y
	page.ScrollBarThickness = 0
	page.AutomaticCanvasSize = Enum.AutomaticSize.Y
	page.CanvasSize = UDim2.new(0, 0, 0, 0)
	page.ZIndex = Z.Content
	page.Parent = pageGroup

	local pagePad = Instance.new("UIPadding")
	pagePad.Name = "PagePadding"
	-- Keep strokes inside the scrolling viewport at fractional UI scales.
	pagePad.PaddingLeft = UDim.new(0, 6)
	pagePad.PaddingTop = UDim.new(0, 3)
	pagePad.PaddingRight = UDim.new(0, 12)
	pagePad.PaddingBottom = UDim.new(0, 6)
	pagePad.Parent = page

	local pageLayout = Instance.new("UIListLayout")
	pageLayout.Name = "PageLayout"
	pageLayout.Padding = UDim.new(0, 8)
	pageLayout.SortOrder = Enum.SortOrder.LayoutOrder
	pageLayout.Parent = page

	AddScrollbar(page)
	AddContentScrollThumb(page, pageLayout, pageGroup, jan)
	AddEmptyState(page, pageGroup, jan)

	local tabObj = setmetatable({
		Name      = name,
		_page     = page,
		_group    = pageGroup,
		_button   = tabButton,
		_icon     = iconLabel,
		_label    = textLabel,
		_window   = self,
		_janitor  = jan,
		_password = opts.Password,
	}, Tab)

	local myIndex = #self._tabs + 1

	local function updateTabHeight()
  local available = math.max(24, (self._TabWidth or 130) - 24 - (hasIcon and 26 or 0))
  local lines, line = {}, ""
  for paragraph in (name .. "\n"):gmatch("(.-)\n") do
   line = ""
   for word in paragraph:gmatch("%S+") do
    local candidate = line == "" and word or (line .. " " .. word)
    local width = MeasureText(candidate, 14, 10000)
    if line ~= "" and width > available then
     table.insert(lines, line)
     line = word
    else line = candidate end
   end
   table.insert(lines, line)
  end
  textLabel.Text = table.concat(lines, "\n")
  textLabel.TextTruncate = Enum.TextTruncate.None
  textLabel.TextWrapped = true
  textLabel.TextYAlignment = Enum.TextYAlignment.Center
  textLabel.Size = UDim2.new(0, available, 1, 0)
  local _, measuredHeight = MeasureText(textLabel.Text, 14, available)
  local height = math.max(34, #lines * 18 + 12, measuredHeight + 12)
  tabButton.Size = UDim2.new(1, 0, 0, height)
  if self._currentTab == tabObj then self._tabIndicator.Size = UDim2.new(1, 0, 0, height) end
 end
 tabObj._updateTabHeight = updateTabHeight
 updateTabHeight()
 local function indicatorY()
		return (tabButton.AbsolutePosition.Y - self._tabBar.AbsolutePosition.Y) / GetUIScale()
	end

	local function syncIndicatorPosition()
		if self._currentTab ~= tabObj then return end
		if self._indicatorTween and self._indicatorTween.PlaybackState == Enum.PlaybackState.Playing then return end
		self._tabIndicator.Size = UDim2.new(1, 0, 0, tabButton.Size.Y.Offset)
		self._tabIndicator.Position = UDim2.new(0, 0, 0, indicatorY())
	end

	local function selectTab()
		if tabObj._SidebarGroup then tabObj._SidebarGroup:SetCollapsed(false) end
		self._tabIndicator.Visible = not hidden
  self._tabIndicator.Size = UDim2.new(1, 0, 0, tabButton.Size.Y.Offset)
		if self._currentTab == tabObj then return end

		self._tabSwitchToken = (self._tabSwitchToken or 0) + 1
		local myToken = self._tabSwitchToken

		local direction = 0
		if self._currentIndex then
			direction = (myIndex > self._currentIndex) and 1 or -1
		end
		self._currentIndex = myIndex

		local previousTab = self._currentTab
		self._currentTab = tabObj
		for _, fn in ipairs(self._tabChangeListeners) do
			SpawnCallback(fn, tabObj)
		end

		for _, t in pairs(self._tabs) do
			local isSelected = (t == tabObj)
			Tween(t._label, { TextColor3 = isSelected and ThemeValue("Text") or ThemeValue("TextDim") }, 0.22)
			if t._icon then
				Tween(t._icon, { ImageColor3 = isSelected and ThemeValue("Accent") or ThemeValue("TextDim") }, 0.22)
			end
			if not isSelected then
				Tween(t._button, { BackgroundTransparency = 1 }, 0.15)
			end
		end

		if hidden then
			Tween(self._tabIndicator, { BackgroundTransparency = 1 }, 0.15)
		else
			if self._indicatorTween then self._indicatorTween:Cancel(); self._indicatorTween = nil end
			local targetPosition = UDim2.new(0, 0, 0, indicatorY())
			local targetSize = UDim2.new(1, 0, 0, tabButton.Size.Y.Offset)
			self._tabIndicator.BackgroundTransparency = 0.82
			if previousTab then
				self._indicatorTween = Tween(self._tabIndicator, {
					Position = targetPosition,
					Size = targetSize,
				}, 0.34, Enum.EasingStyle.Quint, Enum.EasingDirection.Out)
				local indicatorTween = self._indicatorTween
				indicatorTween.Completed:Connect(function(playbackState)
					if playbackState ~= Enum.PlaybackState.Completed then return end
					if self._tabSwitchToken ~= myToken or self._currentTab ~= tabObj then return end
					self._indicatorTween = nil
					syncIndicatorPosition()
				end)
			else
				self._tabIndicator.Position = targetPosition
				self._tabIndicator.Size = targetSize
				self._tabIndicator.BackgroundTransparency = 1
				Tween(self._tabIndicator, { BackgroundTransparency = 0.82 }, 0.2)
			end
		end

		for _, otherTab in pairs(self._tabs) do
			if otherTab ~= tabObj then
				otherTab._group.Visible = false
				otherTab._group.Position = UDim2.fromOffset(0, 0)
			end
		end

		pageGroup.Position = previousTab and UDim2.fromOffset(direction * 20, 0) or UDim2.fromOffset(0, 0)
		pageGroup.Visible = true
		if previousTab then
			Tween(pageGroup, { Position = UDim2.fromOffset(0, 0) }, TRANSITION_ENTER, Enum.EasingStyle.Quint, Enum.EasingDirection.Out)
		end
	end

	local promptOpen = false
	local function guardedSelect()
		if isPrivate and not unlocked then
			if promptOpen then return end
			promptOpen = true
			self:_PromptTabPassword(tabObj, function(success, remember)
				promptOpen = false
				if not success then return end
				SetPrivateTabRemembered(tabObj.Name, remember == true)
				unlocked = true
				tabObj.Unlocked = true
				if glowPulse then glowPulse:Cancel() end
				if glowStroke then Tween(glowStroke, { Transparency = 0.9 }, 0.4) end
				if lockBadge then
					Tween(lockBadge, { BackgroundTransparency = 1 }, 0.25)
					task.delay(0.25, function()
						if lockBadge then lockBadge:Destroy(); lockBadge = nil end
					end)
				end
				selectTab()
			end)
			return
		end
		selectTab()
	end

	tabObj._select = guardedSelect
	tabObj.IsPrivate = isPrivate
	tabObj.Unlocked = unlocked
	tabObj.Hidden = hidden

	if not hidden then
	  jan:Add(ObserveProperties({{tabButton, "AbsolutePosition"}}, syncIndicatorPosition))
	  jan:Add(self._tabBar:GetPropertyChangedSignal("CanvasPosition"):Connect(syncIndicatorPosition))

		jan:Add(tabButton.MouseButton1Click:Connect(guardedSelect))

		jan:Add(tabButton.MouseEnter:Connect(function()
			if self._currentTab ~= tabObj then
				Tween(tabButton, { BackgroundTransparency = 0.95 }, 0.15)
			end
		end))
		jan:Add(tabButton.MouseLeave:Connect(function()
			if self._currentTab ~= tabObj then
				Tween(tabButton, { BackgroundTransparency = 1 }, 0.15)
			end
		end))
	end

	table.insert(self._tabs, tabObj)
	if not hidden then

		self._visibleTabCount = (self._visibleTabCount or 0) + 1
		if self._visibleTabCount == 1 then
			guardedSelect()
		end
		if self._defaultTabName and name == self._defaultTabName then
			guardedSelect()
		end
	end

	return tabObj
end

function Window:AddPrivateTab(opts)
	opts = type(opts) == "table" and opts or { Name = opts }
	assert(opts.Password and opts.Password ~= "", "AddPrivateTab requires opts.Password")
	return self:AddTab(opts)
end

function Window:_PromptTabPassword(tabObj, callback)
	local root = NullUI._Root
	local jan = Janitor.new()
	local closed = false
	local settled = false

	local backdrop = Instance.new("TextButton")
	backdrop.Name = "TabPasswordBackdrop"
	backdrop.Text = ""
	backdrop.AutoButtonColor = false
	backdrop.BackgroundColor3 = Color3.new(0, 0, 0)
	backdrop.BackgroundTransparency = 1
	backdrop.BorderSizePixel = 0
	backdrop.Size = UDim2.fromScale(1, 1)
	backdrop.ZIndex = Z.Modal
	backdrop.Parent = root

	local dialog = Instance.new("Frame")
	dialog.Name = "TabPasswordDialog"
	dialog.AnchorPoint = Vector2.new(0.5, 0.5)
	do
		local cx, cy = ComputeDialogCenter(self._gui)
		local s = GetUIScale()
		dialog.Position = UDim2.fromOffset(math.round(cx / s), math.round(cy / s))
	end
	BindTheme(dialog, "BackgroundColor3", "Background")
	dialog.BackgroundTransparency = 1
	dialog.BorderSizePixel = 0
	dialog.ClipsDescendants = true
	dialog.AutomaticSize = Enum.AutomaticSize.Y
	dialog.Size = UDim2.new(0, 300, 0, 0)
	dialog.ZIndex = Z.ModalTop
	dialog.Parent = backdrop
	Corner(dialog, 14)
	local dialogStroke = Stroke(dialog, Color3.new(1, 1, 1), 1, 0.9)

	local scale = Instance.new("UIScale")
	scale.Scale = 0.94
	scale.Parent = dialog

	local pad = Instance.new("UIPadding")
	pad.PaddingTop = UDim.new(0, 18)
	pad.PaddingBottom = UDim.new(0, 18)
	pad.PaddingLeft = UDim.new(0, 18)
	pad.PaddingRight = UDim.new(0, 18)
	pad.Parent = dialog

	local dialogLayout = Instance.new("UIListLayout")
	dialogLayout.Padding = UDim.new(0, 8)
	dialogLayout.SortOrder = Enum.SortOrder.LayoutOrder
	dialogLayout.Parent = dialog

	local header = Instance.new("Frame")
	header.BackgroundTransparency = 1
	header.Size = UDim2.new(1, 0, 0, 20)
	header.LayoutOrder = 1
	header.ZIndex = Z.ModalTop + 1
	header.Parent = dialog

	local lockIcon = Instance.new("ImageLabel")
	lockIcon.BackgroundTransparency = 1
	lockIcon.Image = ResolveIcon("lock")
	BindTheme(lockIcon, "ImageColor3", "TextDim")
	lockIcon.Size = UDim2.fromOffset(18, 18)
	lockIcon.Position = UDim2.fromOffset(0, 0)
	lockIcon.ZIndex = Z.ModalTop + 2
	lockIcon.Parent = header

	local title = Instance.new("TextLabel")
	title.BackgroundTransparency = 1
	title.FontFace = NullUI.Theme.Font
	title.Text = "Private Tab"
	BindTheme(title, "TextColor3", "Text")
	title.TextSize = 16
	title.TextXAlignment = Enum.TextXAlignment.Left
	title.Size = UDim2.new(1, -26, 1, 0)
	title.Position = UDim2.fromOffset(26, 0)
	title.ZIndex = Z.ModalTop + 2
	title.Parent = header

	local subtitle = Instance.new("TextLabel")
	subtitle.BackgroundTransparency = 1
	subtitle.FontFace = NullUI.Theme.FontRegular
	subtitle.Text = ("Enter the password to unlock \"%s\""):format(tabObj.Name or "")
	BindTheme(subtitle, "TextColor3", "TextDim")
	subtitle.TextSize = 12
	subtitle.TextWrapped = true
	subtitle.TextXAlignment = Enum.TextXAlignment.Left
	subtitle.TextYAlignment = Enum.TextYAlignment.Top
	subtitle.AutomaticSize = Enum.AutomaticSize.Y
	subtitle.Size = UDim2.new(1, 0, 0, 0)
	subtitle.LayoutOrder = 2
	subtitle.ZIndex = Z.ModalTop + 1
	subtitle.Parent = dialog

	local fieldHolder = Instance.new("Frame")
	BindTheme(fieldHolder, "BackgroundColor3", "Card")
	fieldHolder.BackgroundTransparency = 0.94
	fieldHolder.BorderSizePixel = 0
	fieldHolder.ClipsDescendants = true
	fieldHolder.Size = UDim2.new(1, 0, 0, 36)
	fieldHolder.LayoutOrder = 3
	fieldHolder.ZIndex = Z.ModalTop + 1
	fieldHolder.Parent = dialog
	Corner(fieldHolder, 8)
	local fieldStroke = Stroke(fieldHolder, Color3.new(1, 1, 1), 1, 0.88)

	local box = Instance.new("TextBox")
	box.BackgroundTransparency = 1
	box.FontFace = NullUI.Theme.FontRegular
	box.PlaceholderText = ""
	box.Text = ""
	BindTheme(box, "TextColor3", "Text")
	box.TextTransparency = 1
	box.TextSize = 14
	box.ClearTextOnFocus = false
	box.TextXAlignment = Enum.TextXAlignment.Left
	box.Position = UDim2.fromOffset(10, 0)
	box.Size = UDim2.new(1, -20, 1, 0)
	box.ZIndex = Z.ModalTop + 2
	box.Parent = fieldHolder

	local maskLabel = Instance.new("TextLabel")
	maskLabel.BackgroundTransparency = 1
	maskLabel.FontFace = NullUI.Theme.FontRegular
	maskLabel.Text = ""
	BindTheme(maskLabel, "TextColor3", "Text")
	maskLabel.TextSize = 14
	maskLabel.TextXAlignment = Enum.TextXAlignment.Left
	maskLabel.Position = box.Position
	maskLabel.Size = box.Size
	maskLabel.ZIndex = box.ZIndex + 1
	maskLabel.Parent = fieldHolder

	local placeholderLabel = Instance.new("TextLabel")
	placeholderLabel.BackgroundTransparency = 1
	placeholderLabel.FontFace = NullUI.Theme.FontRegular
	placeholderLabel.Text = "Password"
	BindTheme(placeholderLabel, "TextColor3", "TextDim")
	placeholderLabel.TextSize = 14
	placeholderLabel.TextXAlignment = Enum.TextXAlignment.Left
	placeholderLabel.Position = box.Position
	placeholderLabel.Size = box.Size
	placeholderLabel.ZIndex = box.ZIndex + 1
	placeholderLabel.Parent = fieldHolder

	jan:Add(box:GetPropertyChangedSignal("Text"):Connect(function()
		maskLabel.Text = string.rep("\226\128\162", #box.Text)
		placeholderLabel.Visible = (#box.Text == 0)
	end))

	local rememberRow = Instance.new("Frame")
	rememberRow.BackgroundTransparency = 1
	rememberRow.Size = UDim2.new(1, 0, 0, 18)
	rememberRow.LayoutOrder = 4
	rememberRow.ZIndex = Z.ModalTop + 1
	rememberRow.Parent = dialog

	local remember = IsPrivateTabRemembered(tabObj.Name)

	local rememberSwitch = Instance.new("Frame")
	rememberSwitch.AnchorPoint = Vector2.new(0, 0.5)
	rememberSwitch.Position = UDim2.new(0, 0, 0.5, 0)
	rememberSwitch.Size = UDim2.fromOffset(32, 18)
	BindTheme(rememberSwitch, "BackgroundColor3", function(theme) return remember and theme.ToggleOn or theme.ToggleOff end)
	rememberSwitch.BorderSizePixel = 0
	rememberSwitch.ZIndex = Z.ModalTop + 2
	rememberSwitch.Parent = rememberRow
	Corner(rememberSwitch, 9)

	local rememberLabel = Instance.new("TextLabel")
	rememberLabel.BackgroundTransparency = 1
	rememberLabel.FontFace = NullUI.Theme.FontRegular
	rememberLabel.Text = "Remember me"
	BindTheme(rememberLabel, "TextColor3", "TextDim")
	rememberLabel.TextSize = 12
	rememberLabel.TextXAlignment = Enum.TextXAlignment.Left
	rememberLabel.AnchorPoint = Vector2.new(0, 0.5)
	rememberLabel.Position = UDim2.new(0, 42, 0.5, 0)
	rememberLabel.Size = UDim2.new(1, -42, 1, 0)
	rememberLabel.ZIndex = Z.ModalTop + 2
	rememberLabel.Parent = rememberRow

	local rememberKnob = Instance.new("Frame")
	rememberKnob.Size = UDim2.fromOffset(14, 14)
	rememberKnob.AnchorPoint = Vector2.new(0, 0.5)
	rememberKnob.Position = remember and UDim2.new(1, -16, 0.5, 0) or UDim2.new(0, 2, 0.5, 0)
	BindTheme(rememberKnob, "BackgroundColor3", function(theme) return remember and theme.ToggleKnobOn or theme.ToggleKnob end)
	rememberKnob.BorderSizePixel = 0
	rememberKnob.ZIndex = Z.ModalTop + 3
	rememberKnob.Parent = rememberSwitch
	Corner(rememberKnob, 7)

	local rememberClick = Instance.new("TextButton")
	rememberClick.Text = ""
	rememberClick.AutoButtonColor = false
	rememberClick.BackgroundTransparency = 1
	rememberClick.Size = UDim2.fromScale(1, 1)
	rememberClick.ZIndex = Z.ModalTop + 3
	rememberClick.Parent = rememberRow

	jan:Add(rememberClick.MouseButton1Click:Connect(function()
		remember = not remember
		Tween(rememberSwitch, {
			BackgroundColor3 = remember and Color3.new(1, 1, 1) or Color3.fromRGB(60, 60, 60),
		}, 0.18, Enum.EasingStyle.Quint, Enum.EasingDirection.InOut)
		Tween(rememberKnob, {
			BackgroundColor3 = remember and Color3.fromRGB(18, 18, 18) or Color3.new(1, 1, 1),
			Position = remember and UDim2.new(1, -16, 0.5, 0) or UDim2.new(0, 2, 0.5, 0),
		}, 0.18, Enum.EasingStyle.Quint, Enum.EasingDirection.InOut)
	end))

	local buttonsRow = Instance.new("Frame")
	buttonsRow.BackgroundTransparency = 1
	buttonsRow.Size = UDim2.new(1, 0, 0, 34)
	buttonsRow.LayoutOrder = 5
	buttonsRow.ZIndex = Z.ModalTop + 1
	buttonsRow.Parent = dialog

	local rowLayout = Instance.new("UIListLayout")
	rowLayout.FillDirection = Enum.FillDirection.Horizontal
	rowLayout.Padding = UDim.new(0, 8)
	rowLayout.SortOrder = Enum.SortOrder.LayoutOrder
	rowLayout.Parent = buttonsRow

	local function makeButton(text_, order, filled)
		local btn = Instance.new("TextButton")
		btn.Text = ""
		btn.AutoButtonColor = false
		BindTheme(btn, "BackgroundColor3", "Card")
		btn.BackgroundTransparency = filled and 0.82 or 1
		btn.BorderSizePixel = 0
		btn.Size = UDim2.new(0.5, -4, 1, 0)
		btn.LayoutOrder = order
		btn.ZIndex = Z.ModalTop + 1
		btn.Parent = buttonsRow
		Corner(btn, 10)
		local btnStroke = Stroke(btn, Color3.new(1, 1, 1), 1, filled and 0.7 or 0.85)

		local lbl = Instance.new("TextLabel")
		lbl.BackgroundTransparency = 1
		lbl.FontFace = NullUI.Theme.Font
		lbl.Text = text_
		BindTheme(lbl, "TextColor3", "Text")
		lbl.TextSize = 13
		lbl.Size = UDim2.fromScale(1, 1)
		lbl.ZIndex = Z.ModalTop + 2
		lbl.Parent = btn

		jan:Add(btn.MouseEnter:Connect(function()
			Tween(btn, { BackgroundTransparency = math.max((filled and 0.82 or 1) - 0.1, 0) }, 0.12)
		end))
		jan:Add(btn.MouseLeave:Connect(function()
			Tween(btn, { BackgroundTransparency = filled and 0.82 or 1 }, 0.12)
		end))

		return btn
	end

	local cancelBtn  = makeButton("Cancel", 1, false)
	local unlockBtn  = makeButton("Unlock", 2, true)

	local function close(success)
		if closed then return end
		closed = true

		Tween(scale, { Scale = 0.94 }, 0.15, Enum.EasingStyle.Quint, Enum.EasingDirection.In)
		Tween(dialog, { BackgroundTransparency = 1 }, 0.15)
		Tween(dialogStroke, { Transparency = 1 }, 0.15)
		Tween(backdrop, { BackgroundTransparency = 1 }, 0.15)
		task.delay(0.16, function()
			jan:Destroy()
			backdrop:Destroy()
		end)

		SpawnCallback(callback, success, remember)
	end

	local function shakeError()
		Tween(fieldStroke, { Color = ThemeValue("Danger"), Transparency = 0.4 }, 0.12)
		placeholderLabel.Text = "Incorrect password"
		Tween(placeholderLabel, { TextColor3 = ThemeValue("Danger") }, 0.12)

		local baseX = dialog.Position.X.Offset
		local seq = { 8, -7, 5, -4, 0 }
		local t = 0
		for _, dx in ipairs(seq) do
			t = t + 0.05
			task.delay(t, function()
				if closed then return end
				Tween(dialog, {
					Position = UDim2.fromOffset(baseX + dx, dialog.Position.Y.Offset),
				}, 0.05, Enum.EasingStyle.Sine, Enum.EasingDirection.Out)
			end)
		end

		task.delay(1.4, function()
			if closed then return end
			Tween(fieldStroke, { Color = ThemeValue("Border"), Transparency = 0.88 }, 0.3)
			Tween(placeholderLabel, { TextColor3 = ThemeValue("TextDim") }, 0.3)
			task.delay(0.3, function()
				if not closed then placeholderLabel.Text = "Password" end
			end)
		end)
	end

	local function attempt()
		if closed or settled then return end
		if box.Text == tabObj._password then
			settled = true
			close(true)
		else
			shakeError()
			box.Text = ""
		end
	end

	jan:Add(cancelBtn.MouseButton1Click:Connect(function() close(false) end))
	jan:Add(unlockBtn.MouseButton1Click:Connect(attempt))
	jan:Add(backdrop.MouseButton1Click:Connect(function() close(false) end))

	jan:Add(UserInputService.InputBegan:Connect(function(input, gameProcessed)
		if closed then return end
		if input.KeyCode == Enum.KeyCode.Return or input.KeyCode == Enum.KeyCode.KeypadEnter then
			attempt()
		elseif input.KeyCode == Enum.KeyCode.Escape and not gameProcessed then
			close(false)
		end
	end))

	Tween(backdrop, { BackgroundTransparency = 0.5 }, 0.18)
	Tween(dialog, { BackgroundTransparency = 0 }, 0.18)
	Tween(dialogStroke, { Transparency = 0.8 }, 0.18)
	Tween(scale, { Scale = 1 }, 0.24, Enum.EasingStyle.Quint, Enum.EasingDirection.Out)

	task.defer(function()
		if box.Parent then box:CaptureFocus() end
	end)
end

function Window:SelectTab(nameOrIndex)
	if type(nameOrIndex) == "number" then
		local t = self._tabs[nameOrIndex]
		if t then t._select() end
		return t
	end
	for _, t in ipairs(self._tabs) do
		if t.Name == nameOrIndex then
			t._select()
			return t
		end
	end
	return nil
end

function Window:_RegisterSearchable(tabObj, title, instance, icon)
	if not title or title == "" or not instance then return end
	table.insert(self._searchIndex, { title = title, instance = instance, tabObj = tabObj, icon = icon })
end

local function SearchEntryPath(tabObj)
	if not tabObj then return "" end
	if tabObj._parentTabName then
		return tabObj._parentTabName .. " \226\128\186 " .. tabObj.Name
	end
	return tabObj.Name or ""
end

function Window:_JumpToSearchable(entry)
	local tabObj = entry.tabObj
	local inst = entry.instance
	if not tabObj or not inst or not inst.Parent then return end

	if tabObj._parentTab then
		tabObj._parentTab._select()
		tabObj._parentTab:SelectSubTab(tabObj._subTabIdx)
	elseif tabObj._select then
		tabObj._select()
	end

	task.delay(0.6, function()
		if not inst.Parent then return end
		local page = (tabObj._RootTab or tabObj)._page
		if not page then return end
		local targetY = math.max(
			0,
			(inst.AbsolutePosition.Y - page.AbsolutePosition.Y) + page.CanvasPosition.Y - 40
		)
		page.CanvasPosition = Vector2.new(page.CanvasPosition.X, targetY)

		local baseColor = inst.BackgroundColor3
		local baseBg = inst.BackgroundTransparency

		BindTheme(inst, "BackgroundColor3", "Accent")
		Tween(inst, { BackgroundTransparency = 0.85 }, 0.3, Enum.EasingStyle.Quint, Enum.EasingDirection.Out)

		task.delay(0.5, function()
			if not inst.Parent then return end
			Tween(inst, { BackgroundTransparency = baseBg }, 0.7, Enum.EasingStyle.Quint, Enum.EasingDirection.InOut)
			task.delay(0.7, function()
				if inst.Parent then inst.BackgroundColor3 = baseColor end
			end)
		end)
	end)
end

function Window:JumpToElement(query)
	query = tostring(query or "")
	if query == "" then return false, "No element name given" end

	local q = query:lower()
	local best, bestScore = nil, 0
	for _, entry in ipairs(self._searchIndex) do
		local title = tostring(entry.title or ""):lower()
		if title == q then
			best, bestScore = entry, math.huge
			break
		elseif title:find(q, 1, true) then
			local score = 1000 - math.abs(#title - #q)
			if score > bestScore then best, bestScore = entry, score end
		end
	end

	if not best then
		return false, "No element found matching '" .. query .. "'"
	end

	self:_JumpToSearchable(best)
	return true, best.title
end

function Window:_OpenSearch()
	local self_ = self
	local root = NullUI._Root
	local panelW = 380
	local HEADER_H = 60
	local MAX_RESULTS_H = 240
	local function measurePanel()
		local scale = GetUIScale()
		local available = self_._gui.AbsoluteSize
		panelW = math.max(100, math.min(380, available.X / scale - 32, ViewportSize().X / scale - 32))
		MAX_RESULTS_H = math.max(20, math.min(240, available.Y / scale - HEADER_H - 44, ViewportSize().Y / scale - HEADER_H - 44))
	end
	measurePanel()
	local ROW_H = 36

	local open = true
	local backdrop, panel, scale
	local heartbeatConn, textConn, focusConn, keyConn, resizeConn
	local rows, selectedIndex = {}, 1
	local lastMatches = {}

	local restY

	local function closeSearch()
		if not open then return end
		open = false
		RegisterPopupClose(closeSearch)
		if resizeConn then resizeConn:Destroy(); resizeConn = nil end
		if keyConn then keyConn:Disconnect(); keyConn = nil end
		if heartbeatConn then heartbeatConn:Disconnect(); heartbeatConn = nil end
		if textConn then textConn:Disconnect(); textConn = nil end
		if focusConn then focusConn:Disconnect(); focusConn = nil end

		local b, p = backdrop, panel
		backdrop, panel = nil, nil
		if p then
			Tween(p, { Position = UDim2.fromOffset(p.Position.X.Offset, p.Position.Y.Offset - 8) }, 0.32,
				Enum.EasingStyle.Quint, Enum.EasingDirection.In)
			Tween(p, { GroupTransparency = 1 }, 0.26, Enum.EasingStyle.Quint, Enum.EasingDirection.In)
		end
		if b then Tween(b, { BackgroundTransparency = 1 }, 0.32, Enum.EasingStyle.Quint, Enum.EasingDirection.In) end
		task.delay(0.32, function()
			if b then b:Destroy() end
			if p then p:Destroy() end
		end)
	end

	RegisterPopupOpen(closeSearch)
	backdrop = MakePopupBackdrop(closeSearch)
	backdrop.BackgroundColor3 = Color3.new(0, 0, 0)
	Tween(backdrop, { BackgroundTransparency = 0.4 }, 0.36, Enum.EasingStyle.Quint, Enum.EasingDirection.Out)

	panel = Instance.new("CanvasGroup")
	panel.Name = "SearchPalette"
	panel.AnchorPoint = Vector2.new(0.5, 0.5)
	do
		local cx, cy = ComputeDialogCenter(self_._gui)
		local s = GetUIScale()
		local px, py = math.round(cx / s), math.round(cy / s)
		restY = py
		panel.Position = UDim2.fromOffset(px, py - 8)
	end
	panel.Size = UDim2.new(0, panelW, 0, HEADER_H)
	BindTheme(panel, "BackgroundColor3", "Background")
	panel.BackgroundTransparency = 0
	panel.GroupTransparency = 1
	panel.BorderSizePixel = 0
	panel.ClipsDescendants = true
	panel.ZIndex = Z.Modal
	panel.Parent = root
	Corner(panel, 16)
	Stroke(panel, Color3.new(1, 1, 1), 1, 0.8)
	GlassLayer(panel, 16, 0.985)

	scale = Instance.new("UIScale")
	scale.Scale = 0.97
	scale.Parent = panel

	local inputSurface = Instance.new("Frame")
	inputSurface.Name = "SearchInputSurface"
	inputSurface.Position = UDim2.fromOffset(12, 12)
	inputSurface.Size = UDim2.new(1, -24, 0, 36)
	BindTheme(inputSurface, "BackgroundColor3", "Surface")
	inputSurface.BorderSizePixel = 0
	inputSurface.ZIndex = Z.Modal + 1
	inputSurface.Parent = panel
	Corner(inputSurface, 8)
	Stroke(inputSurface, Color3.new(1, 1, 1), 1, 0.92)

	local searchIcon = Instance.new("ImageLabel")
	searchIcon.BackgroundTransparency = 1
	searchIcon.Image = ResolveIcon("search")
	BindTheme(searchIcon, "ImageColor3", "TextDim")
	searchIcon.Size = UDim2.fromOffset(17, 17)
	searchIcon.AnchorPoint = Vector2.new(0, 0.5)
	searchIcon.Position = UDim2.new(0, 24, 0, 30)
	searchIcon.ZIndex = Z.Modal + 2
	searchIcon.Parent = panel

	local closeBtn = Instance.new("TextButton")
	closeBtn.Name = "CloseButton"
	closeBtn.Text = ""
	closeBtn.AutoButtonColor = false
	BindTheme(closeBtn, "BackgroundColor3", "Card")
	closeBtn.BackgroundTransparency = 1
	closeBtn.BorderSizePixel = 0
	closeBtn.AnchorPoint = Vector2.new(1, 0.5)
	closeBtn.Size = UDim2.fromOffset(24, 24)
	closeBtn.Position = UDim2.new(1, -20, 0, 30)
	closeBtn.ZIndex = Z.Modal + 2
	closeBtn.Parent = panel
	Corner(closeBtn, 7)

	local closeIcon = Instance.new("ImageLabel")
	closeIcon.BackgroundTransparency = 1
	closeIcon.Image = ResolveIcon("x")
	BindTheme(closeIcon, "ImageColor3", "TextDim")
	closeIcon.Size = UDim2.fromOffset(12, 12)
	closeIcon.AnchorPoint = Vector2.new(0.5, 0.5)
	closeIcon.Position = UDim2.fromScale(0.5, 0.5)
	closeIcon.ZIndex = Z.Modal + 3
	closeIcon.Parent = closeBtn

	closeBtn.MouseEnter:Connect(function()
		Tween(closeBtn, { BackgroundTransparency = 0.9 }, 0.12)
		Tween(closeIcon, { ImageColor3 = ThemeValue("Text") }, 0.12)
	end)
	closeBtn.MouseLeave:Connect(function()
		Tween(closeBtn, { BackgroundTransparency = 1 }, 0.12)
		Tween(closeIcon, { ImageColor3 = ThemeValue("TextDim") }, 0.12)
	end)
	closeBtn.MouseButton1Click:Connect(closeSearch)

	local box = Instance.new("TextBox")
	box.Name = "SearchBox"
	box.BackgroundTransparency = 1
	box.FontFace = NullUI.Theme.FontRegular
	box.PlaceholderText = "Search everything..."
	box.Text = ""
	BindTheme(box, "TextColor3", "Text")
	BindTheme(box, "PlaceholderColor3", "TextDim")
	box.TextSize = 14
	box.ClearTextOnFocus = false
	box.TextXAlignment = Enum.TextXAlignment.Left
	box.Position = UDim2.new(0, 48, 0, 12)
	box.Size = UDim2.new(1, -98, 0, 36)
	box.ZIndex = Z.Modal + 2
	box.Parent = panel

	local resultsHolder = Instance.new("ScrollingFrame")
	resultsHolder.Name = "Results"
	resultsHolder.BackgroundTransparency = 1
	resultsHolder.BorderSizePixel = 0
	resultsHolder.Position = UDim2.new(0, 12, 0, HEADER_H)
	resultsHolder.Size = UDim2.new(1, -24, 0, 0)
	resultsHolder.Visible = false
	resultsHolder.ScrollingDirection = Enum.ScrollingDirection.Y
	resultsHolder.ScrollBarThickness = 0
	resultsHolder.AutomaticCanvasSize = Enum.AutomaticSize.Y
	resultsHolder.CanvasSize = UDim2.new(0, 0, 0, 0)
	resultsHolder.ZIndex = Z.Modal + 1
	resultsHolder.Parent = panel

	local resultsPad = Instance.new("UIPadding")
	resultsPad.PaddingTop = UDim.new(0, 0)
	resultsPad.PaddingBottom = UDim.new(0, 0)
	resultsPad.PaddingLeft = UDim.new(0, 0)
	resultsPad.PaddingRight = UDim.new(0, 10)
	resultsPad.Parent = resultsHolder

	local resultsLayout = Instance.new("UIListLayout")
	resultsLayout.Padding = UDim.new(0, 2)
	resultsLayout.SortOrder = Enum.SortOrder.LayoutOrder
	resultsLayout.Parent = resultsHolder

	AddScrollbar(resultsHolder)
	AddContentScrollThumb(resultsHolder, resultsLayout, panel, {
		Add = function(_, conn) heartbeatConn = conn end,
	}, 2, 3)

	local emptyLabel = Instance.new("TextLabel")
	emptyLabel.BackgroundTransparency = 1
	emptyLabel.FontFace = NullUI.Theme.FontRegular
	emptyLabel.Text = "No results"
	BindTheme(emptyLabel, "TextColor3", "TextDim")
	emptyLabel.TextSize = 13
	emptyLabel.Visible = false
	emptyLabel.Position = UDim2.new(0, 0, 0, HEADER_H + 9)
	emptyLabel.Size = UDim2.new(1, 0, 0, 26)
	emptyLabel.ZIndex = Z.Modal + 1
	emptyLabel.Parent = panel

	local function activate(entry)
		closeSearch()
		self_:_JumpToSearchable(entry)
	end

	local function selectRow(index, scrollIntoView)
		selectedIndex = math.clamp(index, 1, math.max(1, #rows))
		for i, row in ipairs(rows) do
			Tween(row, {BackgroundTransparency = i == selectedIndex and 0.91 or 1}, 0.18, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
		end
		local row = rows[selectedIndex]
		if scrollIntoView and row then
			local top = row.AbsolutePosition.Y - resultsHolder.AbsolutePosition.Y + resultsHolder.CanvasPosition.Y
			local bottom = top + ROW_H
			local y = resultsHolder.CanvasPosition.Y
			if top < y then y = top elseif bottom > y + resultsHolder.AbsoluteSize.Y then y = bottom - resultsHolder.AbsoluteSize.Y end
			resultsHolder.CanvasPosition = Vector2.new(0, math.max(0, y))
		end
	end

	local function rebuild(query)
		for _, child in ipairs(resultsHolder:GetChildren()) do
			if child:IsA("TextButton") or child:IsA("TextLabel") then child:Destroy() end
		end

		local q = query:lower():match("^%s*(.-)%s*$")
		local matches, groups, groupOrder = {}, {}, {}
		local matchCount = 0
		rows = {}
		resultsHolder.CanvasPosition = Vector2.new(0, 0)
		for _, entry in ipairs(self_._searchIndex) do
			if entry.instance and entry.instance.Parent then
				if q == "" or entry.title:lower():find(q, 1, true) then
					local group = SearchEntryPath(entry.tabObj)
					if not groups[group] then groups[group] = {}; table.insert(groupOrder, group) end
					table.insert(groups[group], entry)
					matchCount = matchCount + 1
					if matchCount >= 15 then break end
				end
			end
		end
		for _, group in ipairs(groupOrder) do
			for _, entry in ipairs(groups[group]) do table.insert(matches, entry) end
		end
		lastMatches = matches

		local showEmpty = (#matches == 0)
		emptyLabel.Visible = showEmpty
		resultsHolder.Visible = (#matches > 0)

		local lastGroup, order = nil, 0
		for i, entry in ipairs(matches) do
			local group = SearchEntryPath(entry.tabObj)
			if group ~= lastGroup then
				lastGroup = group
				order = order + 1
				local heading = Instance.new("TextLabel")
				heading.Name = "GroupHeading"
				heading.Text = group
				heading.FontFace = NullUI.Theme.FontRegular
				BindTheme(heading, "TextColor3", "TextDim")
				heading.TextTransparency = 0.28
				heading.TextSize = 11
				heading.TextXAlignment = Enum.TextXAlignment.Left
				heading.BackgroundTransparency = 1
				heading.Size = UDim2.new(1, -8, 0, 24)
				heading.LayoutOrder = order
				heading.ZIndex = Z.Modal + 2
				heading.Parent = resultsHolder
				local pad = Instance.new("UIPadding"); pad.PaddingLeft = UDim.new(0, 8); pad.Parent = heading
			end
			order = order + 1
			local row = Instance.new("TextButton")
			row.Text = ""
			row.AutoButtonColor = false
			BindTheme(row, "BackgroundColor3", "Card")
			row.BackgroundTransparency = 1
			row.BorderSizePixel = 0
			row.Size = UDim2.new(1, 0, 0, ROW_H)
			row.LayoutOrder = order
			row.Name = "SearchResult"
			table.insert(rows, row)
			row.ZIndex = Z.Modal + 2
			row.Parent = resultsHolder
			Corner(row, 8)

			local iconAsset = entry.icon and ResolveIcon(entry.icon) or ""
			local hasIcon = iconAsset ~= nil and iconAsset ~= "" and iconAsset ~= false
			local textInset = hasIcon and 35 or 8
			local titleLbl = Instance.new("TextLabel")
			titleLbl.BackgroundTransparency = 1
			titleLbl.FontFace = NullUI.Theme.FontRegular
			titleLbl.Text = entry.title
			BindTheme(titleLbl, "TextColor3", "Text")
			titleLbl.TextSize = 13
			titleLbl.TextXAlignment = Enum.TextXAlignment.Left
			titleLbl.TextTruncate = Enum.TextTruncate.AtEnd
			titleLbl.Position = UDim2.fromOffset(textInset, 0)
			titleLbl.Size = UDim2.new(1, -(textInset + 8), 1, 0)
			titleLbl.ZIndex = Z.Modal + 3
			titleLbl.Parent = row

			local icon = Instance.new("ImageLabel")
			icon.Name = "ResultIcon"
			icon.BackgroundTransparency = 1
			icon.Image = iconAsset or ""
			icon.Visible = hasIcon
			BindTheme(icon, "ImageColor3", "TextDim")
			icon.Size = UDim2.fromOffset(17, 17)
			icon.AnchorPoint = Vector2.new(0, 0.5)
			icon.Position = UDim2.new(0, 8, 0.5, 0)
			icon.ZIndex = Z.Modal + 3
			icon.Parent = row

			row.MouseEnter:Connect(function()
				selectRow(i, false)
			end)
			row.MouseLeave:Connect(function()
				Tween(row, {BackgroundTransparency = i == selectedIndex and 0.91 or 1}, 0.18, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
			end)
			row.MouseButton1Click:Connect(function()
				activate(entry)
			end)
		end

		selectRow(1, false)
		local resultsH = math.min(#matches * (ROW_H + 2) + #groupOrder * 26, MAX_RESULTS_H)

		local extraH = 0
		if resultsH > 0 then
			extraH = resultsH + 12
		elseif showEmpty then
			extraH = math.min(60, MAX_RESULTS_H + 12)
		end

		Tween(resultsHolder, { Size = UDim2.new(1, -24, 0, resultsH) }, 0.32, Enum.EasingStyle.Quint, Enum.EasingDirection.InOut)
		Tween(panel, { Size = UDim2.new(0, panelW, 0, HEADER_H + extraH) }, 0.32, Enum.EasingStyle.Quint, Enum.EasingDirection.InOut)
	end

	resizeConn = ObserveProperties({{self_._gui, "AbsoluteSize", "AbsolutePosition"}}, function()
		if not open or not panel then return end
		measurePanel()
		local cx, cy = ComputeDialogCenter(self_._gui)
		restY = math.round(cy / GetUIScale())
		panel.Position = UDim2.fromOffset(math.round(cx / GetUIScale()), restY)
		local resultsH = math.min(resultsHolder.Size.Y.Offset, MAX_RESULTS_H)
		resultsHolder.Size = UDim2.new(1, -24, 0, resultsH)
		panel.Size = UDim2.fromOffset(panelW, HEADER_H + (resultsHolder.Visible and resultsH + 12 or math.min(60, MAX_RESULTS_H + 12)))
	end)

	local rebuildToken = 0
	textConn = box:GetPropertyChangedSignal("Text"):Connect(function()
		rebuildToken = rebuildToken + 1
		local myToken = rebuildToken
		local text = box.Text
		task.delay(0.12, function()
			if open and rebuildToken == myToken and box.Parent then
				rebuild(text)
			end
		end)
	end)

	focusConn = box.FocusLost:Connect(function(enterPressed)
		if enterPressed and lastMatches[selectedIndex] then
			activate(lastMatches[selectedIndex])
		end
	end)

	keyConn = UserInputService.InputBegan:Connect(function(input)
		if not open then return end
		if input.KeyCode == Enum.KeyCode.Escape then closeSearch()
		elseif input.KeyCode == Enum.KeyCode.Down then selectRow(selectedIndex + 1, true)
		elseif input.KeyCode == Enum.KeyCode.Up then selectRow(selectedIndex - 1, true)
		end
	end)

	rebuild("")

	scale.Scale = 0.97
	Tween(panel, {
		GroupTransparency = 0,
		Position = UDim2.fromOffset(panel.Position.X.Offset, restY),
	}, 0.34, Enum.EasingStyle.Quint, Enum.EasingDirection.Out)
	Tween(scale, { Scale = 1 }, 0.34, Enum.EasingStyle.Quint, Enum.EasingDirection.Out)

	task.defer(function()
		if box.Parent then box:CaptureFocus() end
	end)
end

local SUBTAB_EXIT  = 0.28
local SUBTAB_GAP   = 0.06
local SUBTAB_ENTER = 0.46

function Tab:AddSubTab(nameOrOpts)
	local opts = type(nameOrOpts) == "table" and nameOrOpts or { Name = nameOrOpts }
	local title = opts.Name or "SubTab"
	local iconAsset = opts.Icon and ResolveIcon(opts.Icon) or nil
	local jan = self._janitor

	self._subTabCount = (self._subTabCount or 0) + 1
	local idx = self._subTabCount

	if not self._subTabHolder then
		local page = self._page
		page.ScrollingEnabled = false
		page.AutomaticCanvasSize = Enum.AutomaticSize.None
		page.CanvasSize = UDim2.new(0, 0, 0, 0)

		local pl = page:FindFirstChildOfClass("UIListLayout")
		if pl then pl:Destroy() end
		local pp = page:FindFirstChildOfClass("UIPadding")
		if pp then pp:Destroy() end
		local oldTrack = page:FindFirstChild("ScrollTrack")
		if oldTrack then oldTrack:Destroy() end

		self._subTabHolder = Instance.new("ScrollingFrame")
		self._subTabHolder.Name = "SubTabBar"
		self._subTabHolder.Size = UDim2.new(1, -20, 0, 40)
		self._subTabHolder.Position = UDim2.fromOffset(8, 6)
		self._subTabHolder.BackgroundTransparency = 1
		self._subTabHolder.BorderSizePixel = 0
		self._subTabHolder.ScrollingDirection = Enum.ScrollingDirection.X
		self._subTabHolder.ScrollBarThickness = 0
		self._subTabHolder.AutomaticCanvasSize = Enum.AutomaticSize.X
		self._subTabHolder.CanvasSize = UDim2.new(0, 0, 0, 40)
		self._subTabHolder.ZIndex = Z.Content
		self._subTabHolder.Parent = page
		AddScrollbar(self._subTabHolder)

		self._subTabIndicatorLayer = Instance.new("Frame")
		self._subTabIndicatorLayer.Name = "SubTabIndicatorLayer"
		self._subTabIndicatorLayer.BackgroundTransparency = 1
		self._subTabIndicatorLayer.ClipsDescendants = true
		self._subTabIndicatorLayer.ZIndex = Z.Window
		self._subTabIndicatorLayer.Position = self._subTabHolder.Position
		self._subTabIndicatorLayer.Size = self._subTabHolder.Size
		self._subTabIndicatorLayer.Parent = page

		self._subTabIndicator = Instance.new("Frame")
		self._subTabIndicator.Name = "Indicator"
		BindTheme(self._subTabIndicator, "BackgroundColor3", "Card")
		self._subTabIndicator.BackgroundTransparency = 1
		self._subTabIndicator.BorderSizePixel = 0
		self._subTabIndicator.ZIndex = Z.Window
		self._subTabIndicator.Size = UDim2.fromOffset(0, 32)
		self._subTabIndicator.Position = UDim2.fromOffset(0, 4)
		self._subTabIndicator.Parent = self._subTabIndicatorLayer
		Corner(self._subTabIndicator, 8)

		local sl = Instance.new("UIListLayout")
		sl.FillDirection = Enum.FillDirection.Horizontal
		sl.VerticalAlignment = Enum.VerticalAlignment.Center
		sl.Padding = UDim.new(0, 6)
		sl.SortOrder = Enum.SortOrder.LayoutOrder
		sl.Parent = self._subTabHolder

		self._subTabBody = Instance.new("Frame")
		self._subTabBody.Name = "SubTabBody"
		self._subTabBody.Size = UDim2.new(1, 0, 1, -62)
		self._subTabBody.Position = UDim2.fromOffset(0, 56)
		self._subTabBody.BackgroundTransparency = 1
		self._subTabBody.BorderSizePixel = 0
		self._subTabBody.ClipsDescendants = true
		self._subTabBody.ZIndex = Z.Content
		self._subTabBody.Parent = page

		-- Match the compact native scrollbar used by TabBox tabs.
		self._subTabHolder.ScrollBarThickness = 2
		self._subTabHolder.ScrollBarImageTransparency = 0
		BindTheme(self._subTabHolder, "ScrollBarImageColor3", "TextDim")

		self._subTabs = {}

		function self._syncSubIndicator(animated)
			local sel = self._subTabs and self._subTabs[self.SelectedSubTab]
			if not sel or not sel.Button.Parent then return end
			local holder = self._subTabHolder
			local s = GetUIScale()
			local relX = (sel.Button.AbsolutePosition.X - holder.AbsolutePosition.X) / s
			local w = sel.Button.AbsoluteSize.X / s
			if w <= 0 then return end
			local goal = {
				Position = UDim2.fromOffset(math.round(relX), 4),
				Size = UDim2.fromOffset(math.round(w), 32),
				BackgroundTransparency = 0.86,
			}
			if animated then
				Tween(self._subTabIndicator, goal, 0.32, Enum.EasingStyle.Quint, Enum.EasingDirection.Out)
			else
				self._subTabIndicator.Position = goal.Position
				self._subTabIndicator.Size = goal.Size
				self._subTabIndicator.BackgroundTransparency = goal.BackgroundTransparency
			end
		end

		jan:Add(self._subTabHolder:GetPropertyChangedSignal("CanvasPosition"):Connect(function()
			self._syncSubIndicator(false)
		end))
	end

	local btn = Instance.new("TextButton")
	btn.Name = "SubTab_" .. title:gsub("%s", "")
	btn.Text = ""
	btn.AutoButtonColor = false
	BindTheme(btn, "BackgroundColor3", "Card")
	btn.BackgroundTransparency = 1
	btn.BorderSizePixel = 0
	btn.AutomaticSize = Enum.AutomaticSize.X
	btn.Size = UDim2.fromOffset(0, 32)
	btn.LayoutOrder = idx
	btn.ZIndex = Z.Content
	btn.Parent = self._subTabHolder
	Corner(btn, 8)

	local bl = Instance.new("UIListLayout")
	bl.FillDirection = Enum.FillDirection.Horizontal
	bl.VerticalAlignment = Enum.VerticalAlignment.Center
	bl.SortOrder = Enum.SortOrder.LayoutOrder
	bl.Padding = UDim.new(0, 6)
	bl.Parent = btn

	local bpad = Instance.new("UIPadding")
	bpad.PaddingLeft = UDim.new(0, 12)
	bpad.PaddingRight = UDim.new(0, 12)
	bpad.Parent = btn

	local ic = nil
	if iconAsset and iconAsset ~= "" then
		ic = Instance.new("ImageLabel")
		ic.BackgroundTransparency = 1
		ic.Image = iconAsset
		BindTheme(ic, "ImageColor3", "TextDim")
		ic.Size = UDim2.fromOffset(16, 16)
		ic.LayoutOrder = 1
		ic.ZIndex = Z.Content + 1
		ic.Parent = btn
	end

	local lbl = Instance.new("TextLabel")
	lbl.BackgroundTransparency = 1
	lbl.FontFace = NullUI.Theme.Font
	lbl.Text = title
	BindTheme(lbl, "TextColor3", "TextDim")
	lbl.TextSize = 13
	lbl.TextXAlignment = Enum.TextXAlignment.Center
	lbl.TextYAlignment = Enum.TextYAlignment.Center
	lbl.Size = UDim2.new(0, 0, 0, 32)
	lbl.AutomaticSize = Enum.AutomaticSize.X
	lbl.LayoutOrder = 2
	lbl.ZIndex = Z.Content + 1
	lbl.Parent = btn

	local group = Instance.new("Frame")
	group.Name = title .. "Group"
	group.Size = UDim2.fromScale(1, 1)
	group.BackgroundTransparency = 1
	group.Visible = false
	group.ZIndex = Z.Content
	group.Parent = self._subTabBody

	local container = Instance.new("ScrollingFrame")
	container.Name = title .. "Page"
	container.Position = UDim2.fromOffset(0, 2)
	container.Size = UDim2.new(1, 0, 1, -4)
	container.BackgroundTransparency = 1
	container.BorderSizePixel = 0
	container.ScrollingDirection = Enum.ScrollingDirection.Y
	container.ScrollBarThickness = 0
	container.AutomaticCanvasSize = Enum.AutomaticSize.Y
	container.CanvasSize = UDim2.new(0, 0, 0, 0)
	container.ZIndex = Z.Content
	container.Parent = group

	local cpad = Instance.new("UIPadding")
	cpad.Name = "PagePadding"
	-- Keep strokes inside the scrolling viewport at fractional UI scales.
	cpad.PaddingLeft = UDim.new(0, 8)
	cpad.PaddingTop = UDim.new(0, 3)
	cpad.PaddingRight = UDim.new(0, 12)
	cpad.PaddingBottom = UDim.new(0, 6)
	cpad.Parent = container

	local clayout = Instance.new("UIListLayout")
	clayout.Name = "PageLayout"
	clayout.Padding = UDim.new(0, 8)
	clayout.SortOrder = Enum.SortOrder.LayoutOrder
	clayout.Parent = container

	AddScrollbar(container)
	AddContentScrollThumb(container, clayout, group, jan)
	AddEmptyState(container, group, jan)

	local sub = setmetatable({
		Name           = title,
		_page          = container,
		_window        = self._window,
		_janitor       = jan,
		_parentTab     = self,
		_parentTabName = self.Name,
		_subTabIdx     = idx,
		Button    = btn,
		Label     = lbl,
		Icon      = ic,
		Container = container,
		Group     = group,
		Selected  = false,
	}, Tab)

	self._subTabs[idx] = sub

	jan:Add(ObserveProperties({{btn, "AbsolutePosition", "AbsoluteSize"}}, function()
		if self.SelectedSubTab == idx then
			self._syncSubIndicator(false)
		end
	end))

	jan:Add(btn.MouseEnter:Connect(function()
		if idx ~= self.SelectedSubTab then
			Tween(btn, { BackgroundTransparency = 0.94 }, 0.15)
		end
	end))
	jan:Add(btn.MouseLeave:Connect(function()
		if idx ~= self.SelectedSubTab then
			Tween(btn, { BackgroundTransparency = 1 }, 0.15)
		end
	end))

	local downPos = nil
	jan:Add(btn.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1
			or input.UserInputType == Enum.UserInputType.Touch then
			downPos = input.Position
		end
	end))
	jan:Add(btn.InputEnded:Connect(function(input)
		if (input.UserInputType == Enum.UserInputType.MouseButton1
			or input.UserInputType == Enum.UserInputType.Touch) and downPos then
			if (input.Position - downPos).Magnitude < DRAG_THRESHOLD then
				self:SelectSubTab(idx)
			end
			downPos = nil
		end
	end))

	if not self.SelectedSubTab then
		self:SelectSubTab(idx)
	end

	return sub
end

function Tab:SelectSubTab(idx)
	if not self._subTabs then return end
	local previous = self.SelectedSubTab
	if previous == idx then return end

	self._subTabSwitchToken = (self._subTabSwitchToken or 0) + 1
	local myToken = self._subTabSwitchToken

	local direction = 0
	if previous then
		direction = (idx > previous) and 1 or -1
	end

	self.SelectedSubTab = idx
	local target = self._subTabs[idx]
	local previousSub = previous and self._subTabs[previous]
	if not target then return end

	self._syncSubIndicator(previous ~= nil)

	for i, st in pairs(self._subTabs) do
		local sel = (i == idx)
		st.Selected = sel
		if not sel then
			Tween(st.Button, { BackgroundTransparency = 1 }, 0.15)
		end
		Tween(st.Label, { TextColor3 = sel and ThemeValue("Text") or ThemeValue("TextDim") }, 0.22)
		if st.Icon then
			Tween(st.Icon, { ImageColor3 = sel and ThemeValue("Text") or ThemeValue("TextDim") }, 0.22)
		end
	end

	for _, st in pairs(self._subTabs) do
		if st ~= target and st ~= previousSub and st.Group.Visible then
			st.Group.Visible = false
		end
	end

	local function playEnter()
		if self._subTabSwitchToken ~= myToken then return end
		target.Group.Visible = true
		target.Group.Position = UDim2.fromOffset(direction * 20, 0)
		Tween(target.Group, {
			Position = UDim2.fromOffset(0, 0),
		}, SUBTAB_ENTER, Enum.EasingStyle.Quint, Enum.EasingDirection.Out)
	end

	if previousSub and previousSub.Group.Visible then
		local g = previousSub.Group
		Tween(g, {
			Position = UDim2.fromOffset(-direction * 20, 0),
		}, SUBTAB_EXIT, Enum.EasingStyle.Quint, Enum.EasingDirection.In)
		task.delay(SUBTAB_EXIT, function()
			if g then g.Visible = false end
			task.delay(SUBTAB_GAP, playEnter)
		end)
	else
		playEnter()
	end
end

function Tab:SelectSubTabByName(name)
	if not self._subTabs then return nil end
	for idx, st in pairs(self._subTabs) do
		if st.Name == name then
			self:SelectSubTab(idx)
			return st
		end
	end
	return nil
end

local function RegisterFlag(opts, api, kind)
	if opts.Flag then
		NullUI.Flags[opts.Flag] = api
		api.Flag = opts.Flag
		api.Kind = kind
		api.Label = opts.Text or opts.Label or opts.Flag
	end
	return api
end

function Tab:AddLabel(text)
	local label = Instance.new("TextLabel")
	label.BackgroundTransparency = 1
	label.FontFace = NullUI.Theme.FontRegular
	label.Text = text
	BindTheme(label, "TextColor3", "TextDim")
	label.TextSize = 13
	label.TextWrapped = true
	label.TextXAlignment = Enum.TextXAlignment.Left
	label.AutomaticSize = Enum.AutomaticSize.Y
	label.Size = UDim2.new(1, 0, 0, 16)
	label.ZIndex = Z.Content
	label.Parent = self._page

	return {
		Instance = label,
		Set = function(_, v) label.Text = v end,
		Get = function() return label.Text end,
		Destroy = function() label:Destroy() end,
	}
end

function Tab:AddSection(textOrOpts, maybeIcon)
	local opts = type(textOrOpts) == "table" and textOrOpts or { Text = textOrOpts, Icon = maybeIcon }
	local text = opts.Text or "Section"
	local iconAsset = opts.Icon and ResolveIcon(opts.Icon) or ""

	local holder = Instance.new("Frame")
	holder.Name = "Section"
	holder.BackgroundTransparency = 1
	holder.Size = UDim2.new(1, 0, 0, 24)
	holder.ZIndex = Z.Content
	holder.Parent = self._page

	local x = 2
	if iconAsset ~= "" then
		local img = Instance.new("ImageLabel")
		img.BackgroundTransparency = 1
		img.Image = iconAsset
		BindTheme(img, "ImageColor3", "TextDim")
		img.Size = UDim2.fromOffset(13, 13)
		img.Position = UDim2.fromOffset(2, 8)
		img.ZIndex = Z.Content + 1
		img.Parent = holder
		x = 2 + 13 + 7
	end

	local label = Instance.new("TextLabel")
	label.BackgroundTransparency = 1
	label.FontFace = NullUI.Theme.Font
	label.Text = string.upper(text)
	BindTheme(label, "TextColor3", "TextDim")
	label.TextSize = 12
	label.TextXAlignment = Enum.TextXAlignment.Left
	label.TextTruncate = Enum.TextTruncate.AtEnd
	label.Position = UDim2.fromOffset(x, 8)
	label.Size = UDim2.new(1, -(x + 2), 0, 14)
	label.ZIndex = Z.Content + 1
	label.Parent = holder

	return {
		Instance = holder,
		Set = function(_, v) label.Text = string.upper(v) end,
		Destroy = function() holder:Destroy() end,
	}
end

function Tab:AddDivider()
	local holder = Instance.new("Frame")
	holder.Name = "Divider"
	holder.BackgroundTransparency = 1
	holder.Size = UDim2.new(1, 0, 0, 13)
	holder.ZIndex = Z.Content
	holder.Parent = self._page

	local line = Instance.new("Frame")
	line.AnchorPoint = Vector2.new(0, 0.5)
	line.Position = UDim2.new(0, 0, 0.5, 0)
	line.Size = UDim2.new(1, 0, 0, 1)
	BindTheme(line, "BackgroundColor3", "Card")
	line.BackgroundTransparency = 0.92
	line.BorderSizePixel = 0
	line.ZIndex = Z.Content
	line.Parent = holder

	return { Instance = holder, Destroy = function() holder:Destroy() end }
end

Tab.AddLine = Tab.AddDivider

function Tab:AddLineText(text)
	text = tostring(text or "")

	local holder = Instance.new("Frame")
	holder.Name = "LineText"
	holder.BackgroundTransparency = 1
	holder.Size = UDim2.new(1, 0, 0, 20)
	holder.ZIndex = Z.Content
	holder.Parent = self._page

	local left = Instance.new("Frame")
	left.Name = "Left"
	left.AnchorPoint = Vector2.new(0, 0.5)
	left.Position = UDim2.fromScale(0, 0.5)
	left.Size = UDim2.new(0.5, -10, 0, 1)
	BindTheme(left, "BackgroundColor3", "Card")
	left.BackgroundTransparency = 0.92
	left.BorderSizePixel = 0
	left.ZIndex = Z.Content
	left.Parent = holder

	local right = Instance.new("Frame")
	right.Name = "Right"
	right.AnchorPoint = Vector2.new(1, 0.5)
	right.Position = UDim2.fromScale(1, 0.5)
	right.Size = UDim2.new(0.5, -10, 0, 1)
	BindTheme(right, "BackgroundColor3", "Card")
	right.BackgroundTransparency = 0.92
	right.BorderSizePixel = 0
	right.ZIndex = Z.Content
	right.Parent = holder

	local label = Instance.new("TextLabel")
	label.Name = "Label"
	label.BackgroundTransparency = 1
	label.FontFace = NullUI.Theme.FontRegular
	label.Text = text
	BindTheme(label, "TextColor3", "TextDim")
	label.TextSize = 12
	label.AnchorPoint = Vector2.new(0.5, 0.5)
	label.Position = UDim2.fromScale(0.5, 0.5)
	label.AutomaticSize = Enum.AutomaticSize.XY
	label.Size = UDim2.fromOffset(0, 16)
	label.ZIndex = Z.Content + 1
	label.Parent = holder

	local gap = 10
	local minSide = 6
	local lastW = -1

	local function relayout()
		local w = holder.AbsoluteSize.X / GetUIScale()
		if w <= 0 or math.abs(w - lastW) < 1 then return end
		lastW = w

		local textW = MeasureText(text, 12, w)
		local sideW = math.max((w - textW) / 2 - gap, minSide)
		left.Size = UDim2.new(0, sideW, 0, 1)
		right.Size = UDim2.new(0, sideW, 0, 1)
	end

	BindWidthLayout(holder, relayout)
	task.defer(relayout)

	return {
		Instance = holder,
		Set = function(_, v)
			text = tostring(v or "")
			label.Text = text
			lastW = -1
			relayout()
		end,
		Destroy = function() holder:Destroy() end,
	}
end

function Tab:AddParagraph(opts)
	opts = opts or {}

	local card = BaseCard(self._page, 10)
	card.AutomaticSize = Enum.AutomaticSize.Y

	local pad = Instance.new("UIPadding")
	pad.PaddingTop = UDim.new(0, 12)
	pad.PaddingBottom = UDim.new(0, 12)
	pad.PaddingLeft = UDim.new(0, 14)
	pad.PaddingRight = UDim.new(0, 14)
	pad.Parent = card

	local layout = Instance.new("UIListLayout")
	layout.Padding = UDim.new(0, 4)
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.Parent = card

	local titleLabel
	if opts.Title then
		local titleRow = Instance.new("Frame")
		titleRow.BackgroundTransparency = 1
		titleRow.Size = UDim2.new(1, 0, 0, 18)
		titleRow.AutomaticSize = Enum.AutomaticSize.Y
		titleRow.LayoutOrder = 1
		titleRow.ZIndex = Z.Content + 1
		titleRow.Parent = card

		local rowLayout = Instance.new("UIListLayout")
		rowLayout.FillDirection = Enum.FillDirection.Horizontal
		rowLayout.VerticalAlignment = Enum.VerticalAlignment.Center
		rowLayout.SortOrder = Enum.SortOrder.LayoutOrder
		rowLayout.Padding = UDim.new(0, 7)
		rowLayout.Parent = titleRow

		local iconAsset = opts.Icon and ResolveIcon(opts.Icon) or ""
		if iconAsset ~= "" then
			local img = Instance.new("ImageLabel")
			img.BackgroundTransparency = 1
			img.Image = iconAsset
			BindTheme(img, "ImageColor3", "Text")
			img.Size = UDim2.fromOffset(15, 15)
			img.LayoutOrder = 1
			img.ZIndex = Z.Content + 2
			img.Parent = titleRow
		end

		titleLabel = Instance.new("TextLabel")
		titleLabel.BackgroundTransparency = 1
		titleLabel.FontFace = NullUI.Theme.Font
		titleLabel.Text = opts.Title
		BindTheme(titleLabel, "TextColor3", "Text")
		titleLabel.TextSize = 14
		titleLabel.TextXAlignment = Enum.TextXAlignment.Left
		titleLabel.TextYAlignment = Enum.TextYAlignment.Center
		titleLabel.AutomaticSize = Enum.AutomaticSize.X
		titleLabel.Size = UDim2.fromOffset(0, 18)
		titleLabel.LayoutOrder = 2
		titleLabel.ZIndex = Z.Content + 2
		titleLabel.Parent = titleRow

		local titlePadding = Instance.new("UIPadding")
		titlePadding.PaddingTop = UDim.new(0, 2)
		titlePadding.Parent = titleLabel
	end

	local textLabel = Instance.new("TextLabel")
	textLabel.BackgroundTransparency = 1
	textLabel.FontFace = NullUI.Theme.FontRegular
	textLabel.Text = opts.Text or ""
	BindTheme(textLabel, "TextColor3", "TextDim")
	textLabel.TextSize = 13
	textLabel.TextWrapped = true
	textLabel.TextXAlignment = Enum.TextXAlignment.Left
	textLabel.AutomaticSize = Enum.AutomaticSize.Y
	textLabel.Size = UDim2.new(1, 0, 0, 16)
	textLabel.LayoutOrder = 2
	textLabel.ZIndex = Z.Content + 1
	textLabel.Parent = card

	return {
		Instance = card,
		Set = function(_, v) textLabel.Text = v end,
		Get = function() return textLabel.Text end,
		SetTitle = function(_, v) if titleLabel then titleLabel.Text = v end end,
		Destroy = function() card:Destroy() end,
	}
end

local function BuildStarRow(parent, layoutOrder, maxStars, starColor, starSize, default)
	local starOutline = ResolveIcon("Phosphor:star")
	local starFilled = ResolveIcon("Material:star")

	local row = Instance.new("Frame")
	row.Name = "Stars"
	row.BackgroundTransparency = 1
	row.Size = UDim2.new(1, 0, 0, starSize)
	row.LayoutOrder = layoutOrder
	row.ZIndex = Z.Content + 1
	row.Parent = parent

	local rowLayout = Instance.new("UIListLayout")
	rowLayout.FillDirection = Enum.FillDirection.Horizontal
	rowLayout.HorizontalAlignment = Enum.HorizontalAlignment.Center
	rowLayout.VerticalAlignment = Enum.VerticalAlignment.Center
	rowLayout.Padding = UDim.new(0, 8)
	rowLayout.SortOrder = Enum.SortOrder.LayoutOrder
	rowLayout.Parent = row

	local stars = {}
	local selected = math.clamp(default or 0, 0, maxStars)

	local function paint(previewCount)
		local count = previewCount or selected
		for i, button in ipairs(stars) do
			local on = i <= count
			button.Image = on and starFilled or starOutline
			Tween(button, { ImageColor3 = on and starColor or ThemeValue("TextDim") }, 0.12)
		end
	end

	for i = 1, maxStars do
		local button = Instance.new("ImageButton")
		button.Name = "Star" .. i
		button.BackgroundTransparency = 1
		button.AutoButtonColor = false
		button.Image = starOutline
		BindTheme(button, "ImageColor3", "TextDim")
		button.Size = UDim2.fromOffset(starSize, starSize)
		button.LayoutOrder = i
		button.ZIndex = Z.Content + 2
		button.Parent = row

		button.MouseEnter:Connect(function() paint(i) end)
		button.MouseLeave:Connect(function() paint() end)
		button.MouseButton1Click:Connect(function()
			selected = i
			paint()
		end)

		stars[i] = button
	end
	paint()

	return {
		Row = row,
		Get = function() return selected end,
		Set = function(v)
			selected = math.clamp(v or 0, 0, maxStars)
			paint()
		end,
		Nudge = function()
			for _, button in ipairs(stars) do Tween(button, { Rotation = 8 }, 0.06) end
			task.delay(0.06, function()
				for _, button in ipairs(stars) do Tween(button, { Rotation = 0 }, 0.12) end
			end)
		end,
	}
end

local function NormalizeFeedbackText(text)
	local invisibleChars = {
		["\226\128\139"] = "", ["\226\128\142"] = "", ["\226\128\143"] = "",
		["\239\187\191"] = "", ["\194\173"] = "",
	}
	for char, replacement in pairs(invisibleChars) do
		text = text:gsub(char, replacement)
	end
	text = text:gsub("%s+", " ")
	text = text:gsub("^%s+", "")
	text = text:gsub("%s+$", "")
	return text
end

local FeedbackEvasionPatterns = {
	{pattern = "d%s*i%s*s%s*c%s*o%s*r%s*d", name = "discord"},
	{pattern = "t%s*e%s*l%s*e%s*g%s*r%s*a%s*m", name = "telegram"},
	{pattern = "w%s*h%s*a%s*t%s*s%s*a%s*p%s*p", name = "whatsapp"},
	{pattern = "h%s*t%s*t%s*p", name = "http"},
	{pattern = "h%s*t%s*t%s*p%s*s", name = "https"},
	{pattern = "w%s*w%s*w", name = "www"},
	{pattern = "c%s*o%s*m", name = "com"},
	{pattern = "o%s*r%s*g", name = "org"},
	{pattern = "n%s*e%s*t", name = "net"},
	{pattern = ".%s*g%s*g", name = ".gg"},
	{pattern = ".%s*c%s*o%s*m", name = ".com"},
	{pattern = "/%s*i%s*n%s*v%s*i%s*t%s*e", name = "/invite"},
	{pattern = "d%s*o%s*t%s*%s*c%s*o%s*m", name = "dot com"},
	{pattern = "a%s*t%s*%s*%s*h%s*e%s*r%s*e", name = "@here"},
	{pattern = "a%s*t%s*%s*%s*e%s*v%s*e%s*r%s*y%s*o%s*n%s*e", name = "@everyone"},
}

local function DetectFeedbackEvasion(text)
	for _, evasion in ipairs(FeedbackEvasionPatterns) do
		if text:match(evasion.pattern) then
			return true, evasion.name
		end
	end
	local dotCount, slashCount = 0, 0
	for i = 1, #text do
		local char = text:sub(i, i)
		if char == "." then dotCount = dotCount + 1 end
		if char == "/" then slashCount = slashCount + 1 end
	end
	if dotCount >= 3 or slashCount >= 3 then
		return true, "suspicious link/invite"
	end
	return false, nil
end

local FeedbackAsciiMap = {
	["á"] = "a", ["à"] = "a", ["ã"] = "a", ["â"] = "a", ["ä"] = "a",
	["Á"] = "A", ["À"] = "A", ["Ã"] = "A", ["Â"] = "A", ["Ä"] = "A",
	["é"] = "e", ["è"] = "e", ["ê"] = "e", ["ë"] = "e",
	["É"] = "E", ["È"] = "E", ["Ê"] = "E", ["Ë"] = "E",
	["í"] = "i", ["ì"] = "i", ["î"] = "i", ["ï"] = "i",
	["Í"] = "I", ["Ì"] = "I", ["Î"] = "I", ["Ï"] = "I",
	["ó"] = "o", ["ò"] = "o", ["õ"] = "o", ["ô"] = "o", ["ö"] = "o",
	["Ó"] = "O", ["Ò"] = "O", ["Õ"] = "O", ["Ô"] = "O", ["Ö"] = "O",
	["ú"] = "u", ["ù"] = "u", ["û"] = "u", ["ü"] = "u",
	["Ú"] = "U", ["Ù"] = "U", ["Û"] = "U", ["Ü"] = "U",
	["ç"] = "c", ["Ç"] = "C", ["ñ"] = "n", ["Ñ"] = "N",
	["°"] = " ", ["º"] = " ", ["ª"] = " ",
}

local FeedbackAllowedChars = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789 .,!?;:()[]{}@#%&*+-=/_\"'"

local function SanitizeFeedbackText(text)
	if not text or text == "" then
		return "_No message_"
	end

	text = NormalizeFeedbackText(text)

	local hasEvasion, evasionType = DetectFeedbackEvasion(text)
	if hasEvasion then
		return "[Message blocked - " .. evasionType .. "]"
	end

	text = text:gsub("@everyone", "@\226\128\139everyone")
	text = text:gsub("@here", "@\226\128\139here")
	text = text:gsub("<@!?(%d+)>", "[user]")
	text = text:gsub("<@&(%d+)>", "[role]")

	text = text:gsub("d[iI][sS][cC][oO][rR][dD]%.?[gG][gG]%s*/?%s*[%w%-_]+", "[invite removed]")
	text = text:gsub("d[iI][sS][cC][oO][rR][dD]%.?[cC][oO][mM]%s*/?%s*[iI][nN][vV][iI][tT][eE]%s*/?%s*[%w%-_]+", "[invite removed]")
	text = text:gsub("https?%s*:%s*//%s*[%w%-%.]+%s*%.%s*[%w]+[%w%-%./?=&%%]*", "[link removed]")
	text = text:gsub("www%s*%.%s*[%w%-]+%s*%.%s*[%w]+", "[link removed]")
	text = text:gsub("t[eE][lL][eE][gG][rR][aA][mM]%.?%s*[mM][eE]%s*/%s*[%w%-_]+", "[invite removed]")

	for old, new in pairs(FeedbackAsciiMap) do
		text = text:gsub(old, new)
	end

	local cleaned = ""
	for i = 1, #text do
		local char = text:sub(i, i)
		if FeedbackAllowedChars:find(char, 1, true) then
			cleaned = cleaned .. char
		else
			cleaned = cleaned .. " "
		end
	end
	text = cleaned

	text = text:gsub("%s+", " ")
	text = text:gsub("^%s+", "")
	text = text:gsub("%s+$", "")

	local hasEvasionAfter = DetectFeedbackEvasion(text)
	if hasEvasionAfter then
		return "[Message blocked - suspicious content]"
	end

	if #text > 500 then
		text = text:sub(1, 500) .. "..."
	end

	return text
end

function NullUI:SanitizeText(text, opts)
	opts = opts or {}
	local maxLength = opts.MaxLength or 500

	if not text or text == "" then
		return "", false, nil
	end

	local normalized = NormalizeFeedbackText(tostring(text))
	local hasEvasion, evasionType = DetectFeedbackEvasion(normalized)
	if hasEvasion then
		return "", true, evasionType
	end

	local cleaned = SanitizeFeedbackText(text)
	if cleaned == "_No message_" then
		return "", false, nil
	end
	if cleaned:find("^%[Message blocked") then
		return "", true, "blocked content"
	end

	if #cleaned > maxLength then
		cleaned = cleaned:sub(1, maxLength)
	end

	return cleaned, false, nil
end

local function BuildFeedbackRow(parent, layoutOrder, rowH, placeholder, buttonIcon)
	local row = Instance.new("Frame")
	row.Name = "Feedback"
	row.BackgroundTransparency = 1
	row.Size = UDim2.new(1, 0, 0, rowH)
	row.LayoutOrder = layoutOrder
	row.ZIndex = Z.Content + 1
	row.Parent = parent

	local pill = Instance.new("Frame")
	pill.Name = "Pill"
	BindTheme(pill, "BackgroundColor3", "Card")
	pill.BackgroundTransparency = 0.95
	pill.BorderSizePixel = 0
	pill.Size = UDim2.new(1, -(rowH + 6), 1, 0)
	pill.ZIndex = Z.Content + 1
	pill.Parent = row
	Corner(pill, 9)
	local pillStroke = Stroke(pill, Color3.new(1, 1, 1), 1, 0.9)

	local pillPad = Instance.new("UIPadding")
	pillPad.PaddingLeft = UDim.new(0, 10)
	pillPad.PaddingRight = UDim.new(0, 10)
	pillPad.Parent = pill

	local box = Instance.new("TextBox")
	box.BackgroundTransparency = 1
	box.ClearTextOnFocus = false
	box.FontFace = NullUI.Theme.FontRegular
	box.PlaceholderText = placeholder or "Give us some feedback!"
	BindTheme(box, "PlaceholderColor3", "TextDim")
	box.Text = ""
	BindTheme(box, "TextColor3", "Text")
	box.TextSize = 13
	box.TextXAlignment = Enum.TextXAlignment.Left
	box.TextYAlignment = Enum.TextYAlignment.Center
	box.TextTruncate = Enum.TextTruncate.AtEnd
	box.ClipsDescendants = true
	box.Size = UDim2.fromScale(1, 1)
	box.ZIndex = Z.Content + 2
	box.Parent = pill

	box.Focused:Connect(function()
		Tween(pillStroke, { Color = ThemeValue("Accent"), Transparency = 0.3 }, 0.15)
	end)
	box.FocusLost:Connect(function()
		Tween(pillStroke, { Color = ThemeValue("Border"), Transparency = 0.9 }, 0.15)
	end)

	local sendBtn = Instance.new("TextButton")
	sendBtn.Name = "Send"
	sendBtn.Text = ""
	sendBtn.AutoButtonColor = false
	BindTheme(sendBtn, "BackgroundColor3", "Card")
	sendBtn.BackgroundTransparency = 0.9
	sendBtn.BorderSizePixel = 0
	sendBtn.AnchorPoint = Vector2.new(1, 0)
	sendBtn.Position = UDim2.new(1, 0, 0, 0)
	sendBtn.Size = UDim2.fromOffset(rowH, rowH)
	sendBtn.ZIndex = Z.Content + 1
	sendBtn.Parent = row
	Corner(sendBtn, 9)

	local sendIcon = Instance.new("ImageLabel")
	sendIcon.BackgroundTransparency = 1
	sendIcon.Image = ResolveIcon(buttonIcon or "send")
	BindTheme(sendIcon, "ImageColor3", "Text")
	sendIcon.Size = UDim2.fromOffset(12, 12)
	sendIcon.AnchorPoint = Vector2.new(0.5, 0.5)
	sendIcon.Position = UDim2.fromScale(0.5, 0.5)
	sendIcon.ZIndex = Z.Content + 2
	sendIcon.Parent = sendBtn

	sendBtn.MouseEnter:Connect(function() Tween(sendBtn, { BackgroundTransparency = 0.8 }, 0.12) end)
	sendBtn.MouseLeave:Connect(function() Tween(sendBtn, { BackgroundTransparency = 0.9 }, 0.12) end)

	return { Row = row, Box = box, SendBtn = sendBtn }
end

function Tab:AddRating(opts)
	opts = opts or {}
	local maxStars = math.max(1, opts.MaxStars or 5)
	local starColor = opts.StarColor or Color3.fromRGB(255, 196, 64)
	local hasTitle = opts.Title and opts.Title ~= ""

	local card = BaseCard(self._page, 10)
	card.AutomaticSize = Enum.AutomaticSize.Y

	local pad = Instance.new("UIPadding")
	pad.PaddingTop = UDim.new(0, 10)
	pad.PaddingBottom = UDim.new(0, 10)
	pad.PaddingLeft = UDim.new(0, 14)
	pad.PaddingRight = UDim.new(0, 14)
	pad.Parent = card

	local layout = Instance.new("UIListLayout")
	layout.Padding = UDim.new(0, 8)
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.Parent = card

	if hasTitle then
		local titleLabel = Instance.new("TextLabel")
		titleLabel.BackgroundTransparency = 1
		titleLabel.FontFace = NullUI.Theme.Font
		titleLabel.Text = opts.Title
		BindTheme(titleLabel, "TextColor3", "Text")
		titleLabel.TextSize = 14
		titleLabel.TextXAlignment = Enum.TextXAlignment.Left
		titleLabel.Size = UDim2.new(1, 0, 0, 16)
		titleLabel.LayoutOrder = 1
		titleLabel.ZIndex = Z.Content + 1
		titleLabel.Parent = card

		self._window:_RegisterSearchable(self, opts.Title, card, opts.Icon)
	end

	local starBar = BuildStarRow(card, 2, maxStars, starColor, 20, opts.Default)
	local feedback = BuildFeedbackRow(card, 3, 26, opts.Placeholder, opts.ButtonIcon)

	local clearOnSubmit = opts.ClearOnSubmit ~= false
	feedback.SendBtn.MouseButton1Click:Connect(function()
		local selected = starBar.Get()
		if selected <= 0 then
			starBar.Nudge()
			return
		end
		if opts.Callback then SpawnCallback(opts.Callback, selected, feedback.Box.Text) end
		if opts.WebhookUrl then
			task.spawn(function()
				NullUI:SendFeedbackWebhook(opts.WebhookUrl, selected, feedback.Box.Text, opts.WebhookOptions)
			end)
		end
		if clearOnSubmit then
			feedback.Box.Text = ""
			starBar.Set(opts.Default or 0)
		end
	end)

	return {
		Instance = card,
		Get = function() return starBar.Get(), feedback.Box.Text end,
		Set = function(_, newStars, newText)
			starBar.Set(newStars)
			if newText ~= nil then feedback.Box.Text = newText end
		end,
		Destroy = function() card:Destroy() end,
	}
end

function Tab:AddButtonGroup(opts)
	opts = opts or {}
	local items = opts.Buttons or opts
	local gap = math.clamp(tonumber(opts.Gap) or 6, 0, 24)
	local height = math.clamp(tonumber(opts.Height) or 34, 28, 64)
	local minWidth = math.max(60, tonumber(opts.MinButtonWidth) or 96)
	local group = Instance.new("Frame")
	group.Name = "ButtonGroup"
	group.BackgroundTransparency = 1
	group.BorderSizePixel = 0
	group.Size = UDim2.new(1, 0, 0, height)
	group.ZIndex = Z.Content
	group.Parent = self._page
	local jan = Janitor.new()
	self._janitor:Add(jan)
	local buttons = {}
	for _, item in ipairs(items) do
		if type(item) == "string" then item = {Text = item} end
		if type(item) == "table" then
			local button = Instance.new("TextButton")
			button.Name = "GroupButton"
			button.Text = ""
			button.AutoButtonColor = false
			button.BorderSizePixel = 0
			BindTheme(button, "BackgroundColor3", "Card")
			button.BackgroundTransparency = 0.96
			button.ZIndex = Z.Content + 1
			button.Parent = group
			Corner(button, NullUI.Theme.CornerRadiusSm)
			Stroke(button, Color3.new(1, 1, 1), 1, 0.88)
			local asset = item.Icon and ResolveIcon(item.Icon) or ""
			local hasIcon = asset ~= nil and asset ~= "" and asset ~= false
			local label = Instance.new("TextLabel")
			label.BackgroundTransparency = 1
			label.FontFace = NullUI.Theme.FontRegular
			label.Text = tostring(item.Text or "Button")
			label.TextSize = 13
			label.TextTruncate = Enum.TextTruncate.AtEnd
			BindTheme(label, "TextColor3", "Text")
			label.ZIndex = Z.Content + 2
			label.Parent = button
			local icon
			if hasIcon then
				icon = Instance.new("ImageLabel")
				icon.BackgroundTransparency = 1
				icon.Image = asset
				BindTheme(icon, "ImageColor3", "Text")
				icon.Size = UDim2.fromOffset(14, 14)
				icon.AnchorPoint = Vector2.new(0, 0.5)
				icon.ZIndex = Z.Content + 2
				icon.Parent = button
			end
			local entry = {Instance = button, Label = label, Icon = icon, Enabled = item.Disabled ~= true}
			buttons[#buttons + 1] = entry
			local index = #buttons
			local function enabled(value)
				entry.Enabled = value ~= false
				button.Active = entry.Enabled
				button.Selectable = entry.Enabled
				label.TextTransparency = entry.Enabled and 0 or 0.55
				if icon then icon.ImageTransparency = entry.Enabled and 0 or 0.55 end
				button.BackgroundTransparency = 0.96
			end
			entry.SetEnabled = function(_, value) enabled(value) end
			enabled(entry.Enabled)
			jan:Add(button.MouseEnter:Connect(function()
				if entry.Enabled then Tween(button, {BackgroundTransparency = 0.88}, 0.15) end
			end))
			jan:Add(button.MouseLeave:Connect(function()
				Tween(button, {BackgroundTransparency = 0.96}, 0.15)
			end))
			jan:Add(button.Activated:Connect(function()
				if entry.Enabled and type(item.Callback) == "function" then SpawnCallback(item.Callback, index) end
			end))
			self._window:_RegisterSearchable(self, label.Text, button, item.Icon)
		end
	end
	local function layout()
		local width = math.max(1, group.AbsoluteSize.X / GetUIScale())
		local count = #buttons
		if count == 0 then group.Size = UDim2.new(1, 0, 0, 0); return end
		local columns = math.clamp(math.floor((width + gap) / (minWidth + gap)), 1, count)
		local rowCount = math.ceil(count / columns)
		group.Size = UDim2.new(1, 0, 0, rowCount * height + (rowCount - 1) * gap)
		for i, entry in ipairs(buttons) do
			local row = math.floor((i - 1) / columns)
			local col = (i - 1) % columns
			local rowItems = math.min(columns, count - row * columns)
			local cellWidth = math.max(1, (width - gap * (rowItems - 1)) / rowItems)
			entry.Instance.Position = UDim2.fromOffset(col * (cellWidth + gap), row * (height + gap))
			entry.Instance.Size = UDim2.fromOffset(cellWidth, height)
			local iconWidth = entry.Icon and 20 or 0
			local textWidth = math.min(MeasureText(entry.Label.Text, 13, 10000), math.max(1, cellWidth - 16 - iconWidth))
			local left = math.max(8, (cellWidth - textWidth - iconWidth) / 2)
			entry.Label.Position = UDim2.fromOffset(left + iconWidth, 0)
			entry.Label.Size = UDim2.new(0, textWidth, 1, 0)
			if entry.Icon then entry.Icon.Position = UDim2.new(0, left, 0.5, 0) end
		end
	end
	jan:Add(ObserveProperties({{group, "AbsoluteSize", "Visible"}}, layout))
	jan:Add(group.Destroying:Connect(function() jan:Destroy() end))
	layout()
	return {
		Instance = group,
		Buttons = buttons,
		SetEnabled = function(_, index, value)
			if buttons[index] then buttons[index]:SetEnabled(value) end
		end,
		Destroy = function() jan:Destroy(); group:Destroy() end,
	}
end

function Tab:AddButton(opts)
	opts = opts or {}
	local hasDesc = opts.Description and opts.Description ~= ""
	local height = hasDesc and 56 or 44
	local card = BaseCard(self._page, height)

	local textX = AddLeadingIcon(card, opts.Icon, height)
	AddTitleDesc(card, textX, 44, opts.Text or "Button", opts.Description, height)
	self._window:_RegisterSearchable(self, opts.Text or "Button", card, opts.Icon)

	local chev = Instance.new("ImageLabel")
	chev.BackgroundTransparency = 1
	chev.Image = ResolveIcon("chevron-right")
	BindTheme(chev, "ImageColor3", "TextDim")
	chev.Size = UDim2.fromOffset(14, 14)
	chev.AnchorPoint = Vector2.new(1, 0.5)
	chev.Position = UDim2.new(1, -16, 0.5, 0)
	chev.ZIndex = Z.Content + 1
	chev.Parent = card

	local click = Instance.new("TextButton")
	click.Text = ""
	click.AutoButtonColor = false
	click.BackgroundTransparency = 1
	click.Size = UDim2.fromScale(1, 1)
	click.ZIndex = Z.Content + 3
	click.Parent = card

	click.MouseEnter:Connect(function()
		Tween(card, { BackgroundTransparency = 0.9 }, 0.15)
		Tween(chev, { ImageColor3 = ThemeValue("Text"), Position = UDim2.new(1, -12, 0.5, 0) }, 0.15)
	end)
	click.MouseLeave:Connect(function()
		Tween(card, { BackgroundTransparency = 0.94 }, 0.15)
		Tween(chev, { ImageColor3 = ThemeValue("TextDim"), Position = UDim2.new(1, -16, 0.5, 0) }, 0.15)
	end)
	click.MouseButton1Click:Connect(function()
		Tween(card, { BackgroundTransparency = 0.8 }, 0.08)
		Tween(chev, { ImageColor3 = ThemeValue("Accent") }, 0.08)
		task.delay(0.08, function()
			if not card.Parent then return end
			Tween(card, { BackgroundTransparency = 0.9 }, 0.15)
			Tween(chev, { ImageColor3 = ThemeValue("Text") }, 0.15)
		end)
		if opts.Callback then SpawnCallback(opts.Callback) end
	end)

	return {
		Instance = card,
		Destroy = function() card:Destroy() end,
	}
end

function Tab:AddCard(opts)
	opts = opts or {}
	local hasDesc = opts.Description and opts.Description ~= ""
	local hasImage = (opts.Image and opts.Image ~= "") or opts.UserId ~= nil
	local hasButton = opts.ButtonText ~= nil and opts.ButtonText ~= ""
	local BUTTON_H, BUTTON_GAP, BUTTON_MARGIN = 32, 6, 4
	local buttonReserve = hasButton and (BUTTON_GAP + BUTTON_H + BUTTON_MARGIN) or 0

	local hasRating = type(opts.Rating) == "table"
	local RATING_LABEL_H, RATING_STAR_H, RATING_INPUT_H = 14, 20, 26
	local RATING_ROW_GAP, RATING_TOP_GAP, RATING_BOTTOM_MARGIN = 6, 10, 8
	local ratingHasTitle = hasRating and opts.Rating.Title and opts.Rating.Title ~= ""
	local ratingBlockH = 0
	if hasRating then
		local bodyH = (ratingHasTitle and (RATING_LABEL_H + RATING_ROW_GAP) or 0)
			+ RATING_STAR_H + RATING_ROW_GAP + RATING_INPUT_H
		ratingBlockH = RATING_TOP_GAP + bodyH + RATING_BOTTOM_MARGIN
	end

	local extraBottom = buttonReserve + ratingBlockH
	local topHeight = hasDesc and 56 or 44
	local height = topHeight + extraBottom
	local imgSize, imgPad = 34, 10

	local card = BaseCard(self._page, height)
	local textX = 14

	if hasImage then
		local imgHolder = Instance.new("Frame")
		imgHolder.Name = "Image"
		imgHolder.AnchorPoint = Vector2.new(0, 0.5)
		imgHolder.Position = UDim2.fromOffset(10, topHeight / 2)
		imgHolder.Size = UDim2.fromOffset(imgSize, imgSize)
		imgHolder.BackgroundTransparency = 1
		imgHolder.BorderSizePixel = 0
		imgHolder.ClipsDescendants = true
		imgHolder.ZIndex = Z.Content + 1
		imgHolder.Parent = card
		Corner(imgHolder, NullUI.Theme.CornerRadiusSm)
		Stroke(imgHolder, Color3.new(1, 1, 1), 1, 0.85)

		local img = Instance.new("ImageLabel")
		img.BackgroundTransparency = 1
		img.ScaleType = Enum.ScaleType.Crop
		img.Size = UDim2.fromScale(1, 1)
		img.ZIndex = Z.Content + 2
		img.Parent = imgHolder
		Corner(img, NullUI.Theme.CornerRadiusSm)

		if opts.UserId then
			task.spawn(function()
				local ok, content = pcall(
					Players.GetUserThumbnailAsync,
					Players,
					opts.UserId,
					opts.ThumbnailType or Enum.ThumbnailType.HeadShot,
					opts.ThumbnailSize or Enum.ThumbnailSize.Size100x100
				)
				if ok and content and img.Parent then
					img.Image = content
				end
			end)
		else
			img.Image = ResolveIcon(opts.Image)
		end

		textX = 10 + imgSize + imgPad
	end

	local rightReserve = opts.Callback and 44 or 14
	AddTitleDesc(card, textX, rightReserve, opts.Title or "Card", opts.Description, topHeight, extraBottom)
	self._window:_RegisterSearchable(self, opts.Title or "Card", card, opts.Icon)

	if opts.Callback then
		local chev = Instance.new("ImageLabel")
		chev.BackgroundTransparency = 1
		chev.Image = ResolveIcon("chevron-right")
		BindTheme(chev, "ImageColor3", "TextDim")
		chev.Size = UDim2.fromOffset(14, 14)
		chev.AnchorPoint = Vector2.new(1, 0.5)
		chev.Position = UDim2.new(1, -16, 0.5, 0)
		chev.ZIndex = Z.Content + 1
		chev.Parent = card

		local click = Instance.new("TextButton")
		click.Text = ""
		click.AutoButtonColor = false
		click.BackgroundTransparency = 1
		click.Size = UDim2.fromScale(1, 1)
		click.ZIndex = Z.Content + 3
		click.Parent = card

		click.MouseEnter:Connect(function()
			Tween(card, { BackgroundTransparency = 0.9 }, 0.15)
			Tween(chev, { ImageColor3 = ThemeValue("Text"), Position = UDim2.new(1, -12, 0.5, 0) }, 0.15)
		end)
		click.MouseLeave:Connect(function()
			Tween(card, { BackgroundTransparency = 0.94 }, 0.15)
			Tween(chev, { ImageColor3 = ThemeValue("TextDim"), Position = UDim2.new(1, -16, 0.5, 0) }, 0.15)
		end)
		click.MouseButton1Click:Connect(function()
			Tween(card, { BackgroundTransparency = 0.8 }, 0.08)
			task.delay(0.08, function()
				if card.Parent then Tween(card, { BackgroundTransparency = 0.9 }, 0.15) end
			end)
			SpawnCallback(opts.Callback)
		end)
	end

	if hasButton then
		local footerBtn = Instance.new("TextButton")
		footerBtn.Name = "FooterButton"
		footerBtn.Text = ""
		footerBtn.AutoButtonColor = false
		BindTheme(footerBtn, "BackgroundColor3", "Card")
		footerBtn.BackgroundTransparency = 0.85
		footerBtn.BorderSizePixel = 0
		footerBtn.Position = UDim2.new(0, 10, 1, -(BUTTON_H + BUTTON_MARGIN))
		footerBtn.Size = UDim2.new(1, -20, 0, BUTTON_H)
		footerBtn.ZIndex = Z.Content + 1
		footerBtn.Parent = card
		Corner(footerBtn, 8)
		local footerStroke = Stroke(footerBtn, Color3.new(1, 1, 1), 1, 0.85)

		local footerLabel = Instance.new("TextLabel")
		footerLabel.BackgroundTransparency = 1
		footerLabel.FontFace = NullUI.Theme.Font
		footerLabel.Text = opts.ButtonText
		BindTheme(footerLabel, "TextColor3", "Text")
		footerLabel.TextSize = 13
		footerLabel.Size = UDim2.fromScale(1, 1)
		footerLabel.ZIndex = Z.Content + 2
		footerLabel.Parent = footerBtn

		footerBtn.MouseEnter:Connect(function()
			Tween(footerBtn, { BackgroundTransparency = 0.7 }, 0.12)
			Tween(footerStroke, { Transparency = 0.7 }, 0.12)
		end)
		footerBtn.MouseLeave:Connect(function()
			Tween(footerBtn, { BackgroundTransparency = 0.85 }, 0.12)
			Tween(footerStroke, { Transparency = 0.85 }, 0.12)
		end)
		footerBtn.MouseButton1Click:Connect(function()
			Tween(footerBtn, { BackgroundTransparency = 0.55 }, 0.08)
			task.delay(0.08, function()
				if footerBtn.Parent then Tween(footerBtn, { BackgroundTransparency = 0.7 }, 0.15) end
			end)
			if opts.ButtonCallback then SpawnCallback(opts.ButtonCallback) end
		end)
	end

	local ratingBar
	if hasRating then
		local ratingOpts = opts.Rating

		local ratingHolder = Instance.new("Frame")
		ratingHolder.Name = "Rating"
		ratingHolder.BackgroundTransparency = 1
		ratingHolder.Position = UDim2.new(0, 10, 1, -(ratingBlockH + buttonReserve))
		ratingHolder.Size = UDim2.new(1, -20, 0, ratingBlockH - RATING_BOTTOM_MARGIN)
		ratingHolder.ZIndex = Z.Content + 1
		ratingHolder.Parent = card

		local divider = Instance.new("Frame")
		divider.Name = "Divider"
		BindTheme(divider, "BackgroundColor3", "Card")
		divider.BackgroundTransparency = 0.94
		divider.BorderSizePixel = 0
		divider.Size = UDim2.new(1, 0, 0, 1)
		divider.ZIndex = Z.Content + 1
		divider.Parent = ratingHolder

		local ratingBody = Instance.new("Frame")
		ratingBody.BackgroundTransparency = 1
		ratingBody.Position = UDim2.new(0, 0, 0, RATING_TOP_GAP)
		ratingBody.Size = UDim2.new(1, 0, 1, -RATING_TOP_GAP)
		ratingBody.ZIndex = Z.Content + 1
		ratingBody.Parent = ratingHolder

		local ratingLayout = Instance.new("UIListLayout")
		ratingLayout.Padding = UDim.new(0, RATING_ROW_GAP)
		ratingLayout.SortOrder = Enum.SortOrder.LayoutOrder
		ratingLayout.Parent = ratingBody

		if ratingHasTitle then
			local ratingLabel = Instance.new("TextLabel")
			ratingLabel.BackgroundTransparency = 1
			ratingLabel.FontFace = NullUI.Theme.Font
			ratingLabel.Text = ratingOpts.Title
			BindTheme(ratingLabel, "TextColor3", "Text")
			ratingLabel.TextSize = 13
			ratingLabel.TextXAlignment = Enum.TextXAlignment.Left
			ratingLabel.Size = UDim2.new(1, 0, 0, RATING_LABEL_H)
			ratingLabel.LayoutOrder = 1
			ratingLabel.ZIndex = Z.Content + 1
			ratingLabel.Parent = ratingBody
		end

		local starBar = BuildStarRow(ratingBody, 2, math.max(1, ratingOpts.MaxStars or 5),
			ratingOpts.StarColor or Color3.fromRGB(255, 196, 64), RATING_STAR_H, ratingOpts.Default)
		local feedback = BuildFeedbackRow(ratingBody, 3, RATING_INPUT_H, ratingOpts.Placeholder, ratingOpts.ButtonIcon)

		local clearOnSubmit = ratingOpts.ClearOnSubmit ~= false
		feedback.SendBtn.MouseButton1Click:Connect(function()
			local sel = starBar.Get()
			if sel <= 0 then
				starBar.Nudge()
				return
			end
			if ratingOpts.Callback then SpawnCallback(ratingOpts.Callback, sel, feedback.Box.Text) end
			if ratingOpts.WebhookUrl then
				task.spawn(function()
					NullUI:SendFeedbackWebhook(ratingOpts.WebhookUrl, sel, feedback.Box.Text, ratingOpts.WebhookOptions)
				end)
			end
			if clearOnSubmit then
				feedback.Box.Text = ""
				starBar.Set(ratingOpts.Default or 0)
			end
		end)

		ratingBar = {
			Get = function() return starBar.Get(), feedback.Box.Text end,
			Set = function(newStars, newText)
				starBar.Set(newStars)
				if newText ~= nil then feedback.Box.Text = newText end
			end,
		}
	end

	return {
		Instance = card,
		Rating = ratingBar,
		Destroy = function() card:Destroy() end,
	}
end

local CHANGELOG_TYPES = {
 Added={Color="Success",Icon="plus"}, Fixed={Color="Info",Icon="wrench"},
 Changed={Color="Warning",Icon="refresh-cw"}, Removed={Color="Danger",Icon="minus"},
}

function Tab:AddChangelogEntry(opts)
	opts = opts or {}
	local version = opts.Version or "Update"
	local date = opts.Date
	local changes = opts.Changes or {}

	local PAD = 12
	local HEADER_H = 18
	local ROW_H = 22
	local ROW_GAP = 2
	local height = PAD * 2 + HEADER_H + (#changes > 0 and 8 or 0)

	local card = BaseCard(self._page, height)
	card.AutomaticSize = Enum.AutomaticSize.Y
	self._window:_RegisterSearchable(self, version, card, opts.Icon)

	local pad = Instance.new("UIPadding")
	pad.PaddingTop = UDim.new(0, PAD)
	pad.PaddingBottom = UDim.new(0, PAD)
	pad.PaddingLeft = UDim.new(0, PAD)
	pad.PaddingRight = UDim.new(0, PAD)
	pad.Parent = card

	local versionLabel = Instance.new("TextLabel")
	versionLabel.BackgroundTransparency = 1
	versionLabel.FontFace = NullUI.Theme.Font
	versionLabel.Text = version
	BindTheme(versionLabel, "TextColor3", "Text")
	versionLabel.TextSize = 14
	versionLabel.TextXAlignment = Enum.TextXAlignment.Left
	versionLabel.TextTruncate = Enum.TextTruncate.AtEnd
	versionLabel.Size = UDim2.new(1, date and -90 or 0, 0, HEADER_H)
	versionLabel.ZIndex = Z.Content + 1
	versionLabel.Parent = card

	if date then
		local dateLabel = Instance.new("TextLabel")
		dateLabel.BackgroundTransparency = 1
		dateLabel.FontFace = NullUI.Theme.FontRegular
		dateLabel.Text = date
		BindTheme(dateLabel, "TextColor3", "TextDim")
		dateLabel.TextSize = 12
		dateLabel.TextXAlignment = Enum.TextXAlignment.Right
		dateLabel.AnchorPoint = Vector2.new(1, 0)
		dateLabel.Position = UDim2.new(1, 0, 0, 2)
		dateLabel.Size = UDim2.fromOffset(90, HEADER_H)
		dateLabel.ZIndex = Z.Content + 1
		dateLabel.Parent = card
	end

	local rowsHolder = Instance.new("Frame")
	rowsHolder.Name = "Rows"
	rowsHolder.BackgroundTransparency = 1
	rowsHolder.Position = UDim2.fromOffset(0, HEADER_H + 8)
	rowsHolder.Size = UDim2.new(1, 0, 0, 0)
	rowsHolder.AutomaticSize = Enum.AutomaticSize.Y
	rowsHolder.ZIndex = Z.Content + 1
	rowsHolder.Parent = card

	local rowsLayout = Instance.new("UIListLayout")
	rowsLayout.FillDirection = Enum.FillDirection.Vertical
	rowsLayout.SortOrder = Enum.SortOrder.LayoutOrder
	rowsLayout.Padding = UDim.new(0, ROW_GAP)
	rowsLayout.Parent = rowsHolder

	for i, change in ipairs(changes) do
		local kind = CHANGELOG_TYPES[change.Type] and change.Type or "Changed"
		local meta = CHANGELOG_TYPES[kind]

		local row = Instance.new("Frame")
		row.Name = "Row" .. i
		row.BackgroundTransparency = 1
		row.Size = UDim2.new(1, 0, 0, ROW_H)
		row.AutomaticSize = Enum.AutomaticSize.Y
		row.LayoutOrder = i * 2 - 1
		row.ZIndex = Z.Content + 1
		row.Parent = rowsHolder

		local pill = Instance.new("Frame")
		BindTheme(pill, "BackgroundColor3", meta.Color)
		pill.BackgroundTransparency = 0.85
		pill.BorderSizePixel = 0
		pill.AnchorPoint = Vector2.zero
		pill.Position = UDim2.fromOffset(0, 1)
		pill.Size = UDim2.fromOffset(66, 18)
		pill.ZIndex = Z.Content + 2
		pill.Parent = row
		Corner(pill, 5)

		local pillLayout = Instance.new("UIListLayout")
		pillLayout.FillDirection = Enum.FillDirection.Horizontal
		pillLayout.VerticalAlignment = Enum.VerticalAlignment.Center
		pillLayout.HorizontalAlignment = Enum.HorizontalAlignment.Center
		pillLayout.Padding = UDim.new(0, 3)
		pillLayout.Parent = pill

		local pillIcon = Instance.new("ImageLabel")
		pillIcon.BackgroundTransparency = 1
		pillIcon.Image = ResolveIcon(meta.Icon)
		BindTheme(pillIcon, "ImageColor3", meta.Color)
		pillIcon.Size = UDim2.fromOffset(9, 9)
		pillIcon.LayoutOrder = 1
		pillIcon.ZIndex = Z.Content + 3
		pillIcon.Parent = pill

		local pillLabel = Instance.new("TextLabel")
		pillLabel.BackgroundTransparency = 1
		pillLabel.FontFace = NullUI.Theme.Font
		pillLabel.Text = string.upper(kind)
		BindTheme(pillLabel, "TextColor3", meta.Color)
		pillLabel.TextSize = 9
		pillLabel.AutomaticSize = Enum.AutomaticSize.X
		pillLabel.Size = UDim2.fromOffset(0, 12)
		pillLabel.LayoutOrder = 2
		pillLabel.ZIndex = Z.Content + 3
		pillLabel.Parent = pill

		local changeLabel = Instance.new("TextLabel")
		changeLabel.BackgroundTransparency = 1
		changeLabel.FontFace = NullUI.Theme.FontRegular
		changeLabel.Text = tostring(change.Text or "")
		BindTheme(changeLabel, "TextColor3", "TextDim")
		changeLabel.TextSize = 12
		changeLabel.TextXAlignment = Enum.TextXAlignment.Left
		changeLabel.TextYAlignment = Enum.TextYAlignment.Top
		changeLabel.TextWrapped = true
		changeLabel.TextTruncate = Enum.TextTruncate.None
		changeLabel.AutomaticSize = Enum.AutomaticSize.Y
		changeLabel.Position = UDim2.fromOffset(76, 0)
		changeLabel.Size = UDim2.new(1, -76, 0, ROW_H)
		changeLabel.ZIndex = Z.Content + 2
		changeLabel.Parent = row

		local function alignChangelogRow()
			local isMultiline = changeLabel.TextBounds.Y > 18
			if isMultiline then
				pill.AnchorPoint = Vector2.zero
				pill.Position = UDim2.fromOffset(0, 1)
				changeLabel.TextYAlignment = Enum.TextYAlignment.Top
			else
				pill.AnchorPoint = Vector2.new(0, 0.5)
				pill.Position = UDim2.new(0, 0, 0.5, 0)
				changeLabel.TextYAlignment = Enum.TextYAlignment.Center
			end
		end
		changeLabel:GetPropertyChangedSignal("TextBounds"):Connect(alignChangelogRow)
		task.defer(alignChangelogRow)

		if i < #changes then
			local separator = Instance.new("Frame")
			separator.Name = "Separator" .. i
			BindTheme(separator, "BackgroundColor3", "Card")
			separator.BackgroundTransparency = 0.93
			separator.BorderSizePixel = 0
			separator.Size = UDim2.new(1, 0, 0, 1)
			separator.LayoutOrder = i * 2
			separator.ZIndex = Z.Content + 1
			separator.Parent = rowsHolder
		end
	end

	return { Instance = card, Destroy = function() card:Destroy() end }
end

function Tab:AddLoadoutGroup(opts)
	opts = opts or {}
	local title = opts.Title or "Loadout"
	local color = opts.Color or NullUI.Theme.Accent
	local icons = opts.Icons or {}
	local buttonText = opts.ButtonText or "Equip"

	local PAD = 12
	local HEADER_H = 16
	local ICON_SIZE = 44
	local ROW_GAP = 8
	local BUTTON_H = 30
	local GAP1, GAP2 = 8, 10
	local height = PAD * 2 + HEADER_H + GAP1 + ICON_SIZE + GAP2 + BUTTON_H

	local card = BaseCard(self._page, height)
	self._window:_RegisterSearchable(self, title, card, opts.Icon)

	local pad = Instance.new("UIPadding")
	pad.PaddingTop = UDim.new(0, PAD)
	pad.PaddingBottom = UDim.new(0, PAD)
	pad.PaddingLeft = UDim.new(0, PAD)
	pad.PaddingRight = UDim.new(0, PAD)
	pad.Parent = card

	local header = Instance.new("Frame")
	header.BackgroundTransparency = 1
	header.Position = UDim2.fromOffset(0, 0)
	header.Size = UDim2.new(1, 0, 0, HEADER_H)
	header.ZIndex = Z.Content + 1
	header.Parent = card

	local dot = Instance.new("Frame")
	dot.AnchorPoint = Vector2.new(0, 0.5)
	dot.Position = UDim2.new(0, 1, 0.5, 0)
	dot.Size = UDim2.fromOffset(6, 6)
	dot.BackgroundColor3 = color
	dot.BorderSizePixel = 0
	dot.ZIndex = Z.Content + 2
	dot.Parent = header
	Corner(dot, 3)

	local titleLabel = Instance.new("TextLabel")
	titleLabel.BackgroundTransparency = 1
	titleLabel.FontFace = NullUI.Theme.Font
	titleLabel.Text = string.upper(title)
	BindTheme(titleLabel, "TextColor3", "TextDim")
	titleLabel.TextSize = 12
	titleLabel.TextXAlignment = Enum.TextXAlignment.Left
	titleLabel.Position = UDim2.fromOffset(15, 0)
	titleLabel.Size = UDim2.new(1, -15, 1, 0)
	titleLabel.ZIndex = Z.Content + 2
	titleLabel.Parent = header

	local iconsRow = Instance.new("Frame")
	iconsRow.Name = "Icons"
	iconsRow.BackgroundTransparency = 1
	iconsRow.Position = UDim2.fromOffset(0, HEADER_H + GAP1)
	iconsRow.Size = UDim2.new(1, 0, 0, ICON_SIZE)
	iconsRow.ZIndex = Z.Content + 1
	iconsRow.Parent = card

	local rowLayout = Instance.new("UIListLayout")
	rowLayout.FillDirection = Enum.FillDirection.Horizontal
	rowLayout.Padding = UDim.new(0, ROW_GAP)
	rowLayout.SortOrder = Enum.SortOrder.LayoutOrder
	rowLayout.Parent = iconsRow

	for i, iconAsset in ipairs(icons) do
		local slot = Instance.new("Frame")
		slot.Name = "Slot" .. i
		BindTheme(slot, "BackgroundColor3", "Card")
		slot.BackgroundTransparency = 0.95
		slot.BorderSizePixel = 0
		slot.ClipsDescendants = true
		slot.Size = UDim2.new(1 / 3, -ROW_GAP * 2 / 3, 1, 0)
		slot.LayoutOrder = i
		slot.ZIndex = Z.Content + 2
		slot.Parent = iconsRow
		Corner(slot, NullUI.Theme.CornerRadiusSm)
		Stroke(slot, Color3.new(1, 1, 1), 1, 0.94)

		local img = Instance.new("ImageLabel")
		img.BackgroundTransparency = 1
		img.Image = ResolveIcon(iconAsset)
		img.ImageColor3 = color
		img.ScaleType = Enum.ScaleType.Fit
		img.Position = UDim2.fromOffset(8, 8)
		img.Size = UDim2.new(1, -16, 1, -16)
		img.ZIndex = Z.Content + 3
		img.Parent = slot
	end

	local btn = Instance.new("TextButton")
	btn.Name = "EquipButton"
	btn.Text = ""
	btn.AutoButtonColor = false
	BindTheme(btn, "BackgroundColor3", "Card")
	btn.BackgroundTransparency = 0.92
	btn.BorderSizePixel = 0
	btn.Position = UDim2.fromOffset(0, HEADER_H + GAP1 + ICON_SIZE + GAP2)
	btn.Size = UDim2.new(1, 0, 0, BUTTON_H)
	btn.ZIndex = Z.Content + 1
	btn.Parent = card
	Corner(btn, 8)

	local btnLabel = Instance.new("TextLabel")
	btnLabel.BackgroundTransparency = 1
	btnLabel.FontFace = NullUI.Theme.Font
	btnLabel.Text = buttonText
	BindTheme(btnLabel, "TextColor3", "Text")
	btnLabel.TextSize = 12
	btnLabel.Size = UDim2.fromScale(1, 1)
	btnLabel.ZIndex = Z.Content + 2
	btnLabel.Parent = btn

	btn.MouseEnter:Connect(function()
		Tween(btn, { BackgroundTransparency = 0.85 }, 0.12)
	end)
	btn.MouseLeave:Connect(function()
		Tween(btn, { BackgroundTransparency = 0.92 }, 0.12)
	end)
	btn.MouseButton1Click:Connect(function()
		Tween(btn, { BackgroundTransparency = 0.7 }, 0.08)
		task.delay(0.08, function()
			if btn.Parent then Tween(btn, { BackgroundTransparency = 0.85 }, 0.15) end
		end)
		if opts.Callback then SpawnCallback(opts.Callback) end
	end)

	return { Instance = card, Destroy = function() card:Destroy() end }
end

function Tab:AddInfoGrid(opts)
	opts = opts or {}
	local title = opts.Title or "Info"
	local hasDesc = opts.Description and opts.Description ~= ""
	local items = opts.Items or {}
	local color = opts.Color
	local columns = opts.Columns or 2

	local PAD = 12
	local HEADER_H = hasDesc and 32 or 16
	local CHIP_H = 38
	local GRID_GAP = 8
	local rows = math.ceil(#items / columns)
	local gridH = rows > 0 and (rows * CHIP_H + (rows - 1) * GRID_GAP) or 0
	local height = PAD * 2 + HEADER_H + (rows > 0 and (10 + gridH) or 0)

	local card = BaseCard(self._page, height)
	self._window:_RegisterSearchable(self, title, card, opts.Icon)

	local leftInset = 0
	if color then
		local accent = Instance.new("Frame")
		accent.Name = "Accent"
		accent.BackgroundColor3 = color
		accent.BorderSizePixel = 0
		accent.Size = UDim2.new(0, 3, 1, PAD * 2 - 16)
		accent.Position = UDim2.fromOffset(6 - (PAD + 6), 8 - PAD)
		accent.ZIndex = Z.Content + 1
		accent.Parent = card
		Corner(accent, 1.5)
		leftInset = 6
	end

	local pad = Instance.new("UIPadding")
	pad.PaddingTop = UDim.new(0, PAD)
	pad.PaddingBottom = UDim.new(0, PAD)
	pad.PaddingLeft = UDim.new(0, PAD + leftInset)
	pad.PaddingRight = UDim.new(0, PAD)
	pad.Parent = card

	local titleLabel = Instance.new("TextLabel")
	titleLabel.BackgroundTransparency = 1
	titleLabel.FontFace = NullUI.Theme.Font
	titleLabel.Text = title
	BindTheme(titleLabel, "TextColor3", "Text")
	titleLabel.TextSize = 14
	titleLabel.TextXAlignment = Enum.TextXAlignment.Left
	titleLabel.TextTruncate = Enum.TextTruncate.AtEnd
	titleLabel.Position = UDim2.fromOffset(0, 0)
	titleLabel.Size = UDim2.new(1, 0, 0, 16)
	titleLabel.ZIndex = Z.Content + 1
	titleLabel.Parent = card

	if hasDesc then
		local descLabel = Instance.new("TextLabel")
		descLabel.BackgroundTransparency = 1
		descLabel.FontFace = NullUI.Theme.FontRegular
		descLabel.Text = opts.Description
		BindTheme(descLabel, "TextColor3", "TextDim")
		descLabel.TextSize = 12
		descLabel.TextWrapped = true
		descLabel.TextXAlignment = Enum.TextXAlignment.Left
		descLabel.TextYAlignment = Enum.TextYAlignment.Top
		descLabel.Position = UDim2.fromOffset(0, 18)
		descLabel.Size = UDim2.new(1, 0, 0, 14)
		descLabel.ZIndex = Z.Content + 1
		descLabel.Parent = card
	end

	local chipValues = {}

	if rows > 0 then
		local grid = Instance.new("Frame")
		grid.Name = "Grid"
		grid.BackgroundTransparency = 1
		grid.Position = UDim2.fromOffset(0, HEADER_H + 10)
		grid.Size = UDim2.new(1, 0, 0, gridH)
		grid.ZIndex = Z.Content + 1
		grid.Parent = card

		local gridLayout = Instance.new("UIGridLayout")
		gridLayout.CellPadding = UDim2.fromOffset(GRID_GAP, GRID_GAP)
		gridLayout.FillDirectionMaxCells = columns
		gridLayout.SortOrder = Enum.SortOrder.LayoutOrder
		gridLayout.Parent = grid

		local function relayout()
			local w = grid.AbsoluteSize.X / GetUIScale()
			if w <= 0 then return end
			local cellW = (w - GRID_GAP * (columns - 1)) / columns
			gridLayout.CellSize = UDim2.fromOffset(cellW, CHIP_H)
		end
		BindWidthLayout(grid, relayout)
		task.defer(relayout)

		for i, item in ipairs(items) do
			local chip = Instance.new("Frame")
			chip.Name = "Chip" .. i
			BindTheme(chip, "BackgroundColor3", "Card")
			chip.BackgroundTransparency = 0.95
			chip.BorderSizePixel = 0
			chip.LayoutOrder = i
			chip.ZIndex = Z.Content + 2
			chip.Parent = grid
			Corner(chip, 6)

			local chipPad = Instance.new("UIPadding")
			chipPad.PaddingTop = UDim.new(0, 6)
			chipPad.PaddingLeft = UDim.new(0, 8)
			chipPad.PaddingRight = UDim.new(0, 8)
			chipPad.Parent = chip

			local labelLabel = Instance.new("TextLabel")
			labelLabel.BackgroundTransparency = 1
			labelLabel.FontFace = NullUI.Theme.Font
			labelLabel.Text = tostring(item.Label or "")
			BindTheme(labelLabel, "TextColor3", "Text")
			labelLabel.TextSize = 12
			labelLabel.TextXAlignment = Enum.TextXAlignment.Left
			labelLabel.TextTruncate = Enum.TextTruncate.AtEnd
			labelLabel.Size = UDim2.new(1, 0, 0, 15)
			labelLabel.ZIndex = Z.Content + 3
			labelLabel.Parent = chip

			local valueLabel = Instance.new("TextLabel")
			valueLabel.Name = "Value"
			valueLabel.BackgroundTransparency = 1
			valueLabel.FontFace = NullUI.Theme.FontRegular
			valueLabel.Text = tostring(item.Value or "")
			BindTheme(valueLabel, "TextColor3", "TextDim")
			valueLabel.TextSize = 11
			valueLabel.TextXAlignment = Enum.TextXAlignment.Left
			valueLabel.TextTruncate = Enum.TextTruncate.AtEnd
			valueLabel.Position = UDim2.fromOffset(0, 15)
			valueLabel.Size = UDim2.new(1, 0, 0, 12)
			valueLabel.ZIndex = Z.Content + 3
			valueLabel.Parent = chip

			if item.Label then chipValues[item.Label] = valueLabel end
		end
	end

	return {
		Instance = card,
		SetValue = function(_, label, value)
			local lbl = chipValues[label]
			if lbl then lbl.Text = tostring(value) end
		end,
		Destroy = function() card:Destroy() end,
	}
end

function Tab:AddSystemInfoGrid(opts)
	opts = opts or {}
	local Stats = game:GetService("Stats")
	local LocalPlayer = Players.LocalPlayer

	local runCount = BumpRunCount()

	local grid = self:AddInfoGrid({
		Title       = opts.Title or "System Info",
		Description = opts.Description,
		Color       = opts.Color,
		Columns     = opts.Columns or 2,
		Items = {
			{ Label = "FPS",           Value = "--" },
			{ Label = "Ping",          Value = "-- ms" },
			{ Label = "Executor",      Value = GetExecutorName() },
			{ Label = "Executions",    Value = tostring(runCount) },
			{ Label = "Server Region", Value = "Unknown" },
			{ Label = "Time of Day",   Value = "--:--" },
		},
	})

	local frames = 0
	local lastFpsUpdate = os.clock()
	self._janitor:Add(RunService.Heartbeat:Connect(function()
		frames = frames + 1
		local now = os.clock()
		local elapsed = now - lastFpsUpdate
		if elapsed >= 1 then
			grid:SetValue("FPS", math.floor(frames / elapsed + 0.5))
			frames = 0
			lastFpsUpdate = now
		end
	end))

	local alive = true
	self._janitor:Add(function() alive = false end)

	task.spawn(function()
		while alive and grid.Instance.Parent do
			pcall(function()
				local ping = 0
				pcall(function()
					ping = math.clamp(Stats.Network.ServerStatsItem["Data Ping"]:GetValue(), 0, 9999)
				end)
				grid:SetValue("Ping", math.floor(ping) .. " ms")

				local h = tonumber(os.date("%H"))
				local m = tonumber(os.date("%M"))
				grid:SetValue("Time of Day", FormatClock(h * 60 + m))
			end)
			task.wait(1)
		end
	end)

	task.spawn(function()
		local ok, region = pcall(function()
			return game:GetService("LocalizationService"):GetCountryRegionForPlayerAsync(LocalPlayer)
		end)
		if ok and region and alive then grid:SetValue("Server Region", region) end
	end)

	return grid
end

function Tab:AddActiveUsersGrid(opts)
	opts = opts or {}
	local service = opts.Service
	local interval = opts.Interval or 30

	local grid = self:AddInfoGrid({
		Title       = opts.Title or "People online",
		Description = opts.Description,
		Color       = opts.Color,
		Columns     = 1,
		Items = { { Label = "Online now", Value = "--" } },
	})

	if not service then
		grid:SetValue("Online now", "Connect Cloud to see live activity.")
		return grid
	end

	local alive = true
	self._janitor:Add(function() alive = false end)

	task.spawn(function()
		while alive and grid.Instance.Parent do
			service:Heartbeat()
			local count, err = service:GetActiveCount()
			if alive and grid.Instance.Parent then
				grid:SetValue("Online now", count and tostring(count) or ("Could not load activity"))
			end
			task.wait(interval)
		end
	end)

	return grid
end

function Tab:AddLeaderboard(opts)
	opts = opts or {}
	local jan = self._janitor
	local service = opts.Service
	local interval = opts.Interval or 30
	local limit = math.clamp(opts.Limit or 5, 1, 50)
	local title = opts.Title or "Leaderboard"
	local hasDesc = opts.Description and opts.Description ~= ""

	local PAD = 12
	local HEADER_H = hasDesc and 32 or 16
	local ROW_H, ROW_GAP = 44, 6
	local listY = PAD + HEADER_H + 12
	local listH = limit * ROW_H + (limit - 1) * ROW_GAP
	local totalHeight = listY + listH + PAD

	local container = Instance.new("Frame")
	container.Name = "Leaderboard"
	BindTheme(container, "BackgroundColor3", "Surface")
	container.BackgroundTransparency = 0.35
	container.BorderSizePixel = 0
	container.ClipsDescendants = true
	container.Size = UDim2.new(1, 0, 0, totalHeight)
	container.ZIndex = Z.Content
	container.Parent = self._page
	Corner(container, NullUI.Theme.CornerRadiusSm)
	Stroke(container, Color3.new(1, 1, 1), 1, 0.92)
	self._window:_RegisterSearchable(self, title, container, opts.Icon)

	local titleLabel = Instance.new("TextLabel")
	titleLabel.BackgroundTransparency = 1
	titleLabel.FontFace = NullUI.Theme.Font
	titleLabel.Text = title
	BindTheme(titleLabel, "TextColor3", "Text")
	titleLabel.TextSize = 14
	titleLabel.TextXAlignment = Enum.TextXAlignment.Left
	titleLabel.TextTruncate = Enum.TextTruncate.AtEnd
	titleLabel.Position = UDim2.fromOffset(PAD, PAD)
	titleLabel.Size = UDim2.new(1, -PAD * 2 - 32, 0, 16)
	titleLabel.ZIndex = Z.Content + 1
	titleLabel.Parent = container

	if hasDesc then
		local descLabel = Instance.new("TextLabel")
		descLabel.BackgroundTransparency = 1
		descLabel.FontFace = NullUI.Theme.FontRegular
		descLabel.Text = opts.Description
		BindTheme(descLabel, "TextColor3", "TextDim")
		descLabel.TextSize = 12
		descLabel.TextWrapped = true
		descLabel.TextXAlignment = Enum.TextXAlignment.Left
		descLabel.TextYAlignment = Enum.TextYAlignment.Top
		descLabel.Position = UDim2.fromOffset(PAD, PAD + 18)
		descLabel.Size = UDim2.new(1, -PAD * 2 - 32, 0, 14)
		descLabel.ZIndex = Z.Content + 1
		descLabel.Parent = container
	end

	local revealMe = opts.RevealByDefault == true

	local revealBtn = Instance.new("TextButton")
	revealBtn.Name = "RevealToggle"
	revealBtn.Text = ""
	revealBtn.AutoButtonColor = false
	BindTheme(revealBtn, "BackgroundColor3", "Card")
	revealBtn.BackgroundTransparency = 1
	revealBtn.BorderSizePixel = 0
	revealBtn.AnchorPoint = Vector2.new(1, 0)
	revealBtn.Position = UDim2.new(1, -PAD, 0, PAD - 4)
	revealBtn.Size = UDim2.fromOffset(24, 24)
	revealBtn.ZIndex = Z.Content + 2
	revealBtn.Parent = container
	Corner(revealBtn, 7)

	local revealIcon = Instance.new("ImageLabel")
	revealIcon.BackgroundTransparency = 1
	revealIcon.Image = ResolveIcon(revealMe and "eye" or "eye-off")
	BindTheme(revealIcon, "ImageColor3", "TextDim")
	revealIcon.Size = UDim2.fromOffset(14, 14)
	revealIcon.AnchorPoint = Vector2.new(0.5, 0.5)
	revealIcon.Position = UDim2.fromScale(0.5, 0.5)
	revealIcon.ZIndex = Z.Content + 3
	revealIcon.Parent = revealBtn

	jan:Add(revealBtn.MouseEnter:Connect(function()
		Tween(revealBtn, { BackgroundTransparency = 0.9 }, 0.12)
		Tween(revealIcon, { ImageColor3 = ThemeValue("Text") }, 0.12)
	end))
	jan:Add(revealBtn.MouseLeave:Connect(function()
		Tween(revealBtn, { BackgroundTransparency = 1 }, 0.12)
		Tween(revealIcon, { ImageColor3 = ThemeValue("TextDim") }, 0.12)
	end))

	local divider = Instance.new("Frame")
	BindTheme(divider, "BackgroundColor3", "Card")
	divider.BackgroundTransparency = 0.92
	divider.BorderSizePixel = 0
	divider.Position = UDim2.fromOffset(0, PAD + HEADER_H + 8)
	divider.Size = UDim2.new(1, 0, 0, 1)
	divider.ZIndex = Z.Content + 1
	divider.Parent = container

	local list = Instance.new("Frame")
	list.Name = "Rows"
	list.BackgroundTransparency = 1
	list.Position = UDim2.fromOffset(PAD, listY)
	list.Size = UDim2.new(1, -PAD * 2, 0, listH)
	list.ZIndex = Z.Content + 1
	list.Parent = container

	local listLayout = Instance.new("UIListLayout")
	listLayout.Padding = UDim.new(0, ROW_GAP)
	listLayout.SortOrder = Enum.SortOrder.LayoutOrder
	listLayout.Parent = list

	local emptyLabel = Instance.new("TextLabel")
	emptyLabel.BackgroundTransparency = 1
	emptyLabel.FontFace = NullUI.Theme.FontRegular
	emptyLabel.Text = "No one's run this yet"
	BindTheme(emptyLabel, "TextColor3", "TextDim")
	emptyLabel.TextSize = 12
	emptyLabel.Position = UDim2.fromOffset(PAD, listY + 10)
	emptyLabel.Size = UDim2.new(1, -PAD * 2, 0, 16)
	emptyLabel.Visible = false
	emptyLabel.ZIndex = Z.Content + 1
	emptyLabel.Parent = container

	local RANK_COLORS = {
		[1] = Color3.fromRGB(255, 196, 64),
		[2] = Color3.fromRGB(203, 209, 217),
		[3] = Color3.fromRGB(205, 141, 92),
	}
	local RANK_ICONS = { [1] = "crown", [2] = "medal", [3] = "medal" }

	local function formatSeconds(total)
		total = math.floor(total or 0)
		local h = math.floor(total / 3600)
		local m = math.floor((total % 3600) / 60)
		if h > 0 then return string.format("%dh %dm", h, m) end
		if m > 0 then return string.format("%dm", m) end
		return string.format("%ds", total)
	end

	local function fallbackLabel(identity)
		local tag = (identity or ""):gsub("-", ""):sub(1, 4):upper()
		return "Player-" .. (tag ~= "" and tag or "????")
	end

	local rowFrames = {}
	local function clearRows()
		for _, f in ipairs(rowFrames) do f:Destroy() end
		table.clear(rowFrames)
	end

	local function buildRow(index, item)
		local rankColor = RANK_COLORS[index]

		local row = Instance.new("Frame")
		row.Name = "Row" .. index
		row.Active = true
		BindTheme(row, "BackgroundColor3", "Card")
		row.BackgroundTransparency = item.IsYou and 0.9 or 0.96
		row.BorderSizePixel = 0
		row.LayoutOrder = index
		row.Size = UDim2.new(1, 0, 0, ROW_H)
		row.ZIndex = Z.Content + 2
		row.Parent = list
		Corner(row, NullUI.Theme.CornerRadiusSm)
		Stroke(row, Color3.new(1, 1, 1), 1, item.IsYou and 0.88 or 0.94)

		local baseTransparency = row.BackgroundTransparency
		row.MouseEnter:Connect(function() Tween(row, { BackgroundTransparency = baseTransparency - 0.05 }, 0.12) end)
		row.MouseLeave:Connect(function() Tween(row, { BackgroundTransparency = baseTransparency }, 0.12) end)

		local rowPad = Instance.new("UIPadding")
		rowPad.PaddingLeft = UDim.new(0, 10)
		rowPad.PaddingRight = UDim.new(0, 10)
		rowPad.Parent = row

		local badge = Instance.new("Frame")
		badge.AnchorPoint = Vector2.new(0, 0.5)
		badge.Position = UDim2.new(0, 0, 0.5, 0)
		badge.Size = UDim2.fromOffset(28, 28)
		BindTheme(badge, "BackgroundColor3", "Card")
		badge.BackgroundTransparency = 0.94
		badge.BorderSizePixel = 0
		badge.ZIndex = Z.Content + 3
		badge.Parent = row
		Corner(badge, 14)
		Stroke(badge, Color3.new(1, 1, 1), 1, 0.9)

		if rankColor then
			local badgeIcon = Instance.new("ImageLabel")
			badgeIcon.BackgroundTransparency = 1
			badgeIcon.Image = ResolveIcon(RANK_ICONS[index])
			badgeIcon.ImageColor3 = rankColor
			badgeIcon.Size = UDim2.fromOffset(15, 15)
			badgeIcon.AnchorPoint = Vector2.new(0.5, 0.5)
			badgeIcon.Position = UDim2.fromScale(0.5, 0.5)
			badgeIcon.ZIndex = Z.Content + 4
			badgeIcon.Parent = badge
		else
			local badgeLabel = Instance.new("TextLabel")
			badgeLabel.BackgroundTransparency = 1
			badgeLabel.FontFace = NullUI.Theme.Font
			badgeLabel.Text = "#" .. tostring(index)
			BindTheme(badgeLabel, "TextColor3", "TextDim")
			badgeLabel.TextSize = 11
			badgeLabel.Size = UDim2.fromScale(1, 1)
			badgeLabel.ZIndex = Z.Content + 4
			badgeLabel.Parent = badge
		end

		local avatarHolder = Instance.new("Frame")
		avatarHolder.AnchorPoint = Vector2.new(0, 0.5)
		avatarHolder.Position = UDim2.new(0, 34, 0.5, 0)
		avatarHolder.Size = UDim2.fromOffset(28, 28)
		BindTheme(avatarHolder, "BackgroundColor3", "Card")
		avatarHolder.BackgroundTransparency = 0.94
		avatarHolder.BorderSizePixel = 0
		avatarHolder.ClipsDescendants = true
		avatarHolder.ZIndex = Z.Content + 3
		avatarHolder.Parent = row
		Corner(avatarHolder, 14)
		Stroke(avatarHolder, Color3.new(1, 1, 1), 1, 0.85)

		if item.UserId and item.UserId ~= 0 then
			local avatarImg = Instance.new("ImageLabel")
			avatarImg.BackgroundTransparency = 1
			avatarImg.ScaleType = Enum.ScaleType.Crop
			avatarImg.Size = UDim2.fromScale(1, 1)
			avatarImg.ZIndex = Z.Content + 4
			avatarImg.Parent = avatarHolder
			task.spawn(function()
				local ok, content = pcall(
					Players.GetUserThumbnailAsync,
					Players,
					item.UserId,
					Enum.ThumbnailType.HeadShot,
					Enum.ThumbnailSize.Size48x48
				)
				if ok and content and avatarImg.Parent then
					avatarImg.Image = content
				end
			end)
		else
			local placeholder = Instance.new("ImageLabel")
			placeholder.BackgroundTransparency = 1
			placeholder.Image = ResolveIcon("user")
			BindTheme(placeholder, "ImageColor3", "TextDim")
			placeholder.Size = UDim2.fromOffset(14, 14)
			placeholder.AnchorPoint = Vector2.new(0.5, 0.5)
			placeholder.Position = UDim2.fromScale(0.5, 0.5)
			placeholder.ZIndex = Z.Content + 4
			placeholder.Parent = avatarHolder
		end

		local nameLabel = Instance.new("TextLabel")
		nameLabel.BackgroundTransparency = 1
		nameLabel.FontFace = NullUI.Theme.Font
		nameLabel.Text = (item.NamePreview and item.NamePreview ~= "" and item.NamePreview or fallbackLabel(item.Identity))
			.. (item.IsYou and "  (You)" or "")
		BindTheme(nameLabel, "TextColor3", "Text")
		nameLabel.TextSize = 13
		nameLabel.TextXAlignment = Enum.TextXAlignment.Left
		nameLabel.TextTruncate = Enum.TextTruncate.AtEnd
		nameLabel.Position = UDim2.fromOffset(70, 0)
		nameLabel.Size = UDim2.new(1, -70 - 68, 1, 0)
		nameLabel.ZIndex = Z.Content + 3
		nameLabel.Parent = row

		local timeLabel = Instance.new("TextLabel")
		timeLabel.BackgroundTransparency = 1
		timeLabel.FontFace = NullUI.Theme.FontRegular
		timeLabel.Text = formatSeconds(item.Seconds)
		BindTheme(timeLabel, "TextColor3", "TextDim")
		timeLabel.TextSize = 12
		timeLabel.TextXAlignment = Enum.TextXAlignment.Right
		timeLabel.AnchorPoint = Vector2.new(1, 0)
		timeLabel.Position = UDim2.new(1, 0, 0, 0)
		timeLabel.Size = UDim2.fromOffset(60, ROW_H)
		timeLabel.ZIndex = Z.Content + 3
		timeLabel.Parent = row

		return row
	end

	local function renderRows(items)
		clearRows()
		emptyLabel.Visible = #items == 0

		for i, item in ipairs(items) do
			if i > limit then break end
			table.insert(rowFrames, buildRow(i, item))
		end
	end

	renderRows({})

	if not service then
		return { Instance = container }
	end

	local function maskName(letters, stars)
		local name = LocalPlayer.Name or ""
		return name:sub(1, letters) .. stars
	end

	jan:Add(revealBtn.MouseButton1Click:Connect(function()
		revealMe = not revealMe
		revealIcon.Image = ResolveIcon(revealMe and "eye" or "eye-off")
		NullUI:Notify({
			Title = "Leaderboard",
			Text  = revealMe
				and "Your avatar and more of your name will show on the leaderboard."
				or "Back to anonymous -- only 2 letters of your name will show.",
			Type  = "info",
			Duration = 3,
		})
	end))

	local alive = true
	jan:Add(function() alive = false end)

	task.spawn(function()
		while alive and container.Parent do
			local payload = revealMe
				and { UserId = LocalPlayer.UserId, NamePreview = maskName(4, "*******") }
				or { UserId = 0, NamePreview = maskName(2, "********") }
			service:Heartbeat(payload)

			local items, err = service:GetLeaderboard(limit)
			if alive and container.Parent and items then
				for _, item in ipairs(items) do
					item.IsYou = item.Identity == service.Identity
				end
				renderRows(items)
			end
			task.wait(interval)
		end
	end)

	return { Instance = container }
end

function Tab:AddGradientCard(opts)
	opts = opts or {}
	local title = opts.Title or "Card"
	local hasDesc = opts.Description and opts.Description ~= ""
	local colorA = opts.ColorA or NullUI.Theme.Surface
	local colorB = opts.ColorB or NullUI.Theme.Background
	local height = hasDesc and 56 or 44

	local card = Instance.new("Frame")
	card.Name = title .. "GradientCard"
	card.BackgroundColor3 = Color3.new(1,1,1)
	card.BorderSizePixel = 0
	card.Size = UDim2.new(1, 0, 0, height)
	card.ZIndex = Z.Content
	card.Parent = self._page
	Corner(card, NullUI.Theme.CornerRadiusSm)

	local gradient = Instance.new("UIGradient")
	BindTheme(gradient, "Color", function(theme) return ColorSequence.new(opts.ColorA or theme.Surface, opts.ColorB or theme.Background) end)
	gradient.Rotation = 100
	gradient.Parent = card

	self._window:_RegisterSearchable(self, title, card, opts.Icon)

	local PAD = 14
	local rightReserve = opts.Callback and 32 or PAD

	local titleLabel = Instance.new("TextLabel")
	titleLabel.BackgroundTransparency = 1
	titleLabel.FontFace = NullUI.Theme.Font
	titleLabel.Text = title
	BindTheme(titleLabel, "TextColor3", "Text")
	titleLabel.TextSize = 14
	titleLabel.TextXAlignment = Enum.TextXAlignment.Left
	titleLabel.TextTruncate = Enum.TextTruncate.AtEnd
	titleLabel.Position = UDim2.fromOffset(PAD, hasDesc and 9 or 0)
	titleLabel.Size = UDim2.new(1, -(PAD + rightReserve), 0, 18)
	titleLabel.ZIndex = Z.Content + 1
	titleLabel.Parent = card

	if hasDesc then
		local descLabel = Instance.new("TextLabel")
		descLabel.BackgroundTransparency = 1
		descLabel.FontFace = NullUI.Theme.FontRegular
		descLabel.Text = opts.Description
		BindTheme(descLabel, "TextColor3", "Text")
		descLabel.TextTransparency = 0.3
		descLabel.TextSize = 12
		descLabel.TextXAlignment = Enum.TextXAlignment.Left
		descLabel.TextTruncate = Enum.TextTruncate.AtEnd
		descLabel.Position = UDim2.fromOffset(PAD, 29)
		descLabel.Size = UDim2.new(1, -(PAD + rightReserve), 0, 14)
		descLabel.ZIndex = Z.Content + 1
		descLabel.Parent = card
	end

	if opts.Callback then
		local chev = Instance.new("ImageLabel")
		chev.BackgroundTransparency = 1
		chev.Image = ResolveIcon("chevron-right")
		BindTheme(chev, "ImageColor3", "Text")
		chev.ImageTransparency = 0.2
		chev.Size = UDim2.fromOffset(14, 14)
		chev.AnchorPoint = Vector2.new(1, 0.5)
		chev.Position = UDim2.new(1, -14, 0.5, 0)
		chev.ZIndex = Z.Content + 1
		chev.Parent = card

		local veil = Instance.new("Frame")
		veil.Name = "HoverVeil"
		BindTheme(veil, "BackgroundColor3", "Card")
		veil.BackgroundTransparency = 1
		veil.BorderSizePixel = 0
		veil.Size = UDim2.fromScale(1, 1)
		veil.ZIndex = Z.Content + 2
		veil.Parent = card
		Corner(veil, NullUI.Theme.CornerRadiusSm)

		local click = Instance.new("TextButton")
		click.Text = ""
		click.AutoButtonColor = false
		click.BackgroundTransparency = 1
		click.Size = UDim2.fromScale(1, 1)
		click.ZIndex = Z.Content + 3
		click.Parent = card

		click.MouseEnter:Connect(function()
			Tween(veil, { BackgroundTransparency = 0.9 }, 0.15)
			Tween(chev, { Position = UDim2.new(1, -10, 0.5, 0) }, 0.15)
		end)
		click.MouseLeave:Connect(function()
			Tween(veil, { BackgroundTransparency = 1 }, 0.15)
			Tween(chev, { Position = UDim2.new(1, -14, 0.5, 0) }, 0.15)
		end)
		click.MouseButton1Click:Connect(function()
			Tween(veil, { BackgroundTransparency = 0.8 }, 0.08)
			task.delay(0.08, function()
				if veil.Parent then Tween(veil, { BackgroundTransparency = 0.9 }, 0.15) end
			end)
			SpawnCallback(opts.Callback)
		end)
	end

	return { Instance = card, Destroy = function() card:Destroy() end }
end

function Tab:AddToggle(opts)
	opts = opts or {}
	local state = opts.Default == true
	local hasDesc = opts.Description and opts.Description ~= ""
	local height = hasDesc and 56 or 44
	local card = BaseCard(self._page, height)

	local textX = AddLeadingIcon(card, opts.Icon, height)
	AddTitleDesc(card, textX, 66, opts.Text or "Toggle", opts.Description, height)
	self._window:_RegisterSearchable(self, opts.Text or "Toggle", card, opts.Icon)

	local switchBg = Instance.new("Frame")
	switchBg.Name = "ToggleSwitch"
	switchBg.AnchorPoint = Vector2.new(1, 0.5)
	switchBg.Position = UDim2.new(1, -14, 0.5, 0)
	switchBg.Size = UDim2.fromOffset(37, 20)
	BindTheme(switchBg, "BackgroundColor3", state and "ToggleOn" or "ToggleOff")
	switchBg.BackgroundTransparency = state and 0 or 0.32
	switchBg.BorderSizePixel = 0
	switchBg.ZIndex = Z.Content + 1
	switchBg.Parent = card
	Corner(switchBg, 10)

	-- The disabled state stays translucent so the window background remains visible
	-- through the control instead of turning into a flat gray pill.
	local switchStroke = Stroke(
		switchBg,
		NullUI.Theme.Border,
		1,
		state and 0.88 or 0.72
	)

	BindTheme(switchStroke, "Color", "Border")
	local switchGradient = Instance.new("UIGradient")
	switchGradient.Rotation = 90
	switchGradient.Color = ColorSequence.new({
		ColorSequenceKeypoint.new(0, Color3.fromRGB(255, 255, 255)),
		ColorSequenceKeypoint.new(1, Color3.fromRGB(235, 235, 235)),
	})
	switchGradient.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, state and 0 or 0.76),
		NumberSequenceKeypoint.new(1, state and 0 or 0.94),
	})
	switchGradient.Parent = switchBg

	local switchScale = Instance.new("UIScale")
	switchScale.Scale = 1
	switchScale.Parent = switchBg

	local knob = Instance.new("Frame")
	knob.Size = UDim2.fromOffset(14, 14)
	knob.Position = state and UDim2.new(1, -17, 0.5, 0) or UDim2.new(0, 3, 0.5, 0)
	knob.AnchorPoint = Vector2.new(0, 0.5)
	BindTheme(knob, "BackgroundColor3", state and "ToggleKnobOn" or "ToggleKnob")
	knob.BackgroundTransparency = state and 0 or 0.06
	knob.BorderSizePixel = 0
	knob.ZIndex = Z.Content + 2
	knob.Parent = switchBg
	Corner(knob, 7)

	local click = Instance.new("TextButton")
	click.Text = ""
	click.AutoButtonColor = false
	click.BackgroundTransparency = 1
	click.Size = UDim2.fromScale(1, 1)
	click.ZIndex = Z.Content + 3
	click.Parent = card

	local function render()
  BindTheme(knob, "BackgroundColor3", state and "ToggleKnobOn" or "ToggleKnob")
  BindTheme(switchBg, "BackgroundColor3", state and "ToggleOn" or "ToggleOff")
		local anim = 0.28
		local style, dir = Enum.EasingStyle.Quint, Enum.EasingDirection.InOut
		Tween(switchBg, {
			BackgroundColor3 = state and ThemeValue("ToggleOn") or ThemeValue("ToggleOff"),
			BackgroundTransparency = state and 0 or 0.32,
		}, anim, style, dir)
		Tween(switchStroke, {
			Color = ThemeValue("Border"),
			Transparency = state and 0.88 or 0.72,
		}, anim, style, dir)
		switchGradient.Transparency = NumberSequence.new({
			NumberSequenceKeypoint.new(0, state and 0 or 0.76),
			NumberSequenceKeypoint.new(1, state and 0 or 0.94),
		})
		Tween(knob, {
			BackgroundColor3 = state and ThemeValue("ToggleKnobOn") or ThemeValue("ToggleKnob"),
			BackgroundTransparency = state and 0 or 0.06,
			Position = state and UDim2.new(1, -17, 0.5, 0) or UDim2.new(0, 3, 0.5, 0),
		}, anim, style, dir)
	end

	local signal = MakeSignal()
	local function fireChanged(newState)
		if opts.Callback then SpawnCallback(opts.Callback, newState) end
		signal.Fire(newState)
	end

	local locked = opts.Locked == true
	click.MouseButton1Click:Connect(function()
		if locked then return end
		Tween(switchScale, { Scale = 0.91 }, 0.08, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
		task.delay(0.08, function()
			if switchScale.Parent then
				Tween(switchScale, { Scale = 1 }, 0.2, Enum.EasingStyle.Back, Enum.EasingDirection.Out)
			end
		end)
		state = not state
		render()
		fireChanged(state)
	end)

	card.MouseEnter:Connect(function()
		if not locked then
			Tween(card, { BackgroundTransparency = 0.93 }, 0.15)
			if not state then
				Tween(switchStroke, { Transparency = 0.55 }, 0.15)
				Tween(switchBg, { BackgroundTransparency = 0.24 }, 0.15)
			end
		end
	end)
	card.MouseLeave:Connect(function()
		Tween(card, { BackgroundTransparency = 0.94 }, 0.15)
		if not state then
			Tween(switchStroke, { Transparency = 0.72 }, 0.15)
			Tween(switchBg, { BackgroundTransparency = 0.32 }, 0.15)
		end
	end)

	return RegisterFlag(opts, {
		Instance = card,
		Set = function(_, value, silent)
			state = value == true
			render()
			if not silent then fireChanged(state) end
		end,
		Get = function() return state end,
		SetLocked = function(_, v)
			locked = v == true
			card.BackgroundTransparency = locked and 0.98 or 0.94
		end,
		OnChanged = function(_, fn) return signal.Connect(fn) end,
		Destroy = function() signal.Clear(); card:Destroy() end,
	}, "Toggle")
end

function Tab:AddCheckbox(opts)
	opts = opts or {}
	local state = opts.Default == true
	local hasDesc = opts.Description and opts.Description ~= ""
	local height = hasDesc and 56 or 44
	local card = BaseCard(self._page, height)

	local textX = AddLeadingIcon(card, opts.Icon, height)
	AddTitleDesc(card, textX, 66, opts.Text or "Checkbox", opts.Description, height)
	self._window:_RegisterSearchable(self, opts.Text or "Checkbox", card, opts.Icon)

	local box = Instance.new("Frame")
	box.Name = "Checkbox"
	box.AnchorPoint = Vector2.new(1, 0.5)
	box.Position = UDim2.new(1, -14, 0.5, 0)
	box.Size = UDim2.fromOffset(18, 18)
	BindTheme(box, "BackgroundColor3", state and "Accent" or "Card")
	box.BackgroundTransparency = state and 0 or 0.9
	box.BorderSizePixel = 0
	box.ZIndex = Z.Content + 1
	box.Parent = card
	Corner(box, 5)

	local boxStroke = Stroke(box, NullUI.Theme.Border, 1, state and 0.35 or 0.68)
	BindTheme(boxStroke, "Color", "Border")

	local checkScale = Instance.new("UIScale")
	checkScale.Scale = 1
	checkScale.Parent = box

	local checkIcon = Instance.new("ImageLabel")
	checkIcon.Name = "CheckIcon"
	checkIcon.BackgroundTransparency = 1
	checkIcon.Image = ResolveIcon("check")
	BindTheme(checkIcon, "ImageColor3", "OnAccent")
	checkIcon.ImageTransparency = state and 0 or 1
	checkIcon.Size = UDim2.fromOffset(12, 12)
	checkIcon.AnchorPoint = Vector2.new(0.5, 0.5)
	checkIcon.Position = UDim2.fromScale(0.5, 0.5)
	checkIcon.ZIndex = Z.Content + 2
	checkIcon.Parent = box

	local click = Instance.new("TextButton")
	click.Name = "CheckboxHitBox"
	click.Text = ""
	click.AutoButtonColor = false
	click.BackgroundTransparency = 1
	click.Size = UDim2.fromScale(1, 1)
	click.ZIndex = Z.Content + 3
	click.Parent = card

	local function render(animated)
		local boxColor = state and "Accent" or "Card"
		local transparency = state and 0 or 0.9
		local strokeTransparency = state and 0.35 or 0.68
		BindTheme(box, "BackgroundColor3", boxColor)
		BindTheme(boxStroke, "Color", "Border")
		BindTheme(checkIcon, "ImageColor3", "OnAccent")
		if animated == false then
			box.BackgroundTransparency = transparency
			boxStroke.Transparency = strokeTransparency
			checkIcon.ImageTransparency = state and 0 or 1
			checkScale.Scale = 1
			return
		end
		Tween(box, {
			BackgroundColor3 = ThemeValue(boxColor),
			BackgroundTransparency = transparency,
		}, 0.18, Enum.EasingStyle.Quint, Enum.EasingDirection.Out)
		Tween(boxStroke, { Transparency = strokeTransparency }, 0.18)
		Tween(checkIcon, { ImageTransparency = state and 0 or 1 }, 0.14)
		Tween(checkScale, { Scale = state and 1 or 0.92 }, 0.1, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
		if not state then
			task.delay(0.1, function()
				if checkScale.Parent then Tween(checkScale, { Scale = 1 }, 0.16, Enum.EasingStyle.Back, Enum.EasingDirection.Out) end
			end)
		end
	end

	local signal = MakeSignal()
	local function fireChanged(newState)
		if opts.Callback then SpawnCallback(opts.Callback, newState) end
		signal.Fire(newState)
	end

	local locked = opts.Locked == true
	click.MouseButton1Click:Connect(function()
		if locked then return end
		state = not state
		render(true)
		fireChanged(state)
	end)

	card.MouseEnter:Connect(function()
		if locked then return end
		Tween(card, { BackgroundTransparency = 0.93 }, 0.15)
		if not state then
			Tween(box, { BackgroundTransparency = 0.82 }, 0.15)
			Tween(boxStroke, { Transparency = 0.42 }, 0.15)
		end
	end)
	card.MouseLeave:Connect(function()
		Tween(card, { BackgroundTransparency = 0.94 }, 0.15)
		if not state then
			Tween(box, { BackgroundTransparency = 0.9 }, 0.15)
			Tween(boxStroke, { Transparency = 0.68 }, 0.15)
		end
	end)

	return RegisterFlag(opts, {
		Instance = card,
		Set = function(_, value, silent)
			state = value == true
			render(true)
			if not silent then fireChanged(state) end
		end,
		Get = function() return state end,
		SetLocked = function(_, value)
			locked = value == true
			card.BackgroundTransparency = locked and 0.98 or 0.94
		end,
		OnChanged = function(_, fn) return signal.Connect(fn) end,
		Destroy = function() signal.Clear(); card:Destroy() end,
	}, "Checkbox")
end

local ActiveSliderOwner = nil

function Tab:AddSlider(opts)
	opts = opts or {}
	local min = tonumber(opts.Min) or 0
	local max = tonumber(opts.Max) or 100
	if max < min then min, max = max, min end
	local increment = tonumber(opts.Increment) or 1
	local value = math.clamp(tonumber(opts.Default) or min, min, max)

	local hasDesc = opts.Description and opts.Description ~= ""
	local jan = self._janitor

	local card = BaseCard(self._page, hasDesc and 76 or 56)
	local textX = AddLeadingIcon(card, opts.Icon, 24)
	local leadingIcon = card:FindFirstChild("LeadingIcon")
	if leadingIcon then
		leadingIcon.AnchorPoint = Vector2.new(0, 0)
		leadingIcon.Position = UDim2.fromOffset(14, 9)
	end

	local label = Instance.new("TextLabel")
	label.BackgroundTransparency = 1
	label.FontFace = NullUI.Theme.Font
	label.Text = opts.Text or "Slider"
	BindTheme(label, "TextColor3", "Text")
	label.TextSize = 14
	label.TextXAlignment = Enum.TextXAlignment.Left
	label.TextTruncate = Enum.TextTruncate.AtEnd
	label.Position = UDim2.fromOffset(textX, 8)
	label.Size = UDim2.new(1, -(textX + 76), 0, 18)
	label.ZIndex = Z.Content + 1
	label.Parent = card
	self._window:_RegisterSearchable(self, opts.Text or "Slider", card, opts.Icon)

	local descLabel
	if hasDesc then
		descLabel = Instance.new("TextLabel")
		descLabel.BackgroundTransparency = 1
		descLabel.FontFace = NullUI.Theme.FontRegular
		descLabel.Text = opts.Description
		BindTheme(descLabel, "TextColor3", "TextDim")
		descLabel.TextSize = 12
		descLabel.TextWrapped = true
		descLabel.TextXAlignment = Enum.TextXAlignment.Left
		descLabel.TextYAlignment = Enum.TextYAlignment.Top
		descLabel.AutomaticSize = Enum.AutomaticSize.Y
		descLabel.Position = UDim2.fromOffset(textX, 26)
		descLabel.Size = UDim2.new(1, -(textX + 14), 0, 14)
		descLabel.ZIndex = Z.Content + 1
		descLabel.Parent = card
	end

	local valueLabel = Instance.new("TextLabel")
	valueLabel.BackgroundTransparency = 1
	valueLabel.FontFace = NullUI.Theme.FontRegular
	valueLabel.Text = FormatNumber(value) .. (opts.Suffix or "")
	BindTheme(valueLabel, "TextColor3", "TextDim")
	valueLabel.TextSize = 13
	valueLabel.TextXAlignment = Enum.TextXAlignment.Right
	valueLabel.AnchorPoint = Vector2.new(1, 0)
	valueLabel.Position = UDim2.new(1, -14, 0, 8)
	valueLabel.Size = UDim2.fromOffset(62, 18)
	valueLabel.ZIndex = Z.Content + 1
	valueLabel.Parent = card

	local track = Instance.new("Frame")
	track.Position = UDim2.new(0, 14, 1, -20)
	track.Size = UDim2.new(1, -28, 0, 6)
	-- Nearly transparent white overlay: no gray tint, so the window background
	-- remains visible through the unfilled portion of the slider.
	BindTheme(track, "BackgroundColor3", "Card")
	track.BackgroundTransparency = 0.91
	track.BorderSizePixel = 0
	track.ZIndex = Z.Content + 1
	track.Parent = card
	Corner(track, 3)

	local fill = Instance.new("Frame")
	BindTheme(fill, "BackgroundColor3", "SliderFill")
	fill.BackgroundTransparency = 0
	fill.BorderSizePixel = 0
	fill.Size = UDim2.new(SafeAlpha(value, min, max), 0, 1, 0)
	fill.ZIndex = Z.Content + 2
	fill.Parent = track
	Corner(fill, 3)

	local knob = Instance.new("Frame")
	knob.AnchorPoint = Vector2.new(0.5, 0.5)
	knob.Position = UDim2.new(SafeAlpha(value, min, max), 0, 0.5, 0)
	knob.Size = UDim2.fromOffset(12, 12)
	BindTheme(knob, "BackgroundColor3", "SliderKnob")
	knob.BackgroundTransparency = 0
	knob.BorderSizePixel = 0
	knob.ZIndex = Z.Content + 3
	knob.Parent = track
	Corner(knob, 6)
	BindTheme(Stroke(knob, NullUI.Theme.Background, 1, 0), "Color", "Background")

	if hasDesc then
		local lastW = -1
		local function relayout()
			local w = card.AbsoluteSize.X / GetUIScale()
			if w <= 0 or math.abs(w - lastW) < 1 then return end
			lastW = w
			local _, h = MeasureText(opts.Description, 12, math.max(w - textX - 14, 40))
			card.Size = UDim2.new(1, 0, 0, math.max(76, 26 + h + 8 + 20))
		end
		BindWidthLayout(card, relayout)
		task.defer(relayout)
	end

	local function setVisual(alpha, animated, duration)
		if animated then
			Tween(fill, { Size = UDim2.new(alpha, 0, 1, 0) }, duration or 0.16)
			Tween(knob, { Position = UDim2.new(alpha, 0, 0.5, 0) }, duration or 0.16)
		else
			fill.Size = UDim2.new(alpha, 0, 1, 0)
			knob.Position = UDim2.new(alpha, 0, 0.5, 0)
		end
	end

	local targetAlpha = SafeAlpha(value, min, max)
	local visualAlpha = targetAlpha

	local signal = MakeSignal()
	local function fireChanged(v)
		if opts.Callback then SpawnCallback(opts.Callback, v) end
		signal.Fire(v)
	end

	local function setValueLabel()
		valueLabel.Text = FormatNumber(value) .. (opts.Suffix or "")
	end

	local function moveTo(newValue, animated)
		value = math.clamp(newValue, min, max)
		local alpha = SafeAlpha(value, min, max)
		targetAlpha = alpha
		visualAlpha = alpha
		setValueLabel()
		setVisual(alpha, animated ~= false, 0.18)
	end

	local dragging = false
	local sliderInput = nil
	local sliderOwner = {}
	local followConn = nil

	local function updateFromX(xPos)
		if track.AbsoluteSize.X <= 0 then return end
		targetAlpha = math.clamp((xPos - track.AbsolutePosition.X) / track.AbsoluteSize.X, 0, 1)
		local raw = min + targetAlpha * (max - min)
		local newValue = SnapToIncrement(raw, min, max, increment)
		if newValue ~= value then
			value = newValue
			setValueLabel()
			fireChanged(value)
		end
	end

	local SLIDER_SMOOTH = 22

	local function stopFollow()
		if followConn then
			followConn:Disconnect()
			followConn = nil
		end
	end

	local function releaseSlider()
		if ActiveSliderOwner == sliderOwner then ActiveSliderOwner = nil end
		dragging = false
		sliderInput = nil
		stopFollow()
	end
	jan:Add(releaseSlider)
	jan:Add(card.Destroying:Connect(releaseSlider))
	jan:Add(UserInputService.WindowFocusReleased:Connect(releaseSlider))

	local hitBox = Instance.new("TextButton")
	hitBox.Name = "SliderHitBox"
	hitBox.Text = ""
	hitBox.AutoButtonColor = false
	hitBox.BackgroundTransparency = 1
	hitBox.AnchorPoint = Vector2.new(0.5, 0.5)
	hitBox.Position = UDim2.fromScale(0.5, 0.5)
	hitBox.Size = UDim2.new(1, 8, 0, 26)
	hitBox.ZIndex = Z.Content + 4
	hitBox.Parent = track

	jan:Add(hitBox.InputBegan:Connect(function(input)
		if input.UserInputType ~= Enum.UserInputType.MouseButton1
			and input.UserInputType ~= Enum.UserInputType.Touch then
			return
		end
		if dragging or ActiveSliderOwner ~= nil then return end
		ActiveSliderOwner = sliderOwner
		dragging = true
		sliderInput = input
		updateFromX(input.Position.X)

		stopFollow()
		followConn = RunService.RenderStepped:Connect(function(dt)
			if not track.Parent then stopFollow() return end
			local a = 1 - math.exp(-SLIDER_SMOOTH * dt)
			visualAlpha = visualAlpha + (targetAlpha - visualAlpha) * a
			if math.abs(targetAlpha - visualAlpha) < 0.001 then
				visualAlpha = targetAlpha
			end
			setVisual(visualAlpha, false)
		end)
		jan:Add(followConn)
	end))

	jan:Add(UserInputService.InputChanged:Connect(function(input)
		if not dragging or ActiveSliderOwner ~= sliderOwner then return end
		if input == sliderInput
			or (sliderInput and sliderInput.UserInputType == Enum.UserInputType.MouseButton1
				and input.UserInputType == Enum.UserInputType.MouseMovement) then
			updateFromX(input.Position.X)
		end
	end))

	jan:Add(UserInputService.InputEnded:Connect(function(input)
		if not dragging or ActiveSliderOwner ~= sliderOwner then return end
		if input ~= sliderInput
			and not (sliderInput and sliderInput.UserInputType == Enum.UserInputType.MouseButton1
				and input.UserInputType == Enum.UserInputType.MouseButton1) then
			return
		end
		releaseSlider()
		targetAlpha = SafeAlpha(value, min, max)
		visualAlpha = targetAlpha
		setVisual(targetAlpha, true, 0.12)
	end))

	return RegisterFlag(opts, {
		Instance = card,
		Set = function(_, v, silent)
			moveTo(SnapToIncrement(tonumber(v) or min, min, max, increment), true)
			if not silent then fireChanged(value) end
		end,
		Get = function() return value end,
		SetRange = function(_, newMin, newMax)
			min, max = newMin, newMax
			moveTo(math.clamp(value, min, max), true)
		end,
		OnChanged = function(_, fn) return signal.Connect(fn) end,
		Destroy = function() stopFollow(); signal.Clear(); card:Destroy() end,
	}, "Slider")
end

local function ComputePopupPosition(window, card, w, h)
	local s = GetUIScale()
	local realW, realH = w * s, h * s

	local view = ViewportSize()
	local winPos = window.AbsolutePosition
	local winSize = window.AbsoluteSize
	local cardPos = card.AbsolutePosition

	local px = winPos.X + winSize.X + 12
	if px + realW > view.X - 8 then
		px = winPos.X - realW - 12
	end
	px = SafeClamp(px, 8, view.X - realW - 8)

	local py = cardPos.Y - realH - 8
	py = SafeClamp(py, winPos.Y + 8, winPos.Y + winSize.Y - realH - 8)
	py = SafeClamp(py, 8, view.Y - realH - 8)

	return math.round(px / s), math.round(py / s)
end

local function FollowPopup(window, card, width, height, getPopup)
	return ObserveProperties({
		{window, "AbsolutePosition", "AbsoluteSize"},
		{card, "AbsolutePosition", "AbsoluteSize"},
		{NullUI._Root, "AbsoluteSize"},
		{GlobalScale, "Scale"},
	}, function()
		local popup = getPopup()
		if not popup or not popup.Parent or not card.Parent then return end
		local x, y = ComputePopupPosition(window, card, width, height)
		popup.Position = UDim2.fromOffset(x, y)
	end)
end

function Tab:AddDropdown(opts)
	opts = opts or {}
	local options = opts.Options or {}
	local isMulti = opts.MultiSelect == true
	local hasDesc = opts.Description and opts.Description ~= ""
	local height = hasDesc and 56 or 44
	local jan = self._janitor

	local selected
	if isMulti then
		selected = {}
		if type(opts.Default) == "table" then
			for _, v in ipairs(opts.Default) do selected[v] = true end
		end
	else
		selected = opts.Default or options[1]
	end

	local signal = MakeSignal()
	local function fireChanged(newValue)
		if opts.Callback then SpawnCallback(opts.Callback, newValue) end
		signal.Fire(newValue)
	end

	local function getSelectedList()
		local list = {}
		for _, name in ipairs(options) do
			if isMulti and selected[name] then table.insert(list, name) end
		end
		return list
	end

	local function isOptionSelected(name)
		if isMulti then return selected[name] == true end
		return name == selected
	end

	local function formatValue()
		if isMulti then
			local list = getSelectedList()
			if #list == 0 then return "None" end
			if #list == 1 then return list[1] end
			return #list .. " selected"
		end
		return tostring(selected or "None")
	end

	local card = BaseCard(self._page, height)
	local textX = AddLeadingIcon(card, opts.Icon, height)

	AddTitleDesc(card, textX, 166, opts.Text or "Dropdown", opts.Description, height)
	self._window:_RegisterSearchable(self, opts.Text or "Dropdown", card, opts.Icon)

	local valueLabel = Instance.new("TextLabel")
	valueLabel.BackgroundTransparency = 1
	valueLabel.FontFace = NullUI.Theme.FontRegular
	valueLabel.Text = formatValue()
	BindTheme(valueLabel, "TextColor3", "TextDim")
	valueLabel.TextSize = 13
	valueLabel.TextTruncate = Enum.TextTruncate.AtEnd
	valueLabel.TextXAlignment = Enum.TextXAlignment.Right
	valueLabel.AnchorPoint = Vector2.new(1, 0.5)
	valueLabel.Position = UDim2.new(1, -34, 0.5, 0)
	valueLabel.Size = UDim2.fromOffset(120, height)
	valueLabel.ZIndex = Z.Content + 1
	valueLabel.Parent = card

	local chevron = Instance.new("ImageLabel")
	chevron.BackgroundTransparency = 1
	chevron.Image = ResolveIcon("chevron-down")
	BindTheme(chevron, "ImageColor3", "TextDim")
	chevron.Size = UDim2.fromOffset(14, 14)
	chevron.AnchorPoint = Vector2.new(1, 0.5)
	chevron.Position = UDim2.new(1, -14, 0.5, 0)
	chevron.ZIndex = Z.Content + 1
	chevron.Parent = card

	local click = Instance.new("TextButton")
	click.Text = ""
	click.AutoButtonColor = false
	click.BackgroundTransparency = 1
	click.Size = UDim2.fromScale(1, 1)
	click.ZIndex = Z.Content + 3
	click.Parent = card

	local popupOpen = false
	local popupFrame, popupBackdrop, followConn, scrollConn
	local optionButtons = {}
 local popupAcrylic, countLabel

	local function closePopup()
		if not popupOpen then return end
		popupOpen = false
		RegisterPopupClose(closePopup)
  if popupAcrylic then popupAcrylic:Destroy(); popupAcrylic = nil end
  countLabel = nil
		Tween(chevron, { Rotation = 0 }, 0.15)

		if followConn then followConn:Disconnect(); followConn = nil end
		if scrollConn then scrollConn:Disconnect(); scrollConn = nil end
		table.clear(optionButtons)

		if popupBackdrop then popupBackdrop:Destroy(); popupBackdrop = nil end

		if popupFrame then
			local pf = popupFrame
			popupFrame = nil
			Tween(pf, { Size = UDim2.new(0, pf.Size.X.Offset, 0, 0) }, 0.4,
				Enum.EasingStyle.Quint, Enum.EasingDirection.In)
			Tween(pf, { BackgroundTransparency = 1 }, 0.34, Enum.EasingStyle.Quint, Enum.EasingDirection.In)
			task.delay(0.4, function() if pf then pf:Destroy() end end)
		end
	end

	local function refreshOptionVisual(name)
		local entry = optionButtons[name]
		if not entry then return end
		local sel = isOptionSelected(name)
		Tween(entry.button, { BackgroundTransparency = sel and 0.82 or 0.96 }, 0.14)
		Tween(entry.label, { TextColor3 = sel and ThemeValue("Text") or ThemeValue("TextDim") }, 0.14)
		if entry.check then
			Tween(entry.check, {
				BackgroundColor3 = ThemeValue(sel and "Accent" or "Surface"),
				BackgroundTransparency = sel and 0 or 0.28,
			}, 0.16, Enum.EasingStyle.Quint, Enum.EasingDirection.Out)
		end
		if entry.checkStroke then
			Tween(entry.checkStroke, {
				Color = ThemeValue(sel and "Accent" or "Border"),
				Transparency = sel and 0.1 or 0.38,
			}, 0.16)
		end
		if entry.checkIcon then
			Tween(entry.checkIcon, { ImageTransparency = sel and 0 or 1 }, 0.12)
		end
		if entry.checkScale then
			Tween(entry.checkScale, { Scale = sel and 1 or 0.9 }, 0.12, Enum.EasingStyle.Back, Enum.EasingDirection.Out)
		end
	end

	local function openPopup()
		if popupOpen then return end
		popupOpen = true
		RegisterPopupOpen(closePopup)
		Tween(chevron, { Rotation = 180 }, 0.15)

		local root = NullUI._Root
		local mainWindow = self._window and self._window._gui or root

		local rowH = 38
  local popupW = 380
  local targetHeight = math.clamp(130 + math.max(1, #options) * 44 + (isMulti and 42 or 0), 190, 410)

		popupBackdrop = MakePopupBackdrop(closePopup)

		popupFrame = Instance.new("Frame")
		popupFrame.ClipsDescendants = true
		popupFrame.Name = "DropdownPopup"
		popupFrame.Active = true
		BindTheme(popupFrame, "BackgroundColor3", "Background")
		popupFrame.BackgroundTransparency = 0
		popupFrame.BorderSizePixel = 0
		popupFrame.ZIndex = Z.Popup
		popupFrame.Size = UDim2.new(0, popupW, 0, 0)
		popupFrame.Parent = root
  popupAcrylic = CreateWindowAcrylic(popupFrame)
		Corner(popupFrame, 10)
		local popupStroke = Stroke(popupFrame, Color3.new(1, 1, 1), 1, 0.92)


		popupFrame.AnchorPoint = Vector2.new(0.5, 0.5)
  local fit = Instance.new("UIScale")
  fit.Parent = popupFrame
  local function centerDropdown()
   if not popupFrame then return end
   local view = root.AbsoluteSize
   local safeMargin = 24
   local fitX = math.max(0.05, (view.X - safeMargin * 2) / (popupW * math.max(GetUIScale(), 0.05)))
   local fitY = math.max(0.05, (view.Y - safeMargin * 2) / (targetHeight * math.max(GetUIScale(), 0.05)))
   fit.Scale = math.min(1, fitX, fitY)
   local uiScale = math.max(GetUIScale(), 0.05)
   local halfW, halfH = popupW * uiScale * fit.Scale / 2, targetHeight * uiScale * fit.Scale / 2
   local rootOrigin = root.AbsolutePosition
   local windowCenter = mainWindow.AbsolutePosition - rootOrigin + mainWindow.AbsoluteSize / 2
   local minX, maxX = halfW + safeMargin, math.max(halfW + safeMargin, view.X - halfW - safeMargin)
   local minY, maxY = halfH + safeMargin, math.max(halfH + safeMargin, view.Y - halfH - safeMargin)
   local centerX = math.clamp(windowCenter.X, minX, maxX)
   local centerY = math.clamp(windowCenter.Y, minY, maxY)
   popupFrame.Position = UDim2.fromOffset(centerX / uiScale, centerY / uiScale)
  end
  centerDropdown()
  local title = Instance.new("TextLabel")
  title.BackgroundTransparency = 1
  title.Text = opts.Text or "Select an option"
  title.FontFace = NullUI.Theme.Font
  title.TextSize = 16
  title.TextXAlignment = Enum.TextXAlignment.Left
  title.TextTruncate = Enum.TextTruncate.AtEnd
  title.Position = UDim2.fromOffset(16, 12)
  title.Size = UDim2.new(1, -62, 0, 28)
  title.ZIndex = Z.Popup+2
  BindTheme(title, "TextColor3", "Text")
  title.Parent = popupFrame
  local close = Instance.new("ImageButton")
  close.BackgroundTransparency = 1
  close.Image = ResolveIcon("Lucide:x")
  close.Size = UDim2.fromOffset(22,22)
  close.Position = UDim2.new(1,-38,0,15)
  close.ZIndex = Z.Popup+2
  BindTheme(close, "ImageColor3", "TextDim")
  close.Parent = popupFrame
  close.Activated:Connect(closePopup)
  local search = Instance.new("TextBox")
  search.ClearTextOnFocus = false
  search.Text = ""
  search.PlaceholderText = "Search options..."
  search.FontFace = NullUI.Theme.FontRegular
  search.TextSize = 13
  search.Position = UDim2.fromOffset(16,72)
  search.Size = UDim2.new(1,-32,0,34)
  search.BackgroundTransparency = 0.2
  search.TextXAlignment = Enum.TextXAlignment.Left
  search.BorderSizePixel = 0
  search.ZIndex = Z.Popup+2
  BindTheme(search,"BackgroundColor3","Surface")
  BindTheme(search,"TextColor3","Text")
  search.Parent = popupFrame
  Corner(search,8)
  Stroke(search, NullUI.Theme.TextDim, 1, 0.8)
  local searchPad = Instance.new("UIPadding")
  searchPad.PaddingLeft = UDim.new(0, 34)
  searchPad.PaddingRight = UDim.new(0, 10)
  searchPad.Parent = search
  local lupa = Instance.new("ImageLabel")
  lupa.Name = "SearchIcon"
  lupa.BackgroundTransparency = 1
  lupa.Image = ResolveIcon("Lucide:search")
  lupa.Position = UDim2.fromOffset(26,81)
  lupa.Size = UDim2.fromOffset(16,16)
  lupa.ZIndex = Z.Popup+3
  BindTheme(lupa,"ImageColor3","TextDim")
  lupa.Parent = popupFrame
  local subtitle = Instance.new("TextLabel")
  subtitle.BackgroundTransparency = 1
  subtitle.Text = isMulti and "Choose one or more options" or "Choose an option"
  subtitle.FontFace = NullUI.Theme.FontRegular
  subtitle.TextSize = 12
  subtitle.TextXAlignment = Enum.TextXAlignment.Left
  subtitle.Position = UDim2.fromOffset(16,40)
  subtitle.Size = UDim2.new(1,-32,0,20)
  subtitle.ZIndex = Z.Popup+2
  BindTheme(subtitle,"TextColor3","TextDim")
  subtitle.Parent = popupFrame
  if isMulti then
   countLabel = subtitle
   countLabel.Text = tostring(#getSelectedList()) .. " selected"
   local done = Instance.new("TextButton")
   done.Text = "Done"
   done.FontFace = NullUI.Theme.Font
   done.TextSize = 13
   done.BackgroundTransparency = 0.88
   done.BorderSizePixel = 0
   done.Position = UDim2.new(0,16,1,-44)
   done.Size = UDim2.new(1,-32,0,30)
   done.ZIndex = Z.Popup+2
   BindTheme(done,"BackgroundColor3","Accent")
   BindTheme(done,"TextColor3","Text")
   done.Parent = popupFrame
   Corner(done,8)
   done.Activated:Connect(closePopup)
  end

		local optionsHolder = Instance.new("ScrollingFrame")
		optionsHolder.Name = "Options"
		optionsHolder.BackgroundTransparency = 1
		optionsHolder.BorderSizePixel = 0
		optionsHolder.Size = UDim2.new(1, -32, 1, -(124 + (isMulti and 42 or 0)))
		optionsHolder.Position = UDim2.fromOffset(16, 114)
		optionsHolder.ScrollingDirection = Enum.ScrollingDirection.Y
		optionsHolder.ScrollBarThickness = 0
		optionsHolder.AutomaticCanvasSize = Enum.AutomaticSize.Y
		optionsHolder.CanvasSize = UDim2.new(0, 0, 0, 0)
		optionsHolder.ZIndex = Z.Popup + 1
		optionsHolder.Parent = popupFrame

		local optPad = Instance.new("UIPadding")
		optPad.PaddingTop = UDim.new(0, 6)
		optPad.PaddingBottom = UDim.new(0, 6)
		optPad.PaddingLeft = UDim.new(0, 2)
		optPad.PaddingRight = UDim.new(0, 2)
		optPad.Parent = optionsHolder

		local optLayout = Instance.new("UIListLayout")
		optLayout.Padding = UDim.new(0, 6)
		optLayout.HorizontalAlignment = Enum.HorizontalAlignment.Center
		optLayout.SortOrder = Enum.SortOrder.LayoutOrder
		optLayout.Parent = optionsHolder

		AddScrollbar(optionsHolder)
		AddContentScrollThumb(optionsHolder, optLayout, popupFrame, {
			Add = function(_, conn) scrollConn = conn end,
		}, -8, 2)

		for i, optionName in ipairs(options) do
			local optBtn = Instance.new("TextButton")
			optBtn.Text = ""
			optBtn.AutoButtonColor = false
			BindTheme(optBtn, "BackgroundColor3", "Accent")
			optBtn.BackgroundTransparency = isOptionSelected(optionName) and 0.78 or 0.96
			optBtn.BorderSizePixel = 0
			-- Symmetric inner padding keeps both corners visible and clears the scroll thumb.
			optBtn.Size = UDim2.new(1, 0, 0, rowH)
			optBtn.LayoutOrder = i
			optBtn.ZIndex = Z.Popup + 2
			optBtn.Parent = optionsHolder
			Corner(optBtn, 8)
   Stroke(optBtn, NullUI.Theme.TextDim, 1, 0.9)

			local optLabel = Instance.new("TextLabel")
			optLabel.BackgroundTransparency = 1
			optLabel.FontFace = NullUI.Theme.FontRegular
			optLabel.Text = tostring(optionName)
			BindTheme(optLabel, "TextColor3", function(theme) return isOptionSelected(optionName) and theme.Text or theme.TextDim end)
			optLabel.TextSize = 13
			optLabel.TextXAlignment = Enum.TextXAlignment.Left
			optLabel.TextTruncate = Enum.TextTruncate.AtEnd
			optLabel.Position = UDim2.fromOffset(10, 0)
			optLabel.Size = UDim2.new(1, -34, 1, 0)
			optLabel.ZIndex = Z.Popup + 3
			optLabel.Parent = optBtn

			local entry = { button = optBtn, label = optLabel }

			if isMulti then
				local check = Instance.new("Frame")
				check.Name = "Check"
				check.AnchorPoint = Vector2.new(1, 0.5)
				check.Position = UDim2.new(1, -10, 0.5, 0)
				check.Size = UDim2.fromOffset(18, 18)
				BindTheme(check, "BackgroundColor3", function(theme)
					return isOptionSelected(optionName) and theme.Accent or theme.Surface
				end)
				check.BackgroundTransparency = isOptionSelected(optionName) and 0 or 0.28
				check.BorderSizePixel = 0
				check.ZIndex = Z.Popup + 3
				check.Parent = optBtn
				Corner(check, 5)
				local checkStroke = Stroke(check, NullUI.Theme.Border, 1, isOptionSelected(optionName) and 0.1 or 0.38)
				BindTheme(checkStroke, "Color", function(theme)
					return isOptionSelected(optionName) and theme.Accent or theme.Border
				end)
				local checkScale = Instance.new("UIScale")
				checkScale.Scale = 1
				checkScale.Parent = check

				local checkIcon = Instance.new("ImageLabel")
				checkIcon.Name = "Icon"
				checkIcon.BackgroundTransparency = 1
				checkIcon.Image = ResolveIcon("check")
				BindTheme(checkIcon, "ImageColor3", "OnAccent")
				checkIcon.ImageTransparency = isOptionSelected(optionName) and 0 or 1
				checkIcon.Size = UDim2.fromOffset(12, 12)
				checkIcon.AnchorPoint = Vector2.new(0.5, 0.5)
				checkIcon.Position = UDim2.fromScale(0.5, 0.5)
				checkIcon.ZIndex = Z.Popup + 4
				checkIcon.Parent = check

				entry.check = check
				entry.checkIcon = checkIcon
				entry.checkStroke = checkStroke
				entry.checkScale = checkScale
			elseif isOptionSelected(optionName) then
				local check = Instance.new("ImageLabel")
				check.Name = "SingleCheck"
				check.BackgroundTransparency = 1
				check.Image = ResolveIcon("check")
				BindTheme(check, "ImageColor3", "Text")
				check.Size = UDim2.fromOffset(14, 14)
				check.AnchorPoint = Vector2.new(1, 0.5)
				check.Position = UDim2.new(1, -10, 0.5, 0)
				check.ZIndex = Z.Popup + 3
				check.Parent = optBtn
			end

			optionButtons[optionName] = entry

			optBtn.MouseEnter:Connect(function()
				if not isOptionSelected(optionName) then
					Tween(optBtn, { BackgroundTransparency = 0.85 }, 0.1)
				end
			end)
			optBtn.MouseLeave:Connect(function()
				if not isOptionSelected(optionName) then
					Tween(optBtn, { BackgroundTransparency = 0.96 }, 0.1)
				end
			end)

			optBtn.MouseButton1Click:Connect(function()
				if isMulti then
					selected[optionName] = (not selected[optionName]) or nil
					refreshOptionVisual(optionName)
     if countLabel then countLabel.Text = tostring(#getSelectedList()) .. " selected" end
					valueLabel.Text = formatValue()
					fireChanged(getSelectedList())
				else
					selected = optionName
					valueLabel.Text = formatValue()
					fireChanged(optionName)
					closePopup()
				end
			end)
		end

  local empty = Instance.new("TextLabel")
  empty.BackgroundTransparency = 1
  empty.Text = "No matching options"
  empty.FontFace = NullUI.Theme.FontRegular
  empty.TextSize = 13
  empty.Position = UDim2.fromOffset(16,128)
  empty.Size = UDim2.new(1,-32,0,30)
  empty.ZIndex = Z.Popup+2
  empty.Visible = #options == 0
  BindTheme(empty,"TextColor3","TextDim")
  empty.Parent = popupFrame
  search:GetPropertyChangedSignal("Text"):Connect(function()
   local query = string.lower(search.Text)
   local count = 0
   for name, entry in pairs(optionButtons) do
    local visible = string.find(string.lower(tostring(name)), query, 1, true) ~= nil
    entry.button.Visible = visible
    if visible then count = count + 1 end
   end
   empty.Visible = count == 0
   optionsHolder.CanvasPosition = Vector2.new(0,0)
  end)
		Tween(popupFrame, {
			Size = UDim2.new(0, popupW, 0, targetHeight),
			BackgroundTransparency = 0,
		}, 0.44, Enum.EasingStyle.Quint, Enum.EasingDirection.Out)
		Tween(popupStroke, { Transparency = 0.85 }, 0.4, Enum.EasingStyle.Quint, Enum.EasingDirection.Out)

		followConn = RunService.RenderStepped:Connect(centerDropdown)
		jan:Add(followConn)
	end

	click.MouseButton1Click:Connect(function()
		if popupOpen then closePopup() else openPopup() end
	end)

	card.MouseEnter:Connect(function() Tween(card, { BackgroundTransparency = 0.93 }, 0.15) end)
	card.MouseLeave:Connect(function() Tween(card, { BackgroundTransparency = 0.94 }, 0.15) end)

	return RegisterFlag(opts, {
		Instance = card,
		Set = function(_, v, silent)
			if isMulti then
				selected = {}
				if type(v) == "table" then
					for _, name in ipairs(v) do selected[name] = true end
				end
			else
				selected = v
			end
			valueLabel.Text = formatValue()
			for name in pairs(optionButtons) do refreshOptionVisual(name) end
			if not silent then
				fireChanged(isMulti and getSelectedList() or selected)
			end
		end,
		Get = function()
			if isMulti then return getSelectedList() end
			return selected
		end,
		SetOptions = function(_, newOptions)
			options = newOptions or {}
			closePopup()
			valueLabel.Text = formatValue()
		end,
		Refresh = function(_, newOptions)
			options = newOptions or options
			closePopup()
			valueLabel.Text = formatValue()
		end,
		OnChanged = function(_, fn) return signal.Connect(fn) end,
		Destroy = function() closePopup(); signal.Clear(); card:Destroy() end,
	}, "Dropdown")
end

function Tab:AddTextbox(opts)
	opts = opts or {}
	local hasDesc = opts.Description and opts.Description ~= ""
	local height = hasDesc and 56 or 44
	local card = BaseCard(self._page, height)

	local textX = AddLeadingIcon(card, opts.Icon, height)

	local iconGap, rightPad, pillMinW = 29, 12, 90
	local titleReserve = pillMinW + 26

	local _, _, refreshTextLayout = AddTitleDesc(card, textX, function() return titleReserve end, opts.Text or "Textbox", opts.Description, height)
	self._window:_RegisterSearchable(self, opts.Text or "Textbox", card, opts.Icon)

	local pill, pillStroke = CreateInputPill(card, pillMinW)

	local penIcon = Instance.new("ImageLabel")
	penIcon.BackgroundTransparency = 1
	penIcon.Image = ResolveIcon("pencil")
	BindTheme(penIcon, "ImageColor3", "TextDim")
	penIcon.Size = UDim2.fromOffset(13, 13)
	penIcon.AnchorPoint = Vector2.new(0, 0.5)
	penIcon.Position = UDim2.new(0, 10, 0.5, 0)
	penIcon.ZIndex = Z.Content + 3
	penIcon.Parent = pill

	local box = Instance.new("TextBox")
	box.ClearTextOnFocus = false
	box.FontFace = NullUI.Theme.FontRegular
	box.PlaceholderText = opts.Placeholder or ""
	BindTheme(box, "PlaceholderColor3", "TextDim")
	box.Text = opts.Default or ""
	BindTheme(box, "TextColor3", "Text")
	box.TextSize = 13
	box.TextXAlignment = Enum.TextXAlignment.Left
	box.TextYAlignment = Enum.TextYAlignment.Center
	box.TextTruncate = Enum.TextTruncate.AtEnd
	box.ClipsDescendants = true
	box.BackgroundTransparency = 1
	box.Position = UDim2.fromOffset(iconGap, 0)
	box.Size = UDim2.new(1, -(iconGap + 10), 1, 0)
	box.ZIndex = Z.Content + 3
	box.Parent = pill

	local currentPillW = pillMinW

	local function resizePill(animated)
		local sample = box.Text ~= "" and box.Text or box.PlaceholderText
		local textW = MeasureText(sample, 13, 2000)
		local desiredW = iconGap + textW + rightPad

		local realCardW = card.AbsoluteSize.X > 0 and card.AbsoluteSize.X or 400
		local cardW = realCardW / GetUIScale()
		local maxW = math.max(pillMinW, math.floor(cardW * 0.5))
		local targetW = math.clamp(desiredW, pillMinW, maxW)

		if math.abs(targetW - currentPillW) < 1 then return end
		currentPillW = targetW
		titleReserve = targetW + 26
		refreshTextLayout()

		if animated == false then
			pill.Size = UDim2.fromOffset(targetW, 26)
		else
			Tween(pill, { Size = UDim2.fromOffset(targetW, 26) }, 0.16,
				Enum.EasingStyle.Quint, Enum.EasingDirection.Out)
		end
	end

	box:GetPropertyChangedSignal("Text"):Connect(function() resizePill(true) end)
	BindWidthLayout(card, function() resizePill(false) end)
	task.defer(function() resizePill(false) end)

	box.Focused:Connect(function()
		Tween(pillStroke, { Color = ThemeValue("Accent"), Transparency = 0.3 }, 0.15)
		Tween(pill, { BackgroundTransparency = 0.82 }, 0.15)
	end)

	local signal = MakeSignal()
	local function fireChanged(text, enterPressed)
		if opts.Callback then SpawnCallback(opts.Callback, text, enterPressed) end
		signal.Fire(text, enterPressed)
	end

	box.FocusLost:Connect(function(enterPressed)
		Tween(pillStroke, { Color = ThemeValue("Border"), Transparency = 0.88 }, 0.15)
		Tween(pill, { BackgroundTransparency = 0.9 }, 0.15)
		fireChanged(box.Text, enterPressed)
	end)

	return RegisterFlag(opts, {
		Instance = card,
		Set = function(_, v, silent)
			box.Text = tostring(v or "")
			resizePill()
			if not silent then fireChanged(box.Text, false) end
		end,
		Get = function() return box.Text end,
		OnChanged = function(_, fn) return signal.Connect(fn) end,
		Destroy = function() signal.Clear(); card:Destroy() end,
	}, "Textbox")
end

local function MiniField(parent, label, width, zBase)
	zBase = zBase or Z.Popup

	local holder = Instance.new("Frame")
	holder.BackgroundTransparency = 1
	holder.Size = UDim2.fromOffset(width, 36)
	holder.ZIndex = zBase + 1
	holder.Parent = parent

	local lbl = Instance.new("TextLabel")
	lbl.BackgroundTransparency = 1
	lbl.FontFace = NullUI.Theme.FontRegular
	lbl.Text = label
	BindTheme(lbl, "TextColor3", "TextDim")
	lbl.TextSize = 11
	lbl.TextXAlignment = Enum.TextXAlignment.Left
	lbl.Size = UDim2.new(1, 0, 0, 12)
	lbl.ZIndex = zBase + 2
	lbl.Parent = holder

	local field = Instance.new("Frame")
	field.Position = UDim2.fromOffset(0, 12)
	field.Size = UDim2.new(1, 0, 0, 24)
	BindTheme(field, "BackgroundColor3", "Card")
	field.BackgroundTransparency = 0.92
	field.BorderSizePixel = 0
	field.ZIndex = zBase + 2
	field.Parent = holder
	Corner(field, 7)
	local fieldStroke = Stroke(field, Color3.new(1, 1, 1), 1, 0.88)

	local box = Instance.new("TextBox")
	box.ClearTextOnFocus = false
	box.FontFace = NullUI.Theme.FontRegular
	box.Text = ""
	BindTheme(box, "TextColor3", "Text")
	box.TextSize = 13
	box.TextXAlignment = Enum.TextXAlignment.Center
	box.TextYAlignment = Enum.TextYAlignment.Center
	box.BackgroundTransparency = 1
	box.Size = UDim2.fromScale(1, 1)
	box.ZIndex = zBase + 3
	box.Parent = field

	box.Focused:Connect(function()
		Tween(fieldStroke, { Color = ThemeValue("Accent"), Transparency = 0.3 }, 0.15)
		Tween(field, { BackgroundTransparency = 0.84 }, 0.15)
	end)
	box.FocusLost:Connect(function()
		Tween(fieldStroke, { Color = ThemeValue("Border"), Transparency = 0.88 }, 0.15)
		Tween(field, { BackgroundTransparency = 0.92 }, 0.15)
	end)

	return holder, box
end

function Tab:AddColorPicker(opts)
	opts = opts or {}
	local hasDesc = opts.Description and opts.Description ~= ""
	local height = hasDesc and 56 or 44
	local jan = self._janitor

	local card = BaseCard(self._page, height)
	local textX = AddLeadingIcon(card, opts.Icon, height)
	AddTitleDesc(card, textX, 52, opts.Text or "Color", opts.Description, height)
	self._window:_RegisterSearchable(self, opts.Text or "Color", card, opts.Icon)

	local color = opts.Default or Color3.fromRGB(255, 255, 255)
	local hue, sat, val = Color3.toHSV(color)

	local swatchHolder = Instance.new("Frame")
	swatchHolder.AnchorPoint = Vector2.new(1, 0.5)
	swatchHolder.Position = UDim2.new(1, -14, 0.5, 0)
	swatchHolder.Size = UDim2.fromOffset(24, 24)
	BindTheme(swatchHolder, "BackgroundColor3", "Card")
	swatchHolder.BackgroundTransparency = 0.9
	swatchHolder.BorderSizePixel = 0
	swatchHolder.ZIndex = Z.Content + 1
	swatchHolder.Parent = card
	Corner(swatchHolder, 6)
	local swatchStroke = Stroke(swatchHolder, Color3.new(1, 1, 1), 1, 0.85)

	local swatch = Instance.new("Frame")
	swatch.AnchorPoint = Vector2.new(0.5, 0.5)
	swatch.Position = UDim2.fromScale(0.5, 0.5)
	swatch.Size = UDim2.fromOffset(16, 16)
	swatch.BackgroundColor3 = color
	swatch.BorderSizePixel = 0
	swatch.ZIndex = Z.Content + 2
	swatch.Parent = swatchHolder
	Corner(swatch, 4)

	local click = Instance.new("TextButton")
	click.Text = ""
	click.AutoButtonColor = false
	click.BackgroundTransparency = 1
	click.Size = UDim2.fromScale(1, 1)
	click.ZIndex = Z.Content + 3
	click.Parent = card

	local popupOpen = false
	local popupFrame, popupBackdrop, followConn
	local svCursor, hueCursor, svBox, hueBar, satGradient
	local hexBox, rBox, gBox, bBox
	local originalHue, originalSat, originalVal
	local draggingSV, draggingHue = false, false
	local colorInput = nil
	local dragEndedAt = 0

	local function currentColor()
		return Color3.fromHSV(hue, sat, val)
	end

	local function syncFields()
		if svCursor then svCursor.Position = UDim2.new(sat, 0, 1 - val, 0) end
		if hueCursor then hueCursor.Position = UDim2.new(0.5, 0, hue, 0) end
		if svBox then svBox.BackgroundColor3 = Color3.new(1, 1, 1) end
		if satGradient then
			satGradient.Color = ColorSequence.new(Color3.new(1, 1, 1), Color3.fromHSV(hue, 1, 1))
		end

		local c = currentColor()
		local r = math.floor(c.R * 255 + 0.5)
		local g = math.floor(c.G * 255 + 0.5)
		local b = math.floor(c.B * 255 + 0.5)
		if hexBox and not hexBox:IsFocused() then hexBox.Text = "#" .. c:ToHex():upper() end
		if rBox and not rBox:IsFocused() then rBox.Text = tostring(r) end
		if gBox and not gBox:IsFocused() then gBox.Text = tostring(g) end
		if bBox and not bBox:IsFocused() then bBox.Text = tostring(b) end
	end

	local signal = MakeSignal()
	local lastFired = nil

	local function ColorsClose(a, b)
		if a == nil or b == nil then return false end
		return math.abs(a.R - b.R) < 0.001
			and math.abs(a.G - b.G) < 0.001
			and math.abs(a.B - b.B) < 0.001
	end

	local function applyColor(fireCallback)
		local c = currentColor()
		swatch.BackgroundColor3 = c
		syncFields()
		if fireCallback then
			if not ColorsClose(c, lastFired) then
				lastFired = c
				if opts.Callback then SpawnCallback(opts.Callback, c) end
				signal.Fire(c)
			end
		end
	end

	local function closePopup()
		if not popupOpen then return end
		popupOpen = false
		draggingSV, draggingHue = false, false
		colorInput = nil
		RegisterPopupClose(closePopup)
		Tween(swatchStroke, { Color = ThemeValue("Border"), Transparency = 0.85 }, 0.15)

		if followConn then followConn:Disconnect(); followConn = nil end
		if popupBackdrop then popupBackdrop:Destroy(); popupBackdrop = nil end

		if popupFrame then
			local pf = popupFrame
			popupFrame = nil
			svCursor, hueCursor, svBox, hueBar, satGradient = nil, nil, nil, nil, nil
			hexBox, rBox, gBox, bBox = nil, nil, nil, nil
			Tween(pf, { Size = UDim2.new(0, pf.Size.X.Offset, 0, 0) }, 0.4,
				Enum.EasingStyle.Quint, Enum.EasingDirection.In)
			Tween(pf, { BackgroundTransparency = 1 }, 0.34, Enum.EasingStyle.Quint, Enum.EasingDirection.In)
			task.delay(0.4, function() if pf then pf:Destroy() end end)
		end
	end

	local function updateSV(inputPos)
		if not svBox or svBox.AbsoluteSize.X <= 0 then return end
		local rel, sz = svBox.AbsolutePosition, svBox.AbsoluteSize
		sat = math.clamp((inputPos.X - rel.X) / sz.X, 0, 1)
		val = 1 - math.clamp((inputPos.Y - rel.Y) / sz.Y, 0, 1)
		applyColor(true)
	end

	local function updateHue(inputPos)
		if not hueBar or hueBar.AbsoluteSize.X <= 0 then return end
		local rel, sz = hueBar.AbsolutePosition, hueBar.AbsoluteSize
		hue = math.clamp((inputPos.Y - rel.Y) / sz.Y, 0, 1)
		applyColor(true)
	end

	jan:Add(UserInputService.InputChanged:Connect(function(input)
		if not popupFrame then return end
		if input ~= colorInput
			and not (colorInput and colorInput.UserInputType == Enum.UserInputType.MouseButton1
				and input.UserInputType == Enum.UserInputType.MouseMovement) then
			return
		end
		if draggingSV then updateSV(input.Position) end
		if draggingHue then updateHue(input.Position) end
	end))

	jan:Add(UserInputService.InputEnded:Connect(function(input)
		if input == colorInput
			or (colorInput and colorInput.UserInputType == Enum.UserInputType.MouseButton1
				and input.UserInputType == Enum.UserInputType.MouseButton1) then
			if draggingSV or draggingHue then
				dragEndedAt = os.clock()
			end
			draggingSV, draggingHue = false, false
			colorInput = nil
		end
	end))

	local function requestCloseFromBackdrop()
		if draggingSV or draggingHue then return end
		if os.clock() - dragEndedAt < 0.2 then return end
		closePopup()
	end

	local function openPopup()
		if popupOpen then return end
		popupOpen = true
		originalHue, originalSat, originalVal = hue, sat, val
		lastFired = currentColor()
		RegisterPopupOpen(closePopup)
		Tween(swatchStroke, { Color = ThemeValue("Accent"), Transparency = 0.3 }, 0.15)

		local root = NullUI._Root
		local mainWindow = self._window and self._window._gui or root
		local popupW, popupH = 400, 306

		popupBackdrop = MakePopupBackdrop(requestCloseFromBackdrop)

		popupFrame = Instance.new("ScrollingFrame")
		popupFrame.CanvasSize = UDim2.fromOffset(0, 0)
		popupFrame.ScrollingEnabled = false
		popupFrame.ScrollingDirection = Enum.ScrollingDirection.Y
		popupFrame.ScrollBarThickness = 3
		BindTheme(popupFrame, "ScrollBarImageColor3", "TextDim")
		popupFrame.ScrollBarImageTransparency = 0.35
		popupFrame.BorderSizePixel = 0
		popupFrame.Name = "ColorPickerPopup"
		popupFrame.Active = true
		BindTheme(popupFrame, "BackgroundColor3", "Background")
		popupFrame.BackgroundTransparency = 0
		popupFrame.BorderSizePixel = 0
		popupFrame.ClipsDescendants = true
		popupFrame.ZIndex = Z.Popup
		popupFrame.Size = UDim2.new(0, popupW, 0, 0)
		popupFrame.Parent = root
		Corner(popupFrame, 10)
		local popupStroke = Stroke(popupFrame, Color3.new(1, 1, 1), 1, 0.92)
		GlassLayer(popupFrame, 10, 0.985)

		popupFrame.AnchorPoint = Vector2.new(0.5, 0.5)
  local fit = Instance.new("UIScale")
  fit.Parent = popupFrame
  local function centerPicker()
   if not popupFrame then return end
   local scale = GetUIScale()
   local view = ViewportSize()
   fit.Scale = math.min(1, math.max(0.1, (view.X - 24) / (popupW * scale)), math.max(0.1, (view.Y - 24) / (popupH * scale)))
   local pos, size = mainWindow.AbsolutePosition, mainWindow.AbsoluteSize
   local halfW, halfH = popupW * scale * fit.Scale / 2, popupH * scale * fit.Scale / 2
   local x = math.clamp(pos.X + size.X / 2, halfW + 12, math.max(halfW + 12, view.X - halfW - 12))
   local y = math.clamp(pos.Y + size.Y / 2, halfH + 12, math.max(halfH + 12, view.Y - halfH - 12))
   popupFrame.Position = UDim2.fromOffset(x / scale, y / scale)
  end
  centerPicker()

		local pad = Instance.new("UIPadding")
		pad.PaddingTop = UDim.new(0, 14)
		pad.PaddingBottom = UDim.new(0, 14)
		pad.PaddingLeft = UDim.new(0, 14)
		pad.PaddingRight = UDim.new(0, 14)
		pad.Parent = popupFrame

		local innerW = popupW - 28
  local heading = Instance.new("TextLabel")
  heading.BackgroundTransparency = 1
  heading.Text = opts.Text or "Colorpicker"
  heading.FontFace = NullUI.Theme.Font
  heading.TextSize = 17
  heading.TextXAlignment = Enum.TextXAlignment.Left
  heading.Size = UDim2.new(1, 0, 0, 24)
  heading.ZIndex = Z.Popup + 2
  BindTheme(heading, "TextColor3", "Text")
  heading.Parent = popupFrame

		svBox = Instance.new("Frame")
		svBox.Active = true
		svBox.Position = UDim2.fromOffset(0, 38)
		svBox.Size = UDim2.fromOffset(190, 178)
		svBox.BackgroundColor3 = Color3.new(1, 1, 1)
		svBox.BorderSizePixel = 0
		svBox.ClipsDescendants = true
		svBox.ZIndex = Z.Popup + 1
		svBox.Parent = popupFrame
		Corner(svBox, 8)

		satGradient = Instance.new("UIGradient")
		satGradient.Color = ColorSequence.new(Color3.new(1, 1, 1), Color3.fromHSV(hue, 1, 1))
		satGradient.Parent = svBox

		local valOverlay = Instance.new("Frame")
		valOverlay.BackgroundColor3 = Color3.new(0, 0, 0)
		valOverlay.BorderSizePixel = 0
		valOverlay.Size = UDim2.fromScale(1, 1)
		valOverlay.ZIndex = Z.Popup + 1
		valOverlay.Parent = svBox
		local valGradient = Instance.new("UIGradient")
		valGradient.Rotation = 90
		valGradient.Transparency = NumberSequence.new({
			NumberSequenceKeypoint.new(0, 1),
			NumberSequenceKeypoint.new(1, 0),
		})
		valGradient.Parent = valOverlay

		local svCursorLayer = Instance.new("Frame")
		svCursorLayer.BackgroundTransparency = 1
		svCursorLayer.BorderSizePixel = 0
		svCursorLayer.ClipsDescendants = false
		svCursorLayer.Position = svBox.Position
		svCursorLayer.Size = svBox.Size
		svCursorLayer.ZIndex = Z.Popup + 2
		svCursorLayer.Parent = popupFrame

		svCursor = Instance.new("Frame")
		svCursor.AnchorPoint = Vector2.new(0.5, 0.5)
		svCursor.Position = UDim2.new(sat, 0, 1 - val, 0)
		svCursor.Size = UDim2.fromOffset(16, 16)
		svCursor.BackgroundTransparency = 1
		svCursor.ZIndex = Z.Popup + 3
		svCursor.Parent = svCursorLayer
		Corner(svCursor, 8)
		Stroke(svCursor, Color3.new(0, 0, 0), 2, 0.15)

		local svCursorInner = Instance.new("Frame")
		svCursorInner.AnchorPoint = Vector2.new(0.5, 0.5)
		svCursorInner.Position = UDim2.fromScale(0.5, 0.5)
		svCursorInner.Size = UDim2.fromOffset(11, 11)
		svCursorInner.BackgroundTransparency = 1
		svCursorInner.ZIndex = Z.Popup + 4
		svCursorInner.Parent = svCursor
		Corner(svCursorInner, 6)
		Stroke(svCursorInner, Color3.new(1, 1, 1), 2, 0)

		hueBar = Instance.new("Frame")
		hueBar.Active = true
		hueBar.Position = UDim2.fromOffset(202, 38)
		hueBar.Size = UDim2.fromOffset(12, 178)
		hueBar.BackgroundColor3 = Color3.new(1, 1, 1)
		hueBar.BorderSizePixel = 0
		hueBar.ClipsDescendants = true
		hueBar.ZIndex = Z.Popup + 1
		hueBar.Parent = popupFrame
		Corner(hueBar, 5)

		local hueGradient = Instance.new("UIGradient")
		hueGradient.Color = ColorSequence.new({
			ColorSequenceKeypoint.new(0.000, Color3.fromHSV(0.000, 1, 1)),
			ColorSequenceKeypoint.new(0.166, Color3.fromHSV(0.166, 1, 1)),
			ColorSequenceKeypoint.new(0.333, Color3.fromHSV(0.333, 1, 1)),
			ColorSequenceKeypoint.new(0.500, Color3.fromHSV(0.500, 1, 1)),
			ColorSequenceKeypoint.new(0.666, Color3.fromHSV(0.666, 1, 1)),
			ColorSequenceKeypoint.new(0.833, Color3.fromHSV(0.833, 1, 1)),
			ColorSequenceKeypoint.new(1.000, Color3.fromHSV(1.000, 1, 1)),
		})
		hueGradient.Rotation = 90
		hueGradient.Parent = hueBar

		local hueCursorLayer = Instance.new("Frame")
		hueCursorLayer.BackgroundTransparency = 1
		hueCursorLayer.BorderSizePixel = 0
		hueCursorLayer.ClipsDescendants = false
		hueCursorLayer.Position = hueBar.Position
		hueCursorLayer.Size = hueBar.Size
		hueCursorLayer.ZIndex = Z.Popup + 2
		hueCursorLayer.Parent = popupFrame

		hueCursor = Instance.new("Frame")
		hueCursor.AnchorPoint = Vector2.new(0.5, 0.5)
		hueCursor.Position = UDim2.new(0.5, 0, hue, 0)
		hueCursor.Size = UDim2.fromOffset(12, 6)
		hueCursor.BackgroundColor3 = Color3.new(1, 1, 1)
		hueCursor.BorderSizePixel = 0
		hueCursor.ZIndex = Z.Popup + 3
		hueCursor.Parent = hueCursorLayer
		Corner(hueCursor, 3)
		Stroke(hueCursor, Color3.new(0, 0, 0), 1, 0.4)

		local hexHolder, hexRef = MiniField(popupFrame, "HEX", 140, Z.Popup)
		hexHolder.Position = UDim2.fromOffset(230, 34)
		hexBox = hexRef

		local rgbRow = Instance.new("Frame")
		rgbRow.BackgroundTransparency = 1
		rgbRow.Position = UDim2.fromOffset(230, 80)
		rgbRow.Size = UDim2.fromOffset(140, 136)
		rgbRow.ZIndex = Z.Popup + 1
		rgbRow.Parent = popupFrame

		local rHolder, rRef = MiniField(rgbRow, "Red", 140, Z.Popup)
		rHolder.Position = UDim2.fromOffset(0, 0)
		rBox = rRef

		local gHolder, gRef = MiniField(rgbRow, "Green", 140, Z.Popup)
		gHolder.Position = UDim2.fromOffset(0, 46)
		gBox = gRef

		local bHolder, bRef = MiniField(rgbRow, "Blue", 140, Z.Popup)
		bHolder.Position = UDim2.fromOffset(0, 92)
		bBox = bRef

		local btnRow = Instance.new("Frame")
		btnRow.BackgroundTransparency = 1
		btnRow.Position = UDim2.fromOffset(0, 246)
		btnRow.Size = UDim2.fromOffset(innerW, 30)
		btnRow.ZIndex = Z.Popup + 1
		btnRow.Parent = popupFrame

		local function MakeButton(text, x, w, filled)
			local btn = Instance.new("TextButton")
			btn.Position = UDim2.fromOffset(x, 0)
			btn.Size = UDim2.fromOffset(w, 30)
			btn.FontFace = NullUI.Theme.Font
			btn.Text = text
			btn.TextSize = 13
			btn.AutoButtonColor = false
			btn.BorderSizePixel = 0
			btn.ZIndex = Z.Popup + 2
			if filled then
				BindTheme(btn, "BackgroundColor3", "Accent")
				btn.BackgroundTransparency = 0
				BindTheme(btn, "TextColor3", "Background")
			else
				btn.BackgroundColor3 = Color3.new(1, 1, 1)
				btn.BackgroundTransparency = 0.92
				BindTheme(btn, "TextColor3", "Text")
			end
			btn.Parent = btnRow
			Corner(btn, 8)
			if not filled then Stroke(btn, Color3.new(1, 1, 1), 1, 0.88) end
			return btn
		end

		local halfW = (innerW - 10) / 2
		local cancelBtn = MakeButton("Cancel", 0, halfW, false)
		local doneBtn   = MakeButton("Done", halfW + 10, halfW, true)

		cancelBtn.Activated:Connect(function()
			hue, sat, val = originalHue, originalSat, originalVal
			applyColor(true)
			closePopup()
		end)
		doneBtn.Activated:Connect(closePopup)

		svBox.InputBegan:Connect(function(input)
			if input.UserInputType == Enum.UserInputType.MouseButton1
				or input.UserInputType == Enum.UserInputType.Touch then
				if draggingSV or draggingHue then return end
				draggingSV = true
				colorInput = input
				updateSV(input.Position)
			end
		end)

		hueBar.InputBegan:Connect(function(input)
			if input.UserInputType == Enum.UserInputType.MouseButton1
				or input.UserInputType == Enum.UserInputType.Touch then
				if draggingSV or draggingHue then return end
				draggingHue = true
				colorInput = input
				updateHue(input.Position)
			end
		end)

		hexBox:GetPropertyChangedSignal("Text"):Connect(function()
			local filtered = hexBox.Text:gsub("[^%x]", "")
			filtered = filtered:sub(1, 6)
			if filtered ~= hexBox.Text then hexBox.Text = filtered end
		end)

		hexBox.FocusLost:Connect(function()
			local clean = hexBox.Text:gsub("#", "")
			if #clean == 3 then
				clean = clean:sub(1, 1):rep(2) .. clean:sub(2, 2):rep(2) .. clean:sub(3, 3):rep(2)
			end
			if #clean == 6 then
				local ok, c = pcall(Color3.fromHex, clean)
				if ok and c then
					hue, sat, val = Color3.toHSV(c)
					applyColor(true)
					return
				end
			end
			syncFields()
		end)

		local function filterDigits(b)
			b:GetPropertyChangedSignal("Text"):Connect(function()
				local filtered = b.Text:gsub("%D", ""):sub(1, 3)
				if filtered ~= b.Text then b.Text = filtered end
			end)
		end
		filterDigits(rBox); filterDigits(gBox); filterDigits(bBox)

		local function onRGBCommit()
			local r = math.clamp(tonumber(rBox.Text) or 0, 0, 255)
			local g = math.clamp(tonumber(gBox.Text) or 0, 0, 255)
			local b = math.clamp(tonumber(bBox.Text) or 0, 0, 255)
			hue, sat, val = Color3.toHSV(Color3.fromRGB(r, g, b))
			applyColor(true)
		end
		rBox.FocusLost:Connect(onRGBCommit)
		gBox.FocusLost:Connect(onRGBCommit)
		bBox.FocusLost:Connect(onRGBCommit)

		syncFields()

		Tween(popupFrame, {
			Size = UDim2.new(0, popupW, 0, popupH),
			BackgroundTransparency = 0,
		}, 0.44, Enum.EasingStyle.Quint, Enum.EasingDirection.Out)
		Tween(popupStroke, { Transparency = 0.85 }, 0.4, Enum.EasingStyle.Quint, Enum.EasingDirection.Out)

		followConn = RunService.RenderStepped:Connect(centerPicker)
		jan:Add(followConn)
	end

	click.MouseButton1Click:Connect(function()
		if popupOpen then closePopup() else openPopup() end
	end)

	card.MouseEnter:Connect(function() Tween(card, { BackgroundTransparency = 0.93 }, 0.15) end)
	card.MouseLeave:Connect(function() Tween(card, { BackgroundTransparency = 0.94 }, 0.15) end)

	return RegisterFlag(opts, {
		Instance = card,
		Set = function(_, c, silent)
			hue, sat, val = Color3.toHSV(c)
			applyColor(not silent)
			if silent then lastFired = currentColor() end
		end,
		Get = function() return currentColor() end,
		OnChanged = function(_, fn) return signal.Connect(fn) end,
		Destroy = function() closePopup(); signal.Clear(); card:Destroy() end,
	}, "ColorPicker")
end

function Tab:AddKeybind(opts)
	opts = opts or {}
	local hasDesc = opts.Description and opts.Description ~= ""
	local height = hasDesc and 56 or 44
	local jan = self._janitor

	local card = BaseCard(self._page, height)
	local textX = AddLeadingIcon(card, opts.Icon, height)
	AddTitleDesc(card, textX, 128, opts.Text or "Keybind", opts.Description, height)
	self._window:_RegisterSearchable(self, opts.Text or "Keybind", card, opts.Icon)

	local currentKey = opts.Default

	local pill, pillStroke = CreateInputPill(card, 104)

	local keyIcon = Instance.new("ImageLabel")
	keyIcon.BackgroundTransparency = 1
	keyIcon.Image = ResolveIcon("keyboard")
	BindTheme(keyIcon, "ImageColor3", "TextDim")
	keyIcon.Size = UDim2.fromOffset(13, 13)
	keyIcon.AnchorPoint = Vector2.new(0, 0.5)
	keyIcon.Position = UDim2.new(0, 10, 0.5, 0)
	keyIcon.ZIndex = Z.Content + 3
	keyIcon.Parent = pill

	local keyLabel = Instance.new("TextLabel")
	keyLabel.BackgroundTransparency = 1
	keyLabel.FontFace = NullUI.Theme.FontRegular
	keyLabel.Text = currentKey and currentKey.Name or "None"
	BindTheme(keyLabel, "TextColor3", "Text")
	keyLabel.TextSize = 13
	keyLabel.TextTruncate = Enum.TextTruncate.AtEnd
	keyLabel.TextXAlignment = Enum.TextXAlignment.Left
	keyLabel.Position = UDim2.fromOffset(29, 0)
	keyLabel.Size = UDim2.new(1, -37, 1, 0)
	keyLabel.ZIndex = Z.Content + 3
	keyLabel.Parent = pill

	local click = Instance.new("TextButton")
	click.Text = ""
	click.AutoButtonColor = false
	click.BackgroundTransparency = 1
	click.Size = UDim2.fromScale(1, 1)
	click.ZIndex = Z.Content + 4
	click.Parent = pill

	local listening = false
	local listenConn = nil
	local signal = MakeSignal()

	local function fireChanged(key)
		signal.Fire(key)
	end

	local function stopListening()
		listening = false
		KeybindCapturing = false
		if listenConn then listenConn:Disconnect(); listenConn = nil end
		Tween(pillStroke, { Color = ThemeValue("Border"), Transparency = 0.88 }, 0.15)
		Tween(pill, { BackgroundTransparency = 0.9 }, 0.15)
		keyLabel.Text = currentKey and currentKey.Name or "None"
	end

	local function startListening()
		if listening then return end
		listening = true
		KeybindCapturing = true
		keyLabel.Text = "..."
		Tween(pillStroke, { Color = ThemeValue("Accent"), Transparency = 0.3 }, 0.15)
		Tween(pill, { BackgroundTransparency = 0.82 }, 0.15)

		listenConn = UserInputService.InputBegan:Connect(function(input)
			if input.UserInputType ~= Enum.UserInputType.Keyboard then return end

			if input.KeyCode == Enum.KeyCode.Escape then
				stopListening()
				return
			end
			if input.KeyCode == Enum.KeyCode.Backspace or input.KeyCode == Enum.KeyCode.Delete then
				currentKey = nil
				stopListening()
				fireChanged(nil)
				return
			end

			currentKey = input.KeyCode
			stopListening()
			if opts.Callback then SpawnCallback(opts.Callback, currentKey, "bind") end
			fireChanged(currentKey)
		end)
		jan:Add(listenConn)
	end

	click.MouseButton1Click:Connect(startListening)

	jan:Add(UserInputService.InputBegan:Connect(function(input, gameProcessed)
		if listening or KeybindCapturing or gameProcessed then return end
		if UserInputService:GetFocusedTextBox() then return end
		if currentKey
			and input.UserInputType == Enum.UserInputType.Keyboard
			and input.KeyCode == currentKey then
			if opts.Callback then SpawnCallback(opts.Callback, currentKey, "press") end
		end
	end))

	card.MouseEnter:Connect(function() Tween(card, { BackgroundTransparency = 0.93 }, 0.15) end)
	card.MouseLeave:Connect(function() Tween(card, { BackgroundTransparency = 0.94 }, 0.15) end)

	return RegisterFlag(opts, {
		Instance = card,
		Set = function(_, key, silent)
			currentKey = key
			keyLabel.Text = key and key.Name or "None"
			if not silent then fireChanged(key) end
		end,
		Get = function() return currentKey end,
		OnChanged = function(_, fn) return signal.Connect(fn) end,
		Destroy = function() stopListening(); signal.Clear(); card:Destroy() end,
	}, "Keybind")
end

local ConsoleColors = {
 [Enum.MessageType.MessageInfo]="Info",
 [Enum.MessageType.MessageWarning]="Warning",
 [Enum.MessageType.MessageError]="Danger",
}

function Tab:AddConsole(opts)
	opts = opts or {}
	local height = opts.Height or 200
	local maxLogs = opts.MaxLogs or 300
	local jan = self._janitor

	local container = Instance.new("Frame")
	container.Name = "Console"
	BindTheme(container, "BackgroundColor3", "Surface")
	container.BackgroundTransparency = 0.35
	container.BorderSizePixel = 0
	container.ClipsDescendants = true
	container.Size = UDim2.new(1, 0, 0, height)
	container.ZIndex = Z.Content
	container.Parent = self._page
	Corner(container, NullUI.Theme.CornerRadiusSm)
	Stroke(container, Color3.new(1, 1, 1), 1, 0.92)

	local header = Instance.new("Frame")
	header.Name = "Header"
	header.BackgroundTransparency = 1
	header.Size = UDim2.new(1, 0, 0, 34)
	header.ZIndex = Z.Content + 1
	header.Parent = container

	local headerPad = Instance.new("UIPadding")
	headerPad.PaddingLeft = UDim.new(0, 12)
	headerPad.PaddingRight = UDim.new(0, 8)
	headerPad.Parent = header

	local titleRow = Instance.new("Frame")
	titleRow.BackgroundTransparency = 1
	titleRow.Size = UDim2.new(1, -70, 1, 0)
	titleRow.ZIndex = Z.Content + 2
	titleRow.Parent = header

	local titleLayout = Instance.new("UIListLayout")
	titleLayout.FillDirection = Enum.FillDirection.Horizontal
	titleLayout.VerticalAlignment = Enum.VerticalAlignment.Center
	titleLayout.Padding = UDim.new(0, 7)
	titleLayout.Parent = titleRow

	local titleIcon = Instance.new("ImageLabel")
	titleIcon.BackgroundTransparency = 1
	titleIcon.Image = ResolveIcon("terminal")
	BindTheme(titleIcon, "ImageColor3", "TextDim")
	titleIcon.Size = UDim2.fromOffset(14, 14)
	titleIcon.LayoutOrder = 1
	titleIcon.ZIndex = Z.Content + 3
	titleIcon.Parent = titleRow

	local titleLabel = Instance.new("TextLabel")
	titleLabel.BackgroundTransparency = 1
	titleLabel.FontFace = NullUI.Theme.Font
	titleLabel.Text = opts.Title or "Debug Console"
	BindTheme(titleLabel, "TextColor3", "Text")
	titleLabel.TextSize = 13
	titleLabel.TextXAlignment = Enum.TextXAlignment.Left
	titleLabel.TextTruncate = Enum.TextTruncate.AtEnd
	titleLabel.AutomaticSize = Enum.AutomaticSize.X
	titleLabel.Size = UDim2.fromOffset(0, 14)
	titleLabel.LayoutOrder = 2
	titleLabel.ZIndex = Z.Content + 3
	titleLabel.Parent = titleRow

	local controls = Instance.new("Frame")
	controls.BackgroundTransparency = 1
	controls.AnchorPoint = Vector2.new(1, 0.5)
	controls.Position = UDim2.new(1, 0, 0.5, 0)
	controls.Size = UDim2.fromOffset(58, 24)
	controls.ZIndex = Z.Content + 2
	controls.Parent = header

	local controlsLayout = Instance.new("UIListLayout")
	controlsLayout.FillDirection = Enum.FillDirection.Horizontal
	controlsLayout.HorizontalAlignment = Enum.HorizontalAlignment.Right
	controlsLayout.VerticalAlignment = Enum.VerticalAlignment.Center
	controlsLayout.Padding = UDim.new(0, 4)
	controlsLayout.Parent = controls

	local function iconButton(icon, order)
		local btn = Instance.new("TextButton")
		btn.Text = ""
		btn.AutoButtonColor = false
		BindTheme(btn, "BackgroundColor3", "Card")
		btn.BackgroundTransparency = 1
		btn.BorderSizePixel = 0
		btn.Size = UDim2.fromOffset(24, 24)
		btn.LayoutOrder = order
		btn.ZIndex = Z.Content + 3
		btn.Parent = controls
		Corner(btn, 7)

		local ic = Instance.new("ImageLabel")
		ic.BackgroundTransparency = 1
		ic.Image = ResolveIcon(icon)
		BindTheme(ic, "ImageColor3", "TextDim")
		ic.Size = UDim2.fromOffset(13, 13)
		ic.AnchorPoint = Vector2.new(0.5, 0.5)
		ic.Position = UDim2.fromScale(0.5, 0.5)
		ic.ZIndex = Z.Content + 4
		ic.Parent = btn

		jan:Add(btn.MouseEnter:Connect(function()
			Tween(btn, { BackgroundTransparency = 0.9 }, 0.12)
			Tween(ic, { ImageColor3 = ThemeValue("Text") }, 0.12)
		end))
		jan:Add(btn.MouseLeave:Connect(function()
			Tween(btn, { BackgroundTransparency = 1 }, 0.12)
			Tween(ic, { ImageColor3 = ThemeValue("TextDim") }, 0.12)
		end))

		return btn, ic
	end

	local copyBtn, copyIcon = iconButton("copy", 1)
	local clearBtn = iconButton("trash-2", 2)

	local divider = Instance.new("Frame")
	BindTheme(divider, "BackgroundColor3", "Card")
	divider.BackgroundTransparency = 0.92
	divider.BorderSizePixel = 0
	divider.Size = UDim2.new(1, 0, 0, 1)
	divider.Position = UDim2.fromOffset(0, 34)
	divider.ZIndex = Z.Content + 1
	divider.Parent = container

	local logsScroll = Instance.new("ScrollingFrame")
	logsScroll.Name = "Logs"
	logsScroll.BackgroundTransparency = 1
	logsScroll.BorderSizePixel = 0
	logsScroll.Position = UDim2.fromOffset(0, 35)
	logsScroll.Size = UDim2.new(1, 0, 1, -35)
	logsScroll.ScrollingDirection = Enum.ScrollingDirection.Y
	logsScroll.ScrollBarThickness = 0
	logsScroll.AutomaticCanvasSize = Enum.AutomaticSize.Y
	logsScroll.CanvasSize = UDim2.new(0, 0, 0, 0)
	logsScroll.ZIndex = Z.Content + 1
	logsScroll.Parent = container

	local logsPad = Instance.new("UIPadding")
	logsPad.PaddingTop = UDim.new(0, 8)
	logsPad.PaddingBottom = UDim.new(0, 8)
	logsPad.PaddingLeft = UDim.new(0, 10)
	logsPad.PaddingRight = UDim.new(0, 10)
	logsPad.Parent = logsScroll

	local logsLayout = Instance.new("UIListLayout")
	logsLayout.Padding = UDim.new(0, 4)
	logsLayout.SortOrder = Enum.SortOrder.LayoutOrder
	logsLayout.Parent = logsScroll

	AddScrollbar(logsScroll)
	AddContentScrollThumb(logsScroll, logsLayout, container, jan)

	local emptyState = Instance.new("Frame")
	emptyState.Name = "EmptyState"
	emptyState.BackgroundTransparency = 1
	emptyState.Position = UDim2.fromOffset(0, 35)
	emptyState.Size = UDim2.new(1, 0, 1, -35)
	emptyState.ZIndex = Z.Content + 2
	emptyState.Parent = container

	local emptyLayout = Instance.new("UIListLayout")
	emptyLayout.FillDirection = Enum.FillDirection.Vertical
	emptyLayout.HorizontalAlignment = Enum.HorizontalAlignment.Center
	emptyLayout.VerticalAlignment = Enum.VerticalAlignment.Center
	emptyLayout.Padding = UDim.new(0, 6)
	emptyLayout.Parent = emptyState

	local emptyIcon = Instance.new("ImageLabel")
	emptyIcon.BackgroundTransparency = 1
	emptyIcon.Image = ResolveIcon("frown")
	BindTheme(emptyIcon, "ImageColor3", "TextDim")
	emptyIcon.Size = UDim2.fromOffset(22, 22)
	emptyIcon.LayoutOrder = 1
	emptyIcon.ZIndex = Z.Content + 3
	emptyIcon.Parent = emptyState

	local emptyLabel = Instance.new("TextLabel")
	emptyLabel.BackgroundTransparency = 1
	emptyLabel.FontFace = NullUI.Theme.FontRegular
	emptyLabel.Text = "No logs at the moment"
	BindTheme(emptyLabel, "TextColor3", "TextDim")
	emptyLabel.TextSize = 12
	emptyLabel.AutomaticSize = Enum.AutomaticSize.XY
	emptyLabel.Size = UDim2.fromOffset(0, 14)
	emptyLabel.LayoutOrder = 2
	emptyLabel.ZIndex = Z.Content + 3
	emptyLabel.Parent = emptyState

	local logs = {}
	local logCount = 0
	local counter = 0
	local autoScroll = true

	local function trimLogs()
		while logCount > maxLogs do
			local oldest = table.remove(logs, 1)
			if oldest then
				oldest:Destroy()
				logCount = logCount - 1
			else
				break
			end
		end
	end

	local function escapeRich(text)
		return (text:gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;"))
	end

	local function addLog(message, messageType)
		message = tostring(message or "")
		if message == "" then return end
		trimLogs()

		counter = counter + 1
		local colorToken = ConsoleColors[messageType] or "Text"
		local timestamp = os.date("%H:%M:%S")

		local entry = Instance.new("TextLabel")
		entry.Name = "Entry"
		entry.BackgroundTransparency = 1
		entry.RichText = true
		entry.FontFace = NullUI.Theme.FontRegular
		entry.TextSize = 12
		entry.TextWrapped = true
		entry.TextXAlignment = Enum.TextXAlignment.Left
		entry.TextYAlignment = Enum.TextYAlignment.Top
		entry.LineHeight = 1.25
		entry.AutomaticSize = Enum.AutomaticSize.Y
		entry.Size = UDim2.new(1, 0, 0, 14)
		entry.LayoutOrder = counter
		entry.ZIndex = Z.Content + 2
		BindTheme(entry, "Text", function(theme) return string.format(
   '<font color="#%s" transparency="0.45">[%s]</font> <font color="#%s">%s</font>',
   theme.TextDim:ToHex(), timestamp, theme[colorToken]:ToHex(), escapeRich(message)) end)
		entry.Parent = logsScroll

		table.insert(logs, entry)
		logCount = logCount + 1
		emptyState.Visible = false

		if autoScroll then
			task.defer(function()
				logsScroll.CanvasPosition = Vector2.new(0, logsScroll.AbsoluteCanvasSize.Y)
			end)
		end
	end

	jan:Add(logsScroll:GetPropertyChangedSignal("CanvasPosition"):Connect(function()
		local atBottom = logsScroll.CanvasPosition.Y >= logsScroll.AbsoluteCanvasSize.Y - logsScroll.AbsoluteWindowSize.Y - 20
		autoScroll = atBottom
	end))

	copyBtn.MouseButton1Click:Connect(function()
		local setclipboard = hasFn("setclipboard")
		if not setclipboard then return end

		local lines = {}
		for _, entry in ipairs(logs) do
			local clean = entry.Text
				:gsub('<font[^>]*>', "")
				:gsub("</font>", "")
				:gsub("&lt;", "<")
				:gsub("&gt;", ">")
				:gsub("&amp;", "&")
			table.insert(lines, clean)
		end
		setclipboard(table.concat(lines, "\n"))

		Tween(copyIcon, { ImageColor3 = Color3.fromRGB(120, 220, 140) }, 0.1)
		task.delay(0.4, function()
			if copyIcon.Parent then
				Tween(copyIcon, { ImageColor3 = ThemeValue("TextDim") }, 0.15)
			end
		end)
	end)

	local function clearLogs()
		for _, entry in ipairs(logs) do
			entry:Destroy()
		end
		table.clear(logs)
		logCount = 0
		emptyState.Visible = true
	end

	clearBtn.MouseButton1Click:Connect(clearLogs)

	if opts.AutoCapture ~= false then
		local LogService = game:GetService("LogService")
		jan:Add(LogService.MessageOut:Connect(addLog))
	end

	return {
		Instance = container,
		Log = function(_, message, messageType) addLog(message, messageType) end,
		Clear = function() clearLogs() end,
		Destroy = function() container:Destroy() end,
	}
end

function Tab:AddTable(opts)
	opts = opts or {}
	local jan = self._janitor
	local title = opts.Title or "Table"
	local hasDesc = opts.Description and opts.Description ~= ""
	local columns = opts.Columns or {}
	local rowHeight = opts.RowHeight or 30
	local bodyHeight = opts.Height or 200
	local sortable = opts.Sortable ~= false
	local striped = opts.Striped ~= false

	local totalWeight = 0
	for _, col in ipairs(columns) do
		col.Weight = col.Weight or 1
		totalWeight = totalWeight + col.Weight
	end
	if totalWeight <= 0 then totalWeight = 1 end

	local function colAlign(col)
		if col.Align == "Right" then return Enum.TextXAlignment.Right end
		if col.Align == "Center" then return Enum.TextXAlignment.Center end
		return Enum.TextXAlignment.Left
	end

	local function colX(index)
		local w = 0
		for i = 1, index - 1 do w = w + columns[i].Weight end
		return w / totalWeight
	end

	local PAD = 12
	local HEADER_H = hasDesc and 32 or 16
	local COLHEAD_H = 26
	local GAP1, GAP2 = 10, 6
	local colHeadY = PAD + HEADER_H + GAP1
	local scrollY = colHeadY + COLHEAD_H + GAP2
	local totalHeight = scrollY + bodyHeight + PAD

	local container = Instance.new("Frame")
	container.Name = "Table"
	BindTheme(container, "BackgroundColor3", "Surface")
	container.BackgroundTransparency = 0.35
	container.BorderSizePixel = 0
	container.ClipsDescendants = true
	container.Size = UDim2.new(1, 0, 0, totalHeight)
	container.ZIndex = Z.Content
	container.Parent = self._page
	Corner(container, NullUI.Theme.CornerRadiusSm)
	Stroke(container, Color3.new(1, 1, 1), 1, 0.92)
	self._window:_RegisterSearchable(self, title, container, opts.Icon)

	local titleLabel = Instance.new("TextLabel")
	titleLabel.BackgroundTransparency = 1
	titleLabel.FontFace = NullUI.Theme.Font
	titleLabel.Text = title
	BindTheme(titleLabel, "TextColor3", "Text")
	titleLabel.TextSize = 14
	titleLabel.TextXAlignment = Enum.TextXAlignment.Left
	titleLabel.TextTruncate = Enum.TextTruncate.AtEnd
	titleLabel.Position = UDim2.fromOffset(PAD, PAD)
	titleLabel.Size = UDim2.new(1, -PAD * 2, 0, 16)
	titleLabel.ZIndex = Z.Content + 1
	titleLabel.Parent = container

	if hasDesc then
		local descLabel = Instance.new("TextLabel")
		descLabel.BackgroundTransparency = 1
		descLabel.FontFace = NullUI.Theme.FontRegular
		descLabel.Text = opts.Description
		BindTheme(descLabel, "TextColor3", "TextDim")
		descLabel.TextSize = 12
		descLabel.TextWrapped = true
		descLabel.TextXAlignment = Enum.TextXAlignment.Left
		descLabel.TextYAlignment = Enum.TextYAlignment.Top
		descLabel.Position = UDim2.fromOffset(PAD, PAD + 18)
		descLabel.Size = UDim2.new(1, -PAD * 2, 0, 14)
		descLabel.ZIndex = Z.Content + 1
		descLabel.Parent = container
	end

	local colHead = Instance.new("Frame")
	colHead.Name = "ColumnHeader"
	colHead.BackgroundTransparency = 1
	colHead.Position = UDim2.fromOffset(PAD, colHeadY)
	colHead.Size = UDim2.new(1, -PAD * 2, 0, COLHEAD_H)
	colHead.ZIndex = Z.Content + 1
	colHead.Parent = container

	local sortState = { Key = nil, Asc = true }
	local headerLabels = {}

	for ci, col in ipairs(columns) do
		local x0 = colX(ci)
		local wFrac = col.Weight / totalWeight

		local cellBtn = Instance.new("TextButton")
		cellBtn.Name = "Col" .. ci
		cellBtn.Text = ""
		cellBtn.AutoButtonColor = false
		cellBtn.BackgroundTransparency = 1
		cellBtn.Position = UDim2.new(x0, ci > 1 and 4 or 0, 0, 0)
		cellBtn.Size = UDim2.new(wFrac, ci > 1 and -4 or 0, 1, 0)
		cellBtn.ZIndex = Z.Content + 2
		cellBtn.Parent = colHead

		local lbl = Instance.new("TextLabel")
		lbl.BackgroundTransparency = 1
		lbl.FontFace = NullUI.Theme.Font
		lbl.Text = tostring(col.Label or col.Key or "")
		BindTheme(lbl, "TextColor3", "TextDim")
		lbl.TextSize = 12
		lbl.TextXAlignment = colAlign(col)
		lbl.TextTruncate = Enum.TextTruncate.AtEnd
		lbl.Size = UDim2.new(1, 0, 1, 0)
		lbl.ZIndex = Z.Content + 3
		lbl.Parent = cellBtn

		headerLabels[col.Key] = { Lbl = lbl, Text = tostring(col.Label or col.Key or "") }

		if sortable then
			cellBtn.MouseEnter:Connect(function()
				if sortState.Key ~= col.Key then Tween(lbl, { TextColor3 = ThemeValue("Text") }, 0.12) end
			end)
			cellBtn.MouseLeave:Connect(function()
				if sortState.Key ~= col.Key then Tween(lbl, { TextColor3 = ThemeValue("TextDim") }, 0.12) end
			end)
		end
	end

	local divider = Instance.new("Frame")
	BindTheme(divider, "BackgroundColor3", "Card")
	divider.BackgroundTransparency = 0.92
	divider.BorderSizePixel = 0
	divider.Position = UDim2.fromOffset(0, colHeadY + COLHEAD_H)
	divider.Size = UDim2.new(1, 0, 0, 1)
	divider.ZIndex = Z.Content + 1
	divider.Parent = container

	local scroll = Instance.new("ScrollingFrame")
	scroll.Name = "Rows"
	scroll.BackgroundTransparency = 1
	scroll.BorderSizePixel = 0
	scroll.Position = UDim2.fromOffset(0, scrollY)
	scroll.Size = UDim2.new(1, 0, 0, bodyHeight)
	scroll.ScrollingDirection = Enum.ScrollingDirection.Y
	scroll.ScrollBarThickness = 0
	scroll.AutomaticCanvasSize = Enum.AutomaticSize.Y
	scroll.CanvasSize = UDim2.new(0, 0, 0, 0)
	scroll.ZIndex = Z.Content + 1
	scroll.Parent = container

	local scrollPad = Instance.new("UIPadding")
	scrollPad.PaddingLeft = UDim.new(0, PAD)
	scrollPad.PaddingRight = UDim.new(0, PAD)
	scrollPad.Parent = scroll

	local rowsLayout = Instance.new("UIListLayout")
	rowsLayout.SortOrder = Enum.SortOrder.LayoutOrder
	rowsLayout.Parent = scroll

	AddScrollbar(scroll)
	AddContentScrollThumb(scroll, rowsLayout, container, jan)

	local emptyLabel = Instance.new("TextLabel")
	emptyLabel.BackgroundTransparency = 1
	emptyLabel.FontFace = NullUI.Theme.FontRegular
	emptyLabel.Text = "No rows"
	BindTheme(emptyLabel, "TextColor3", "TextDim")
	emptyLabel.TextSize = 12
	emptyLabel.Position = UDim2.fromOffset(PAD, scrollY + 10)
	emptyLabel.Size = UDim2.new(1, -PAD * 2, 0, 16)
	emptyLabel.Visible = false
	emptyLabel.ZIndex = Z.Content + 1
	emptyLabel.Parent = container

	local currentRows = {}
	local rowFrames = {}

	local function clearRowFrames()
		for _, f in ipairs(rowFrames) do f:Destroy() end
		table.clear(rowFrames)
	end

	local function renderRows()
		clearRowFrames()
		emptyLabel.Visible = #currentRows == 0
		for ri, row in ipairs(currentRows) do
			local rowFrame = Instance.new("Frame")
			rowFrame.Name = "Row" .. ri
			BindTheme(rowFrame, "BackgroundColor3", "Card")
			rowFrame.BackgroundTransparency = (striped and ri % 2 == 0) and 0.97 or 1
			rowFrame.BorderSizePixel = 0
			rowFrame.LayoutOrder = ri
			rowFrame.Size = UDim2.new(1, 0, 0, rowHeight)
			rowFrame.ZIndex = Z.Content + 2
			rowFrame.Parent = scroll

			for ci, col in ipairs(columns) do
				local x0 = colX(ci)
				local wFrac = col.Weight / totalWeight

				local cell = Instance.new("TextLabel")
				cell.Name = "Cell" .. ci
				cell.BackgroundTransparency = 1
				cell.FontFace = NullUI.Theme.FontRegular
				cell.Text = tostring(row[col.Key] == nil and "" or row[col.Key])
				BindTheme(cell, "TextColor3", "Text")
				cell.TextSize = 12
				cell.TextXAlignment = colAlign(col)
				cell.TextTruncate = Enum.TextTruncate.AtEnd
				cell.Position = UDim2.new(x0, ci > 1 and 4 or 0, 0, 0)
				cell.Size = UDim2.new(wFrac, ci > 1 and -4 or 0, 1, 0)
				cell.ZIndex = Z.Content + 3
				cell.Parent = rowFrame
			end

			table.insert(rowFrames, rowFrame)
		end
	end

	local function compareValues(av, bv)
		local an, bn = tonumber(av), tonumber(bv)
		if an and bn then
			if an == bn then return 0 end
			return an < bn and -1 or 1
		end
		local as, bs = tostring(av or ""), tostring(bv or "")
		if as == bs then return 0 end
		return as < bs and -1 or 1
	end

	local function applySort()
		if not sortState.Key then return end
		table.sort(currentRows, function(a, b)
			local c = compareValues(a[sortState.Key], b[sortState.Key])
			if sortState.Asc then return c < 0 else return c > 0 end
		end)
		renderRows()
	end

	if sortable then
		for ci, col in ipairs(columns) do
			local cellBtn = colHead:FindFirstChild("Col" .. ci)
			if cellBtn then
				cellBtn.MouseButton1Click:Connect(function()
					if sortState.Key == col.Key then
						sortState.Asc = not sortState.Asc
					else
						sortState.Key = col.Key
						sortState.Asc = true
					end
					for key, info in pairs(headerLabels) do
						local arrow = ""
						if key == sortState.Key then arrow = sortState.Asc and "  \226\150\178" or "  \226\150\188" end
						info.Lbl.Text = info.Text .. arrow
						BindTheme(info.Lbl, "TextColor3", function(theme) return (key == sortState.Key) and theme.Text or theme.TextDim end)
					end
					applySort()
				end)
			end
		end
	end

	local api = {
		Instance = container,
		SetRows = function(_, rows)
			currentRows = rows or {}
			if sortState.Key then applySort() else renderRows() end
		end,
		GetRows = function() return currentRows end,
		Destroy = function() container:Destroy() end,
	}

	api:SetRows(opts.Rows or {})

	return api
end

local function Serialize(value)
	local t = typeof(value)
	if t == "Color3" then
		return { __t = "Color3", r = value.R, g = value.G, b = value.B }
	elseif t == "EnumItem" then
		return { __t = "Enum", v = tostring(value) }
	elseif t == "table" then
		local out = {}
		for i, v in ipairs(value) do out[i] = Serialize(v) end
		return out
	end
	return value
end

local function Deserialize(value)
	if type(value) ~= "table" then return value end
	if value.__t == "Color3" then
		return Color3.new(value.r, value.g, value.b)
	elseif value.__t == "Enum" then
		local parts = string.split(value.v, ".")
		local ok, result = pcall(function()
			return Enum[parts[2]][parts[3]]
		end)
		return ok and result or nil
	end
	local out = {}
	for i, v in ipairs(value) do out[i] = Deserialize(v) end
	return out
end

function Tab:AddCardGrid(opts)
	opts = opts or {}
	local height = opts.Height or 380
	local sorts = opts.Sorts or {}
	local pageSize = opts.PageSize or 20
	local showSearch = opts.Search ~= false
	local descriptionHeight = opts.DescriptionHeight or 28
	local showNativeScrollbar = opts.ShowScrollbar == true
	local cardPadding = opts.CardPadding or 10

	local outer = Instance.new("Frame")
	outer.Name = "CardGrid"
	BindTheme(outer, "BackgroundColor3", "Card")
	outer.BackgroundTransparency = 0.97
	outer.BorderSizePixel = 0
	outer.Size = UDim2.new(1, 0, 0, height)
	outer.ZIndex = Z.Content
	outer.Parent = self._page
	Corner(outer, NullUI.Theme.CornerRadiusSm)
	Stroke(outer, Color3.new(1, 1, 1), 1, 0.95)
	self._window:_RegisterSearchable(self, opts.Title or "Cards", outer, opts.Icon)

	local content = Instance.new("Frame")
	content.Name = "Content"
	content.BackgroundTransparency = 1
	content.Size = UDim2.fromScale(1, 1)
	content.ZIndex = Z.Content + 1
	content.Parent = outer

	local OUTER_V_PAD = opts.OuterPadding or 18
	local pad = Instance.new("UIPadding")
	pad.PaddingTop = UDim.new(0, OUTER_V_PAD)
	pad.PaddingBottom = UDim.new(0, OUTER_V_PAD)
	pad.PaddingLeft = UDim.new(0, 12)
	pad.PaddingRight = UDim.new(0, 12)
	pad.Parent = content

	local TOP_H, TABS_H = 32, 28
	local headerH = 0
	if showSearch then headerH = headerH + TOP_H end
	if #sorts > 1 then
		if headerH > 0 then headerH = headerH + 8 end
		headerH = headerH + TABS_H
	end
	if headerH > 0 then headerH = headerH + 10 end

	local searchBox
	if showSearch then
		local searchPill = Instance.new("Frame")
		BindTheme(searchPill, "BackgroundColor3", "Card")
		searchPill.BackgroundTransparency = 0.92
		searchPill.BorderSizePixel = 0
		searchPill.Size = UDim2.new(1, 0, 0, TOP_H)
		searchPill.ZIndex = Z.Content + 1
		searchPill.Parent = content
		Corner(searchPill, 9)
		local searchStroke = Stroke(searchPill, Color3.new(1, 1, 1), 1, 0.88)

		local searchIcon = Instance.new("ImageLabel")
		searchIcon.BackgroundTransparency = 1
		searchIcon.Image = ResolveIcon("search")
		BindTheme(searchIcon, "ImageColor3", "TextDim")
		searchIcon.Size = UDim2.fromOffset(13, 13)
		searchIcon.AnchorPoint = Vector2.new(0, 0.5)
		searchIcon.Position = UDim2.new(0, 10, 0.5, 0)
		searchIcon.ZIndex = Z.Content + 2
		searchIcon.Parent = searchPill

		searchBox = Instance.new("TextBox")
		searchBox.ClearTextOnFocus = false
		searchBox.FontFace = NullUI.Theme.FontRegular
		searchBox.PlaceholderText = opts.SearchPlaceholder or "Search by name / tags..."
		BindTheme(searchBox, "PlaceholderColor3", "TextDim")
		searchBox.Text = ""
		BindTheme(searchBox, "TextColor3", "Text")
		searchBox.TextSize = 13
		searchBox.TextXAlignment = Enum.TextXAlignment.Left
		searchBox.TextYAlignment = Enum.TextYAlignment.Center
		searchBox.BackgroundTransparency = 1
		searchBox.ClipsDescendants = true
		searchBox.Position = UDim2.fromOffset(30, 0)
		searchBox.Size = UDim2.new(1, -40, 1, 0)
		searchBox.ZIndex = Z.Content + 2
		searchBox.Parent = searchPill

		searchBox.Focused:Connect(function()
			Tween(searchStroke, { Color = ThemeValue("Accent"), Transparency = 0.3 }, 0.15)
		end)
		searchBox.FocusLost:Connect(function()
			Tween(searchStroke, { Color = ThemeValue("Border"), Transparency = 0.88 }, 0.15)
		end)
	end

	local currentSort = opts.DefaultSort or sorts[1]
	local sortButtons = {}
	if #sorts > 1 then
		local tabsRow = Instance.new("Frame")
		tabsRow.BackgroundTransparency = 1
		tabsRow.Position = UDim2.fromOffset(0, showSearch and (TOP_H + 8) or 0)
		tabsRow.Size = UDim2.new(1, 0, 0, TABS_H)
		tabsRow.ZIndex = Z.Content + 1
		tabsRow.Parent = content

		local tabsLayout = Instance.new("UIListLayout")
		tabsLayout.FillDirection = Enum.FillDirection.Horizontal
		tabsLayout.Padding = UDim.new(0, 6)
		tabsLayout.SortOrder = Enum.SortOrder.LayoutOrder
		tabsLayout.Parent = tabsRow

		for i, sortName in ipairs(sorts) do
			local btn = Instance.new("TextButton")
			btn.AutoButtonColor = false
			btn.Text = ""
			BindTheme(btn, "BackgroundColor3", "Card")
			btn.BackgroundTransparency = (sortName == currentSort) and 0.85 or 1
			btn.BorderSizePixel = 0
			btn.AutomaticSize = Enum.AutomaticSize.X
			btn.Size = UDim2.fromOffset(0, TABS_H)
			btn.LayoutOrder = i
			btn.ZIndex = Z.Content + 1
			btn.Parent = tabsRow
			Corner(btn, 7)

			local btnPad = Instance.new("UIPadding")
			btnPad.PaddingLeft = UDim.new(0, 10)
			btnPad.PaddingRight = UDim.new(0, 10)
			btnPad.Parent = btn

			local lbl = Instance.new("TextLabel")
			lbl.BackgroundTransparency = 1
			lbl.FontFace = NullUI.Theme.Font
			lbl.Text = string.upper(sortName)
			BindTheme(lbl, "TextColor3", function(theme) return (sortName == currentSort) and theme.Text or theme.TextDim end)
			lbl.TextSize = 11
			lbl.AutomaticSize = Enum.AutomaticSize.X
			lbl.Size = UDim2.fromOffset(0, TABS_H)
			lbl.ZIndex = Z.Content + 2
			lbl.Parent = btn

			sortButtons[sortName] = { Button = btn, Label = lbl }
		end
	end

	local gridScroll = Instance.new("ScrollingFrame")
	gridScroll.BackgroundTransparency = 1
	gridScroll.BorderSizePixel = 0
	gridScroll.Position = UDim2.fromOffset(0, headerH)
	gridScroll.Size = UDim2.new(1, 0, 1, -headerH)
	gridScroll.ScrollingDirection = Enum.ScrollingDirection.Y
	gridScroll.ScrollingEnabled = true
	gridScroll.Active = true
	gridScroll.ElasticBehavior = Enum.ElasticBehavior.Never
	gridScroll.VerticalScrollBarInset = Enum.ScrollBarInset.ScrollBar
	gridScroll.ScrollBarThickness = showNativeScrollbar and (opts.ScrollBarThickness or 4) or 0
	BindTheme(gridScroll, "ScrollBarImageColor3", "TextDim")
	gridScroll.ScrollBarImageTransparency = 0.35
	gridScroll.AutomaticCanvasSize = Enum.AutomaticSize.None
	gridScroll.CanvasSize = UDim2.new(0, 0, 0, 0)
	gridScroll.ZIndex = Z.Content + 1
	gridScroll.Parent = content

	-- Reserve room for the visible scrollbar so cards never sit underneath it.
	local GRID_RIGHT_PAD = gridScroll.ScrollBarThickness > 0 and (gridScroll.ScrollBarThickness + 6) or 16
	local GRID_LEFT_PAD = GRID_RIGHT_PAD
	local GRID_TOP_PAD = 8
	local GRID_BOTTOM_PAD = 8
	local gridPad = Instance.new("UIPadding")
	gridPad.PaddingTop = UDim.new(0, GRID_TOP_PAD)
	gridPad.PaddingLeft = UDim.new(0, GRID_LEFT_PAD)
	gridPad.PaddingRight = UDim.new(0, GRID_RIGHT_PAD)
	gridPad.Parent = gridScroll

	local MIN_CELL_W = opts.CardMinWidth or opts.CardWidth or 190
	local FIXED_COLUMNS = opts.Columns
	local MAX_COLUMNS = opts.MaxColumns
	local CELL_H = opts.CardHeight or 88
	local CELL_GAP = 8

	local gridLayout = Instance.new("UIGridLayout")
	gridLayout.CellPadding = UDim2.fromOffset(CELL_GAP, CELL_GAP)
	gridLayout.CellSize = UDim2.fromOffset(MIN_CELL_W, CELL_H)
	gridLayout.SortOrder = Enum.SortOrder.LayoutOrder
	gridLayout.Parent = gridScroll

	local function updateGridCanvas()
		gridScroll.CanvasSize = UDim2.new(
			0, 0, 0,
			math.max(0, (gridLayout.AbsoluteContentSize.Y / GetUIScale()) + GRID_TOP_PAD + GRID_BOTTOM_PAD)
		)
	end
	self._janitor:Add(ObserveProperties({{gridLayout, "AbsoluteContentSize"}}, updateGridCanvas))
	task.defer(updateGridCanvas)

	local SAFETY_MARGIN = 4
	local currentColumns = 1
	local function relayoutGridColumns()
		local availableW = (gridScroll.AbsoluteSize.X / GetUIScale())
			- GRID_LEFT_PAD - GRID_RIGHT_PAD - SAFETY_MARGIN
		if availableW <= 0 then return end
		local columns = FIXED_COLUMNS and math.max(1, FIXED_COLUMNS)
			or math.max(1, math.floor((availableW + CELL_GAP) / (MIN_CELL_W + CELL_GAP)))
		if not FIXED_COLUMNS and MAX_COLUMNS then columns = math.min(columns, math.max(1, MAX_COLUMNS)) end
		local cellW = math.floor((availableW - (columns - 1) * CELL_GAP) / columns)
		currentColumns = columns
		gridLayout.CellSize = UDim2.fromOffset(math.max(1, cellW), CELL_H)
	end
	BindWidthLayout(gridScroll, relayoutGridColumns)
	task.defer(relayoutGridColumns)

	if not showNativeScrollbar then
		AddScrollbar(gridScroll)
		AddContentScrollThumb(gridScroll, gridLayout, outer, self._janitor)
	end

	local MAX_OUTER_H = opts.Height or 300
	local showingCards = false

	local function applyOuterHeight(target)
		Tween(outer, { Size = UDim2.new(1, 0, 0, target) }, 0.22, Enum.EasingStyle.Quint, Enum.EasingDirection.Out)
	end

	local EMPTY_STATE_H = 220
	local function resizeOuterEmpty()
		showingCards = false
		if opts.FixedHeight then
			applyOuterHeight(MAX_OUTER_H)
			return
		end
		applyOuterHeight(math.min(headerH + OUTER_V_PAD + EMPTY_STATE_H + OUTER_V_PAD, MAX_OUTER_H))
	end

	local function resizeOuterToGridContent()
		if not showingCards then return end
		if opts.FixedHeight then
			applyOuterHeight(MAX_OUTER_H)
			return
		end
		local contentH = gridLayout.AbsoluteContentSize.Y
		if contentH <= 0 then return end
		local target = math.min(headerH + OUTER_V_PAD + contentH + OUTER_V_PAD, MAX_OUTER_H)
		applyOuterHeight(target)
	end
	gridLayout:GetPropertyChangedSignal("AbsoluteContentSize"):Connect(resizeOuterToGridContent)

	local statusHolder = Instance.new("Frame")
	statusHolder.BackgroundTransparency = 1
	statusHolder.Position = UDim2.fromOffset(0, headerH)
	statusHolder.Size = UDim2.new(1, 0, 1, -headerH)
	statusHolder.Visible = false
	statusHolder.ZIndex = Z.Content + 2
	statusHolder.Parent = content

	local statusLayout = Instance.new("UIListLayout")
	statusLayout.FillDirection = Enum.FillDirection.Vertical
	statusLayout.HorizontalAlignment = Enum.HorizontalAlignment.Center
	statusLayout.VerticalAlignment = Enum.VerticalAlignment.Center
	statusLayout.Padding = UDim.new(0, 6)
	statusLayout.Parent = statusHolder

	local statusIcon = Instance.new("ImageLabel")
	statusIcon.BackgroundTransparency = 1
	BindTheme(statusIcon, "ImageColor3", "TextDim")
	statusIcon.Size = UDim2.fromOffset(24, 24)
	statusIcon.LayoutOrder = 1
	statusIcon.Visible = false
	statusIcon.ZIndex = Z.Content + 3
	statusIcon.Parent = statusHolder
	local spinnerDots = Instance.new("Frame")
	spinnerDots.Name = "LoadingSpinner"
	spinnerDots.BackgroundTransparency = 1
	spinnerDots.Size = UDim2.fromOffset(24, 24)
	spinnerDots.LayoutOrder = 1
	spinnerDots.Visible = false
	spinnerDots.ZIndex = Z.Content + 3
	spinnerDots.Parent = statusHolder
	local spinnerDotList = {}
	for index = 1, 8 do
		local angle = ((index - 1) / 8) * math.pi * 2
		local dot = Instance.new("Frame")
		dot.Name = "Dot" .. index
		dot.BorderSizePixel = 0
		dot.BackgroundTransparency = 0.15
		BindTheme(dot, "BackgroundColor3", "Accent")
		dot.Size = UDim2.fromOffset(4, 4)
		dot.Position = UDim2.fromOffset(10 + math.cos(angle) * 8, 10 + math.sin(angle) * 8)
		dot.ZIndex = Z.Content + 4
		dot.Parent = spinnerDots
		Corner(dot, 2)
		table.insert(spinnerDotList, dot)
	end
	local loadingConnection
	self._janitor:Add(statusIcon.Destroying:Connect(function()
		if loadingConnection then loadingConnection:Disconnect(); loadingConnection = nil end
	end))
	self._janitor:Add(spinnerDots.Destroying:Connect(function()
		if loadingConnection then loadingConnection:Disconnect(); loadingConnection = nil end
	end))

	local statusLabel = Instance.new("TextLabel")
	statusLabel.BackgroundTransparency = 1
	statusLabel.FontFace = NullUI.Theme.FontRegular
	BindTheme(statusLabel, "TextColor3", "TextDim")
	statusLabel.TextSize = 12
	statusLabel.TextWrapped = true
	statusLabel.TextXAlignment = Enum.TextXAlignment.Center
	statusLabel.AutomaticSize = Enum.AutomaticSize.Y
	statusLabel.Size = UDim2.new(1, -20, 0, 16)
	statusLabel.LayoutOrder = 2
	statusLabel.ZIndex = Z.Content + 3
	statusLabel.Parent = statusHolder

	local STATUS_ICONS = { loading = "loader-circle", empty = "frown", error = "triangle-alert" }

	local function openCardMenu(anchor, actions)
		if type(actions) ~= "table" or #actions == 0 then return end

		local popup, backdrop
		local function closeMenu()
			RegisterPopupClose(closeMenu)
			if backdrop then backdrop:Destroy(); backdrop = nil end
			if popup then popup:Destroy(); popup = nil end
		end

		RegisterPopupOpen(closeMenu)
		backdrop = MakePopupBackdrop(closeMenu)

		local rowH, gap, pad = 32, 2, 8
		local popupW = 190
		local popupH = pad * 2 + #actions * rowH + math.max(0, #actions - 1) * gap
		local scale = GetUIScale()
		local view = ViewportSize()
		local anchorPos, anchorSize = anchor.AbsolutePosition, anchor.AbsoluteSize
		local px = (anchorPos.X + anchorSize.X) / scale - popupW
		local py = (anchorPos.Y + anchorSize.Y) / scale + 5
		px = SafeClamp(px, 8, view.X / scale - popupW - 8)
		py = SafeClamp(py, 8, view.Y / scale - popupH - 8)

		popup = Instance.new("Frame")
		popup.ClipsDescendants = true
		popup.Name = "CardActionsPopup"
		popup.Active = true
		BindTheme(popup, "BackgroundColor3", "Background")
		popup.BackgroundTransparency = 0.04
		popup.BorderSizePixel = 0
		popup.Position = UDim2.fromOffset(math.round(px), math.round(py))
		popup.Size = UDim2.fromOffset(popupW, popupH)
		popup.ZIndex = Z.Popup
		popup.Parent = NullUI._Root
		Corner(popup, 10)
		Stroke(popup, Color3.new(1, 1, 1), 1, 0.9)
		GlassLayer(popup, 10, 0.985)

		local actionsHolder = Instance.new("Frame")
		actionsHolder.Name = "Actions"
		actionsHolder.BackgroundTransparency = 1
		actionsHolder.Size = UDim2.fromScale(1, 1)
		actionsHolder.ZIndex = Z.Popup + 1
		actionsHolder.Parent = popup

		local popupPad = Instance.new("UIPadding")
		popupPad.PaddingTop = UDim.new(0, pad)
		popupPad.PaddingBottom = UDim.new(0, pad)
		popupPad.PaddingLeft = UDim.new(0, pad)
		popupPad.PaddingRight = UDim.new(0, pad)
		popupPad.Parent = actionsHolder

		local popupLayout = Instance.new("UIListLayout")
		popupLayout.Padding = UDim.new(0, gap)
		popupLayout.SortOrder = Enum.SortOrder.LayoutOrder
		popupLayout.Parent = actionsHolder

		for i, action in ipairs(actions) do
			local button = Instance.new("TextButton")
			button.Name = "Action" .. i
			button.Text = ""
			button.AutoButtonColor = false
			BindTheme(button, "BackgroundColor3", "Card")
			button.BackgroundTransparency = 1
			button.BorderSizePixel = 0
			button.Size = UDim2.new(1, 0, 0, rowH)
			button.LayoutOrder = i
			button.ZIndex = Z.Popup + 1
			button.Parent = actionsHolder
			Corner(button, 7)

			local icon = Instance.new("ImageLabel")
			icon.BackgroundTransparency = 1
			icon.Image = ResolveIcon(action.Icon or "circle")
			BindTheme(icon, "ImageColor3", function(theme) return action.Danger and theme.Danger or theme.TextDim end)
			icon.Size = UDim2.fromOffset(14, 14)
			icon.AnchorPoint = Vector2.new(0, 0.5)
			icon.Position = UDim2.new(0, 9, 0.5, 0)
			icon.ZIndex = Z.Popup + 2
			icon.Parent = button

			local label = Instance.new("TextLabel")
			label.BackgroundTransparency = 1
			label.FontFace = NullUI.Theme.FontRegular
			label.Text = tostring(action.Text or "Action")
			BindTheme(label, "TextColor3", function(theme) return action.Danger and theme.Danger or theme.Text end)
			label.TextSize = 12
			label.TextXAlignment = Enum.TextXAlignment.Left
			label.Position = UDim2.fromOffset(31, 0)
			label.Size = UDim2.new(1, -39, 1, 0)
			label.ZIndex = Z.Popup + 2
			label.Parent = button

			button.MouseEnter:Connect(function()
				Tween(button, { BackgroundTransparency = 0.9 }, 0.1)
			end)
			button.MouseLeave:Connect(function()
				Tween(button, { BackgroundTransparency = 1 }, 0.1)
			end)
			button.MouseButton1Click:Connect(function()
				closeMenu()
				if action.Callback then SpawnCallback(action.Callback) end
			end)
		end
	end

	local function buildCard(item, animDelay)
		local cell = Instance.new("Frame")
		cell.Name = "GridCard"
		BindTheme(cell, "BackgroundColor3", "Card")
		cell.BackgroundTransparency = 1
		cell.BorderSizePixel = 0
		cell.ClipsDescendants = true
		cell.ZIndex = Z.Content + 2
		cell.Parent = gridScroll
		Corner(cell, NullUI.Theme.CornerRadiusSm)
		local cellStroke = Stroke(cell, Color3.new(1, 1, 1), 1, 1)

		local cellScale = Instance.new("UIScale")
		cellScale.Scale = 0.9
		cellScale.Parent = cell

		task.delay(animDelay or 0, function()
			if not cell.Parent then return end
			Tween(cell, { BackgroundTransparency = 0.94 }, 0.22, Enum.EasingStyle.Quint, Enum.EasingDirection.Out)
			Tween(cellStroke, { Transparency = 0.9 }, 0.22, Enum.EasingStyle.Quint, Enum.EasingDirection.Out)
			Tween(cellScale, { Scale = 1 }, 0.26, Enum.EasingStyle.Back, Enum.EasingDirection.Out)
		end)

		local cellPad = Instance.new("UIPadding")
		cellPad.PaddingTop = UDim.new(0, cardPadding)
		cellPad.PaddingBottom = UDim.new(0, cardPadding)
		cellPad.PaddingLeft = UDim.new(0, cardPadding)
		cellPad.PaddingRight = UDim.new(0, cardPadding)
		cellPad.Parent = cell

		local textX = 0
		if item.Icon then
			local ICON_BOX = 24
			local iconHolder = Instance.new("Frame")
			BindTheme(iconHolder, "BackgroundColor3", "Card")
			iconHolder.BackgroundTransparency = 0.9
			iconHolder.BorderSizePixel = 0
			iconHolder.Size = UDim2.fromOffset(ICON_BOX, ICON_BOX)
			iconHolder.ZIndex = Z.Content + 3
			iconHolder.Parent = cell
			Corner(iconHolder, 7)

			local iconImg = Instance.new("ImageLabel")
			iconImg.BackgroundTransparency = 1
			iconImg.Image = ResolveIcon(item.Icon)
			BindTheme(iconImg, "ImageColor3", "Accent")
			iconImg.Size = UDim2.fromOffset(13, 13)
			iconImg.AnchorPoint = Vector2.new(0.5, 0.5)
			iconImg.Position = UDim2.fromScale(0.5, 0.5)
			iconImg.ZIndex = Z.Content + 4
			iconImg.Parent = iconHolder

			textX = ICON_BOX + 8
		end

		local hasPrimaryAction = item.Callback ~= nil
		local hasSecondaryAction = item.SecondaryCallback ~= nil
		local hasMenuAction = item.Menu and #item.Menu > 0
		local trailingReserve = (hasPrimaryAction and 26 or 0)
			+ (hasSecondaryAction and 30 or 0)
			+ (hasMenuAction and 30 or 0)
		if hasPrimaryAction then

			local actionBadge = Instance.new("Frame")
			actionBadge.Name = "LoadBadge"
			BindTheme(actionBadge, "BackgroundColor3", "Accent")
			actionBadge.BackgroundTransparency = 0.8
			actionBadge.BorderSizePixel = 0
			actionBadge.AnchorPoint = Vector2.new(1, 0)
			actionBadge.Position = UDim2.new(1, 0, 0, 0)
			actionBadge.Size = UDim2.fromOffset(22, 22)
			actionBadge.ZIndex = Z.Content + 6
			actionBadge.Parent = cell
			Corner(actionBadge, 7)

			local actionIcon = Instance.new("ImageLabel")
			actionIcon.BackgroundTransparency = 1
			actionIcon.Image = ResolveIcon(item.ActionIcon or "download")
			BindTheme(actionIcon, "ImageColor3", "Accent")
			actionIcon.Size = UDim2.fromOffset(12, 12)
			actionIcon.AnchorPoint = Vector2.new(0.5, 0.5)
			actionIcon.Position = UDim2.fromScale(0.5, 0.5)
			actionIcon.ZIndex = Z.Content + 7
			actionIcon.Parent = actionBadge

			local actionClick = Instance.new("TextButton")
			actionClick.Text = ""
			actionClick.AutoButtonColor = false
			actionClick.BackgroundTransparency = 1
			actionClick.Size = UDim2.fromScale(1, 1)
			actionClick.ZIndex = Z.Content + 8
			actionClick.Parent = actionBadge
			actionClick.MouseButton1Click:Connect(function()
				SpawnCallback(item.Callback)
			end)
		end

		if hasSecondaryAction then
			local secondaryBadge = Instance.new("Frame")
			secondaryBadge.Name = "SecondaryActionBadge"
			secondaryBadge.BackgroundColor3 = item.SecondaryDanger
				and Color3.fromRGB(225, 76, 88)
				or NullUI.Theme.Accent
			secondaryBadge.BackgroundTransparency = item.SecondaryDanger and 0.82 or 0.8
			secondaryBadge.BorderSizePixel = 0
			secondaryBadge.AnchorPoint = Vector2.new(1, 0)
			secondaryBadge.Position = UDim2.new(1, hasPrimaryAction and -30 or 0, 0, 0)
			secondaryBadge.Size = UDim2.fromOffset(22, 22)
			secondaryBadge.ZIndex = Z.Content + 6
			secondaryBadge.Parent = cell
			Corner(secondaryBadge, 7)

			local secondaryIcon = Instance.new("ImageLabel")
			secondaryIcon.BackgroundTransparency = 1
			secondaryIcon.Image = ResolveIcon(item.SecondaryIcon or "trash-2")
			secondaryIcon.ImageColor3 = item.SecondaryDanger
				and Color3.fromRGB(255, 125, 135)
				or NullUI.Theme.Accent
			secondaryIcon.Size = UDim2.fromOffset(12, 12)
			secondaryIcon.AnchorPoint = Vector2.new(0.5, 0.5)
			secondaryIcon.Position = UDim2.fromScale(0.5, 0.5)
			secondaryIcon.ZIndex = Z.Content + 7
			secondaryIcon.Parent = secondaryBadge

			local secondaryClick = Instance.new("TextButton")
			secondaryClick.Text = ""
			secondaryClick.AutoButtonColor = false
			secondaryClick.BackgroundTransparency = 1
			secondaryClick.Size = UDim2.fromScale(1, 1)
			secondaryClick.ZIndex = Z.Content + 8
			secondaryClick.Parent = secondaryBadge
			secondaryClick.MouseButton1Click:Connect(function()
				SpawnCallback(item.SecondaryCallback)
			end)
		end

		if hasMenuAction then
			local menuBadge = Instance.new("Frame")
			menuBadge.Name = "MenuBadge"
			BindTheme(menuBadge, "BackgroundColor3", "Accent")
			menuBadge.BackgroundTransparency = 0.8
			menuBadge.BorderSizePixel = 0
			menuBadge.AnchorPoint = Vector2.new(1, 0)
			menuBadge.Position = UDim2.new(
				1,
				-((hasPrimaryAction and 30 or 0) + (hasSecondaryAction and 30 or 0)),
				0,
				0
			)
			menuBadge.Size = UDim2.fromOffset(22, 22)
			menuBadge.ZIndex = Z.Content + 6
			menuBadge.Parent = cell
			Corner(menuBadge, 7)

			local menuIcon = Instance.new("ImageLabel")
			menuIcon.BackgroundTransparency = 1
			menuIcon.Image = ResolveIcon("Lucide:settings")
			BindTheme(menuIcon, "ImageColor3", "Accent")
			menuIcon.Size = UDim2.fromOffset(12, 12)
			menuIcon.AnchorPoint = Vector2.new(0.5, 0.5)
			menuIcon.Position = UDim2.fromScale(0.5, 0.5)
			menuIcon.ZIndex = Z.Content + 7
			menuIcon.Parent = menuBadge

			local menuClick = Instance.new("TextButton")
			menuClick.Text = ""
			menuClick.AutoButtonColor = false
			menuClick.BackgroundTransparency = 1
			menuClick.Size = UDim2.fromScale(1, 1)
			menuClick.ZIndex = Z.Content + 8
			menuClick.Parent = menuBadge
			menuClick.MouseButton1Click:Connect(function()
				openCardMenu(menuBadge, item.Menu)
			end)
		end

		local cursorY = 0

		local titleLbl = Instance.new("TextLabel")
		titleLbl.BackgroundTransparency = 1
		titleLbl.FontFace = NullUI.Theme.Font
		titleLbl.Text = item.Title or "Untitled"
		BindTheme(titleLbl, "TextColor3", "Text")
		titleLbl.TextSize = 13
		titleLbl.TextXAlignment = Enum.TextXAlignment.Left
		titleLbl.TextYAlignment = Enum.TextYAlignment.Center
		titleLbl.TextTruncate = Enum.TextTruncate.AtEnd
		titleLbl.Position = UDim2.fromOffset(textX, item.Icon and 4 or cursorY)
		titleLbl.Size = UDim2.new(1, -(textX + trailingReserve), 0, item.Icon and 24 or 16)
		titleLbl.ZIndex = Z.Content + 3
		titleLbl.Parent = cell
		cursorY = math.max(item.Icon and (24 + 6) or 0, cursorY + 16 + 3)

		if item.Description and item.Description ~= "" then

			local descLbl = Instance.new("TextLabel")
			descLbl.BackgroundTransparency = 1
			descLbl.FontFace = NullUI.Theme.FontRegular
			descLbl.Text = item.Description
			BindTheme(descLbl, "TextColor3", "TextDim")
			descLbl.TextSize = 11
			descLbl.TextWrapped = true
			descLbl.TextTruncate = Enum.TextTruncate.None
			descLbl.TextXAlignment = Enum.TextXAlignment.Left
			descLbl.TextYAlignment = Enum.TextYAlignment.Top
			descLbl.Position = UDim2.fromOffset(0, cursorY)
			descLbl.Size = UDim2.new(1, -trailingReserve, 0, descriptionHeight)
			descLbl.ZIndex = Z.Content + 3
			descLbl.Parent = cell
			cursorY = cursorY + descriptionHeight + 3
		end

		if item.Byline and item.Byline ~= "" then
			local bylineLbl = Instance.new("TextLabel")
			bylineLbl.BackgroundTransparency = 1
			bylineLbl.FontFace = NullUI.Theme.FontRegular
			bylineLbl.Text = item.Byline
			BindTheme(bylineLbl, "TextColor3", "TextDim")
			bylineLbl.TextTransparency = 0.25
			bylineLbl.TextSize = 10
			bylineLbl.TextXAlignment = Enum.TextXAlignment.Left
			bylineLbl.TextTruncate = Enum.TextTruncate.AtEnd
			bylineLbl.Position = UDim2.fromOffset(0, cursorY)
			bylineLbl.Size = UDim2.new(1, -trailingReserve, 0, 12)
			bylineLbl.ZIndex = Z.Content + 3
			bylineLbl.Parent = cell
		end

		if item.Stats and #item.Stats > 0 then
			local statsRow = Instance.new("Frame")
			statsRow.BackgroundTransparency = 1
			statsRow.AnchorPoint = Vector2.new(0, 1)
			statsRow.Position = UDim2.new(0, 0, 1, 0)
			statsRow.Size = UDim2.new(1, 0, 0, 16)
			statsRow.ZIndex = Z.Content + 3
			statsRow.Parent = cell

			local statsLayout = Instance.new("UIListLayout")
			statsLayout.FillDirection = Enum.FillDirection.Horizontal
			statsLayout.Padding = UDim.new(0, 10)
			statsLayout.SortOrder = Enum.SortOrder.LayoutOrder
			statsLayout.Parent = statsRow

			for i, stat in ipairs(item.Stats) do

				local statFrame = Instance.new(stat.Callback and "TextButton" or "Frame")
				statFrame.BackgroundTransparency = 1
				statFrame.AutomaticSize = Enum.AutomaticSize.X
				statFrame.Size = UDim2.fromOffset(0, 14)
				statFrame.LayoutOrder = i
				statFrame.ZIndex = Z.Content + 3
				statFrame.Parent = statsRow
				if stat.Callback then
					statFrame.Text = ""
					statFrame.AutoButtonColor = false
				end

				local statLayout = Instance.new("UIListLayout")
				statLayout.FillDirection = Enum.FillDirection.Horizontal
				statLayout.VerticalAlignment = Enum.VerticalAlignment.Center
				statLayout.Padding = UDim.new(0, 3)
				statLayout.Parent = statFrame

				local statIcon = Instance.new("ImageLabel")
				statIcon.BackgroundTransparency = 1
				statIcon.Image = ResolveIcon(stat.Icon or "circle")
				BindTheme(statIcon, "ImageColor3", "TextDim")
				statIcon.Size = UDim2.fromOffset(11, 11)
				statIcon.LayoutOrder = 1
				statIcon.ZIndex = Z.Content + 4
				statIcon.Parent = statFrame

				local statLbl = Instance.new("TextLabel")
				statLbl.BackgroundTransparency = 1
				statLbl.FontFace = NullUI.Theme.FontRegular
				statLbl.Text = tostring(stat.Text or "")
				BindTheme(statLbl, "TextColor3", "TextDim")
				statLbl.TextSize = 10
				statLbl.AutomaticSize = Enum.AutomaticSize.X
				statLbl.Size = UDim2.fromOffset(0, 12)
				statLbl.LayoutOrder = 2
				statLbl.ZIndex = Z.Content + 4
				statLbl.Parent = statFrame

				if stat.Callback then
					statFrame.MouseEnter:Connect(function()
						Tween(statIcon, { ImageColor3 = ThemeValue("Accent") }, 0.1)
						Tween(statLbl, { TextColor3 = ThemeValue("Accent") }, 0.1)
					end)
					statFrame.MouseLeave:Connect(function()
						Tween(statIcon, { ImageColor3 = ThemeValue("TextDim") }, 0.1)
						Tween(statLbl, { TextColor3 = ThemeValue("TextDim") }, 0.1)
					end)
					statFrame.MouseButton1Click:Connect(function()
						SpawnCallback(stat.Callback)
					end)
				end
			end
		end

		if item.Callback then

			local hasInteractiveStat = false
			if item.Stats then
				for _, stat in ipairs(item.Stats) do
					if stat.Callback then hasInteractiveStat = true end
				end
			end

			local click = Instance.new("TextButton")
			click.Text = ""
			click.AutoButtonColor = false
			click.BackgroundTransparency = 1
			click.Size = hasInteractiveStat and UDim2.new(1, 0, 1, -20) or UDim2.fromScale(1, 1)
			click.ZIndex = Z.Content + 5
			click.Parent = cell

			click.MouseEnter:Connect(function()
				Tween(cell, { BackgroundTransparency = 0.88 }, 0.12)
				Tween(cellStroke, { Transparency = 0.8 }, 0.12)
			end)
			click.MouseLeave:Connect(function()
				Tween(cell, { BackgroundTransparency = 0.94 }, 0.12)
				Tween(cellStroke, { Transparency = 0.9 }, 0.12)
			end)
			click.MouseButton1Click:Connect(function()
				SpawnCallback(item.Callback)
			end)
		end

		return cell
	end

	local currentQuery = ""
	local loadToken = 0

	local function clearGrid()
		for _, child in ipairs(gridScroll:GetChildren()) do
			if child.Name == "GridCard" then child:Destroy() end
		end
	end

	local function setStatus(msg, kind)
		local visible = msg ~= nil and msg ~= ""
		if loadingConnection then loadingConnection:Disconnect(); loadingConnection = nil end
		statusIcon.Rotation = 0
		statusLabel.Text = msg or ""
		statusHolder.Visible = visible
		local iconName = visible and STATUS_ICONS[kind]
		local isLoading = visible and kind == "loading"
		spinnerDots.Visible = isLoading
		statusIcon.Visible = iconName ~= nil and not isLoading
		if iconName and not isLoading then
			statusIcon.Image = ResolveIcon(iconName)
		end
		if isLoading then
			local phase = 0
			loadingConnection = RunService.Heartbeat:Connect(function(dt)
				if not spinnerDots.Parent or not statusHolder.Visible or not spinnerDots.Visible then
					if loadingConnection then loadingConnection:Disconnect(); loadingConnection = nil end
					return
				end
				phase = (phase + dt * 8) % #spinnerDotList
				for index, dot in ipairs(spinnerDotList) do
					local distance = (phase - (index - 1)) % #spinnerDotList
					dot.BackgroundTransparency = 0.12 + math.clamp(distance / 5, 0, 1) * 0.78
				end
			end)
		end
	end

	local function computeCellHeight(items)
		local hasIcon, hasDesc, hasByline, hasStats = false, false, false, false
		for _, item in ipairs(items) do
			if item.Icon then hasIcon = true end
			if item.Description and item.Description ~= "" then hasDesc = true end
			if item.Byline and item.Byline ~= "" then hasByline = true end
			if item.Stats and #item.Stats > 0 then hasStats = true end
		end
		local h = 20
		h = h + (hasIcon and 24 or 16) + 3
		if hasDesc then h = h + descriptionHeight + 3 end
		if hasByline then h = h + 12 end
		if hasStats then h = h + 16 + 4 end
		return h
	end

	local function refresh()
		if not opts.Fetch then return end
		loadToken = loadToken + 1
		local myToken = loadToken
		clearGrid()
		setStatus(opts.LoadingText or "Loading...", "loading")
		resizeOuterEmpty()
		task.spawn(function()
			local ok, items, fetchErr = pcall(opts.Fetch, {
				Query = currentQuery,
				Sort = currentSort,
				PageSize = pageSize,
			})
			if myToken ~= loadToken then return end
			if not ok then
				setStatus(opts.ErrorText or tostring(items), "error")
				resizeOuterEmpty()
				return
			end
			if fetchErr then
				setStatus(opts.ErrorText or tostring(fetchErr), "error")
				resizeOuterEmpty()
				return
			end
			items = items or {}
			if #items == 0 then
				setStatus(opts.EmptyText or "Nothing here yet.", "empty")
				resizeOuterEmpty()
				return
			end
			setStatus(nil)
			if opts.AutoCardHeight ~= false then
				CELL_H = math.max(computeCellHeight(items), opts.MinCardHeight or 0)
				gridLayout.CellSize = UDim2.new(
					gridLayout.CellSize.X.Scale, gridLayout.CellSize.X.Offset,
					0, CELL_H
				)
			end
			showingCards = true
			for i, item in ipairs(items) do

				buildCard(item, math.min(i - 1, 8) * 0.035)
			end

			task.spawn(function()
				RunService.Heartbeat:Wait()
				RunService.Heartbeat:Wait()
				if myToken == loadToken then resizeOuterToGridContent() end
			end)
		end)
	end

	if searchBox then
		local debounceToken = 0
		searchBox:GetPropertyChangedSignal("Text"):Connect(function()
			currentQuery = searchBox.Text
			debounceToken = debounceToken + 1
			local myDebounce = debounceToken
			task.delay(0.35, function()
				if myDebounce == debounceToken then refresh() end
			end)
		end)
	end

	for sortName, entry in pairs(sortButtons) do
		entry.Button.MouseButton1Click:Connect(function()
			if currentSort == sortName then return end
			currentSort = sortName
			for otherName, otherEntry in pairs(sortButtons) do
				local active = otherName == currentSort
				Tween(otherEntry.Button, { BackgroundTransparency = active and 0.85 or 1 }, 0.12)
				Tween(otherEntry.Label, { TextColor3 = active and ThemeValue("Text") or ThemeValue("TextDim") }, 0.12)
			end
			refresh()
		end)
	end

	if opts.AutoLoad ~= false and opts.Fetch then
		task.defer(refresh)
	end

	return {
		Instance = outer,
		Refresh = refresh,
		SetQuery = function(_, q)
			currentQuery = q or ""
			if searchBox then searchBox.Text = currentQuery end
			refresh()
		end,
		SetSort = function(_, s)
			currentSort = s
			refresh()
		end,
		Destroy = function() outer:Destroy() end,
	}
end

function NullUI:GetConfig()
	local data = {}
	for flag, api in pairs(NullUI.Flags) do
		if api.Get then
			local ok, value = pcall(api.Get)
			if ok then data[flag] = Serialize(value) end
		end
	end
	return data
end

function NullUI:SetConfig(data, silent)
	if type(data) ~= "table" then return false end
	for flag, raw in pairs(data) do
		local api = NullUI.Flags[flag]
		if api and api.Set then
			pcall(api.Set, api, Deserialize(raw), silent ~= false)
		end
	end
	return true
end

function NullUI:ListUIElements()
	local out = {}
	for flag, api in pairs(NullUI.Flags) do
		local ok, value = pcall(api.Get)
		table.insert(out, {
			Flag  = flag,
			Kind  = api.Kind,
			Label = api.Label,
			Value = ok and value or nil,
		})
	end
	table.sort(out, function(a, b) return a.Flag < b.Flag end)
	return out
end

function NullUI:SetUIElementValue(flag, value, silent)
	local api = NullUI.Flags[flag]
	if not api or not api.Set then
		return false, "Unknown UI element: " .. tostring(flag)
	end
	local ok, err = pcall(api.Set, api, value, silent ~= false)
	if not ok then return false, tostring(err) end
	return true
end

local CONFIGS_FOLDER = "NullUI/Configs"

local function EnsureConfigsFolder()
	if not (fn_isfolder and fn_makefolder) then return false end
	local ok = pcall(function()
		if not fn_isfolder("NullUI") then fn_makefolder("NullUI") end
		if not fn_isfolder(CONFIGS_FOLDER) then fn_makefolder(CONFIGS_FOLDER) end
	end)
	return ok
end

local function SafeConfigName(name)
	name = tostring(name or "config"):gsub("[^%w_%- ]", "_"):gsub("^%s+", ""):gsub("%s+$", "")
	if name == "" then name = "config" end
	return name
end

local function ConfigPath(name)
	return CONFIGS_FOLDER .. "/" .. SafeConfigName(name) .. ".json"
end

local function LegacyConfigPath(name)
	return "NullUI/" .. SafeConfigName(name) .. ".json"
end

local function BuildConfigEnvelope(name, data, meta)
	meta = meta or {}
	return {
		Schema      = 1,
		Name        = name,
		Description = meta.Description or "",
		Tags        = meta.Tags or {},
		CreatedAt   = meta.CreatedAt or os.time(),
		Data        = data,
	}
end

local function ReadConfigFile(path)
	if not (fn_isfile and fn_readfile) then return nil, "readfile unavailable" end
	local existsOk, exists = pcall(fn_isfile, path)
	if not existsOk or not exists then return nil, "config does not exist" end
	local ok, raw = pcall(fn_readfile, path)
	if not ok then return nil, raw end
	local decodeOk, decoded = pcall(function() return HttpService:JSONDecode(raw) end)
	if not decodeOk then return nil, "failed to decode config" end
	if type(decoded) ~= "table" then return nil, "malformed config" end

	if decoded.Data == nil then
		return BuildConfigEnvelope(nil, decoded, {}), nil
	end
	return decoded, nil
end

function NullUI:SaveConfig(name, opts)
	if not fn_writefile then return false, "writefile unavailable" end
	opts = opts or {}
	EnsureConfigsFolder()
	name = name or "config"
	local envelope = BuildConfigEnvelope(name, NullUI:GetConfig(), opts)
	local ok, err = pcall(function()
		fn_writefile(ConfigPath(name), HttpService:JSONEncode(envelope))
	end)
	return ok, err
end

function NullUI:LoadConfig(name, silent)
	name = name or "config"
	local envelope, err = ReadConfigFile(ConfigPath(name))
	if not envelope then
		envelope, err = ReadConfigFile(LegacyConfigPath(name))
	end
	if not envelope then return false, err end
	return NullUI:SetConfig(envelope.Data, silent)
end

function NullUI:GetConfigMeta(name)
	local envelope, err = ReadConfigFile(ConfigPath(name))
	if not envelope then return nil, err end
	return {
		Name        = envelope.Name or name,
		Description = envelope.Description or "",
		Tags        = envelope.Tags or {},
		CreatedAt   = envelope.CreatedAt,
	}
end

function NullUI:GetSavedConfig(name)
	local envelope, err = ReadConfigFile(ConfigPath(name))
	if not envelope then return nil, err end
	return envelope, nil
end

function NullUI:ListConfigs()
	if not fn_listfiles then return {}, "listfiles unavailable" end
	EnsureConfigsFolder()
	local ok, files = pcall(fn_listfiles, CONFIGS_FOLDER)
	if not ok or type(files) ~= "table" then return {}, "failed to list configs" end

	local out = {}
	for _, path in ipairs(files) do
		if tostring(path):match("%.json$") then
			local envelope = ReadConfigFile(path)
			if envelope then
				local fileName = tostring(path):match("([^/\\]+)%.json$") or envelope.Name
				table.insert(out, {
					Name        = envelope.Name or fileName,
					FileName    = fileName,
					Description = envelope.Description or "",
					Tags        = envelope.Tags or {},
					CreatedAt   = envelope.CreatedAt or 0,
				})
			end
		end
	end

	table.sort(out, function(a, b) return (a.CreatedAt or 0) > (b.CreatedAt or 0) end)
	return out, nil
end

function NullUI:DeleteConfig(name)
	if not (fn_isfile and fn_delfile) then return false, "delfile unavailable" end
	local path = ConfigPath(name)
	local ok, exists = pcall(fn_isfile, path)
	if not ok or not exists then return false, "config does not exist" end
	local delOk, err = pcall(fn_delfile, path)
	return delOk, err
end

function NullUI:RenameConfig(oldName, newName)
	local envelope, err = ReadConfigFile(ConfigPath(oldName))
	if not envelope then return false, err end
	envelope.Name = newName
	local ok, writeErr = pcall(function()
		EnsureConfigsFolder()
		fn_writefile(ConfigPath(newName), HttpService:JSONEncode(envelope))
	end)
	if not ok then return false, writeErr end
	if ConfigPath(oldName) ~= ConfigPath(newName) then
		pcall(fn_delfile, ConfigPath(oldName))
	end
	return true
end

function NullUI:CreateSnapshot()
	return { Data = NullUI:GetConfig(), CreatedAt = os.time() }
end

function NullUI:RestoreSnapshot(snapshot, silent)
	if type(snapshot) ~= "table" or type(snapshot.Data) ~= "table" then
		return false, "invalid snapshot"
	end
	return NullUI:SetConfig(snapshot.Data, silent)
end

function NullUI:SetLayoutDebug(enabled)
	if self._DebugJanitor then self._DebugJanitor:Destroy(); self._DebugJanitor = nil end
	if not enabled then return end
	local jan = Janitor.new()
	self._DebugJanitor = jan
	LibJanitor:Add(jan)
	local function mark(object)
		if not object:IsA("GuiObject") or object.Name == "LayoutDebug" then return end
		local outline = Instance.new("Frame")
		outline.Name = "LayoutDebug"
		outline.BackgroundTransparency = 1
		outline.Size = UDim2.fromScale(1, 1)
		outline.ZIndex = Z.Toast + 20
		outline.Parent = self._Root
		Stroke(outline, Color3.fromRGB(0, 220, 180), 1, 0.45)
		jan:Add(outline)
		local targets = {{object, "AbsolutePosition", "AbsoluteSize", "Visible"}}
		local ancestor = object.Parent
		while ancestor and ancestor:IsA("GuiObject") do
			table.insert(targets, {ancestor, "Visible"})
			ancestor = ancestor.Parent
		end
		jan:Add(ObserveProperties(targets, function()
			local visible = object.Parent ~= nil
			local current = object
			while current and current:IsA("GuiObject") do
				visible = visible and current.Visible
				current = current.Parent
			end
			outline.Visible = visible
			local scale = GetUIScale()
			local position = object.AbsolutePosition - self._Root.AbsolutePosition
			outline.Position = UDim2.fromOffset(position.X / scale, position.Y / scale)
			outline.Size = UDim2.fromOffset(object.AbsoluteSize.X / scale, object.AbsoluteSize.Y / scale)
		end))
	end
	for _, window in ipairs(self._Windows) do
		local descendants = window._gui:GetDescendants()
		mark(window._gui)
		for _, object in ipairs(descendants) do mark(object) end
	end
end

function Window:ShowNotificationHistory()
	if not self._HistoryTab then self._HistoryTab = self:AddTab({Name = "Notifications", Icon = "bell", Hidden = true}) end
	for _, card in ipairs(self._HistoryCards or {}) do card:Destroy() end
	self._HistoryCards = {}
	local history = NullUI:GetNotificationHistory()
	if #history == 0 then
		local paragraph = self._HistoryTab:AddParagraph({Title = "No notifications", Text = "Notifications will appear here after being shown."})
		table.insert(self._HistoryCards, paragraph.Instance)
	else
		for i = #history, 1, -1 do
			local item = history[i]
			local paragraph = self._HistoryTab:AddParagraph({Title = item.Title, Text = item.Text})
			table.insert(self._HistoryCards, paragraph.Instance)
		end
	end
	self._HistoryTab._select()
end

function Window:AddUIPreferences()
	if self._PreferencesTab then return self._PreferencesTab end
	local tab = self:AddTab({Name = "Interface", Icon = "settings"})
	self._PreferencesTab = tab
	tab:AddDropdown({Text = "Density", Options = {"comfortable", "compact"}, Default = NullUI:GetDensity(), Callback = function(mode) NullUI:SetDensity(mode) end})
	tab:AddButton({Text = "Restore window layout", Callback = function() self:ResetLayout() end})
	tab:AddButton({Text = "Notification history", Callback = function() self:ShowNotificationHistory() end})
	tab:AddButton({Text = "Clear notification history", Callback = function() NullUI:ClearNotificationHistory() end})
	return tab
end

local function DestroyAllWindowJanitors()
	for _, win in ipairs(NullUI._Windows) do
		win._destroyed = true
		if win._janitor then win._janitor:Destroy() end
	end
	table.clear(NullUI._Windows)
end

NullUI._Root.Destroying:Connect(function()
	AcrylicShuttingDown = true
	DestroyAllWindowJanitors()
	DestroyAllAcrylicControllers()
	LibJanitor:Destroy()
end)

function NullUI:Unload()
	CloseAnyOpenPopup()
	AcrylicShuttingDown = true
	DestroyAllWindowJanitors()
	DestroyAllAcrylicControllers()
	LibJanitor:Destroy()
	if NullUI._Root then NullUI._Root:Destroy() end
end

do
	local globalTable = GetGlobalTable()
	globalTable.__NullUI_Unload = function()
		pcall(function() NullUI:Unload() end)
	end
end

local function CollapsibleHeading(header, title, inset, token, rightAligned, leadingIcon)
 header.Text = ""
 local icon = Instance.new("ImageLabel")
 icon.Name = "CollapseChevron"
 icon.BackgroundTransparency = 1
 icon.Size = UDim2.fromOffset(14, 14)
 icon.AnchorPoint = Vector2.new(rightAligned and 1 or 0, 0.5)
 icon.Position = rightAligned and UDim2.new(1, -inset, 0.5, 0) or UDim2.new(0, inset, 0.5, 0)
 icon.Image = ResolveIcon("Lucide:chevron-down")
 BindTheme(icon, "ImageColor3", token)
 icon.Parent = header
 local label = Instance.new("TextLabel")
 label.Name = "HeadingText"
 label.BackgroundTransparency = 1
 label.Position = UDim2.fromOffset(rightAligned and inset or (inset + 22), 0)
 label.Size = UDim2.new(1, -(inset + 32), 1, 0)
 label.FontFace = header.FontFace
 label.TextSize = header.TextSize
 label.TextXAlignment = Enum.TextXAlignment.Left
 label.TextTruncate = Enum.TextTruncate.AtEnd
 label.Text = title
 BindTheme(label, "TextColor3", token)
 label.Parent = header
 if leadingIcon and rightAligned then
  local symbol = Instance.new("ImageLabel")
  symbol.Name = "SectionIcon"
  symbol.BackgroundTransparency = 1
  symbol.Size = UDim2.fromOffset(16, 16)
  symbol.AnchorPoint = Vector2.new(0, 0.5)
  symbol.Position = UDim2.new(0, inset, 0.5, 0)
  symbol.Image = ResolveIcon(leadingIcon)
  BindTheme(symbol, "ImageColor3", token)
  symbol.Parent = header
  label.Position = UDim2.fromOffset(inset + 24, 0)
  label.Size = UDim2.new(1, -(inset + 56), 1, 0)
 end
 return icon
end

local function AnimateCollapsibleBody(body, chevron, janitor)
 local clip = Instance.new("Frame")
 clip.Name = "CollapseViewport"
 clip.BackgroundTransparency = 1
 clip.ClipsDescendants = true
 clip.LayoutOrder = body.LayoutOrder
 clip.Size = UDim2.new(1, 0, 0, 0)
 clip.Parent = body.Parent
 body.Parent = clip
 local collapsed, initialized = false, false
 local heightTween, arrowTween, completion
 local targetHeight = -1
 local disposed = false
 local function cancelHeight()
  if completion then completion:Disconnect(); completion = nil end
  if heightTween then heightTween:Cancel(); heightTween = nil end
 end
 local function apply(immediate)
  if disposed then return end
  local height = collapsed and 0 or math.max(0, body.AbsoluteSize.Y / GetUIScale())
  if height == targetHeight and not immediate then return end
  targetHeight = height
  cancelHeight()
  clip.Visible = true
  if immediate then
   clip.Size = UDim2.new(1, 0, 0, height)
   clip.Visible = not collapsed
   return
  end
  heightTween = TweenService:Create(clip, TweenInfo.new(0.22, Enum.EasingStyle.Quint, Enum.EasingDirection.Out), {Size = UDim2.new(1, 0, 0, height)})
  completion = heightTween.Completed:Connect(function()
   if completion then completion:Disconnect(); completion = nil end
   clip.Visible = not collapsed
  end)
  heightTween:Play()
 end
	janitor:Add(ObserveProperties({{body, "AbsoluteSize"}}, function()
  if disposed then return end
  local height = collapsed and 0 or math.max(0, body.AbsoluteSize.Y / GetUIScale())
  if math.abs(height - targetHeight) < 0.5 then return end
  -- Layout changes must not restart an animation on every resize frame.
  apply(true)
 end))
 janitor:Add(function()
  disposed = true
  cancelHeight()
  if arrowTween then arrowTween:Cancel() end
 end)
 return function(value)
  local nextCollapsed = value == true
  if initialized and nextCollapsed == collapsed then return end
  collapsed = nextCollapsed
  if arrowTween then arrowTween:Cancel() end
  if not initialized and chevron then
   chevron.Rotation = collapsed and -90 or 0
  elseif chevron then
   arrowTween = Tween(chevron, {Rotation = collapsed and -90 or 0}, 0.22, Enum.EasingStyle.Quint, Enum.EasingDirection.Out)
  end
  apply(not initialized)
  initialized = true
 end
end

function Window:AddTabGroup(options)
	options = type(options) == "string" and {Name = options} or (options or {})
	local group = {Tabs = {}, Collapsed = options.Collapsed == true}
	local frame = Instance.new("Frame")
	frame.Name = "TabGroup"
	frame.ZIndex = Z.Content
	frame.BackgroundTransparency = 1
	frame.Size = UDim2.new(1, 0, 0, 0)
	frame.AutomaticSize = Enum.AutomaticSize.Y
	frame.Parent = self._tabBar
	local layout = Instance.new("UIListLayout")
	layout.Padding = UDim.new(0, 4)
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.Parent = frame
	local header = Instance.new("TextButton")
	header.AutoButtonColor = false
	header.BackgroundTransparency = 1
	header.Size = UDim2.new(1, 0, 0, 28)
	header.FontFace = NullUI.Theme.Font
	header.TextSize = 12
	header.TextXAlignment = Enum.TextXAlignment.Left
	header.TextTruncate = Enum.TextTruncate.AtEnd
	BindTheme(header, "TextColor3", "TextDim")
	header.Parent = frame
	local body = Instance.new("Frame")
	body.BackgroundTransparency = 1
	body.Size = UDim2.new(1, 0, 0, 0)
	body.AutomaticSize = Enum.AutomaticSize.Y
	body.LayoutOrder = 1
	body.Parent = frame
	local list = Instance.new("UIListLayout")
	list.Padding = UDim.new(0, 4)
	list.SortOrder = Enum.SortOrder.LayoutOrder
	list.Parent = body
	local chevron = CollapsibleHeading(header, options.Name or "Group", 6, "TextDim")
	local animate = AnimateCollapsibleBody(body, chevron, self._janitor)
	function group:SetCollapsed(value)
		self.Collapsed = value == true
		animate(self.Collapsed)
		for _, tab in ipairs(self.Tabs or {}) do
			if tab._window._currentTab == tab then tab._window._tabIndicator.Visible = not self.Collapsed end
		end
	end
	function group:Toggle() self:SetCollapsed(not self.Collapsed) end
	local window = self
	function group:AddTab(opts)
		local tab = window:AddTab(opts)
		if not tab.Hidden then tab._button.Parent = body end
		tab._SidebarGroup = self
		table.insert(self.Tabs, tab)
		return tab
	end
	self._janitor:Add(header.Activated:Connect(function() group:Toggle() end))
	group:SetCollapsed(group.Collapsed)
	group.Instance = frame
	return group
end

function Tab:AddCollapsibleSection(options)
	options = type(options) == "string" and {Title = options} or (options or {})
	local frame = BaseCard(self._page, 0)
	frame.Name = "CollapsibleSection"
	frame.AutomaticSize = Enum.AutomaticSize.Y
	local layout = Instance.new("UIListLayout")
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.Parent = frame
	local header = Instance.new("TextButton")
	header.BackgroundTransparency = 1
	header.AutoButtonColor = false
	header.Size = UDim2.new(1, 0, 0, 36)
	header.FontFace = NullUI.Theme.Font
	header.TextSize = 14
	header.TextTruncate = Enum.TextTruncate.AtEnd
	header.TextXAlignment = Enum.TextXAlignment.Left
	BindTheme(header, "TextColor3", "Text")
	header.Parent = frame
	local body = Instance.new("Frame")
	body.BackgroundTransparency = 1
	body.Size = UDim2.new(1, 0, 0, 0)
	body.AutomaticSize = Enum.AutomaticSize.Y
	body.LayoutOrder = 1
	body.Parent = frame
	local bodyPad = Instance.new("UIPadding")
	bodyPad.PaddingLeft = UDim.new(0, 10)
	bodyPad.PaddingRight = UDim.new(0, 10)
	bodyPad.PaddingBottom = UDim.new(0, 10)
	bodyPad.Parent = body
	local list = Instance.new("UIListLayout")
	list.Padding = UDim.new(0, 8)
	list.SortOrder = Enum.SortOrder.LayoutOrder
	list.Parent = body
	local parent = self
	local section = setmetatable({Name = self.Name, Instance = frame, _page = body, _window = self._window,
		_group = self._group, _janitor = self._janitor, _RootTab = self._RootTab or self,
		_ParentSection = self._IsSection and self or nil, _IsSection = true}, Tab)
	local chevron = CollapsibleHeading(header, options.Title or options.Text or "Section", 12, "Text", true, options.Icon)
	local animate = AnimateCollapsibleBody(body, chevron, self._janitor)
	function section:SetCollapsed(value)
		self.Collapsed = value == true
		animate(self.Collapsed)
		for _, tab in ipairs(self.Tabs or {}) do
			if tab._window._currentTab == tab then tab._window._tabIndicator.Visible = not self.Collapsed end
		end
	end
	function section:Toggle() self:SetCollapsed(not self.Collapsed) end
	function section:Expand()
		if self._ParentSection then self._ParentSection:Expand() end
		self:SetCollapsed(false)
	end
	section._select = function()
  if parent._select then parent._select()
  elseif parent._parentTab then parent._parentTab._select(); parent._parentTab:SelectSubTab(parent._subTabIdx) end
  section:Expand()
 end
	self._janitor:Add(header.Activated:Connect(function() section:Toggle() end))
	section:SetCollapsed(options.Collapsed == true)
	return section
end

local function EmbeddedPage(parent, body, selectPage)
 return setmetatable({Name = parent.Name, _page = body, _window = parent._window,
  _group = parent._group, _janitor = parent._janitor,
  _RootTab = parent._RootTab or parent, _select = selectPage}, Tab)
end

local function SelectEmbeddedParent(parent)
 if parent._select then parent._select()
 elseif parent._parentTab then parent._parentTab._select(); parent._parentTab:SelectSubTab(parent._subTabIdx) end
end

function Tab:AddTabBox(options)
 options = options or {}
 local parent = self
 local frame = BaseCard(self._page, 0)
 frame.Name = "TabBox"
 frame.BackgroundTransparency = 0.98
 frame.AutomaticSize = Enum.AutomaticSize.Y
 local inset = Instance.new("UIPadding")
 inset.PaddingLeft = UDim.new(0, 12)
 inset.PaddingRight = UDim.new(0, 12)
 inset.PaddingTop = UDim.new(0, 12)
 inset.PaddingBottom = UDim.new(0, 12)
 inset.Parent = frame
 local layout = Instance.new("UIListLayout")
 layout.SortOrder = Enum.SortOrder.LayoutOrder
 layout.Parent = frame
 local bar = Instance.new("ScrollingFrame")
 bar.Name = "TabBoxTabs"
 bar.BackgroundTransparency = 1
 BindTheme(bar, "BackgroundColor3", "Accent")
 Corner(bar, 8)
 bar.BorderSizePixel = 0
 bar.Size = UDim2.new(1, 0, 0, 40)
 bar.CanvasSize = UDim2.new()
 bar.AutomaticCanvasSize = Enum.AutomaticSize.X
 bar.ScrollingDirection = Enum.ScrollingDirection.X
 bar.ScrollBarThickness = 2
 BindTheme(bar, "ScrollBarImageColor3", "TextDim")
 bar.Parent = frame
 local row = Instance.new("UIListLayout")
 row.FillDirection = Enum.FillDirection.Horizontal
 row.SortOrder = Enum.SortOrder.LayoutOrder
 row.Padding = UDim.new(0, 4)
 row.Parent = bar
 local box = {Instance = frame, Tabs = {}}
 local transition, completion
 local generation = 0
 local function cancelTransition()
  generation = generation + 1
  if completion then completion:Disconnect(); completion = nil end
  if transition then transition:Cancel(); transition = nil end
 end
 parent._janitor:Add(cancelTransition)
 local function resizeButtons()
  local count = #box.Tabs
  if count == 0 then return end
  local available = bar.AbsoluteSize.X / GetUIScale()
  local width = math.max(80, (available - (count - 1) * 4) / count)
  for _, tab in ipairs(box.Tabs) do tab._button.Size = UDim2.fromOffset(width, 36) end
 end
 parent._janitor:Add(BindWidthLayout(bar, resizeButtons))
 function box:SelectTab(value)
  local selected
  for index, tab in ipairs(self.Tabs) do
   if value == index or value == tab.Name or value == tab then selected = tab; break end
  end
  if not selected then return end
  if self.Selected == selected then return end
  local previous = self.Selected
  cancelTransition()
  local token = generation
  self.Selected = selected
  local function reveal()
   if token ~= generation or not frame.Parent then return end
   for _, item in ipairs(self.Tabs) do item._page.Visible = item == selected end
   selected._page.GroupTransparency = previous and 1 or 0
   if previous then
    transition = Tween(selected._page, {GroupTransparency = 0}, 0.42, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut)
   end
  end
  if previous and previous._page.Visible then
   transition = TweenService:Create(previous._page, TweenInfo.new(0.24, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut), {GroupTransparency = 1})
   completion = transition.Completed:Connect(function()
    if completion then completion:Disconnect(); completion = nil end
    reveal()
   end)
   transition:Play()
  else
   reveal()
  end
  for _, tab in ipairs(self.Tabs) do
   BindTheme(tab._button, "TextColor3", tab == selected and "Text" or "TextDim")
   if tab._label then BindTheme(tab._label, "TextColor3", tab == selected and "Text" or "TextDim") end
   if tab._icon then BindTheme(tab._icon, "ImageColor3", tab == selected and "Text" or "TextDim") end
   Tween(tab._button, {BackgroundTransparency = tab == selected and 0.96 or 1}, 0.30, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut)
   Tween(tab._underline, {BackgroundTransparency = tab == selected and 0.1 or 1}, 0.30, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut)
  end
 end
 function box:AddTab(value)
  local opts = type(value) == "string" and {Name = value} or (value or {})
  local button = Instance.new("TextButton")
  button.AutoButtonColor = false
  button.Text = opts.Name or "Tab"
  button.FontFace = NullUI.Theme.Font
  button.TextSize = 13
  button.TextTruncate = Enum.TextTruncate.AtEnd
  button.Size = UDim2.fromOffset(math.max(80, MeasureText(button.Text, 13) + 28), 34)
  button.BackgroundTransparency = 1
  BindTheme(button, "BackgroundColor3", "Accent")
  Corner(button, 7)
  button.Parent = bar
  local underline = Instance.new("Frame")
  underline.Name = "ActiveUnderline"
  underline.BorderSizePixel = 0
  underline.AnchorPoint = Vector2.new(0.5, 1)
  underline.Position = UDim2.new(0.5, 0, 1, 0)
  underline.Size = UDim2.new(1, -24, 0, 2)
  underline.BackgroundTransparency = 1
  BindTheme(underline, "BackgroundColor3", "Accent")
  Corner(underline, 2)
  underline.Parent = button
  local icon, label
  if opts.Icon then
   button.Text = ""
   icon = Instance.new("ImageLabel")
   icon.BackgroundTransparency = 1
   icon.Size = UDim2.fromOffset(15, 15)
   icon.AnchorPoint = Vector2.new(0, 0.5)
   icon.Position = UDim2.new(0, 10, 0.5, 0)
   icon.Image = ResolveIcon(opts.Icon)
   icon.Parent = button
   label = Instance.new("TextLabel")
   label.BackgroundTransparency = 1
   label.Position = UDim2.fromOffset(31, 0)
   label.Size = UDim2.new(1, -39, 1, -2)
   label.FontFace = button.FontFace
   label.TextSize = button.TextSize
   label.TextXAlignment = Enum.TextXAlignment.Left
   label.TextTruncate = Enum.TextTruncate.AtEnd
   label.Text = opts.Name or "Tab"
   label.Parent = button
  end
  local body = Instance.new("CanvasGroup")
  body.GroupTransparency = 0
  body.BackgroundTransparency = 1
  body.Size = UDim2.new(1, 0, 0, 0)
  body.AutomaticSize = Enum.AutomaticSize.Y
  body.LayoutOrder = 1
  body.Visible = false
  body.Parent = frame
  local padding = Instance.new("UIPadding")
  padding.PaddingLeft = UDim.new(0, 3)
  padding.PaddingRight = UDim.new(0, 3)
  padding.PaddingTop = UDim.new(0, 12)
  padding.PaddingBottom = UDim.new(0, 3)
  padding.Parent = body
  local list = Instance.new("UIListLayout")
  list.Padding = UDim.new(0, 12)
  list.SortOrder = Enum.SortOrder.LayoutOrder
  list.Parent = body
  local tab
  tab = EmbeddedPage(parent, body, function() SelectEmbeddedParent(parent); box:SelectTab(tab) end)
  tab.Name = opts.Name or "Tab"
  tab._icon = icon
  tab._label = label
  tab._button = button
  tab._underline = underline
  table.insert(self.Tabs, tab)
  resizeButtons()
  parent._janitor:Add(button.Activated:Connect(function() box:SelectTab(tab) end))
  if not self.Selected then box:SelectTab(tab)
  else
   BindTheme(button, "TextColor3", "TextDim")
   if label then BindTheme(label, "TextColor3", "TextDim") end
   if icon then BindTheme(icon, "ImageColor3", "TextDim") end
  end
  return tab
 end
 return box
end

function Tab:AddToggleSection(options)
 options = options or {}
 local section = self:AddCollapsibleSection({Title = options.Title or "Settings", Icon = options.Icon, Collapsed = options.Collapsed})
 local toggle = section:AddToggle({Text = options.Text or "Enable", Default = options.Default == true, Flag = options.Flag, Callback = options.Callback})
 local body = Instance.new("Frame")
 body.Name = "DependentControls"
 body.BackgroundTransparency = 1
 body.Size = UDim2.new(1, 0, 0, 0)
 body.AutomaticSize = Enum.AutomaticSize.Y
 body.LayoutOrder = 1
 body.Parent = section._page
 local layout = Instance.new("UIListLayout")
 layout.Padding = UDim.new(0, 8)
 layout.SortOrder = Enum.SortOrder.LayoutOrder
 layout.Parent = body
 local animate = AnimateCollapsibleBody(body, nil, self._janitor)
 animate(not toggle:Get())
 self._janitor:Add(toggle:OnChanged(function(value) animate(not value) end))
 local originalSet = toggle.Set
 toggle.Set = function(handle, value, silent)
  originalSet(handle, value, silent)
  animate(not handle:Get())
 end
 local content = EmbeddedPage(section, body, function() section._select() end)
 content.Toggle = toggle
 content.Section = section
 content.Instance = section.Instance
 content.SetEnabled = function(_, value, silent) toggle:Set(value, silent) end
 content.GetEnabled = function() return toggle:Get() end
 content.SetCollapsed = function(_, value) section:SetCollapsed(value) end
 return content
end

function Window:SetBackground(options)
	options = type(options) == "string" and {Image = options} or (options or {})
	if not self._BackgroundImage then
		local image = Instance.new("ImageLabel")
		image.Name = "WindowBackground"
		image.BackgroundTransparency = 1
		image.Size = UDim2.fromScale(1, 1)
		image.ScaleType = Enum.ScaleType.Crop
		image.ZIndex = Z.Glass
		image.Parent = self._gui
		Corner(image, NullUI.Theme.CornerRadius)
		self._BackgroundImage = image
	end
	self._BackgroundOptions = self._BackgroundOptions or {Image = "", Transparency = 0.7}
	for key, value in pairs(options) do self._BackgroundOptions[key] = value end
	local image = tostring(self._BackgroundOptions.Image or "")
	self._BackgroundImage.Image = image:match("^%d+$") and ("rbxassetid://" .. image) or image
	self._BackgroundImage.ImageTransparency = math.clamp(tonumber(self._BackgroundOptions.Transparency) or 0.7, 0, 1)
	self._BackgroundImage.Visible = image ~= ""
	return self
end

function Window:SetBackgroundFromUrl(url, options)
	url = tostring(url or ""):match("^%s*(.-)%s*$")
	options = options or {}
	if url == "" then return false, "Paste an image URL first" end
	if url:match("^%d+$") or url:match("^rbxassetid://%d+$") then
		self:SetBackground({Image = url, Transparency = options.Transparency})
		return true
	end
	if not url:match("^https://") then return false, "Use an HTTPS image URL" end
	if not (fn_customasset and fn_writefile) then
		return false, "This executor needs getcustomasset/getsynasset and writefile for web URLs; Roblox asset IDs work without them"
	end
	local body
	local ok, err = pcall(function()
		if fn_http_request then
			local response = fn_http_request({
				Url = url,
				Method = "GET",
				Headers = {
					["User-Agent"] = "Mozilla/5.0",
					Accept = "image/*,*/*;q=0.8",
					Referer = "https://www.pinterest.com/",
				},
			})
			if type(response) ~= "table" or response.Success == false or (tonumber(response.StatusCode) and tonumber(response.StatusCode) >= 400) then
				error("The image URL could not be downloaded")
			end
			body = response.Body
		else
			body = game:HttpGet(url)
		end
	end)
	if not ok then return false, tostring(err) end
	if type(body) ~= "string" or #body == 0 or #body > 12 * 1024 * 1024 then
		return false, "Image is empty or larger than 12 MB"
	end
	local extension
	if body:sub(1, 8) == "\137PNG\13\10\26\10" then
		extension = "png"
	elseif body:sub(1, 3) == "\255\216\255" then
		extension = "jpg"
	else
		return false, "URL must return a direct PNG or JPG image"
	end
	local hash = 2166136261
	for i = 1, #url do hash = bit32.bxor(hash, string.byte(url, i)); hash = (hash * 16777619) % 4294967296 end
	local path = ASSETS_FOLDER .. "/background_" .. tostring(hash) .. "." .. extension
	local writeOk, writeErr = pcall(function()
		EnsureAssetsFolder()
		fn_writefile(path, body)
	end)
	if not writeOk then return false, "Could not save the image: " .. tostring(writeErr) end
	local assetOk, asset = pcall(fn_customasset, path)
	if not assetOk or type(asset) ~= "string" then return false, "Executor could not load the downloaded image" end
	self:SetBackground({Image = asset, Transparency = options.Transparency})
	self._BackgroundOptions.Url = url
	return true
end

function Window:SetBackgroundTransparency(value)
 self._BackgroundTransparency = math.clamp(tonumber(value) or 0.15, 0, 1)
 self._gui.BackgroundTransparency = self._BackgroundTransparency
 return self
end

function Window:AddAppearanceTab(options)
	if self._AppearanceTab then return self._AppearanceTab end
	options = options or {}
	local tab = self:AddTab({Name = options.Name or "Appearance", Icon = "palette"})
	self._AppearanceTab = tab
	local themeSection = tab:AddCollapsibleSection({Title = "Theme and colors"})
	local pickers = {}
	themeSection:AddDropdown({Text = "Font family", Options = NullUI:GetFonts(), Default = NullUI._FontName or "Figtree", Callback = function(name)
		NullUI:SetFont(name)
	end})
	local themeDropdown = themeSection:AddDropdown({Text = "Theme", Options = NullUI:GetThemes(), Default = NullUI._ThemeName or "Dark", Callback = function(name)
		NullUI:SetTheme(name)
		for token, picker in pairs(pickers) do picker:Set(NullUI.Theme[token], true) end
	end})
	for _, entry in ipairs({{"Accent", "Accent"}, {"Background", "Background"}, {"Surface", "Surface"}, {"Text", "Text"}, {"TextDim", "Secondary text"}}) do
		local token = entry[1]
		pickers[token] = themeSection:AddColorPicker({Text = entry[2], Default = NullUI.Theme[token], Callback = function(color) NullUI:SetTheme({[token] = color}) end})
	end
	local themeName = "My Theme"
	themeSection:AddTextbox({Text = "Custom theme name", Placeholder = "Type a name to save", Default = "", Callback = function(value) themeName = value end})
	themeSection:AddButton({Text = "Save current theme", Callback = function()
		local ok, saved, detail, savedName = pcall(function()
			local persisted, note, normalizedName = NullUI:SaveTheme(themeName)
			themeDropdown:Refresh(NullUI:GetThemes())
			themeDropdown:Set(normalizedName, true)
			return persisted, note, normalizedName
		end)
		if ok then NullUI:Notify({Title = "Custom theme", Text = saved and "Theme saved for future sessions" or tostring(detail), Type = saved and "success" or "warning"})
		else NullUI:Notify({Title = "Custom theme", Text = tostring(saved), Type = "error"}) end
	end})
	local opacitySection = tab:AddCollapsibleSection({Title = "Window background", Icon = "Lucide:blend"})
 opacitySection:AddSlider({Text = "Background transparency", Description = "0 = opaque, 100 = transparent", Min = 0, Max = 100, Default = (self._BackgroundTransparency or 0.15) * 100,
  Callback = function(value) self:SetBackgroundTransparency(value / 100) end})
 local controls = tab:AddCollapsibleSection({Title = "Control colors", Icon = "Lucide:sliders-horizontal"})
 for _, item in ipairs({{"ToggleOn","Toggle enabled"},{"ToggleOff","Toggle disabled"},{"ToggleKnobOn","Toggle knob (on)"},{"ToggleKnob","Toggle knob (off)"},{"SliderFill","Slider fill"},{"SliderKnob","Slider knob"},{"Card","Cards"}}) do
  local token = item[1]
  controls:AddColorPicker({Text = item[2], Default = NullUI.Theme[token], Callback = function(color) NullUI:SetTheme({[token] = color}) end})
 end
 local sizing = tab:AddCollapsibleSection({Title = "Layout", Icon = "Lucide:layout-dashboard"})
 sizing:AddSlider({Text = "Sidebar width", Min = 110, Max = 260, Default = self._TabWidth or 130, Callback = function(value) self:SetTabWidth(value) end})
 sizing:AddDropdown({Text = "Density", Options = {"comfortable","compact"}, Default = NullUI:GetDensity(), Callback = function(value) NullUI:SetDensity(value) end})
 sizing:AddButton({Text = "Reset window layout", Callback = function() self:ResetLayout() end})
 local imageSection = tab:AddCollapsibleSection({Title = "Background image"})
	imageSection:AddTextbox({Text = "Roblox image asset", Description = "Numeric ID or rbxassetid://...", Default = "", Callback = function(value) self:SetBackground({Image = value}) end})
	local backgroundUrl = ""
	imageSection:AddTextbox({Text = "Image URL", Description = "Direct HTTPS link to a PNG or JPG", Placeholder = "https://.../image.png", Default = "", Callback = function(value) backgroundUrl = value end})
	imageSection:AddButton({Text = "Load image URL", Callback = function()
		local ok, message = self:SetBackgroundFromUrl(backgroundUrl)
		NullUI:Notify({Title = "Background image", Text = ok and "Image loaded" or tostring(message), Type = ok and "success" or "error"})
	end})
	imageSection:AddSlider({Text = "Transparency", Min = 0, Max = 100, Default = 70, Callback = function(value) self:SetBackground({Transparency = value / 100}) end})
	imageSection:AddButton({Text = "Remove image", Callback = function() self:SetBackground({Image = ""}) end})
	local effects = tab:AddCollapsibleSection({Title = "Effects"})
	effects:AddToggle({Text = "Blur", Default = NullUI.Config.Blur, Callback = function(enabled) NullUI:SetBlurEnabled(enabled) end})
	return tab
end

local IntegrationContext = {
 ThemeValue = ThemeValue,
	BindTheme = BindTheme,
	ASSETS_FOLDER = ASSETS_FOLDER,
	AddContentScrollThumb = AddContentScrollThumb,
	AddScrollbar = AddScrollbar,
	Corner = Corner,
	DetectFeedbackEvasion = DetectFeedbackEvasion,
	EnsureAssetsFolder = EnsureAssetsFolder,
	HttpService = HttpService,
	LocalPlayer = LocalPlayer,
	MeasureText = MeasureText,
	NormalizeFeedbackText = NormalizeFeedbackText,
	NullUI = NullUI,
	Players = Players,
	ResolveIcon = ResolveIcon,
	RunService = RunService,
	SafeConfigName = SafeConfigName,
	SanitizeFeedbackText = SanitizeFeedbackText,
	Stroke = Stroke,
	Tab = Tab,
	Tween = Tween,
	TweenService = TweenService,
	UserInputService = UserInputService,
	Window = Window,
	Z = Z,
	fn_customasset = fn_customasset,
	fn_isfile = fn_isfile,
	fn_readfile = fn_readfile,
	fn_writefile = fn_writefile,
	hasFn = hasFn,
}
NullUI._Modules = {}
function NullUI:Use(module)
	assert(type(module) == "table" and type(module.Name) == "string", "Use expects a VindUI module")
	if self._Modules[module.Name] then return self end
	if module.Modules then
		for _, child in ipairs(module.Modules) do self:Use(child) end
	else
		assert(module.API == 1 and type(module.Install) == "function", "Incompatible VindUI module")
		for _, dependency in ipairs(module.Requires or {}) do
			assert(self._Modules[dependency], "Load " .. dependency .. " before " .. module.Name)
		end
		module.Install(IntegrationContext)
	end
	self._Modules[module.Name] = true
	return self
end
function NullUI:HasModule(name) return self._Modules[name] == true end

return NullUI
