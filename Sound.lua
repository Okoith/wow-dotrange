local _, ns = ...

-- Sound und Aufblinken beim Verlassen der Nahkampfreichweite
-- (Zustand 3 = "melee" -> near/far/inactive). Die Entscheidung fällt einmal (leftMelee)
-- und gilt für beide Signale; jedes lässt sich einzeln ein- und ausschalten.
--
-- Regeln (für Sound und Aufblinken gleich):
-- - Nur im Kampf (ns.inCombat), nie im Bearbeitungsmodus.
-- - "Auch bei Zielwechsel" aus: kein Sound, wenn der Übergang durch PLAYER_TARGET_CHANGED,
--   den Tod des Ziels oder ein fehlendes Ziel entsteht. Nach einem Zielwechsel zählt erst
--   der nächste Übergang, nachdem der neue Zustand einmal sicher festgestellt wurde.
-- - Geheimer Wert oder fehlgeschlagener pcall: kein Sound, nur Debug-Eintrag.
-- - Feste Sperre: nach einem Signal 1,0 s lang kein weiteres (GetTime()).
--
-- Es werden nur die Zustandszahlen von Display:Update() verglichen (0-3, nie geheim);
-- Werte aus Unit-APIs laufen über Display.SafeBool (pcall + issecretvalue).

local Sound = {}
ns.Sound = Sound

local L = ns.L
local issecret = issecretvalue or function() return false end

local LOCK_SECONDS = 1.0
local MELEE = 3
local DEFAULT_CHANNEL = "Master"

-- Soundquellen wie in HolyAlert (Sounds.lua). Gespeichert wird nur ein Schlüssel (Text),
-- nie ein geheimer Wert:
--   "kit:<NAME>"  WoW-Sound über SOUNDKIT.<NAME>
--   "lsm:<name>"  bei LibSharedMedia-3.0 registrierter Sound
-- Eigene Sounddateien gibt es nicht.
Sound.FALLBACK_KEY = "kit:READY_CHECK"
local FALLBACK_KEY = Sound.FALLBACK_KEY

-- LibSharedMedia ist optional (embeds.xml, .pkgmeta). Ohne LSM werden nur WoW-Sounds angeboten.
local LSM = LibStub and LibStub("LibSharedMedia-3.0", true)
Sound.LSM = LSM

-- WoW-Sounds, dieselbe Liste wie HolyAlert. Alle Namen stehen in SoundKitConstants.lua,
-- github.com/Gethe/wow-ui-source, Interface/AddOns/Blizzard_SharedXML/Mainline/SoundKitConstants.lua
-- (Branch live, geprüft 2026-12-18): RAID_WARNING = 8959, READY_CHECK = 8960,
-- ALARM_CLOCK_WARNING_2 = 12867, ALARM_CLOCK_WARNING_3 = 12889,
-- RAID_BOSS_EMOTE_WARNING = 12197, PVP_THROUGH_QUEUE = 8459.
-- Angeboten wird nur, was zur Laufzeit in SOUNDKIT als Zahl existiert.
Sound.SOUNDKITS = {
  "RAID_WARNING",
  "READY_CHECK",
  "ALARM_CLOCK_WARNING_2",
  "ALARM_CLOCK_WARNING_3",
  "RAID_BOSS_EMOTE_WARNING",
  "PVP_THROUGH_QUEUE",
}
local offeredKit = {}
for _, name in ipairs(Sound.SOUNDKITS) do offeredKit[name] = true end

-- Tonkanäle laut warcraft.wiki.gg API:PlaySound und API:PlaySoundFile
-- (Master, Music, SFX, Ambience, Dialog), Reihenfolge wie in HolyAlert.
Sound.CHANNELS = { "Master", "SFX", "Dialog", "Music", "Ambience" }

local validChannel = {}
for _, channel in ipairs(Sound.CHANNELS) do validChannel[channel] = true end

local STATE_NAMES = { [3] = "melee", [2] = "near", [1] = "far", [0] = "inactive" }

local prevState            -- letzter Zustand; nil = noch keiner festgestellt
local targetChangePending  -- Zielwechsel, neuer Zustand noch nicht sicher festgestellt
local lastPlayed           -- GetTime() des letzten Sounds (Sperre)

local function now()
  local ok, t = pcall(GetTime)
  if ok and not issecret(t) and type(t) == "number" then return t end
  if not ok then ns.Debug:Error("GetTime", t) end
  return nil
end

---------------------------------------------------------------------------
-- Auflösen und Auswahlliste
---------------------------------------------------------------------------

local function soundKitID(name)
  local kit = SOUNDKIT
  if type(kit) ~= "table" then return nil end
  local id = kit[name]
  if id == nil or issecret(id) or type(id) ~= "number" then return nil end
  return id
end

