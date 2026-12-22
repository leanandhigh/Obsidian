local cloneref = (cloneref or clonereference or function(instance: any)
	return instance
end)
local clonefunction = (clonefunction or copyfunction or function(func)
	return func
end)

local HttpService: HttpService = cloneref(game:GetService("HttpService"))
local Players: Players = cloneref(game:GetService("Players"))

--// Fix is_____ functions for shitsploits, those functions should never error, only return a boolean. (why is this still a problem in the big 2026)
local isfolder, isfile, listfiles = isfolder, isfile, listfiles
local isfolder_copy, isfile_copy, listfiles_copy = clonefunction(isfolder), clonefunction(isfile), clonefunction(listfiles)
local isfolder_success, isfolder_error = pcall(function()
	return isfolder_copy("test" .. tostring(math.random(1000000, 9999999)))
end)

if isfolder_success == false or typeof(isfolder_error) ~= "boolean" then
	isfolder = function(folder)
		local success, data = pcall(isfolder_copy, folder)
		return (if success then data else false)
	end

	isfile = function(file)
		local success, data = pcall(isfile_copy, file)
		return (if success then data else false)
	end

	listfiles = function(folder)
		local success, data = pcall(listfiles_copy, folder)
		return (if success then data else {})
	end
end

--// Save Manager
local SaveManager = {
	Library = nil,

	Folder = "ObsidianSettings",
	SubFolder = "",

	Ignore = {},
	LoadingOrder = {},
	UseLoadingOrder = false,

	AutoloadConfig = nil,
	AutoloadForAccount = false, --// true when the current autoload config is this account's own

	--// Auto Save: writes the current settings into AutoSaveConfig whenever they change
	AutoSave = false,
	AutoSaveByDefault = true, --// used until the user flips the toggle; set to false before BuildConfigSection to opt out
	AutoSaveConfig = nil :: string?,
	AutoSaveInterval = 10, --// backup check; changes are saved after AutoSaveDelay
	AutoSaveDelay = 0.5,
	LastAutoSave = nil,
}

local AutoSaveState = {
	Thread = nil,
	LastData = nil,
	PausedUntil = 0,
	Listeners = {},
	Dirty = false,
	DirtyAt = 0,
	WaitForChange = false,
	LastCheck = 0,
}

function SaveManager:SetLibrary(Library)
	SaveManager.Library = Library
end

--// Element Parser \\--
local SpecialValueParser = {
	UDim2 = {
		Encode = function(Value: UDim2)
			return {
				X = { Scale = Value.X.Scale, Offset = Value.X.Offset },
				Y = { Scale = Value.Y.Scale, Offset = Value.Y.Offset }
			}
		end,

		Decode = function(Data: any)
			local DataType = typeof(Data)
			if DataType == "table" then
				return UDim2.new(Data.X.Scale, Data.X.Offset, Data.Y.Scale, Data.Y.Offset)
			elseif DataType == "UDim2" then
				return Data
			end

			return nil
		end
	}
}

local ElementParser = {}; do
	local function CreateParser(
		ElementType: string,
		LibaryIndex: string,

		Save: (string, any, ...any) -> any,
		Load: (any?, any) -> any,
		CustomElementFetcher: boolean?
	)
		ElementParser[ElementType] = {
			Save = function(Index: string, Element: any, ...)
				local Data = Save(Index, Element, ...)
				Data.type = ElementType
				Data.idx = Index

				return Data
			end,

			Load = function(Index: string?, Data: any)
				if CustomElementFetcher == true then
					return Load(nil, Data)
				end

				local Elements = SaveManager.Library and SaveManager.Library[LibaryIndex]
				local Element = Elements and Elements[Index]
				return Load(Element, Data)
			end
		}
	end

	CreateParser(
		"Toggle", "Toggles",
		function(Index: string, Toggle: any)
			return { value = Toggle.Value }
		end,
		function(Element: any?, Data: any)
			if not Element then return end
			if Element.Value == Data.value then
				Element:RunChanged()
				return
			end

			Element:SetValue(Data.value)
		end
	)

	CreateParser(
		"Slider", "Options",
		function(Index: string, Slider: any)
			return { value = tostring(Slider.Value) }
		end,
		function(Element: any?, Data: any)
			if not Element then return end
			if Element.Value == Data.value then
				Element:RunChanged()
				return
			end

			Element:SetValue(Data.value)
		end
	)

	CreateParser(
		"Dropdown", "Options",
		function(Index: string, Dropdown: any)
			return { value = Dropdown.Value, multi = Dropdown.Multi }
		end,
		function(Element: any?, Data: any)
			if not Element then return end
			if Element.Value == Data.value then
				Element:RunChanged()
				return
			end

			Element:SetValue(Data.value)
		end
	)

	CreateParser(
		"ColorPicker", "Options",
		function(Index: string, ColorPicker: any)
			return { value = ColorPicker.Value:ToHex(), transparency = ColorPicker.Transparency }
		end,
		function(Element: any?, Data: any)
			if not Element then return end

			Element:SetValueRGB(Color3.fromHex(Data.value), Data.transparency)
		end
	)

	CreateParser(
		"KeyPicker", "Options",
		function(Index: string, KeyPicker: any)
			return { mode = KeyPicker.Mode, key = KeyPicker.Value, modifiers = KeyPicker.Modifiers, toggled = KeyPicker.Toggled }
		end,
		function(Element: any?, Data: any)
			if not Element then return end

			Element:SetValue({ Data.key, Data.mode, Data.modifiers })
			if Data.mode == "Toggle" and Data.toggled ~= nil then
				Element.Toggled = Data.toggled
				Element:Update()
			end
		end
	)

	CreateParser(
		"Input", "Options",
		function(Index: string, Input: any)
			return { text = Input.Value }
		end,
		function(Element: any?, Data: any)
			if not Element then return end
			if typeof(Data.text) ~= "string" then return end

			if Element.Value == Data.text then
				Element:RunChanged()
				return
			end

			Element:SetValue(Data.text)
		end
	)

	CreateParser(
		"Groupbox", "Tabs",
		function(Index: string, Groupbox: any, TabIndex: string)
			return { collapsed = Groupbox.Collapsed, tabIdx = TabIndex }
		end,
		function(_, Data: any)
			local TabIndex, Index = Data.tabIdx, Data.idx
			if typeof(TabIndex) ~= "string" or typeof(Index) ~= "string" then return end

			local Tabs = SaveManager.Library and SaveManager.Library.Tabs
			local Tab = Tabs and Tabs[TabIndex]
			if not Tab then return end

			local Groupbox = Tab.Groupboxes[Index]
			if not Groupbox or Groupbox.Collapsed == Data.collapsed then return end

			Groupbox:SetCollapsed(Data.collapsed == true)
		end,
		true
	)
