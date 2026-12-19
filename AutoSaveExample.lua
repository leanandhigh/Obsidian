--[[
    Auto Save test

    1. Run this script.
    2. UI Settings tab -> Configuration: pick a config in "Config List", or type a name in
       "Config Name" and press "Create Config". The selected / loaded / created config is the
       one auto save writes to. Just selecting one doesn't overwrite it: it is only saved
       after you change a setting.
    3. Turn on "Auto Save". The label under it shows "Auto save: on -> <your config>".
    4. Go to the "Test" tab and change the toggles / slider / dropdown / input / color.
       About half a second after each change the label shows "Last saved: HH:MM:SS".
    5. Press "Unload" (or rejoin), run the script again, select your config, press "Load"
       (or set it as autoload) - everything you changed is back, and Auto Save is still on.

    The "Test" tab also shows what auto save is doing right now.
]]

local Branch = "claude/vigilant-franklin-9cqnbm"

-- GitHub caches branch files for ~5 minutes after a push. Ask which commit the branch is on
-- and load the files from that exact commit, so you always run the newest version.
local Ref = Branch
pcall(function()
	local Response = game:HttpGet("https://api.github.com/repos/leanandhigh/Obsidian/commits/" .. Branch)
	local Sha = game:GetService("HttpService"):JSONDecode(Response).sha
	if typeof(Sha) == "string" and #Sha == 40 then
		Ref = Sha
	end
end)
print("[AutoSaveExample] loading from", Ref)

local repo = "https://raw.githubusercontent.com/leanandhigh/Obsidian/" .. Ref .. "/"
local Library = loadstring(game:HttpGet(repo .. "Library.lua"))()
local ThemeManager = loadstring(game:HttpGet(repo .. "addons/ThemeManager.lua"))()
local SaveManager = loadstring(game:HttpGet(repo .. "addons/SaveManager.lua"))()
local Options = Library.Options
local Toggles = Library.Toggles

local Window = Library:CreateWindow({
	Title = "Auto Save Test",
	Footer = "SaveManager auto save",
	NotifySide = "Right",
	ShowCustomCursor = true,
})

local Tabs = {
	Test = Window:AddTab("Test", "flask-conical"),
	["UI Settings"] = Window:AddTab("UI Settings", "settings"),
}

--// Settings to change - these are what gets auto saved
local Settings = Tabs.Test:AddGroupbox({
	Side = "Left",
	Name = "Change these",
	IconName = "sliders-horizontal",
})

Settings:AddToggle("TestToggle", {
	Text = "Test Toggle",
	Default = false,
})

Settings:AddToggle("TestToggleWithBind", {
	Text = "Toggle With Keybind",
	Default = false,
}):AddKeyPicker("TestKeybind", {
	Default = "F",
	Mode = "Toggle",
	Text = "Test Keybind",
	SyncToggleState = true,
})

Settings:AddSlider("TestSlider", {
	Text = "Test Slider",
	Default = 50,
	Min = 0,
	Max = 100,
	Rounding = 0,
})

Settings:AddDropdown("TestDropdown", {
	Text = "Test Dropdown",
	Values = { "Head", "Torso", "Random" },
	Default = 1,
})

Settings:AddDropdown("TestMultiDropdown", {
	Text = "Test Multi Dropdown",
	Values = { "Players", "NPCs", "Items" },
	Multi = true,
	Default = { "Players" },
})

Settings:AddInput("TestInput", {
	Text = "Test Input",
	Default = "hello",
	Placeholder = "type something",
})

Settings:AddLabel("Test Color"):AddColorPicker("TestColor", {
	Default = Color3.fromRGB(255, 0, 0),
	Title = "Test Color",
})

--// Live view of the auto save state
local Status = Tabs.Test:AddGroupbox({
	Side = "Right",
	Name = "Auto save status",
	IconName = "save",
})

local StatusLabel = Status:AddLabel("...", true)

local function UpdateStatus()
	StatusLabel:SetText(string.format(
		"Enabled: %s\nConfig: %s\nSaves %ss after a change (backup check every %ss)\nLast saved: %s",
		tostring(SaveManager.AutoSave),
		tostring(SaveManager.AutoSaveConfig or "none"),
		tostring(SaveManager.AutoSaveDelay),
		tostring(SaveManager.AutoSaveInterval),
		tostring(SaveManager.LastAutoSave or "never")
	))
end
SaveManager:OnAutoSaveChanged(UpdateStatus)

Status:AddButton("Notify on next auto save", function()
	local Notified = false
	SaveManager:OnAutoSaveChanged(function()
		if Notified or not SaveManager.LastAutoSave then
			return
		end
		Notified = true
		Library:Notify({
			Title = "Auto Saved",
			Description = string.format("Saved to %q at %s", SaveManager.AutoSaveConfig, SaveManager.LastAutoSave),
			Time = 3,
		})
	end)
	Library:Notify({ Title = "Auto Save", Description = "Now change something in the Test tab.", Time = 3 })
end)

Status:AddButton("Print config file", function()
	local Name = SaveManager.AutoSaveConfig
	if not Name then
		Library:Notify({ Title = "Auto Save", Description = "No auto save config yet.", Time = 3 })
		return
	end

	local Path = string.format("%s/settings/%s/%s.json", SaveManager.Folder, SaveManager.SubFolder, Name)
	if SaveManager.SubFolder == "" then
		Path = string.format("%s/settings/%s.json", SaveManager.Folder, Name)
	end

	local Ok, Content = pcall(readfile, Path)
	print(Ok and Content or ("Could not read " .. Path))
	Library:Notify({ Title = "Auto Save", Description = "Printed to the console (F9).", Time = 3 })
end)

--// Code API (same as the toggle / slider in the Configuration box)
-- SaveManager:SetAutoSaveConfig("MyConfig")
-- SaveManager:SetAutoSaveInterval(5)
-- SaveManager:SetAutoSave(true)
-- SaveManager:RunAutoSave()   -- save now if something changed

--// Menu
local MenuGroup = Tabs["UI Settings"]:AddGroupbox({
	Side = "Left",
	Name = "Menu",
	IconName = "wrench",
})

MenuGroup:AddToggle("KeybindMenuOpen", {
	Default = Library.KeybindFrame.Visible,
	Text = "Open Keybind Menu",
	Callback = function(Value)
		Library.KeybindFrame.Visible = Value
	end,
})

MenuGroup:AddLabel("Menu bind"):AddKeyPicker("MenuKeybind", {
	Default = "RightShift",
	NoUI = true,
	Text = "Menu keybind",
})

MenuGroup:AddButton("Unload", function()
	Library:Unload()
end)

Library.ToggleKeybind = Options.MenuKeybind

ThemeManager:SetLibrary(Library)
SaveManager:SetLibrary(Library)

SaveManager:IgnoreThemeSettings()
SaveManager:SetIgnoreIndexes({ "MenuKeybind" })

ThemeManager:SetFolder("AutoSaveTest")
SaveManager:SetFolder("AutoSaveTest/game")

SaveManager:BuildConfigSection(Tabs["UI Settings"]) -- adds Auto Save, Auto Save Interval and Save Now
ThemeManager:ApplyToTab(Tabs["UI Settings"])

SaveManager:LoadAutoloadConfig() -- also makes the autoload config the auto save config
UpdateStatus()