-- LSM:Fetch mit noDefault = true liefert nil, wenn der Name nicht registriert ist
-- (LibSharedMedia-3.0.lua, lib:Fetch). Rückgabe: Pfad oder FileDataID, sonst nil.
local function lsmFetch(name)
  if not LSM then return nil end
  local ok, data = pcall(LSM.Fetch, LSM, LSM.MediaType.SOUND, name, true)
  if not ok then
    ns.Debug:Error("LSM:Fetch", data)
    return nil
  end
  if issecret(data) then return nil end
  if type(data) ~= "string" and type(data) ~= "number" then return nil end
  return data
end

local function kitLabel(name)
  return L["SOUND_KIT"]:format(L["KIT_" .. name])
end

local function lsmLabel(name)
  return L["SOUND_LSM"]:format(name)
end

-- Rückgabe: source ("kit" | "lsm"), Wert (SoundKit-ID bzw. Pfad/FileDataID), Anzeigename.
-- nil, wenn der Schlüssel nicht (mehr) auflösbar ist.
function Sound:Resolve(key)
  if type(key) ~= "string" then return nil end
  local source, value = key:match("^(%a+):(.+)$")
  if source == "kit" then
    local id = offeredKit[value] and soundKitID(value)
    if id then return "kit", id, kitLabel(value) end
  elseif source == "lsm" then
    local data = lsmFetch(value)
    if data then return "lsm", data, lsmLabel(value) end
  end
  return nil
end