end

--// Helpers \\--
local function Trim(Text: string)
	return Text:match("^%s*(.-)%s*$")
end

local function IsStringEmpty(String: string): boolean
	return if typeof(String) == "string" then Trim(String) == "" else true
end

--// File names SaveManager uses for itself; never listed or used as configs
--// Only names that can't clash with a real config. Windows file names ignore case, so a reserved
--// "autosave" would hide (and overwrite) a config called "AutoSave".
local ReservedNames = { autoload = true, _autosave_settings = true }
local function IsReservedName(Name: string?): boolean
	if typeof(Name) ~= "string" then
		return false
	end

	local Lower = string.lower(Trim(Name))
	return ReservedNames[Lower] == true or string.match(Lower, "^autoload_%d+$") ~= nil
end

local function IsValidFolderPath(Name: string): boolean
	return typeof(Name) == "string" and (
		Trim(Name) ~= "" and
		not Name:match("^%s*$") and
		not Name:find('[<>:"|%?%*%z]')
	)
end

--// Folder helper \\--
local function SplitPath(Path: string): {string}
	local Result = {}
	local Current = ""

	for Part in string.gmatch(Path, "[^/]+") do
		Current = if Current == "" then Part else (Current .. "/" .. Part)
		table.insert(Result, Current)
	end

	return Result
end

local function GetFolderPath(): false | string
	if IsStringEmpty(SaveManager.Folder) then
		return false
	end

	return string.format("%s/settings", SaveManager.Folder)
end

local function GetSubFolderPath(): false | string
	if IsStringEmpty(SaveManager.Folder) or IsStringEmpty(SaveManager.SubFolder) then
		return false
	end

	return string.format("%s/settings/%s", SaveManager.Folder, SaveManager.SubFolder)
end

local function GetCurrentSettingsPath(): false | string
	local SubFolderPath = GetSubFolderPath()
	return if SubFolderPath == false then GetFolderPath() else SubFolderPath
end

--// Files helper \\--
local function GetConfigPath(ConfigName: string): false | string
	local CurrentSettingsPath = GetCurrentSettingsPath()
	return if CurrentSettingsPath == false then false else string.format("%s/%s.json", CurrentSettingsPath, ConfigName)
end

local function DoesConfigExist(ConfigName: string): boolean
	local ConfigPath = GetConfigPath(ConfigName)
	return if ConfigPath == false then false else isfile(ConfigPath)
end

local function GetAutoloadPath(): false | string
	local CurrentSettingsPath = GetCurrentSettingsPath()
	return if CurrentSettingsPath == false then false else string.format("%s/autoload.txt", CurrentSettingsPath)
end

--// This account's own autoload (autoload_<UserId>.txt); it wins over the all-accounts one
local function GetAccountAutoloadPath(): false | string
	local CurrentSettingsPath = GetCurrentSettingsPath()
	local LocalPlayer = Players.LocalPlayer
	if CurrentSettingsPath == false or not LocalPlayer then
		return false
	end

	return string.format("%s/autoload_%d.txt", CurrentSettingsPath, LocalPlayer.UserId)
end

local function GetAutoloadPathFor(ForAccount: boolean?): false | string
	return if ForAccount then GetAccountAutoloadPath() else GetAutoloadPath()
end

--// Returns the config name stored in an autoload file, or nil
local function ReadAutoloadFile(Path: false | string): string?
	if Path == false or not isfile(Path) then
		return nil
	end

	local SuccessRead, Name = pcall(readfile, Path)
	if not SuccessRead or typeof(Name) ~= "string" then
		return nil
	end

	Name = Trim(Name)
	return if Name == "" then nil else Name
end

local function GetAutoSavePath(): false | string
	local CurrentSettingsPath = GetCurrentSettingsPath()
	return if CurrentSettingsPath == false then false else string.format("%s/_autosave_settings.json", CurrentSettingsPath)
end

--// Strips the timestamp so two saves of the same settings compare equal
local function StripTimestamp(Data: string): string
	return (string.gsub(Data, '"timestamp":"[^"]*",?', ""))
end

--// Indexes \\--
function SaveManager:SetLoadingOrder(Enabled: boolean, Order: {string}?)
	SaveManager.UseLoadingOrder = Enabled == true
	SaveManager.LoadingOrder = typeof(Order) == "table" and Order or SaveManager.LoadingOrder
end

function SaveManager:SetIgnoreIndexes(Indexes: {string}?)
	assert(typeof(Indexes) == "table", "Expected table, got " .. typeof(Indexes))

	for _, Index in Indexes do
		SaveManager.Ignore[Index] = true
	end
end

function SaveManager:IgnoreThemeSettings()
	SaveManager:SetIgnoreIndexes({
		"BackgroundColor",
		"MainColor",
		"AccentColor",
		"OutlineColor",
		"FontColor",
		"FontFace",
		"BackgroundImageEnabled",
		"BackgroundImage",
		"WindowGlow",
		"ThemeManager_ThemeList",
		"ThemeManager_CustomThemeList",
		"ThemeManager_CustomThemeName"
	})
