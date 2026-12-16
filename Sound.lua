local _, ns = ...

-- Sound beim Verlassen der Nahkampfreichweite (Zustand 3 = "melee" -> near/far/inactive).
--
-- Regeln:
-- - Nur im Kampf (ns.inCombat), nie im Bearbeitungsmodus.
-- - "Auch bei Zielwechsel" aus: kein Sound, wenn der Übergang durch PLAYER_TARGET_CHANGED,
--   den Tod des Ziels oder ein fehlendes Ziel entsteht. Nach einem Zielwechsel zählt erst
--   der nächste Übergang, nachdem der neue Zustand einmal sicher festgestellt wurde.
-- - Geheimer Wert oder fehlgeschlagener pcall: kein Sound, nur Debug-Eintrag.
-- - Feste Sperre: nach einem Sound 1,0 s lang kein weiterer Sound (GetTime()).
--
-- Es werden nur die Zustandszahlen von Display:Update() verglichen (0-3, nie geheim);
-- Werte aus Unit-APIs laufen über Display.SafeBool (pcall + issecretvalue).

local Sound = {}
ns.Sound = Sound

local issecret = issecretvalue or function() return false end

local LOCK_SECONDS = 1.0
local MELEE = 3
local FALLBACK_KEY = "READY_CHECK"
local DEFAULT_CHANNEL = "Master"

-- Auswahlliste. Alle Schlüssel stehen in SOUNDKIT, Quelle:
-- github.com/Gethe/wow-ui-source, Interface/AddOns/Blizzard_SharedXML/Mainline/SoundKitConstants.lua
-- (Branch live, Commit ff5f9e7 "12.1.7 (71423)"). Zur Laufzeit wird trotzdem geprüft,
-- ob der Schlüssel existiert, sonst Rückfall auf READY_CHECK.
Sound.KEYS = {
  "READY_CHECK",                  -- = 8960, SoundKitConstants.lua; auch warcraft.wiki.gg API:PlaySound
  "RAID_WARNING",                 -- = 8959, SoundKitConstants.lua
  "RAID_BOSS_EMOTE_WARNING",      -- = 12197, SoundKitConstants.lua
  "UI_RAID_BOSS_WHISPER_WARNING", -- = 37666, SoundKitConstants.lua
  "ALARM_CLOCK_WARNING_3",        -- = 12889, SoundKitConstants.lua
  "MAP_PING",                     -- = 3175, SoundKitConstants.lua
}

-- Tonkanäle laut warcraft.wiki.gg API:PlaySound (Master, Music, SFX, Ambience, Dialog);
-- angeboten werden Master, SFX und Dialog.
Sound.CHANNELS = { "Master", "SFX", "Dialog" }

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

-- SOUNDKIT[key] prüfen, sonst READY_CHECK. Rückgabe: soundKitID, verwendeter Schlüssel
function Sound:Resolve(key)
  local kit = SOUNDKIT
  if type(kit) ~= "table" then return nil end
  local id = type(key) == "string" and kit[key] or nil
  if id ~= nil and not issecret(id) and type(id) == "number" then return id, key end
  id = kit[FALLBACK_KEY]
  if id ~= nil and not issecret(id) and type(id) == "number" then return id, FALLBACK_KEY end
  return nil
end

-- Spielt einen Sound. Rückgabe: gespielt (bool), Grund falls nicht, verwendeter Schlüssel
function Sound:Play(key, channel)
  local id, usedKey = self:Resolve(key)
  if not id then return false, "noSoundKit" end
  if not validChannel[channel] then channel = DEFAULT_CHANNEL end
  local ok, success = pcall(PlaySound, id, channel)
  if not ok then
    ns.Debug:Error("PlaySound", success)
    return false, "error", usedKey
  end
  -- Rückgabe laut API-Doku: success (bool). Geheim oder unbekannt: als gespielt werten.
  if not issecret(success) and success == false then
    return false, "playSoundFalse", usedKey
  end
  return true, nil, usedKey
end

-- Button "Vorschau" in den Einstellungen
function Sound:Preview()
  local cfg = ns.db.profile.rangeSound
  local played, why, usedKey = self:Play(cfg.sound, cfg.channel)
  ns.Debug:Add("rangeSoundPreview", {
    sound = cfg.sound, used = usedKey, channel = cfg.channel, played = played, why = why,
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
  local reason, reasonUnclear = cause(targetPending)
  local played, usedKey = false, nil
  local why

  if not cfg.enabled then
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
      played, why, usedKey = Sound:Play(cfg.sound, cfg.channel)
      if played then lastPlayed = t end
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
    sound = played and usedKey or nil,
    channel = played and cfg.channel or nil,
  })
end

-- Nach jeder Aktualisierung mit dem Zustand aus Display:Update() aufrufen
function Sound:OnState(state)
  if ns.Display.editMode then
    -- Bearbeitungsmodus: nie Sound; danach neu beginnen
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
