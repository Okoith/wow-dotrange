local ADDON_NAME, ns = ...
local L = ns.L

-- Einstellungsmenü (SPEC 3.3) mit AceConfig-3.0 / AceConfigDialog-3.0,
-- eingetragen unter Einstellungen > AddOns. Profile über AceDBOptions-3.0 (SPEC 3.2).
-- Jede Änderung wird sofort angewendet (ns:Refresh), ohne /reload. Übernommen aus OwnDPS.

local Options = {}
ns.Options = Options

local AceConfig = LibStub("AceConfig-3.0", true)
local AceConfigDialog = LibStub("AceConfigDialog-3.0", true)
local AceDBOptions = LibStub("AceDBOptions-3.0", true)

---------------------------------------------------------------------------
-- Zugriff auf Profilwerte über info.arg = { "pfad", "zum", "schlüssel" }
---------------------------------------------------------------------------

local function resolve(path)
  local t = ns.db.profile
  for i = 1, #path - 1 do t = t[path[i]] end
  return t, path[#path]
end

local function get(info)
  local t, k = resolve(info.arg)
  return t[k]
end

local function set(info, value)
  local t, k = resolve(info.arg)
  t[k] = value
  ns.Debug:Add("setting", { [table.concat(info.arg, ".")] = value })
  ns:Refresh()
  ns.EditMode:Refresh()   -- Sperre und Skalierung im Bearbeitungsmodus-Dialog nachziehen
end

local function getColor(info)
  local t, k = resolve(info.arg)
  local c = t[k]
  return c.r, c.g, c.b
end

local function setColor(info, r, g, b)
  local t, k = resolve(info.arg)
  t[k] = { r = r, g = g, b = b }
  ns:Refresh()
end

---------------------------------------------------------------------------
-- Soundauswahl: Werte und Reihenfolge aus ns.Sound:List() (erst WoW, dann LSM), wie in
-- HolyAlert. Ein gespeicherter Schlüssel, der nicht mehr in der Liste ist (z. B. Addon mit
-- LSM-Sounds entfernt), erscheint als "<Name> (missing)", damit das Dropdown nicht leer ist.
-- Er wird nicht überschrieben; beim Abspielen greift der Rückfall auf kit:READY_CHECK.
---------------------------------------------------------------------------

local function soundValues()
  local values, sorting = {}, {}
  for _, entry in ipairs(ns.Sound:List()) do
    values[entry.key] = entry.label
    sorting[#sorting + 1] = entry.key
  end
  local current = ns.db.profile.rangeSound.sound
  if current ~= nil and values[current] == nil then
    local name = tostring(current):match("^%a+:(.+)$") or tostring(current)
    values[current] = L["SOUND_MISSING"]:format(name)
    sorting[#sorting + 1] = current
  end
  return values, sorting
end

---------------------------------------------------------------------------
-- Optionstabelle
---------------------------------------------------------------------------

local function buildOptions()
  local o = {
    type = "group",
    name = "DotRange",
    childGroups = "tab",
    args = {},
  }

  -- Addon-Version oben im Fenster, über den Tabs (ns.VERSION, zur Laufzeit aus der TOC gelesen)
  o.args.version = {
    type = "description", order = 0, width = "full",
    name = function() return L["OPT_VERSION"]:format(ns.VERSION) .. "\n" end,
  }

  -- Allgemein ---------------------------------------------------------------
  o.args.general = {
    type = "group", order = 1, name = L["TAB_GENERAL"],
    args = {
      -- Hinweis, wenn der Charakter keinen passenden Zauber kennt (SPEC 3.7)
      unavailable = {
        type = "description", order = 0, fontSize = "medium", width = "full",
        name = function() return "|cffff8020" .. L["NOT_AVAILABLE"] .. "|r\n" end,
        hidden = function() return ns.Spells.available end,
      },
      targetHeader = { type = "header", order = 10, name = L["OPT_TARGET"] },
      hideNoTarget = {
        type = "toggle", order = 11, name = L["OPT_HIDE_NO_TARGET"], width = "full",
        arg = { "hideNoTarget" }, get = get, set = set,
      },
      hostileOnly = {
        type = "toggle", order = 12, name = L["OPT_HOSTILE_ONLY"], desc = L["OPT_HOSTILE_ONLY_DESC"], width = "full",
        arg = { "hostileOnly" }, get = get, set = set,
      },
      visibilityHeader = { type = "header", order = 20, name = L["OPT_VISIBILITY"] },
      visibility = {
        type = "select", order = 21, name = L["OPT_VISIBILITY"], desc = L["OPT_VISIBILITY_DESC"],
        values = {
          always = L["VISIBILITY_ALWAYS"], combat = L["VISIBILITY_COMBAT"],
          instance = L["VISIBILITY_INSTANCE"], group = L["VISIBILITY_GROUP"],
        },
        sorting = { "always", "combat", "instance", "group" },
        arg = { "visibility" }, get = get, set = set,
      },
      hideInVehicle = {
        type = "toggle", order = 22, name = L["OPT_HIDE_VEHICLE"],
        arg = { "hideInVehicle" }, get = get, set = set,
      },
      positionHeader = { type = "header", order = 30, name = L["OPT_POSITION"] },
      positionNote = { type = "description", order = 31, name = L["OPT_POSITION_NOTE"] },
      locked = {
        type = "toggle", order = 32, name = L["OPT_LOCKED"], desc = L["OPT_LOCKED_DESC"],
        arg = { "locked" }, get = get, set = set,
      },
      resetPosition = {
        type = "execute", order = 33, name = L["OPT_RESET_POSITION"], desc = L["OPT_RESET_POSITION_DESC"],
        func = function() ns.EditMode:ResetPosition() end,
      },
      -- Sound und Aufblinken beim Verlassen der Nahkampfreichweite (Sound.lua)
      soundHeader = { type = "header", order = 40, name = L["OPT_LEAVE_MELEE"] },
      soundEnabled = {
        type = "toggle", order = 41, name = L["OPT_SOUND_LEFT"], desc = L["OPT_SOUND_LEFT_DESC"], width = "full",
        arg = { "rangeSound", "enabled" }, get = get, set = set,
      },
      flashEnabled = {
        type = "toggle", order = 41.1, name = L["OPT_FLASH"], desc = L["OPT_FLASH_DESC"], width = "full",
        arg = { "flashOnLeave" }, get = get, set = set,
      },
      soundTargetChange = {
        type = "toggle", order = 42, name = L["OPT_SOUND_TARGET_CHANGE"], desc = L["OPT_SOUND_TARGET_CHANGE_DESC"],
        width = "full",
        disabled = function()
          local p = ns.db.profile
          return not p.rangeSound.enabled and not p.flashOnLeave
        end,
        arg = { "rangeSound", "onTargetChange" }, get = get, set = set,
      },
      soundKit = {
        type = "select", order = 43, name = L["OPT_SOUND_KIT"], desc = L["OPT_SOUND_KIT_DESC"],
        width = "double",
        values = function() return (soundValues()) end,
        sorting = function() return select(2, soundValues()) end,
        arg = { "rangeSound", "sound" }, get = get, set = set,
      },
      soundChannel = {
        type = "select", order = 44, name = L["OPT_SOUND_CHANNEL"], desc = L["OPT_SOUND_CHANNEL_DESC"],
        values = function()
          local values = {}
          for _, channel in ipairs(ns.Sound.CHANNELS) do values[channel] = L["CHANNEL_" .. channel:upper()] end
          return values
        end,
        sorting = ns.Sound.CHANNELS,
        arg = { "rangeSound", "channel" }, get = get, set = set,
      },
      soundPreview = {
        type = "execute", order = 45, name = L["OPT_SOUND_PREVIEW"], desc = L["OPT_SOUND_PREVIEW_DESC"],
        func = function() ns.Sound:Preview() end,
      },
      flashPreview = {
        type = "execute", order = 46, name = L["OPT_FLASH_PREVIEW"], desc = L["OPT_FLASH_PREVIEW_DESC"],
        func = function() ns.Sound.PreviewFlash() end,
      },
      debugHeader = { type = "header", order = 90, name = L["OPT_DEBUG"] },
      debug = {
        type = "toggle", order = 91, name = L["OPT_DEBUG"], desc = L["OPT_DEBUG_DESC"], width = "full",
        get = function() return ns.Debug:IsEnabled() end,
        set = function(_, value)
          if not value then ns.Debug:Add("debugOff") end
          ns.Debug:SetEnabled(value)
        end,
      },
    },
  }

  -- Darstellung -------------------------------------------------------------
  o.args.appearance = {
    type = "group", order = 2, name = L["TAB_APPEARANCE"],
    args = {
      styleHeader = { type = "header", order = 1, name = L["OPT_STYLE"] },
      style = {
        type = "select", order = 2, name = L["OPT_STYLE"], desc = L["OPT_STYLE_DESC"],
        values = function()
          local values = {}
          for _, style in ipairs(ns.Display.STYLES) do values[style] = L["STYLE_" .. style:upper()] end
          return values
        end,
        sorting = ns.Display.STYLES,
        arg = { "style" }, get = get, set = set,
      },
      barText = {
        type = "toggle", order = 3, name = L["OPT_BAR_TEXT"], desc = L["OPT_BAR_TEXT_DESC"],
        disabled = function() return ns.db.profile.style ~= "bar" end,
        arg = { "barText" }, get = get, set = set,
      },
      colorsHeader = { type = "header", order = 10, name = L["OPT_COLORS"] },
      colorMelee = {
        type = "color", order = 11, name = L["COLOR_MELEE"], desc = L["COLOR_MELEE_DESC"],
        arg = { "colors", "melee" }, get = getColor, set = setColor,
      },
      colorNear = {
        type = "color", order = 12, name = L["COLOR_NEAR"], desc = L["COLOR_NEAR_DESC"],
        arg = { "colors", "near" }, get = getColor, set = setColor,
      },
      colorMedium = {
        type = "color", order = 13, name = L["COLOR_MEDIUM"], desc = L["COLOR_MEDIUM_DESC"],
        arg = { "colors", "medium" }, get = getColor, set = setColor,
      },
      colorOff = {
        type = "color", order = 14, name = L["COLOR_OFF"], desc = L["COLOR_OFF_DESC"],
        arg = { "colors", "off" }, get = getColor, set = setColor,
      },
      colorBorder = {
        type = "color", order = 15, name = L["COLOR_BORDER"],
        arg = { "colors", "border" }, get = getColor, set = setColor,
      },
      sizeHeader = { type = "header", order = 20, name = L["OPT_SIZE"] },
      boxSize = {
        type = "range", order = 21, name = L["OPT_BOX_SIZE"], min = 12, max = 48, step = 1,
        arg = { "boxSize" }, get = get, set = set,
      },
      borderSize = {
        type = "range", order = 22, name = L["OPT_BORDER_SIZE"], min = 0, max = 4, step = 1,
        arg = { "borderSize" }, get = get, set = set,
      },
      scale = {
        type = "range", order = 23, name = L["OPT_SCALE"], min = 0.5, max = 3, step = 0.05, isPercent = true,
        arg = { "scale" }, get = get,
        set = function(info, value) set(info, ns.RoundScale(value)) end,
      },
      alpha = {
        type = "range", order = 24, name = L["OPT_ALPHA"], min = 0.2, max = 1, step = 0.05, isPercent = true,
        arg = { "alpha" }, get = get, set = set,
      },
    },
  }

  -- M+-Statistik (Stats.lua) -------------------------------------------------
  o.args.stats = {
    type = "group", order = 3, name = L["TAB_STATS"],
    args = {
      note = { type = "description", order = 1, name = L["OPT_STATS_NOTE"] .. "\n" },
      enabled = {
        type = "toggle", order = 2, name = L["OPT_STATS_ENABLED"], width = "full",
        get = function() return ns.db.profile.stats.enabled end,
        set = function(_, value)
          ns.Debug:Add("setting", { ["stats.enabled"] = value })
          ns.Stats:SetEnabled(value)
        end,
      },
      showWindow = {
        type = "toggle", order = 3, name = L["OPT_STATS_WINDOW"], width = "full",
        arg = { "stats", "showWindow" }, get = get, set = set,
      },
      lastRun = {
        type = "execute", order = 4, name = L["OPT_STATS_SHOW_LAST"],
        disabled = function() return ns.db.char.mplusLast == nil end,
        func = function() ns.Stats:ShowWindow(ns.db.char.mplusLast) end,
      },
      overviewHeader = { type = "header", order = 10, name = L["OPT_STATS_OVERVIEW"] },
      overview = {
        type = "description", order = 11, fontSize = "medium", width = "full",
        name = function()
          local list = ns.Stats:Overview()
          if #list == 0 then return L["OPT_STATS_EMPTY"] end
          local lines = {}
          for _, e in ipairs(list) do
            lines[#lines + 1] = L["OPT_STATS_LINE"]:format(e.name, e.runs,
              ns.Stats.FormatPct(e.best), ns.Stats.FormatPct(e.avg))
          end
          return table.concat(lines, "\n")
        end,
      },
      resetHeader = { type = "header", order = 20, name = "" },
      reset = {
        type = "execute", order = 21, name = L["OPT_STATS_RESET"], desc = L["OPT_STATS_RESET_DESC"],
        confirm = true, confirmText = L["OPT_STATS_RESET_CONFIRM"],
        func = function()
          ns.Stats:Reset()
          ns.Print(L["STATS_RESET_DONE"])
        end,
      },
    },
  }

  -- Profile: "Kopieren von", Zurücksetzen usw. (AceDBOptions-3.0) ------------
  if AceDBOptions then
    o.args.profiles = AceDBOptions:GetOptionsTable(ns.db)
    o.args.profiles.order = 100
  end

  return o
end

---------------------------------------------------------------------------
-- Registrieren und Öffnen
---------------------------------------------------------------------------

function Options:Init()
  if not (AceConfig and AceConfigDialog) then
    ns.Debug:Error("Options", "AceConfig-3.0 missing")
    return
  end
  local ok, err = pcall(function()
    AceConfig:RegisterOptionsTable(ADDON_NAME, buildOptions())
    -- Seit Ace3 r1390 (WoW 12.0) muss die zweite Rückgabe an Settings.OpenToCategory
    -- weitergegeben werden (Ace3 changelog.txt, bei OwnDPS getestet).
    local _, categoryID = AceConfigDialog:AddToBlizOptions(ADDON_NAME, "DotRange")
    self.categoryID = categoryID
  end)
  if not ok then ns.Debug:Error("Options:Init", err) end
end

-- Rückgabe true, wenn das Menü verfügbar ist (auch wenn es im Kampf gesperrt ist)
function Options:Open()
  if not self.categoryID then return false end
  -- C_SettingsUtil.OpenSettingsPanel ist als HasRestrictions markiert: im Kampf nicht aufrufen
  if InCombatLockdown() then
    ns.Print(L["NOT_IN_COMBAT"])
    return true
  end
  local ok, err = pcall(Settings.OpenToCategory, self.categoryID)
  if not ok then
    ns.Debug:Error("OpenToCategory", err)
    return false
  end
  return true
end

-- Offenes Menü aktualisieren, wenn sich etwas außerhalb davon ändert
function Options:Notify()
  local registry = LibStub("AceConfigRegistry-3.0", true)
  if registry then pcall(registry.NotifyChange, registry, ADDON_NAME) end
end

local function editModeShown()
  if not EditModeManagerFrame then return "missing" end
  local ok, shown = pcall(EditModeManagerFrame.IsShown, EditModeManagerFrame)
  return ok and shown or "error"
end

-- Eigenständiges AceConfigDialog-Fenster, für den Button im Bearbeitungsmodus.
-- Settings.OpenToCategory lief dort bei OwnDPS ohne Fehler, zeigte aber kein Fenster.
-- Das AceGUI-Fenster liegt in der Ebene FULLSCREEN_DIALOG, der Bearbeitungsmodus in DIALOG.
function Options:OpenStandalone()
  if not AceConfigDialog then return false end
  local ok, err = pcall(AceConfigDialog.Open, AceConfigDialog, ADDON_NAME)
  local openFrame = AceConfigDialog.OpenFrames and AceConfigDialog.OpenFrames[ADDON_NAME]
  local okShown, frameShown = false, nil
  if openFrame and openFrame.frame then
    okShown, frameShown = pcall(openFrame.frame.IsShown, openFrame.frame)
  end
  ns.Debug:Add("optionsStandalone", {
    ok = ok,
    err = err,
    editModeShown = editModeShown(),
    frameShown = okShown and frameShown or false,
  })
  if not ok then ns.Debug:Error("AceConfigDialog:Open", err) end
  return ok
end