end

--// Folders \\--
function SaveManager:GetPaths(): {string}
	local SubFolderPath = GetSubFolderPath()
	if SubFolderPath == false then
		local FolderPath = GetFolderPath()
		return if FolderPath == false then {} else SplitPath(FolderPath)
	end

	return SplitPath(SubFolderPath)
end

function SaveManager:BuildFolderTree(SkipWhenCreated: boolean?)
	local Paths = SaveManager:GetPaths()
	if #Paths == 0 then
		return false
	end

	if SkipWhenCreated == true then
		if isfolder(Paths[1]) then
			return true
		end
	end

	for _, Path in Paths do
		if isfolder(Path) then continue end

		makefolder(Path)
	end

	return true
end

function SaveManager:CheckFolderTree()
	return SaveManager:BuildFolderTree(true)
end

function SaveManager:CheckSubFolder(CreateFolder: boolean)
	local SubFolderPath = GetSubFolderPath()
	if SubFolderPath == false then
		return false
	end

	local FolderExists = isfolder(SubFolderPath)
	if not CreateFolder then
		return FolderExists
	end

	makefolder(SubFolderPath)
	return true
end

function SaveManager:SetFolder(Folder: string)
	assert(IsValidFolderPath(Folder), "Invalid path provided")

	SaveManager.Folder = Folder
	SaveManager:BuildFolderTree()
end

function SaveManager:SetSubFolder(SubFolder: string)
	assert(IsValidFolderPath(SubFolder), "Invalid path provided")

	SaveManager.SubFolder = SubFolder
	SaveManager:BuildFolderTree()
end

--// Config Management \\--
function SaveManager:RefreshConfigList()
	local SettingsPath = GetCurrentSettingsPath()
	if SettingsPath == false then
		return {}
	end

	local SuccessList, Files = pcall(listfiles, SettingsPath)
	if not (SuccessList and typeof(Files) == "table") then
		SaveManager.Library:Notify({
			Title = "Error",
			Description = string.format("Failed to load config list: %s", tostring(Files)),
			Icon = "circle-x",
		})
		return {}
	end

	local FileNames = {}
	for _, FilePath in Files do
		local RawFileName = FilePath:match("(.+)%..+$")
		if not RawFileName then continue end

		local Position = RawFileName:gsub("\\", "/"):find("/[^/]*$")
		local FileName = Position and RawFileName:sub(Position + 1) or RawFileName
		if not FileName or IsReservedName(FileName) then continue end

		table.insert(FileNames, FileName)
	end

	return FileNames
end

function SaveManager:SaveJSON(ConfigName)
	local Library = SaveManager.Library
	local IgnoreIndexes = SaveManager.Ignore
	local CurrentData = {
		timestamp = os.date("%d.%m.%Y %H:%M:%S"),
		name = ConfigName or "",

		objects = {},
		keybindMenu = if Library.KeybindFrame then {
			visible = Library.KeybindFrame.Visible,
			position = SpecialValueParser.UDim2.Encode(Library.KeybindFrame.Position)
		} else nil
	}

	--// Toggles
	for Index, Toggle in Library.Toggles do
		if not Toggle.Type then continue end
		if IgnoreIndexes[Index] then continue end

		local Parser = ElementParser[Toggle.Type]
		if not Parser then continue end

		table.insert(CurrentData.objects, Parser.Save(Index, Toggle))
	end

	--// Options
	for Index, Option in Library.Options do
		if not Option.Type then continue end
		if IgnoreIndexes[Index] then continue end

		local Parser = ElementParser[Option.Type]
		if not Parser then continue end

		table.insert(CurrentData.objects, Parser.Save(Index, Option))
	end

	--// Groupboxes
	for TabIndex, Tab in Library.Tabs do
		if not Tab.Groupboxes then continue end

		for Index, Groupbox in Tab.Groupboxes do
			if IgnoreIndexes[Index] then continue end

			local Parser = ElementParser.Groupbox
			if not Parser then continue end

			table.insert(CurrentData.objects, Parser.Save(Index, Groupbox, TabIndex))
		end
	end

	local SuccessEncode, EncodedData = pcall(HttpService.JSONEncode, HttpService, CurrentData)
	if not SuccessEncode then
		return "", false, "Failed to encode data"
	end

	return EncodedData, true
end

function SaveManager:Save(ConfigName: string): (boolean, string?)
	if IsStringEmpty(ConfigName) then
		return false, "Invalid config name provided"
	end

	if IsReservedName(ConfigName) then
		return false, "Invalid config name provided"
	end

	local ConfigPath = GetConfigPath(ConfigName)
	if ConfigPath == false then
		return false, "Invalid config name provided"
	end

	SaveManager:CheckFolderTree()

	local EncodedData, SuccessEncode, EncodeErrorMessage = SaveManager:SaveJSON(ConfigName)
	if not SuccessEncode then
		return false, EncodeErrorMessage
	end

	local SuccessWrite, ErrorMessage = pcall(writefile, ConfigPath, EncodedData)
	if not SuccessWrite then
		return false, "Failed to write config file: " .. tostring(ErrorMessage)
	end

	return true
end