-- Auswahlliste: erst WoW-Sounds, dann LSM-Sounds (von LSM alphabetisch sortiert).
-- Rückgabe: Liste von { key = ..., label = ... }
function Sound:List()
  local list = {}
  for _, name in ipairs(self.SOUNDKITS) do
    if soundKitID(name) then
      list[#list + 1] = { key = "kit:" .. name, label = kitLabel(name) }
    end
  end
  if LSM then
    local ok, names = pcall(LSM.List, LSM, LSM.MediaType.SOUND)
    if ok and type(names) == "table" then
      for _, name in ipairs(names) do
        -- "None" ist Stille (LSM registriert dafür den Wert 1)
        if type(name) == "string" and name ~= "None" and lsmFetch(name) then
          list[#list + 1] = { key = "lsm:" .. name, label = lsmLabel(name) }
        end
      end
    elseif not ok then
      ns.Debug:Error("LSM:List", names)
    end
  end
  return list
end

-- Migration alter Werte ohne Präfix (bis 3.3.0 stand dort der SOUNDKIT-Name):
-- in der neuen WoW-Liste -> "kit:<NAME>", sonst -> FALLBACK_KEY.
-- Werte mit Präfix bleiben, wie sie sind. Rückgabe: neuer Schlüssel, geändert (bool)
function Sound.MigrateKey(key)
  if type(key) == "string" and key:match("^%a+:.+$") then return key, false end
  if type(key) == "string" and offeredKit[key] then return "kit:" .. key, true end
  return FALLBACK_KEY, true
end

-- Profil migrieren (beim Laden und nach Profilwechsel, -kopie oder -reset)
function Sound:MigrateProfile(reason)
  local cfg = ns.db and ns.db.profile and ns.db.profile.rangeSound
  if type(cfg) ~= "table" then return end
  local old = cfg.sound
  local new, changed = self.MigrateKey(old)
  if not changed then return end
  cfg.sound = new
  ns.Debug:Add("rangeSoundMigration", {
    reason = reason, profile = ns.db:GetCurrentProfile(), old = old, new = new,
  })
end

---------------------------------------------------------------------------
-- Abspielen: PlaySound für SOUNDKIT, PlaySoundFile für LSM, beides in pcall.
---------------------------------------------------------------------------

-- Spielt einen Sound. Unbekannter oder nicht auflösbarer Schlüssel: Rückfall auf
-- FALLBACK_KEY mit Debug-Eintrag. Rückgabe: gespielt (bool), Grund falls nicht,
-- tatsächlich verwendeter Schlüssel, Quelle ("kit" | "lsm")
function Sound:Play(key, channel)
  local usedKey = key
  local source, value = self:Resolve(key)
  if not source then
    usedKey = FALLBACK_KEY
    source, value = self:Resolve(FALLBACK_KEY)
    ns.Debug:Add("rangeSoundFallback", { key = key, fallback = FALLBACK_KEY, resolved = source ~= nil })
  end
  if not source then return false, "noSound" end
  if not validChannel[channel] then channel = DEFAULT_CHANNEL end

  local ok, success
  if source == "kit" then
    ok, success = pcall(PlaySound, value, channel)
  else
    ok, success = pcall(PlaySoundFile, value, channel)
  end
  if not ok then
    ns.Debug:Error(source == "kit" and "PlaySound" or "PlaySoundFile", success)
    return false, "error", usedKey, source
  end
  -- Rückgabe laut API-Doku: willPlay (bool). Geheim oder unbekannt: als gespielt werten.
  if not issecret(success) and success == false then
    return false, "playSoundFalse", usedKey, source
  end
  return true, nil, usedKey, source
end

-- Button "Vorschau Aufblinken" in den Einstellungen (unabhängig von Kampf und Sperre)
function Sound.PreviewFlash()
  local flash, why = ns.Display.Flash()
  ns.Debug:Add("rangeFlashPreview", { style = ns.Display.GetStyle(), flash = flash, why = why })
end

-- Button "Vorschau" in den Einstellungen
function Sound:Preview()
  local cfg = ns.db.profile.rangeSound
  local played, why, usedKey, source = self:Play(cfg.sound, cfg.channel)
  ns.Debug:Add("rangeSoundPreview", {
    sound = cfg.sound, used = usedKey, source = source, channel = cfg.channel, played = played, why = why,
  })
end

-- Vor der Aktualisierung bei PLAYER_TARGET_CHANGED aufrufen
function Sound:OnTargetChanged()
  targetChangePending = true
end

-- Ursache des Übergangs: "targetChanged", "noTarget", "targetDead" oder "movement".
-- Zweite Rückgabe "secret"/"error", wenn ein benötigter Wert nicht lesbar war.
local function cause(targetPending)
  if targetPending then return "targetChanged" end
  local safeCall = ns.Display.SafeBool
  local exists, existsSecret, existsFailed = safeCall("UnitExists", UnitExists, "target")
  if existsSecret then return "unknown", "secret" end
  if existsFailed then return "unknown", "error" end
  if exists ~= true then return "noTarget" end
  local dead, deadSecret, deadFailed = safeCall("UnitIsDead", UnitIsDead, "target")
  if deadSecret then return "unknown", "secret" end
  if deadFailed then return "unknown", "error" end
  if dead == true then return "targetDead" end
  return "movement"
end

local function leftMelee(oldState, newState, targetPending, uncertain)
  local cfg = ns.db.profile.rangeSound
  local flashOn = ns.db.profile.flashOnLeave == true
  local reason, reasonUnclear = cause(targetPending)
  local played, usedKey, source = false, nil, nil
  local flash, flashWhy = false, nil
  local why

  if not cfg.enabled and not flashOn then
    why = "optionOff"
  elseif not ns.inCombat then
    why = "outOfCombat"
  elseif uncertain then
    why = uncertain                   -- "secret" / "error": Reichweite nicht sicher
  elseif not cfg.onTargetChange and reasonUnclear then
    why = reasonUnclear               -- Ursache nicht feststellbar
  elseif not cfg.onTargetChange and reason ~= "movement" then
    why = "targetChange"              -- Zielwechsel, Tod oder kein Ziel, Option aus
  else
    local t = now()
    if not t then
      why = "error"
    elseif lastPlayed and t - lastPlayed < LOCK_SECONDS then
      why = "lock"
    else
      -- Signal auslösen: Sound und Aufblinken nach derselben Entscheidung
      if cfg.enabled then
        played, why, usedKey, source = Sound:Play(cfg.sound, cfg.channel)
      else
        why = "soundOff"
      end
      if flashOn then
        flash, flashWhy = ns.Display.Flash()
      else
        flashWhy = "flashOff"
      end
      if played or flash then lastPlayed = t end
    end
  end

  ns.Debug:Add("rangeLeftSound", {
    from = STATE_NAMES[oldState],
    to = STATE_NAMES[newState],
    reason = reason,
    reasonUnclear = reasonUnclear,
    rangeUncertain = uncertain or nil,
    hidden = ns.Display.last.hidden,
    played = played,
    why = why,
    sound = cfg.sound,                -- eingestellter Schlüssel
    source = source,                  -- "kit" | "lsm" (nur wenn abgespielt wurde)
    key = usedKey,                    -- tatsächlich gespielter Schlüssel (nach Rückfall)
    channel = played and cfg.channel or nil,
    flash = flash,                    -- Aufblinken gespielt (bool)
    flashWhy = flashWhy,              -- Grund, falls nicht: flashOff / hidden / noAnimation / error
  })
end

-- Nach jeder Aktualisierung mit dem Zustand aus Display:Update() aufrufen
function Sound:OnState(state)
  if ns.Display.editMode then
    -- Bearbeitungsmodus: nie Sound oder Aufblinken; danach neu beginnen
    prevState, targetChangePending = nil, false
    return
  end
  local uncertain = ns.Display.last.uncertain
  local oldState = prevState
  local targetPending = targetChangePending
  prevState = state
  -- Der neue Zustand nach einem Zielwechsel gilt erst als festgestellt, wenn er sicher ist
  if targetChangePending and not uncertain then targetChangePending = false end

  if oldState ~= MELEE or state == MELEE then return end
  leftMelee(oldState, state, targetPending, uncertain)
end