function SaveManager:LoadJSON(Content: string)
	if IsStringEmpty(Content) then
		return false, "No JSON provided"
	end

	local SuccessDecode, Decoded = pcall(HttpService.JSONDecode, HttpService, Content)
	if not SuccessDecode or typeof(Decoded) ~= "table" or typeof(Decoded.objects) ~= "table" then
		return false, "Failed to decode config data"
	end

	local Library = SaveManager.Library
	local LoadingOrder = SaveManager.LoadingOrder
	local IgnoreIndexes = SaveManager.Ignore

	if SaveManager.UseLoadingOrder == true and typeof(LoadingOrder) == "table" then
		table.sort(Decoded.objects, function(a, b)
			local aIndex = table.find(LoadingOrder, a.type) or math.huge
			local bIndex = table.find(LoadingOrder, b.type) or math.huge
			return aIndex < bIndex
		end)
	end

	--// Keybind Menu
	if Library.KeybindFrame and typeof(Decoded.keybindMenu) == "table" then
		local KeybindFrameData = Decoded.keybindMenu
		local IsVisible = KeybindFrameData.visible == true
		local Position = SpecialValueParser.UDim2.Decode(KeybindFrameData.position)

		Library.KeybindFrame.Visible = IsVisible
		Library.KeybindFrame.Position = Position or Library.KeybindFrame.Position

		local KeybindMenuToggle = Library.Options and Library.Options.KeybindMenuOpen
		if KeybindMenuToggle then
			KeybindMenuToggle:SetValue(IsVisible)
		end
	end

	--// Elements
	for _, Option in Decoded.objects do
		if not Option.type then continue end
		if IgnoreIndexes[Option.idx] then continue end

		local Parser = ElementParser[Option.type]
		if not Parser then continue end

		task.defer(Parser.Load, Option.idx, Option)
	end

	return true
end

function SaveManager:Load(ConfigName: string): (boolean, string?)
	if IsStringEmpty(ConfigName) then
		return false, "No config is selected"
	end

	local ConfigPath = GetConfigPath(ConfigName)
	if ConfigPath == false or not isfile(ConfigPath) then
		return false, "Config file does not exist"
	end

	local SuccessRead, Content = pcall(readfile, ConfigPath)
	if not SuccessRead then
		return false, "Failed to read config file"
	end

	--// Hold auto save while the loaded values are applied (they are applied deferred)
	AutoSaveState.PausedUntil = os.clock() + 1.5

	local Success, ErrorMessage = SaveManager:LoadJSON(Content)
	if Success then
		--// Loading alone never rewrites the file (options added later would lose their saved values)
		SaveManager:SetAutoSaveConfig(ConfigName, Content, true)
	end

	return Success, ErrorMessage
end

function SaveManager:Delete(ConfigName: string): (boolean | string?)
	if IsStringEmpty(ConfigName) then
		return false, "No config is selected"
	end

	local ConfigPath = GetConfigPath(ConfigName)
	if ConfigPath == false or not isfile(ConfigPath) then
		return false, "Config file does not exist"
	end

	local SuccessDelete, ErrorMessage = pcall(delfile, ConfigPath)
	if not SuccessDelete then
		return false, "Failed to delete config file: " .. tostring(ErrorMessage)
	end

	--// Clear any autoload (this account's or all accounts') that points at the deleted config
	if ReadAutoloadFile(GetAccountAutoloadPath()) == ConfigName then
		SaveManager:DeleteAutoLoadConfig(true)
	end
	if ReadAutoloadFile(GetAutoloadPath()) == ConfigName then
		SaveManager:DeleteAutoLoadConfig(false)
	end

	--// Don't let auto save write the deleted config back
	if ConfigName == SaveManager.AutoSaveConfig then
		SaveManager:SetAutoSaveConfig(nil)
	end

	return true
end

--// Auto Load Config \\--
--// Returns (name, found, error?, forAccount). This account's autoload wins over the all-accounts one.
function SaveManager:GetAutoloadConfig(): (string, boolean, string?, boolean)
	SaveManager:CheckFolderTree()

	if GetAutoloadPath() == false then
		return "none", false, "Invalid path provided", false
	end

	local Candidates = {
		{ Name = ReadAutoloadFile(GetAccountAutoloadPath()), ForAccount = true },
		{ Name = ReadAutoloadFile(GetAutoloadPath()), ForAccount = false },
	}

	local AnySet = false
	for _, Candidate in Candidates do
		local Name = Candidate.Name
		if Name and not IsReservedName(Name) then
			AnySet = true

			if DoesConfigExist(Name) then
				SaveManager.AutoloadConfig = Name
				SaveManager.AutoloadForAccount = Candidate.ForAccount
				return Name, true, nil, Candidate.ForAccount
			end
		end
	end

	SaveManager.AutoloadConfig = nil
	SaveManager.AutoloadForAccount = false
	return "none", false, if AnySet then "Config file not found" else "Autoload config is not set", false
end

--// Returns the autoload config set for one scope only (this account or all accounts), or nil
function SaveManager:GetAutoloadConfigFor(ForAccount: boolean?): string?
	local Name = ReadAutoloadFile(GetAutoloadPathFor(ForAccount))
	return if Name and not IsReservedName(Name) then Name else nil
end

--// ForAccount = true: only this Roblox account autoloads it. false / nil: every account does.
function SaveManager:SaveAutoloadConfig(ConfigName: string, ForAccount: boolean?): (boolean, string?)
	if IsStringEmpty(ConfigName) then
		return false, "No config is selected"
	end

	SaveManager:CheckFolderTree()

	local AutoloadPath = GetAutoloadPathFor(ForAccount)
	if AutoloadPath == false then
		return false, "Invalid path provided"
	end

	if IsReservedName(ConfigName) or not DoesConfigExist(ConfigName) then
		return false, "Config does not exist"
	end

	local SuccessWrite, ErrorMessage = pcall(writefile, AutoloadPath, ConfigName)
	if not SuccessWrite then
		return false, ErrorMessage
	end

	SaveManager:GetAutoloadConfig()
	return true
end

function SaveManager:LoadAutoloadConfig()
	local ConfigName, Success, FetchErrorMessage = SaveManager:GetAutoloadConfig()
	if not Success or FetchErrorMessage then
		if FetchErrorMessage ~= "Autoload config is not set" then
			SaveManager.Library:Notify({
				Title = "Error",
				Description = string.format("Failed to load autoload config: %s", FetchErrorMessage),
				Icon = "circle-x",
			})
		end

		return
	end

	local SuccessLoad, LoadErrorMessage = SaveManager:Load(ConfigName)
	if not SuccessLoad then
		SaveManager.Library:Notify({
			Title = "Error",
			Description = string.format("Failed to load autoload config: %s", LoadErrorMessage),
			Icon = "circle-x",
		})
		return
	end

	SaveManager.Library:Notify({
		Title = "Autoload Config Loaded",
		Description = string.format("Successfully loaded autoload config: %q", ConfigName),
		Icon = "circle-check"
	})
end

--// ForAccount = true: removes this account's autoload. false / nil: removes the all-accounts one.
function SaveManager:DeleteAutoLoadConfig(ForAccount: boolean?): (boolean, string?)
	SaveManager:CheckFolderTree()

	local AutoloadPath = GetAutoloadPathFor(ForAccount)
	if AutoloadPath == false then
		return false, "Invalid path provided"
	end

	if not isfile(AutoloadPath) then
		return false, "Autoload config is not set"
	end

	local SuccessDelete, ErrorMessage = pcall(delfile, AutoloadPath)
	if not SuccessDelete then
		return false, ErrorMessage
	end

	SaveManager:GetAutoloadConfig()
	return true
end

--// Auto Save \\--
local function FireAutoSaveListeners()
	for _, Listener in AutoSaveState.Listeners do
		task.spawn(Listener)
	end
end

function SaveManager:OnAutoSaveChanged(Callback: () -> ())
	table.insert(AutoSaveState.Listeners, Callback)
end

--// Sets which config auto save writes to (nil = none).
--// KnownContent is the file's current content, if known, so an unchanged state is not rewritten.
--// WaitForChange: don't write until a setting actually changes (used when a config is only selected,
--// so picking a config in the list never overwrites it with the current settings by itself).
function SaveManager:SetAutoSaveConfig(ConfigName: string?, KnownContent: string?, WaitForChange: boolean?)
	if IsStringEmpty(ConfigName) or IsReservedName(ConfigName) then
		ConfigName = nil
	end

	SaveManager.AutoSaveConfig = ConfigName
	AutoSaveState.LastData = nil
	AutoSaveState.Dirty = false
	AutoSaveState.WaitForChange = WaitForChange == true

	if ConfigName then
		local Content = KnownContent
		if not Content then
			local ConfigPath = GetConfigPath(ConfigName)
			if ConfigPath ~= false and isfile(ConfigPath) then
				local SuccessRead, FileContent = pcall(readfile, ConfigPath)
				Content = if SuccessRead then FileContent else nil
			end
		end

		if typeof(Content) == "string" then
			AutoSaveState.LastData = StripTimestamp(Content)
		end
	end

	FireAutoSaveListeners()
end

--// Saves the current settings into the auto save config if they changed since the last save.
--// Returns (saved, error?)
function SaveManager:RunAutoSave(): (boolean, string?)
	local ConfigName = SaveManager.AutoSaveConfig
	if IsStringEmpty(ConfigName) then
		return false, "No auto save config"
	end

	local ConfigPath = GetConfigPath(ConfigName)
	if ConfigPath == false then
		return false, "Invalid config name provided"
	end

	local EncodedData, SuccessEncode, EncodeErrorMessage = SaveManager:SaveJSON(ConfigName)
	if not SuccessEncode then
		return false, EncodeErrorMessage
	end

	local Stripped = StripTimestamp(EncodedData)
	if Stripped == AutoSaveState.LastData and isfile(ConfigPath) then
		return false
	end

	SaveManager:CheckFolderTree()

	local SuccessWrite, ErrorMessage = pcall(writefile, ConfigPath, EncodedData)
	if not SuccessWrite then
		return false, "Failed to write config file: " .. tostring(ErrorMessage)
	end

	AutoSaveState.LastData = Stripped
	AutoSaveState.WaitForChange = false
	SaveManager.LastAutoSave = os.date("%H:%M:%S")
	FireAutoSaveListeners()

	return true
end

function SaveManager:SetAutoSaveInterval(Seconds: number)
	SaveManager.AutoSaveInterval = math.max(tonumber(Seconds) or 2, 0.5)
end

--// Wraps every element's RunChanged so a change marks the settings dirty right away.
--// Runs again on every tick, so elements created later are picked up too.
local function HookElements()
	local Library = SaveManager.Library
	if not Library then
		return
	end

	local function Hook(Index, Element)
		--// Ignored elements (config list, name box, auto save controls...) never trigger a save
		if SaveManager.Ignore[Index] or typeof(Element) ~= "table" or rawget(Element, "__AutoSaveHooked") then
			return
		end

		local Original = Element.RunChanged
		if typeof(Original) ~= "function" then
			return
		end

		Element.__AutoSaveHooked = true
		Element.RunChanged = function(...)
			if os.clock() >= AutoSaveState.PausedUntil then
				AutoSaveState.Dirty = true
				if AutoSaveState.WaitForChange then
					task.defer(FireAutoSaveListeners)
				end
				AutoSaveState.WaitForChange = false
				AutoSaveState.DirtyAt = os.clock()
			end
			return Original(...)
		end
	end

	for Index, Toggle in Library.Toggles do
		Hook(Index, Toggle)
	end
	for Index, Option in Library.Options do
		Hook(Index, Option)
	end
end

function SaveManager:SetAutoSave(Enabled: boolean)
	SaveManager.AutoSave = Enabled == true
	FireAutoSaveListeners()

	if not SaveManager.AutoSave or AutoSaveState.Thread then
		return
	end

	HookElements()
	AutoSaveState.Dirty = not AutoSaveState.WaitForChange
	AutoSaveState.DirtyAt = 0
	AutoSaveState.LastCheck = os.clock()

	AutoSaveState.Thread = task.spawn(function()
		while SaveManager.AutoSave do
			task.wait(0.25)

			local Library = SaveManager.Library
			if not SaveManager.AutoSave or (Library and Library.Unloaded) then
				break
			end

			HookElements()

			local Now = os.clock()
			if Now < AutoSaveState.PausedUntil then
				continue
			end

			--// Save shortly after a change (lets sliders / typing settle), or on the backup interval
			local ChangeReady = AutoSaveState.Dirty and Now - AutoSaveState.DirtyAt >= SaveManager.AutoSaveDelay
			local IntervalReady = not AutoSaveState.WaitForChange
				and Now - AutoSaveState.LastCheck >= SaveManager.AutoSaveInterval
			if not (ChangeReady or IntervalReady) then
				continue
			end

			AutoSaveState.Dirty = false
			AutoSaveState.LastCheck = Now

			local _Saved, ErrorMessage = SaveManager:RunAutoSave()
			if ErrorMessage and ErrorMessage ~= "No auto save config" then
				warn("[SaveManager] Auto save failed:", ErrorMessage)
			end
		end

		AutoSaveState.Thread = nil
	end)
end

--// Remembers whether auto save is on and its interval (not the config, that follows what you load)
function SaveManager:SaveAutoSaveSettings(): (boolean, string?)
	local AutoSavePath = GetAutoSavePath()
	if AutoSavePath == false then
		return false, "Invalid path provided"
	end

	SaveManager:CheckFolderTree()

	local SuccessEncode, Encoded = pcall(HttpService.JSONEncode, HttpService, {
		enabled = SaveManager.AutoSave,
		interval = SaveManager.AutoSaveInterval,
	})
	if not SuccessEncode then
		return false, "Failed to encode auto save settings"
	end

	local SuccessWrite, ErrorMessage = pcall(writefile, AutoSavePath, Encoded)
	if not SuccessWrite then
		return false, ErrorMessage
	end

	return true
end

function SaveManager:LoadAutoSaveSettings(): (boolean, number)
	local AutoSavePath = GetAutoSavePath()
	if AutoSavePath == false or not isfile(AutoSavePath) then
		return SaveManager.AutoSaveByDefault, SaveManager.AutoSaveInterval
	end

	local SuccessRead, Content = pcall(readfile, AutoSavePath)
	if not SuccessRead then
		return SaveManager.AutoSaveByDefault, SaveManager.AutoSaveInterval
	end

	local SuccessDecode, Decoded = pcall(HttpService.JSONDecode, HttpService, Content)
	if not SuccessDecode or typeof(Decoded) ~= "table" then
		return SaveManager.AutoSaveByDefault, SaveManager.AutoSaveInterval
	end

	if typeof(Decoded.interval) == "number" then
		SaveManager:SetAutoSaveInterval(Decoded.interval)
	end

	return Decoded.enabled == true, SaveManager.AutoSaveInterval
end

--// GUI \\--
function SaveManager:BuildConfigSection(Tab: any, IconName: string)
	assert(SaveManager.Library, "Library is not set, call SaveManager:SetLibrary(Library) first.")
	local ConfigurationBox = Tab:AddGroupbox({
        Side = "Right",
        Name = "Configuration",
        IconName = IconName or "folder-cog",
    })

	local ConfigNameInput, ConfigList, ConfigJSONInput, AutoloadConfigLabel

	local function RefreshList()
		ConfigList:SetValues(SaveManager:RefreshConfigList())
		ConfigList:SetValue(nil)
	end

	local function RefreshAutoloadConfigLabel()
		local AutoloadConfigName, Success, _ErrorMessage, ForAccount = SaveManager:GetAutoloadConfig()

		--// An older / overridden GetAutoloadConfig may not return ForAccount: check this account's file
		if Success and ForAccount == nil then
			ForAccount = SaveManager:GetAutoloadConfigFor(true) == AutoloadConfigName
		end
		AutoloadConfigLabel:SetText(if Success
			then string.format("Current autoload config: %s (%s)", AutoloadConfigName, if ForAccount then "this account" else "all accounts")
			else "Current autoload config: none")
		if ConfigList then
			RefreshList()
		end
	end

	--// Create
	ConfigurationBox:AddInput("SaveManager_ConfigName", {
		Text = "Config Name"
	})

	ConfigurationBox:AddButton("Create Config", function()
		local ConfigName = ConfigNameInput.Value
		if IsStringEmpty(ConfigName) then
			SaveManager.Library:Notify({
				Title = "Empty Config Name",
				Description = "Config name cannot be empty.",
				Time = 3,
				Icon = "triangle-alert"
			})
			return
		end

		if IsReservedName(ConfigName) then
			SaveManager.Library:Notify({
				Title = "Invalid Config Name",
				Description = string.format("Invalid config name provided: %q", ConfigName),
				Time = 3,
				Icon = "triangle-alert"
			})
			return
		end

		local Success, ErrorMessage = SaveManager:Save(ConfigName)
		if not Success then
			SaveManager.Library:Notify({
				Title = "Error",
				Description = string.format("Failed to create config %q: %s", ConfigName, ErrorMessage),
				Icon = "circle-x",
			})
			return
		end

		SaveManager.Library:Notify({
			Title = "Config Created",
			Description = string.format("Successfully created config %q.", ConfigName),
			Time = 3,
			Icon = "circle-check"
		})
		SaveManager:SetAutoSaveConfig(ConfigName)
		RefreshList()
	end)

	ConfigurationBox:AddDivider()

	--// Manage
	ConfigurationBox:AddDropdown("SaveManager_ConfigList", {
		Text = "Config List",

		Values = SaveManager:RefreshConfigList(),
		AllowNull = true,
		Multi = false,

		--// Selecting a config makes it the auto save config (it is only written once a setting changes)
		Callback = function(Value)
			if not IsStringEmpty(Value) and Value ~= SaveManager.AutoSaveConfig then
				SaveManager:SetAutoSaveConfig(Value, nil, true)
			end
		end,

		FormatDisplayValue = function(Value: any)
			if Value == SaveManager.AutoloadConfig then
				return string.format("%s (Autoload)", Value)
			end
			return Value
		end,
		FormatListValue = function(Value: any)
			if Value == SaveManager.AutoloadConfig then
				return string.format("%s (Autoload)", Value)
			end
			return Value
		end
	})

	ConfigurationBox:AddButton("Load", function()
		local ConfigName = ConfigList.Value
		if IsStringEmpty(ConfigName) then
			SaveManager.Library:Notify({
				Title = "No Config Selected",
				Description = "Please select a config first.",
				Time = 3,
				Icon = "triangle-alert"
			})
			return
		end

		local Success, ErrorMessage = SaveManager:Load(ConfigName)
		if not Success then
			SaveManager.Library:Notify({
				Title = "Error",
				Description = string.format("Failed to load config %q: %s", ConfigName, ErrorMessage),
				Icon = "circle-x"
			})
			return
		end

		SaveManager.Library:Notify({
			Title = "Config Loaded",
			Description = string.format("Successfully loaded config %q.", ConfigName),
			Time = 3,
			Icon = "circle-check"
		})
	end):AddButton({
		Text = "Overwrite",
		DoubleClick = true,
		Func = function()
			local ConfigName = ConfigList.Value
			if IsStringEmpty(ConfigName) then
				SaveManager.Library:Notify({
					Title = "No Config Selected",
					Description = "Please select a config first.",
					Time = 3,
					Icon = "triangle-alert",
				})
				return
			end

			local Success, ErrorMessage = SaveManager:Save(ConfigName)
			if not Success then
				SaveManager.Library:Notify({
					Title = "Error",
					Description = string.format("Failed to overwrite config %q: %s", ConfigName, ErrorMessage),
					Icon = "circle-x"
				})
				return
			end

			SaveManager:SetAutoSaveConfig(ConfigName)
			SaveManager.Library:Notify({
				Title = "Config Overwritten",
				Description = string.format("Successfully overwrote config %q.", ConfigName),
				Time = 3,
				Icon = "circle-check"
			})
		end
	})

	ConfigurationBox:AddButton({
		Text = "Delete",
		DoubleClick = true,
		Func = function()
			local ConfigName = ConfigList.Value
			if IsStringEmpty(ConfigName) then
				SaveManager.Library:Notify({
					Title = "No Config Selected",
					Description = "Please select a config first.",
					Time = 3,
					Icon = "triangle-alert",
				})
				return
			end

			local Success, ErrorMessage = SaveManager:Delete(ConfigName)
			if not Success then
				SaveManager.Library:Notify({
					Title = "Error",
					Description = string.format("Failed to delete config %q: %s", ConfigName, ErrorMessage),
					Time = 3,
					Icon = "circle-x",
				})
				return
			end

			SaveManager.Library:Notify({
				Title = "Config Deleted",
				Description = string.format("Successfully deleted config %q.", ConfigName),
				Time = 3,
				Icon = "circle-check"
			})
			RefreshAutoloadConfigLabel()
		end
	}):AddButton("Export", function()
		local EncodedData, Success, ErrorMessage = SaveManager:SaveJSON()
		if not Success then
			SaveManager.Library:Notify({
				Title = "Error",
				Description = tostring(ErrorMessage),
				Icon = "circle-x"
			})
			return
		end

		ConfigJSONInput:SetValue(EncodedData)
		if setclipboard then
			setclipboard(EncodedData)
			SaveManager.Library:Notify({
				Title = "Copied to Clipboard",
				Description = "Successfully copied the exported config to your clipboard.",
				Time = 3,
				Icon = "circle-check",
			})
		else
			SaveManager.Library:Notify({
				Title = "Config Exported",
				Description = "Config has been exported to the JSON field.",
				Time = 3,
				Icon = "circle-check",
			})
		end
	end)

	ConfigurationBox:AddButton("Refresh List", RefreshList)

	ConfigurationBox:AddDivider()

	--// Autoload Config
	AutoloadConfigLabel = ConfigurationBox:AddLabel("Current autoload config: none", true)

	ConfigurationBox:AddDropdown("SaveManager_AutoloadScope", {
		Text = "Autoload For",
		Values = { "All Accounts", "This Account" },
		Default = "All Accounts",
		Tooltip = "This Account: only this Roblox account autoloads the config. It wins over All Accounts.",
	})

	local function IsAccountScope(): boolean
		local Scope = SaveManager.Library.Options.SaveManager_AutoloadScope
		return Scope ~= nil and Scope.Value == "This Account"
	end

	local function ScopeName(): string
		return if IsAccountScope() then "this account" else "all accounts"
	end

	ConfigurationBox:AddButton("Set Autoload", function()
		local ConfigName = ConfigList.Value
		if IsStringEmpty(ConfigName) then
			SaveManager.Library:Notify({
				Title = "No Config Selected",
				Description = "Please select a config first.",
				Time = 3,
				Icon = "triangle-alert"
			})
			return
		end

		local Success, ErrorMessage = SaveManager:SaveAutoloadConfig(ConfigName, IsAccountScope())
		if not Success then
			SaveManager.Library:Notify({
				Title = "Error",
				Description = string.format("Failed to set autoload config %q: %s", ConfigName, ErrorMessage),
				Icon = "circle-x"
			})
			return
		end

		SaveManager.Library:Notify({
			Title = "Autoload Config Set",
			Description = string.format("Autoload for %s set to %q.", ScopeName(), ConfigName),
			Time = 3,
			Icon = "circle-check"
		})
		RefreshAutoloadConfigLabel()
	end):AddButton({
		Text = "Reset Autoload",
		DoubleClick = true,
		Func = function()
			local Success, ErrorMessage = SaveManager:DeleteAutoLoadConfig(IsAccountScope())
			if not Success then
				SaveManager.Library:Notify({
					Title = "Error",
					Description = string.format("Failed to reset autoload config: %s", ErrorMessage),
					Icon = "circle-x"
				})
				return
			end

			SaveManager.Library:Notify({
				Title = "Autoload Config Reset",
				Description = string.format("Autoload for %s was reset.", ScopeName()),
				Time = 3,
				Icon = "circle-check"
			})
			RefreshAutoloadConfigLabel()
		end
	})

	ConfigurationBox:AddDivider()

	--// Auto Save
	local AutoSaveLabel = ConfigurationBox:AddLabel("Auto save: off")

	local function RefreshAutoSaveLabel()
		local Text

		if not SaveManager.AutoSave then
			Text = "Auto save: off"
		elseif SaveManager.AutoSaveConfig == nil then
			Text = "Auto save: no config"
		else
			Text = "Auto save: " .. SaveManager.AutoSaveConfig
		end

		AutoSaveLabel:SetText(Text)
	end
	SaveManager:OnAutoSaveChanged(RefreshAutoSaveLabel)

	local SavedAutoSaveEnabled, SavedAutoSaveInterval = SaveManager:LoadAutoSaveSettings()
	local RestoringAutoSave = false

	ConfigurationBox:AddToggle("SaveManager_AutoSave", {
		Text = "Auto Save",
		Default = false,
		Tooltip = "Saves your settings into the selected / loaded config as soon as they change.",
		Callback = function(Value)
			if Value then
				--// Enabling with a config selected in the list makes that the auto save config
				local SelectedConfig = ConfigList and ConfigList.Value
				if not IsStringEmpty(SelectedConfig) and SelectedConfig ~= SaveManager.AutoSaveConfig then
					SaveManager:SetAutoSaveConfig(SelectedConfig, nil, true)
				end

				if SaveManager.AutoSaveConfig == nil and ConfigList and not RestoringAutoSave then
					SaveManager.Library:Notify({
						Title = "Auto Save",
						Description = "Select, load or create a config to auto save into.",
						Time = 3,
						Icon = "triangle-alert",
					})
				end
			end

			SaveManager:SetAutoSave(Value)
			SaveManager:SaveAutoSaveSettings()
		end,
	})

	ConfigurationBox:AddSlider("SaveManager_AutoSaveInterval", {
		Text = "Backup Save Interval",
		Tooltip = "Changes are saved right away. This is an extra check for anything that isn't caught.",
		Default = SavedAutoSaveInterval,
		Min = 1,
		Max = 60,
		Rounding = 0,
		Suffix = "s",
		Callback = function(Value)
			SaveManager:SetAutoSaveInterval(Value)
			SaveManager:SaveAutoSaveSettings()
		end,
	})

	ConfigurationBox:AddButton("Save Now", function()
		local SelectedConfig = ConfigList and ConfigList.Value
		if SaveManager.AutoSaveConfig == nil and not IsStringEmpty(SelectedConfig) then
			SaveManager:SetAutoSaveConfig(SelectedConfig)
		end

		if SaveManager.AutoSaveConfig == nil then
			SaveManager.Library:Notify({
				Title = "Auto Save",
				Description = "No auto save config. Select, load or create one first.",
				Time = 3,
				Icon = "triangle-alert",
			})
			return
		end

		local Saved, ErrorMessage = SaveManager:RunAutoSave()
		if ErrorMessage then
			SaveManager.Library:Notify({
				Title = "Error",
				Description = string.format("Failed to save %q: %s", SaveManager.AutoSaveConfig, ErrorMessage),
				Icon = "circle-x",
			})
			return
		end

		SaveManager.Library:Notify({
			Title = "Config Saved",
			Description = if Saved
				then string.format("Saved to %q.", SaveManager.AutoSaveConfig)
				else string.format("%q is already up to date.", SaveManager.AutoSaveConfig),
			Time = 3,
			Icon = "circle-check",
		})
	end)

	--// Save one last time when the script unloads
	SaveManager.Library:OnUnload(function()
		if SaveManager.AutoSave and SaveManager.AutoSaveConfig and not AutoSaveState.WaitForChange then
			SaveManager:RunAutoSave()
		end
		SaveManager.AutoSave = false
	end)

	ConfigurationBox:AddDivider()

	--// Import & Export
	ConfigurationBox:AddInput("SaveManager_JSON", {
		Text = "Config JSON"
	})

	ConfigurationBox:AddButton({
		Text = "Import Config",
		DoubleClick = true,
		Func = function()
			local ConfigJSON = ConfigJSONInput.Value
			if IsStringEmpty(ConfigJSON) then
				SaveManager.Library:Notify({
					Title = "Empty JSON",
					Description = "Configuration JSON cannot be empty.",
					Time = 3,
					Icon = "triangle-alert"
				})
				return
			end

			local Success, ErrorMessage = SaveManager:LoadJSON(ConfigJSON)
			if not Success then
				SaveManager.Library:Notify({
					Title = "Error",
					Description = string.format("Failed to import config: %s", ErrorMessage),
					Icon = "circle-x"
				})
				return
			end

			SaveManager.Library:Notify({
				Title = "Config Imported",
				Description = "Successfully imported the configuration.",
				Time = 3,
				Icon = "circle-check"
			})
		end
	})

	--// Set variables
	ConfigNameInput, ConfigList, ConfigJSONInput =
		SaveManager.Library.Options.SaveManager_ConfigName,
		SaveManager.Library.Options.SaveManager_ConfigList,
		SaveManager.Library.Options.SaveManager_JSON

	--// Refresh
	RefreshAutoloadConfigLabel()
	SaveManager:SetIgnoreIndexes({
		"SaveManager_ConfigList",
		"SaveManager_ConfigName",
		"SaveManager_JSON",
		"SaveManager_AutoSave",
		"SaveManager_AutoSaveInterval",
		"SaveManager_AutoloadScope",
	})

	--// Restore auto save state from last session
	if SavedAutoSaveEnabled then
		RestoringAutoSave = true
		SaveManager.Library.Toggles.SaveManager_AutoSave:SetValue(true)
		RestoringAutoSave = false
	end
	RefreshAutoSaveLabel()

	return ConfigurationBox
end

SaveManager:BuildFolderTree()
return SaveManager
