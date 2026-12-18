local ADDON_NAME, ns = ...
local L = ns.L

-- M+-Statistik "Zeit in Reichweite" (SPEC Abschnitt 7).
--
-- Gemessen wird nur während eines Mythisch+-Laufs, mit eigenem Ticker (0,2 s), unabhängig
-- davon, ob die Anzeige sichtbar ist. Gezählt wird nur, wenn der Spieler im Kampf ist, lebt
-- und ein angreifbares Ziel hat. "In Reichweite" ist dieselbe Bedingung wie für 3 Boxen.
--
-- Ab 3.2.0 zusätzlich nach Abschnitten wie WarpDeplete: Trash, Boss 1, Trash, Boss 2 ...
-- Trash gehört zum nächsten gepullten Boss; Trash nach dem letzten Boss ist ein eigener
-- Abschnitt. Ein Wipe zählt zum selben Boss-Abschnitt.
--
-- Der laufende Messstand liegt in db.char.mplusCurrent (nur Zahlen und lesbare Texte, nie
-- geheime Werte), damit die Messung nach /reload weiterläuft. Abgeschlossene Läufe landen in
-- db.char.mplus[mapID].
--
-- Jeder API-Aufruf steht in pcall, jedes Ergebnis wird auf Secret Values geprüft,
-- Unbekanntes wird geloggt statt geraten.
--
-- Teile der Bosslisten- und Namenslogik sind nach WarpDeplete (https://github.com/happenslol/
-- WarpDeplete, MIT-Lizenz, Copyright (c) 2021 Hilmar Wiegand) übernommen und angepasst:
-- State.lua UpdateObjectives/LoadKeyDetails, Util.lua getEJInstanceID/formatObjectiveName.

local Stats = {}
ns.Stats = Stats

local issecret = issecretvalue or function() return false end

local TICK_INTERVAL = 0.2
local MAX_TICK_GAP = 1.0          -- größere Lücken (Ladebildschirm, Reload) nicht zählen
local MIN_TOTAL = 30              -- Sekunden, darunter wird ein Lauf nicht gewertet
local MIN_CATEGORY = 10           -- Sekunden, Mindestzeit für Boss-/Trash-Wert und Abschnitte
local TICK_LOG_INTERVAL = 30      -- Zwischenstand im Debug-Log
local RESUME_MAX_AGE = 2 * 3600   -- gespeicherten Lauf höchstens so lange fortsetzen
local ENDED_GUARD = 90 * 60       -- nach Abschluss im selben Dungeon nicht neu starten
local RESET_CONFIRM_SECONDS = 15
local MAX_CRITERIA = 20
local EPSILON = 0.05              -- Toleranz für Gleitkomma-Summen (50 x 0,2 s = 9,9999...)
local CRITERIA_TYPE_DUNGEON_ENCOUNTER = 165   -- assetID = DungeonEncounterID (WarpDeplete)

Stats.CATEGORIES = { "total", "boss", "trash" }

local ticker
local lastTickTime
local lastTickLog = 0
local pendingWindow = false
local resetRequestedAt
-- Vorherige Bestwerte des zuletzt beendeten Laufs, nur zur Laufzeit (nicht gespeichert),
-- für den Tooltip "Neuer Bestwert (vorher x)": { at = result.at, total = x, segments = { [key] = x } }
local previousBests
local ejNames                    -- [DungeonEncounterID] = Name aus dem Dungeonkompendium
local ejSelected = false         -- EJ_SelectInstance in dieser Sitzung schon aufgerufen
local lastBossesSignature

---------------------------------------------------------------------------
-- Hilfen
---------------------------------------------------------------------------

local function pack(...)
  return { n = select("#", ...), ... }
end

-- API geschützt aufrufen. Rückgabe: ok, Ergebnisse ... (bei fehlender API ok = false)
local function try(where, fn, ...)
  if type(fn) ~= "function" then
    return false, "missing"
  end
  local res = pack(pcall(fn, ...))
  if not res[1] then
    ns.Debug:Error(where, res[2])
    return false, res[2]
  end
  return unpack(res, 1, res.n)
end

-- Wert nur zurückgeben, wenn er nicht geheim ist und den erwarteten Typ hat
local function plain(v, wantType)
  if issecret(v) then return nil end
  if wantType and type(v) ~= wantType then return nil end
  return v
end

local function nonEmpty(s)
  if type(s) == "string" and s ~= "" then return s end
  return nil
end

local function round1(v)
  return math.floor(v * 10 + 0.5) / 10
end

local function now()
  return GetTime()
end

local function clock()
  local ok, t = pcall(time)
  return ok and plain(t, "number") or 0
end

local function charDB()
  return ns.db.char
end

function Stats:IsEnabled()
  return ns.db.profile.stats.enabled
end

---------------------------------------------------------------------------
-- Challenge-Mode-Infos (defensiv)
---------------------------------------------------------------------------

local CM = C_ChallengeMode

-- Laufender Schlüssel: mapID, level, known.
-- known = false, wenn eine der APIs fehlt, fehlschlägt oder Geheimes liefert; dann ist
-- "kein Schlüssel" nicht sicher und es wird nichts daraus geschlossen.
local function activeKey()
  if not CM then return nil, nil, false end
  local okMap, mapID = try("GetActiveChallengeMapID", CM.GetActiveChallengeMapID)
  local okKey, level = try("GetActiveKeystoneInfo", CM.GetActiveKeystoneInfo)
  local known = okMap and okKey and not issecret(mapID) and not issecret(level)
  mapID = okMap and plain(mapID, "number") or nil
  level = okKey and plain(level, "number") or nil
  return mapID, level, known and true or false
end

-- true / false, nil = unbekannt
local function challengeModeActive()
  if not CM then return nil end
  local ok, active = try("IsChallengeModeActive", CM.IsChallengeModeActive)
  if not ok then return nil end
  return plain(active, "boolean")
end

-- Name über GetMapUIInfo (1. Rückgabe)
local function mapUIName(mapID)
  if not (CM and mapID) then return nil end
  local ok, name = try("GetMapUIInfo", CM.GetMapUIInfo, mapID)
  return ok and nonEmpty(plain(name, "string")) or nil
end

-- Fallback: Name der aktuellen Instanz (nur in einer Dungeon-Instanz sinnvoll)
local function instanceName()
  local ok, name, instanceType = pcall(GetInstanceInfo)
  if not ok then return nil end
  if plain(instanceType, "string") ~= "party" then return nil end
  return nonEmpty(plain(name, "string"))
end

-- Instanz-ID (8. Rückgabe von GetInstanceInfo), nur in einer Dungeon-Instanz.
-- Im Test (3.1.0, Mördergasse) lieferte CHALLENGE_MODE_START genau diese ID (2813) statt
-- der mapChallengeModeID (587).
local function currentInstanceID()
  local ok, _, instanceType, _, _, _, _, _, instanceID = pcall(GetInstanceInfo)
  if not ok then return nil end
  if plain(instanceType, "string") ~= "party" then return nil end
  return plain(instanceID, "number")
end

function Stats:GetMapName(mapID)
  return mapUIName(mapID)
end

-- Fehlende mapID bzw. fehlenden Namen nachtragen; ein bekannter Name bleibt erhalten
local function resolveRunInfo(run, reason)
  if not run.mapID then
    local mapID = activeKey()
    if mapID then run.mapID = mapID end
  end
  if not run.name then
    local uiName = mapUIName(run.mapID)
    local instName = (not uiName) and instanceName() or nil
    run.name = uiName or instName
    if run.name then
      run.nameSource = uiName and "GetMapUIInfo" or "GetInstanceInfo"
      ns.Debug:Add("mplusName", { reason = reason, mapID = run.mapID, name = run.name, source = run.nameSource })
    end
  end
end

-- Abschlussinfo (Nachfolger von GetCompletionInfo seit 11.0.5, warcraft.wiki.gg)
local function completionInfo()
  if not CM then return nil end
  local ok, info = try("GetChallengeCompletionInfo", CM.GetChallengeCompletionInfo)
  if not ok or issecret(info) or type(info) ~= "table" then return nil end
  return {
    mapID = plain(info.mapChallengeModeID, "number"),
    level = plain(info.level, "number"),
    time = plain(info.time, "number"),
    onTime = plain(info.onTime, "boolean"),
    practiceRun = plain(info.practiceRun, "boolean"),
  }
end

local function inInstance()
  local ok, isIn = pcall(IsInInstance)
  if not ok or issecret(isIn) then return nil end
  return isIn == true
end

---------------------------------------------------------------------------
-- Bossliste aus den Szenario-Zielen (nach WarpDeplete UpdateObjectives)
---------------------------------------------------------------------------

-- Anzahl Kriterien: C_Scenario.GetStepInfo (3. Rückgabe, wie WarpDeplete), sonst
-- C_ScenarioInfo.GetScenarioStepInfo().numCriteria. Rückgabe: Anzahl, Quelle
local function criteriaCount()
  if C_Scenario and C_Scenario.GetStepInfo then
    local ok, _, _, num = try("C_Scenario.GetStepInfo", C_Scenario.GetStepInfo)
    num = ok and plain(num, "number") or nil
    if num then return num, "GetStepInfo" end
  end
  if C_ScenarioInfo and C_ScenarioInfo.GetScenarioStepInfo then
    local ok, info = try("GetScenarioStepInfo", C_ScenarioInfo.GetScenarioStepInfo)
    if ok and type(info) == "table" and not issecret(info) then
      local num = plain(info.numCriteria, "number")
      if num then return num, "GetScenarioStepInfo" end
    end
  end
  return nil, "none"
end

-- Endungen wie "besiegt"/"defeated" entfernen (WarpDeplete formatObjectiveName;
-- deDE-Filter von DotRange ergänzt)
local OBJECTIVE_FILTERS = { " [Bb]esiegt", "[Bb]esiegt", " [Dd]efeated", "[Dd]efeated" }

local function formatObjectiveName(description)
  if type(description) ~= "string" then return nil end
  local result = description
  for _, filter in ipairs(OBJECTIVE_FILTERS) do
    result = result:gsub(filter, "")
  end
  result = result:gsub("^%s+", ""):gsub("%s+$", "")
  return nonEmpty(result)
end
Stats.FormatObjectiveName = formatObjectiveName

-- Liest die Kriterien. Rückgabe: Bossliste { {encounterID, description, completed, index} },
-- flache Tabelle fürs Debug-Log, Signatur
local function readBosses()
  local bosses, log, parts = {}, {}, {}
  if not (C_ScenarioInfo and C_ScenarioInfo.GetCriteriaInfo) then
    return bosses, { missing = "C_ScenarioInfo.GetCriteriaInfo" }, "missing"
  end
  local num, source = criteriaCount()
  log.count = num
  log.countSource = source
  if not num or num <= 0 then return bosses, log, "none" end
  for i = 1, math.min(num, MAX_CRITERIA) do
    local ok, info = try("GetCriteriaInfo", C_ScenarioInfo.GetCriteriaInfo, i)
    if ok and type(info) == "table" and not issecret(info) then
      local ctype = plain(info.criteriaType, "number")
      local asset = plain(info.assetID, "number")
      local desc = plain(info.description, "string")
      local completed = plain(info.completed, "boolean")
      local weighted = plain(info.isWeightedProgress, "boolean")
      log["c" .. i] = table.concat({
        tostring(ctype), tostring(asset), tostring(desc), tostring(completed), tostring(weighted),
      }, "|")
      parts[#parts + 1] = log["c" .. i]
      if weighted ~= true and ctype == CRITERIA_TYPE_DUNGEON_ENCOUNTER and asset and asset ~= 0 then
        bosses[#bosses + 1] = { encounterID = asset, description = desc, completed = completed, index = i }
      end
    else
      log["c" .. i] = "unreadable"
      parts[#parts + 1] = "?"
    end
  end
  return bosses, log, table.concat(parts, ";")
end

function Stats:UpdateBosses(reason)
  local run = charDB().mplusCurrent
  if not run then return end
  local bosses, log, signature = readBosses()
  if #bosses > 0 then run.bosses = bosses end
  if signature ~= lastBossesSignature then
    lastBossesSignature = signature
    log.reason = reason
    log.bosses = #bosses
    ns.Debug:Add("mplusBosses", log)
  end
end

---------------------------------------------------------------------------
-- Bossnamen aus dem Dungeonkompendium (ohne das Fenster zu öffnen)
---------------------------------------------------------------------------

-- Journal-Instanz wie WarpDeplete Util.getEJInstanceID (ohne dessen feste Tabelle alter
-- Dungeons): C_Map.GetBestMapForUnit("player") → EJ_GetInstanceForMap
local function ejInstanceID()
  if not (C_Map and C_Map.GetBestMapForUnit) then return nil end
  local okMap, uiMapID = try("GetBestMapForUnit", C_Map.GetBestMapForUnit, "player")
  uiMapID = okMap and plain(uiMapID, "number") or nil
  if not uiMapID then return nil end
  local ok, id = try("EJ_GetInstanceForMap", EJ_GetInstanceForMap, uiMapID)
  id = ok and plain(id, "number") or nil
  if id and id ~= 0 then return id end
  return nil
end

local function readEJ(instanceID)
  local names, count = {}, 0
  for i = 1, MAX_CRITERIA do
    local ok, name, _, _, _, _, _, dungeonEncounterID = try("EJ_GetEncounterInfoByIndex",
      EJ_GetEncounterInfoByIndex, i, instanceID)
    if not ok then break end
    name = nonEmpty(plain(name, "string"))
    dungeonEncounterID = plain(dungeonEncounterID, "number")
    if not name then break end
    if dungeonEncounterID then
      names[dungeonEncounterID] = name
      count = count + 1
    end
  end
  return names, count
end

-- Laut warcraft.wiki.gg (EJ_GetEncounterInfo) liefert die Funktion mit journalInstanceID nur
-- Werte, wenn EJ_SelectInstance in der Sitzung einmal aufgerufen wurde. Wir rufen es nur
-- dann auf, und nur mit der Instanz des aktuellen Dungeons.
local function loadEJNames(reason)
  local instanceID = ejInstanceID()
  if not instanceID then
    ns.Debug:Add("mplusEJ", { reason = reason, instanceID = "none" })
    return
  end
  local names, count = readEJ(instanceID)
  local selected = false
  if count == 0 and not ejSelected and type(EJ_SelectInstance) == "function" then
    ejSelected = true
    selected = try("EJ_SelectInstance", EJ_SelectInstance, instanceID)
    names, count = readEJ(instanceID)
  end
  ejNames = names
  ns.Debug:Add("mplusEJ", { reason = reason, instanceID = instanceID, count = count, selectInstance = selected })
end

-- Bossname in der Reihenfolge der SPEC: Event, Kompendium, Kriterium, "Boss N".
-- Rückgabe: name, Quelle
local function bossName(run, encounterID, eventName, number)
  local name = nonEmpty(plain(eventName, "string"))
  if name then return name, "event" end
  if encounterID then
    if not ejNames then loadEJNames("bossName") end
    if ejNames and ejNames[encounterID] then return ejNames[encounterID], "journal" end
    for _, b in ipairs(run.bosses or {}) do
      if b.encounterID == encounterID then
        local formatted = formatObjectiveName(b.description)
        if formatted then return formatted, "criteria" end
      end
    end
  end
  return L["STATS_BOSS_N"]:format(number), "number"
end

---------------------------------------------------------------------------
-- Abschnitte
---------------------------------------------------------------------------

local function newCounters()
  return { total = 0, boss = 0, trash = 0 }
end

local function newSegment(key, kind, encounterID, name, nameSource)
  return { key = key, kind = kind, encounterID = encounterID, name = name, nameSource = nameSource,
    time = 0, inRange = 0 }
end

-- Lauf aus 3.1.0 (ohne Abschnitte) bzw. neuer Lauf: offenen Trash-Topf anlegen
local function ensureSegments(run)
  if not run.segments then
    run.segments = { newSegment("trash:open", "trash") }
    run.current = 1
    run.bossNumber = 0
  end
end

local function findSegment(run, key)
  for i, seg in ipairs(run.segments) do
    if seg.key == key then return i, seg end
  end
  return nil
end

local function logSegment(run, seg)
  ns.Debug:Add("mplusSegment", {
    kind = seg.kind, key = seg.key, encounterID = seg.encounterID, name = seg.name,
    nameSource = seg.nameSource, index = run.current,
  })
end

-- ENCOUNTER_START: offenen Trash-Topf diesem Boss zuordnen, Boss-Abschnitt beginnen
local function startBossSegment(run, encounterID, eventName)
  ensureSegments(run)
  local bossKey
  if encounterID then
    bossKey = "boss:" .. encounterID
  end
  local existingIndex = bossKey and findSegment(run, bossKey)
  local number
  if existingIndex then
    number = nil
  else
    run.bossNumber = (run.bossNumber or 0) + 1
    number = run.bossNumber
    if not bossKey then bossKey = "boss:#" .. number end
  end

  local name, nameSource
  if existingIndex then
    local seg = run.segments[existingIndex]
    name, nameSource = seg.name, seg.nameSource
  else
    name, nameSource = bossName(run, encounterID, eventName, number)
  end

  -- offenen Trash-Topf diesem Boss zuordnen (bei einem Wipe in den vorhandenen Trash-Abschnitt)
  local cur = run.segments[run.current]
  if cur and cur.key == "trash:open" then
    local trashKey = "trash:" .. (encounterID or ("#" .. (number or 0)))
    local _, existingTrash = findSegment(run, trashKey)
    if existingTrash then
      existingTrash.time = existingTrash.time + cur.time
      existingTrash.inRange = existingTrash.inRange + cur.inRange
      table.remove(run.segments, run.current)
    else
      cur.key = trashKey
      cur.encounterID = encounterID
      cur.name = L["STATS_TRASH_BEFORE"]:format(name)
    end
  end

  local index = findSegment(run, bossKey)
  if not index then
    run.segments[#run.segments + 1] = newSegment(bossKey, "boss", encounterID, name, nameSource)
    index = #run.segments
  end
  run.current = index
  run.boss = true
  if not encounterID then
    ns.Debug:Add("mplusEncounterUnknown", { bossNumber = number, key = bossKey })
  end
  logSegment(run, run.segments[index])
end

-- ENCOUNTER_END: neuer offener Trash-Topf
local function endBossSegment(run)
  ensureSegments(run)
  run.boss = false
  local _, open = findSegment(run, "trash:open")
  if not open then
    run.segments[#run.segments + 1] = newSegment("trash:open", "trash")
  end
  run.current = (findSegment(run, "trash:open"))
  logSegment(run, run.segments[run.current])
end

---------------------------------------------------------------------------
-- Migration: 3.1.0 speicherte Läufe unter der Instanz-ID (Event-Argument von
-- CHALLENGE_MODE_START) statt unter der mapChallengeModeID.
---------------------------------------------------------------------------

-- source in target zusammenführen (Läufe, Bestwerte, Summen, Abschnitte)
local function mergeEntry(target, source)
  target.runs = (target.runs or 0) + (source.runs or 0)
  target.name = target.name or source.name
  target.best = target.best or {}
  target.sum = target.sum or newCounters()
  target.count = target.count or newCounters()
  for _, cat in ipairs(Stats.CATEGORIES) do
    local a, b = target.best[cat], source.best and source.best[cat]
    if b and (a == nil or b > a) then target.best[cat] = b end
    target.sum[cat] = (target.sum[cat] or 0) + ((source.sum and source.sum[cat]) or 0)
    target.count[cat] = (target.count[cat] or 0) + ((source.count and source.count[cat]) or 0)
  end
  local tLast, sLast = target.last, source.last
  if sLast and (not tLast or (sLast.time or 0) > (tLast.time or 0)) then target.last = sLast end
  if source.segments then
    target.segments = target.segments or {}
    for key, seg in pairs(source.segments) do
      local t = target.segments[key]
      if not t then
        target.segments[key] = seg
      else
        if seg.best and (t.best == nil or seg.best > t.best) then t.best = seg.best end
        t.sum = (t.sum or 0) + (seg.sum or 0)
        t.count = (t.count or 0) + (seg.count or 0)
        t.name = t.name or seg.name
        if t.last == nil then t.last = seg.last end
      end
    end
  end
end

-- Eintrag unter der Instanz-ID auf die mapChallengeModeID umziehen. Nur Altdaten ohne
-- instanceID-Feld werden umgezogen (neue Einträge tragen es), damit nie ein fremder Dungeon
-- betroffen ist. Auch mplusEnded/mplusLast werden umgestellt.
function Stats:MigrateInstanceEntry(mapID, instanceID, reason)
  if not (mapID and instanceID) or mapID == instanceID then return end
  local db = charDB()
  local src = db.mplus[instanceID]
  if src and src.instanceID == nil then
    local dst = db.mplus[mapID]
    local merged = dst ~= nil
    if dst then
      mergeEntry(dst, src)
    else
      db.mplus[mapID] = src
    end
    db.mplus[instanceID] = nil
    ns.Debug:Add("mplusMigrate", {
      reason = reason, from = instanceID, to = mapID, merged = merged,
      runs = db.mplus[mapID].runs, name = db.mplus[mapID].name,
    })
  end
  local m = db.mplus[mapID]
  if m then m.instanceID = instanceID end
  if db.mplusEnded and db.mplusEnded.mapID == instanceID then
    db.mplusEnded.mapID = mapID
    db.mplusEnded.instanceID = instanceID
    ns.Debug:Add("mplusMigrate", { reason = reason, ended = true, from = instanceID, to = mapID })
  end
  if db.mplusLast and db.mplusLast.mapID == instanceID then
    db.mplusLast.mapID = mapID
  end
  ns.Options:Notify()
end

---------------------------------------------------------------------------
-- Messung
---------------------------------------------------------------------------

-- Wahrheitswert einer Unit-API. Rückgabe: Wert, unknown (Fehler oder Secret Value)
local function unitBool(where, fn, ...)
  local value, secret, failed = ns.Display.SafeBool(where, fn, ...)
  if secret or failed then return nil, true end
  return value, false
end

-- Wie Spells:AnyInRange für die Nahkampfstufe, aber dreiwertig:
-- true, false oder nil (unbekannt, wenn kein Treffer und ein Ergebnis geheim/fehlerhaft war)
local function meleeInRange()
  local Spells = ns.Spells
  local unknown = false
  for _, spellID in ipairs(Spells.melee) do
    local inRange, secret, err = Spells:CheckRange(spellID, "target")
    if err then ns.Debug:Error("IsSpellInRange", err) end
    if inRange == true then return true end
    if secret or err then unknown = true end
  end
  if unknown then return nil end
  return false
end

-- Ein Messschritt. Rückgabe: "counted", "skipped" oder nil (nicht zählbar, z. B. außer Kampf)
local function measure(run, dt)
  local okCombat, combat = pcall(InCombatLockdown)
  if not okCombat or issecret(combat) then return "skipped" end
  if combat ~= true then return nil end

  local dead, deadUnknown = unitBool("UnitIsDeadOrGhost", UnitIsDeadOrGhost, "player")
  if deadUnknown then return "skipped" end
  if dead == true then return nil end

  local exists, existsUnknown = unitBool("UnitExists", UnitExists, "target")
  if existsUnknown then return "skipped" end
  if exists ~= true then return nil end

  local isPlayer, isPlayerUnknown = unitBool("UnitIsUnit", UnitIsUnit, "target", "player")
  if isPlayerUnknown then return "skipped" end
  if isPlayer == true then return nil end

  local canAttack, canAttackUnknown = unitBool("UnitCanAttack", UnitCanAttack, "player", "target")
  if canAttackUnknown then return "skipped" end
  if canAttack ~= true then return nil end

  if #ns.Spells.melee == 0 then return nil end
  local inRange = meleeInRange()
  if inRange == nil then return "skipped" end

  local category = run.boss and "boss" or "trash"
  run.time.total = run.time.total + dt
  run.time[category] = run.time[category] + dt
  if inRange then
    run.inRange.total = run.inRange.total + dt
    run.inRange[category] = run.inRange[category] + dt
  end

  ensureSegments(run)
  local seg = run.segments[run.current]
  if seg then
    seg.time = seg.time + dt
    if inRange then seg.inRange = seg.inRange + dt end
  end
  return "counted"
end

local function percent(run, category)
  local t = run.time[category]
  if t <= 0 then return nil end
  return round1(run.inRange[category] / t * 100)
end

local function segmentPercent(seg)
  if seg.time <= 0 then return nil end
  return round1(seg.inRange / seg.time * 100)
end

local function onTick()
  local run = charDB().mplusCurrent
  if not run then
    Stats:StopTicker()
    return
  end
  local t = now()
  local dt = t - (lastTickTime or t)
  lastTickTime = t
  if dt <= 0 then return end
  if dt > MAX_TICK_GAP then
    run.skippedGap = (run.skippedGap or 0) + dt
    return
  end

  local ok, result = pcall(measure, run, dt)
  if not ok then
    ns.Debug:Error("Stats:measure", result)
    run.skippedUnknown = run.skippedUnknown + dt
  elseif result == "skipped" then
    run.skippedUnknown = run.skippedUnknown + dt
  end
  run.updated = clock()

  if ns.Debug:IsEnabled() and t - lastTickLog >= TICK_LOG_INTERVAL then
    lastTickLog = t
    local seg = run.segments and run.segments[run.current]
    ns.Debug:Add("mplusTick", {
      mapID = run.mapID,
      boss = run.boss,
      segment = seg and seg.key,
      timeTotal = round1(run.time.total),
      timeBoss = round1(run.time.boss),
      timeTrash = round1(run.time.trash),
      pctTotal = percent(run, "total"),
      skippedUnknown = round1(run.skippedUnknown),
    })
  end
end

function Stats:StartTicker()
  if ticker then return end
  lastTickTime = now()
  lastTickLog = now()
  local ok, t = pcall(C_Timer.NewTicker, TICK_INTERVAL, onTick)
  if ok then
    ticker = t
  else
    ns.Debug:Error("Stats:NewTicker", t)
  end
end

function Stats:StopTicker()
  if ticker then
    pcall(ticker.Cancel, ticker)
    ticker = nil
  end
end

---------------------------------------------------------------------------
-- Lauf starten, fortsetzen, beenden
---------------------------------------------------------------------------

-- eventMapID: Argument von CHALLENGE_MODE_START, nur fürs Debug-Log.
-- Die mapID kommt immer aus GetActiveChallengeMapID (wie WarpDeplete LoadKeyDetails).
function Stats:StartRun(source, eventMapID)
  if not self:IsEnabled() then return end
  local db = charDB()
  if db.mplusCurrent then
    -- Ein noch offener Lauf wird ersetzt (z. B. neuer Schlüssel ohne Reset-Event)
    self:EndRun("replaced", true)
  end
  local mapID, level = activeKey()
  local instanceID = currentInstanceID()
  local uiName = mapUIName(mapID)
  local instName = instanceName()
  local run = {
    mapID = mapID,
    instanceID = instanceID,
    name = uiName or instName,
    nameSource = (uiName and "GetMapUIInfo") or (instName and "GetInstanceInfo") or nil,
    level = level,
    started = clock(),
    updated = clock(),
    boss = false,
    time = newCounters(),
    inRange = newCounters(),
    skippedUnknown = 0,
    skippedGap = 0,
  }
  ensureSegments(run)
  db.mplusCurrent = run
  db.mplusEnded = nil
  ejNames = nil
  lastBossesSignature = nil
  self:StartTicker()
  ns.Debug:Add("mplusStart", {
    source = source, resumed = false,
    eventMapID = plain(eventMapID, "number"), eventMapIDSecret = issecret(eventMapID) or nil,
    activeMapID = mapID, instanceID = instanceID, level = level,
    nameMapUI = uiName, nameInstance = instName, name = run.name,
  })
  self:MigrateInstanceEntry(mapID, instanceID, "start")
  self:UpdateBosses("start")
  loadEJNames("start")
end

-- Beim Betreten der Welt / nach /reload: laufenden Schlüssel erkennen und fortsetzen,
-- Verlassen der Instanz ohne Abschluss als Abbruch werten.
function Stats:CheckActive(source)
  if not self:IsEnabled() then return end
  local db = charDB()
  local run = db.mplusCurrent
  local mapID, level, known = activeKey()
  local keyRunning = mapID ~= nil and level ~= nil and level > 0
  local inside = inInstance()

  if run then
    if keyRunning and run.mapID == nil then run.mapID = mapID end
    if keyRunning and mapID == run.mapID and clock() - (run.updated or 0) <= RESUME_MAX_AGE then
      if not ticker then
        ensureSegments(run)
        resolveRunInfo(run, "resume")
        run.instanceID = run.instanceID or currentInstanceID()
        self:MigrateInstanceEntry(run.mapID, run.instanceID, "resume")
        self:StartTicker()
        ns.Debug:Add("mplusStart", {
          source = source, resumed = true, activeMapID = mapID, level = run.level,
          name = run.name, nameMapUI = mapUIName(mapID), nameInstance = instanceName(),
          timeTotal = round1(run.time.total), segments = #run.segments,
        })
        self:UpdateBosses("resume")
        if not ejNames then loadEJNames("resume") end
      end
      return
    end
    if clock() - (run.updated or 0) > RESUME_MAX_AGE then
      -- alter Lauf (z. B. Logout mitten im Lauf vor langer Zeit): still verwerfen
      ns.Debug:Add("mplusDiscarded", { mapID = run.mapID, reason = "stale" })
      db.mplusCurrent = nil
      self:StopTicker()
      return
    end
    -- Instanz verlassen bzw. anderer Schlüssel aktiv. Ist der Schlüssel-Status unbekannt
    -- und wir sind noch in einer Instanz, wird nichts beendet, nur weitergemessen.
    if inside == false or (known and (not keyRunning or mapID ~= run.mapID)) then
      self:EndRun("leftInstance")
    else
      ns.Debug:Add("mplusKeyUnknown", { mapID = run.mapID, inside = inside, known = known })
      if not ticker then self:StartTicker() end
    end
    return
  end

  if keyRunning then
    -- Nach Abschluss meldet die API den Schlüssel womöglich noch: nicht neu starten
    -- mplusEnded aus 3.1.0 kann die Instanz-ID statt der mapID enthalten
    local ended = db.mplusEnded
    local instanceID = currentInstanceID()
    local sameDungeon = ended and (ended.mapID == mapID or (instanceID ~= nil and
      (ended.mapID == instanceID or ended.instanceID == instanceID)))
    if sameDungeon and clock() - (ended.at or 0) <= ENDED_GUARD then
      ns.Debug:Add("mplusNoRestart", { mapID = mapID, reason = "recentlyEnded" })
      return
    end
    if challengeModeActive() == false then
      ns.Debug:Add("mplusNoRestart", { mapID = mapID, reason = "notActive" })
      return
    end
    self:StartRun(source)
  end
end

local function categoryValid(run, category)
  if category == "total" then return run.time.total >= MIN_TOTAL - EPSILON end
  return run.time[category] >= MIN_CATEGORY - EPSILON
end

-- Abschnitte für Ergebnis und Speicherung vorbereiten: offener Trash wird zu "trash:end",
-- leere Trash-Abschnitte entfallen.
local function finalizeSegments(run)
  ensureSegments(run)
  local out = {}
  for _, seg in ipairs(run.segments) do
    if seg.key == "trash:open" then
      seg.key = "trash:end"
      seg.name = L["STATS_TRASH_AFTER_LAST"]
    end
    if not (seg.kind == "trash" and seg.time <= 0) then
      out[#out + 1] = {
        key = seg.key, kind = seg.kind, name = seg.name, nameSource = seg.nameSource,
        time = round1(seg.time), pct = segmentPercent(seg), valid = seg.time >= MIN_CATEGORY - EPSILON,
      }
    end
  end
  return out
end

-- Beendet den Lauf. reason: "completed", "reset", "leftInstance", "replaced", "disabled"
function Stats:EndRun(reason, silent)
  local db = charDB()
  local run = db.mplusCurrent
  self:StopTicker()
  if not run then return end
  db.mplusCurrent = nil

  resolveRunInfo(run, "end")
  local info = reason == "completed" and completionInfo() or nil
  if info then
    run.level = run.level or info.level
    -- mapID am Ende aus der Abschlussinfo, falls sie beim Start fehlte (im Test lesbar: 587)
    if run.mapID == nil and info.mapID then
      run.mapID = info.mapID
      info.mapIDUsed = true
      resolveRunInfo(run, "completionInfo")
    elseif run.mapID and info.mapID and info.mapID ~= run.mapID then
      info.mapIDMismatch = run.mapID
    end
    ns.Debug:Add("mplusCompletion", info)
  end
  run.instanceID = run.instanceID or currentInstanceID()
  self:MigrateInstanceEntry(run.mapID, run.instanceID, "end")

  local completed = reason == "completed"
  local rated = completed and run.mapID ~= nil and categoryValid(run, "total")

  local result = {
    mapID = run.mapID,
    name = run.name,
    level = run.level,
    reason = reason,
    completed = completed,
    rated = rated,
    countedTime = round1(run.time.total),
    pct = {}, valid = {}, best = {}, avg = {}, newBest = {},
    segments = finalizeSegments(run),
    runs = 0,
    firstRun = false,
    at = clock(),
    -- nur für den Satz im Fenster: gemessen wurde die Reichweite von Verschlingen
    devourer = ns.Spells.specID ~= nil and ns.Spells.specID == ns.Spells.DEVOURER_SPEC_ID,
  }
  for _, cat in ipairs(self.CATEGORIES) do
    result.pct[cat] = percent(run, cat)
    result.valid[cat] = categoryValid(run, cat) and result.pct[cat] ~= nil
  end

  if rated then
    local m = db.mplus[run.mapID]
    if not m then
      m = { runs = 0, best = {}, sum = newCounters(), count = newCounters(), last = {} }
      db.mplus[run.mapID] = m
    end
    if run.name then m.name = run.name end
    if run.instanceID then m.instanceID = run.instanceID end
    result.firstRun = m.runs == 0
    m.runs = m.runs + 1
    previousBests = { at = result.at, segments = {} }
    for _, cat in ipairs(self.CATEGORIES) do
      local v = result.valid[cat] and result.pct[cat] or nil
      if v then
        local old = m.best[cat]
        if old == nil or v > old then
          m.best[cat] = v
          result.newBest[cat] = old ~= nil   -- beim ersten Wert kein "Neuer Bestwert"
          previousBests[cat] = old
        end
        m.sum[cat] = m.sum[cat] + v
        m.count[cat] = m.count[cat] + 1
      end
      m.last[cat] = v
    end
    m.last.level = run.level
    m.last.time = clock()

    -- Abschnitte (ab 3.2.0; ältere Einträge bekommen die Tabelle hier)
    m.segments = m.segments or {}
    for _, seg in ipairs(result.segments) do
      local s = m.segments[seg.key]
      if not s then
        s = { sum = 0, count = 0 }
        m.segments[seg.key] = s
      end
      if seg.name then s.name = seg.name end
      local v = seg.valid and seg.pct or nil
      if v then
        if s.best == nil or v > s.best then
          seg.newBest = s.best ~= nil
          previousBests.segments[seg.key] = s.best
          s.best = v
        end
        s.sum = s.sum + v
        s.count = s.count + 1
      end
      s.last = v
    end
  end

  -- Vergleichswerte fürs Fenster (auch bei nicht gewerteten Läufen)
  local m = run.mapID and db.mplus[run.mapID]
  if m then
    result.runs = m.runs
    for _, cat in ipairs(self.CATEGORIES) do
      result.best[cat] = m.best[cat]
      if m.count[cat] > 0 then result.avg[cat] = round1(m.sum[cat] / m.count[cat]) end
    end
    for _, seg in ipairs(result.segments) do
      local s = m.segments and m.segments[seg.key]
      if s then seg.best = s.best end
    end
  end

  if completed then db.mplusEnded = { mapID = run.mapID, instanceID = run.instanceID, at = clock() } end
  -- Ersetzte bzw. durch Ausschalten beendete Läufe nicht als "letzten Lauf" anbieten
  if reason ~= "replaced" and reason ~= "disabled" then db.mplusLast = result end

  local log = {
    reason = reason,
    mapID = run.mapID,
    name = run.name,
    level = run.level,
    timeTotal = round1(run.time.total),
    timeBoss = round1(run.time.boss),
    timeTrash = round1(run.time.trash),
    pctTotal = result.pct.total,
    pctBoss = result.pct.boss,
    pctTrash = result.pct.trash,
    skippedUnknown = round1(run.skippedUnknown),
    skippedGap = round1(run.skippedGap or 0),
    rated = rated,
    newBestTotal = result.newBest.total == true,
    newBestBoss = result.newBest.boss == true,
    newBestTrash = result.newBest.trash == true,
  }
  for i, seg in ipairs(result.segments) do
    log["seg" .. i] = table.concat({ seg.key, tostring(seg.name), tostring(seg.time), tostring(seg.pct) }, "|")
  end
  ns.Debug:Add("mplusEnd", log)

  if not silent and reason ~= "replaced" and reason ~= "disabled" then
    self:RequestWindow()
  end
  ns.Options:Notify()
end

---------------------------------------------------------------------------
-- Events (aus Core.lua weitergereicht)
---------------------------------------------------------------------------

function Stats:OnChallengeStart(eventMapID)
  ns.Debug:Add("challengeEvent", {
    event = "CHALLENGE_MODE_START", eventMapID = plain(eventMapID, "number"),
    activeMapID = (activeKey()),
  })
  self:StartRun("event", eventMapID)
end

function Stats:OnChallengeCompleted()
  ns.Debug:Add("challengeEvent", { event = "CHALLENGE_MODE_COMPLETED" })
  if charDB().mplusCurrent then self:EndRun("completed") end
end

function Stats:OnChallengeReset(mapID)
  ns.Debug:Add("challengeEvent", { event = "CHALLENGE_MODE_RESET", mapID = plain(mapID, "number") })
  if charDB().mplusCurrent then self:EndRun("reset") end
end

function Stats:OnScenarioUpdate(event)
  if charDB().mplusCurrent then self:UpdateBosses(event) end
end

function Stats:OnEncounterStart(encounterID, encounterName, difficultyID, groupSize)
  local id = plain(encounterID, "number")
  ns.Debug:Add("encounter", {
    phase = "start",
    encounterID = id,
    encounterName = plain(encounterName, "string"),
    difficultyID = plain(difficultyID, "number"),
    groupSize = plain(groupSize, "number"),
    secretArgs = issecret(encounterID) or issecret(encounterName) or nil,
    running = charDB().mplusCurrent ~= nil,
  })
  local run = charDB().mplusCurrent
  if run then startBossSegment(run, id, encounterName) end
end

function Stats:OnEncounterEnd(encounterID, encounterName, difficultyID, groupSize, success)
  ns.Debug:Add("encounter", {
    phase = "end",
    encounterID = plain(encounterID, "number"),
    encounterName = plain(encounterName, "string"),
    difficultyID = plain(difficultyID, "number"),
    success = plain(success, "number"),
    running = charDB().mplusCurrent ~= nil,
  })
  local run = charDB().mplusCurrent
  if run then endBossSegment(run) end
end

function Stats:OnCombatEnd()
  if pendingWindow then
    pendingWindow = false
    self:ShowWindow(charDB().mplusLast)
  end
end

function Stats:SetEnabled(enabled)
  ns.db.profile.stats.enabled = enabled and true or false
  if enabled then
    self:CheckActive("enabled")
  elseif charDB().mplusCurrent then
    self:EndRun("disabled", true)
  end
end

---------------------------------------------------------------------------
-- Statistik abfragen und zurücksetzen
---------------------------------------------------------------------------

-- Liste für die Übersicht im Menü, sortiert nach Name
function Stats:Overview()
  local list = {}
  for mapID, m in pairs(charDB().mplus) do
    local avg = (m.count.total or 0) > 0 and round1(m.sum.total / m.count.total) or nil
    list[#list + 1] = { mapID = mapID, name = m.name or tostring(mapID), runs = m.runs, best = m.best.total, avg = avg }
  end
  table.sort(list, function(a, b) return a.name < b.name end)
  return list
end

function Stats:Reset()
  local db = charDB()
  wipe(db.mplus)
  db.mplusLast = nil
  db.mplusEnded = nil
  ns.Debug:Add("mplusStatsReset")
  ns.Options:Notify()
  if self.window then self.window:Hide() end
end

-- /dotrange stats reset: zweimal eingeben (innerhalb kurzer Zeit) oder "confirm"
function Stats:ResetCommand(arg)
  local t = now()
  if arg == "confirm" or (resetRequestedAt and t - resetRequestedAt <= RESET_CONFIRM_SECONDS) then
    resetRequestedAt = nil
    self:Reset()
    ns.Print(L["STATS_RESET_DONE"])
  else
    resetRequestedAt = t
    ns.Print(L["STATS_RESET_CONFIRM"])
  end
end

---------------------------------------------------------------------------
-- Fenster am Ende des Laufs
---------------------------------------------------------------------------

local function formatPct(v)
  if v == nil then return "–" end
  local s = string.format("%.1f", v):gsub("%.", L["DECIMAL_SEP"])
  return s .. " %"
end
Stats.FormatPct = formatPct

local function pctColor(v)
  if v == nil then return "|cffaaaaaa" end
  if v >= 90 then return "|cff33ff33" end
  if v >= 75 then return "|cffffd100" end
  return "|cffff4040"
end

local function coloredPct(v)
  return pctColor(v) .. formatPct(v) .. "|r"
end

local function formatDuration(seconds)
  seconds = math.floor((seconds or 0) + 0.5)
  local h = math.floor(seconds / 3600)
  local m = math.floor((seconds % 3600) / 60)
  local s = seconds % 60
  if h > 0 then return string.format("%d:%02d:%02d", h, m, s) end
  return string.format("%d:%02d", m, s)
end
Stats.FormatDuration = formatDuration

function Stats:RequestWindow()
  if not ns.db.profile.stats.showWindow then return end
  local okCombat, combat = pcall(InCombatLockdown)
  if okCombat and combat == true then
    pendingWindow = true
    return
  end
  self:ShowWindow(charDB().mplusLast)
end

-- Aufbau "Ergebnis zuerst": Titel, große Gesamtzahl mit erklärendem Satz, Vergleichszeile,
-- Abschnitte als Balken (Breite = Prozent, weißer Strich = Bestwert im Abschnitt),
-- Fußzeile mit Legende und Bosse · Trash · Kampfzeit. Alle Werte sind vom Addon
-- gemessene Zahlen (keine Secret Values); der Aufbau läuft trotzdem in pcall.
local WIDTH = 440
local PAD = 16
local TOP = 42
local HERO_SIZE = 30            -- Schriftgröße der großen Gesamtzahl
local HERO_H = 38
local LINE = 18
local SEG_NAME_H = 15           -- Name und Prozent eines Abschnitts
local BAR_H = 6
local SEG_GAP = 7               -- Abstand zwischen zwei Abschnitten
local PCT_W = 56                -- Platz für die Prozentzahl rechts
local NEW_W = 34                -- zusätzlicher Platz für "neu" vor der Prozentzahl
local TRACK_W = WIDTH - 2 * PAD

-- Farben wie pctColor (ab 90 grün, ab 75 gelb, sonst rot) als RGB für die Balken
local function pctRGB(v)
  if v == nil then return 0.67, 0.67, 0.67 end
  if v >= 90 then return 0.2, 1, 0.2 end
  if v >= 75 then return 1, 0.82, 0 end
  return 1, 0.25, 0.25
end

local function createWindow()
  local f = CreateFrame("Frame", "DotRangeStatsWindow", UIParent, "BackdropTemplate")
  f:SetSize(WIDTH, 200)
  f:SetFrameStrata("DIALOG")
  f:SetClampedToScreen(true)
  f:SetMovable(true)
  f:EnableMouse(true)
  f:RegisterForDrag("LeftButton")
  f:SetScript("OnDragStart", f.StartMoving)
  f:SetScript("OnDragStop", function(self)
    self:StopMovingOrSizing()
    self:SetUserPlaced(false)   -- Position speichert das Addon selbst
    local point, _, relPoint, x, y = self:GetPoint()
    ns.db.profile.stats.windowPos = {
      point = point, relPoint = relPoint, x = math.floor(x + 0.5), y = math.floor(y + 0.5),
    }
  end)
  f:SetBackdrop({
    bgFile = "Interface\\Buttons\\WHITE8x8",
    edgeFile = "Interface\\Buttons\\WHITE8x8",
    edgeSize = 1,
  })
  f:SetBackdropColor(0.05, 0.05, 0.05, 0.92)
  f:SetBackdropBorderColor(0.3, 0.3, 0.3, 1)

  local close = CreateFrame("Button", nil, f, "UIPanelCloseButton")
  close:SetPoint("TOPRIGHT", f, "TOPRIGHT", 0, 0)
  close:SetScript("OnClick", function() f:Hide() end)

  f.title = f:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
  f.title:SetPoint("TOPLEFT", f, "TOPLEFT", PAD, -14)
  f.title:SetPoint("RIGHT", close, "LEFT", -4, 0)
  f.title:SetJustifyH("LEFT")
  f.title:SetWordWrap(false)

  f.hero = f:CreateFontString(nil, "OVERLAY", "GameFontNormalHuge")
  f.hero:SetJustifyH("LEFT")
  local okFont, file, _, flags = pcall(f.hero.GetFont, f.hero)
  if okFont and file then pcall(f.hero.SetFont, f.hero, file, HERO_SIZE, flags or "") end

  f.heroText = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
  f.heroText:SetJustifyH("LEFT")
  f.heroText:SetJustifyV("MIDDLE")
  f.heroText:SetWordWrap(true)

  f.compare = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  f.compare:SetJustifyH("LEFT")
  f.compare:SetWordWrap(false)

  f.separator = f:CreateTexture(nil, "ARTWORK")
  f.separator:SetColorTexture(0.4, 0.4, 0.4, 0.8)
  f.separator:SetHeight(1)

  f.legend = f:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  f.legend:SetJustifyH("LEFT")
  f.summary = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  f.summary:SetJustifyH("LEFT")
  f.note = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  f.note:SetJustifyH("LEFT")

  f.rows = {}
  return f
end

---------------------------------------------------------------------------
-- Tooltip je Abschnitt und für den Gesamtwert. Werte aus dem Ergebnis und den bereits
-- gespeicherten Daten des Dungeons (Bestwert, Summe, Anzahl); fehlt ein Wert, entfällt
-- die Zeile. Rückgabe von TooltipLines: Liste von { text, r, g, b } (erste = Überschrift).
---------------------------------------------------------------------------

local WHITE, GRAY, GOLD, GREEN = { 1, 1, 1 }, { 0.8, 0.8, 0.8 }, { 1, 0.82, 0 }, { 0.2, 1, 0.6 }

local function addLine(lines, text, color)
  lines[#lines + 1] = { text, color[1], color[2], color[3] }
end

-- seg = nil: Gesamtwert
function Stats.TooltipLines(result, seg)
  local lines = {}
  local m = result.mapID and charDB().mplus[result.mapID]
  local this, valid, best, avg, count, newBest, prev, tooShort

  if seg then
    local s = m and m.segments and m.segments[seg.key]
    valid = seg.valid == true and seg.pct ~= nil
    this = valid and seg.pct or nil
    tooShort = not seg.valid and seg.pct ~= nil
    best = (s and s.best) or seg.best
    count = s and s.count or nil
    if s and (s.count or 0) > 0 then avg = round1(s.sum / s.count) end
    newBest = seg.newBest == true
    prev = previousBests and previousBests.at == result.at and previousBests.segments[seg.key] or nil
    local name = seg.name or (seg.kind == "boss" and "?" or L["STATS_TRASH_LINE"])
    addLine(lines, name, seg.kind == "boss" and WHITE or GRAY)
  else
    valid = result.valid.total == true and result.pct.total ~= nil
    this = valid and result.pct.total or nil
    best = result.best.total
    avg = result.avg.total
    count = m and m.count and m.count.total or nil
    newBest = result.newBest.total == true
    prev = previousBests and previousBests.at == result.at and previousBests.total or nil
    addLine(lines, L["STATS_TT_TOTAL"], WHITE)
  end

  if tooShort then
    addLine(lines, L["STATS_TT_TOO_SHORT"], GRAY)
  elseif this then
    addLine(lines, L["STATS_TT_THIS_RUN"]:format(coloredPct(this)), WHITE)
  end

  -- erster gewerteter Lauf: dieser Wert ist der einzige gespeicherte
  if result.rated and valid and count == 1 then
    addLine(lines, L["STATS_FIRST_RUN"], GREEN)
  else
    if best then addLine(lines, L["STATS_TT_BEST"]:format(formatPct(best)), WHITE) end
    if avg then addLine(lines, L["STATS_TT_AVG"]:format(formatPct(avg)), WHITE) end
  end

  local runs = seg and count or result.runs
  if runs == 1 then
    addLine(lines, L["STATS_RUN_ONE"], GRAY)
  elseif type(runs) == "number" and runs > 1 then
    addLine(lines, L["STATS_RUNS"]:format(runs), GRAY)
  end

  if newBest then
    if prev then
      addLine(lines, L["STATS_TT_NEW_BEST_PREV"]:format(formatPct(prev)), GOLD)
    else
      addLine(lines, L["STATS_TT_NEW_BEST"], GOLD)
    end
  end
  return lines
end

local function showTooltip(hover)
  local ok, err = pcall(function()
    local data = hover.data
    if not data then return end
    local lines = Stats.TooltipLines(data.result, data.seg)
    GameTooltip:SetOwner(hover, "ANCHOR_RIGHT")
    for _, l in ipairs(lines) do GameTooltip:AddLine(l[1], l[2], l[3], l[4]) end
    GameTooltip:Show()
  end)
  if not ok then ns.Debug:Error("Stats:Tooltip", err) end
end

local function hideTooltip(hover)
  local ok, owner = pcall(GameTooltip.GetOwner, GameTooltip)
  if ok and owner == hover then GameTooltip:Hide() end
end

-- Unsichtbarer Maus-Frame über einer Zeile. Ziehen wird an das Fenster weitergegeben,
-- damit es sich auch an den Zeilen verschieben lässt.
local function createHover(f)
  local hover = CreateFrame("Frame", nil, f)
  hover:EnableMouse(true)
  hover:RegisterForDrag("LeftButton")
  hover:SetScript("OnEnter", showTooltip)
  hover:SetScript("OnLeave", function() GameTooltip:Hide() end)
  hover:SetScript("OnHide", hideTooltip)
  hover:SetScript("OnDragStart", function() f:StartMoving() end)
  hover:SetScript("OnDragStop", function()
    local onStop = f:GetScript("OnDragStop")
    if onStop then onStop(f) end
  end)
  return hover
end

-- Abschnittszeile holen bzw. anlegen: Name, "neu", Prozent, Spur, Balken, Bestwert-Strich, Hinweis
local function getRow(f, i)
  local row = f.rows[i]
  if row then return row end
  row = {}
  row.name = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
  row.name:SetJustifyH("LEFT")
  row.name:SetWordWrap(false)
  row.pct = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
  row.pct:SetJustifyH("RIGHT")
  -- kleines goldenes "neu" links vor der Prozentzahl, Schriftgröße wie die Legende
  row.newTag = f:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  row.newTag:SetJustifyH("RIGHT")
  row.track = f:CreateTexture(nil, "BORDER")
  row.track:SetColorTexture(0.14, 0.15, 0.2, 1)
  row.fill = f:CreateTexture(nil, "ARTWORK")
  row.fill:SetColorTexture(1, 1, 1, 1)
  row.best = f:CreateTexture(nil, "OVERLAY")
  row.best:SetColorTexture(0.91, 0.9, 0.87, 1)
  row.hint = f:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  row.hint:SetJustifyH("LEFT")
  row.hover = createHover(f)
  f.rows[i] = row
  return row
end

local function hideRow(row)
  row.name:Hide()
  row.newTag:Hide()
  row.pct:Hide()
  row.track:Hide()
  row.fill:Hide()
  row.best:Hide()
  row.hint:Hide()
  row.hover:Hide()
  row.hover.data = nil
end

-- Prozentwert (0-100) als x-Position auf der Spur
local function trackX(v)
  local clamped = math.max(0, math.min(100, v))
  return TRACK_W * clamped / 100
end

-- Zeichnet einen Abschnitt ab y. Rückgabe: y unter dem Abschnitt
local function placeSegment(f, row, seg, y)
  row.name:ClearAllPoints()
  row.name:SetPoint("TOPLEFT", f, "TOPLEFT", PAD, y)
  -- ohne feste Breite passt sich die Prozentzahl dem Text an; "neu" hängt links daran
  local isNew = seg.newBest == true
  row.name:SetPoint("RIGHT", f, "RIGHT", -(PAD + PCT_W + (isNew and NEW_W or 0)), 0)
  row.pct:ClearAllPoints()
  row.pct:SetPoint("TOPRIGHT", f, "TOPRIGHT", -PAD, y)
  row.name:Show()
  row.pct:Show()
  row.newTag:ClearAllPoints()
  row.newTag:SetPoint("BOTTOMRIGHT", row.pct, "BOTTOMLEFT", -4, 1)
  row.newTag:SetText("|cffffd100" .. L["STATS_NEW_TAG"] .. "|r")
  row.newTag:SetShown(isNew)

  -- Boss weiß, Trash grau (Name aus der Abschnittslogik, z. B. "Trash vor <Boss>")
  if seg.kind == "boss" then
    row.name:SetText("|cffffffff" .. (seg.name or "?") .. "|r")
  else
    row.name:SetText("|cff9d9d9d" .. (seg.name or L["STATS_TRASH_LINE"]) .. "|r")
  end

  local v = seg.valid and seg.pct or nil
  row.pct:SetText(coloredPct(v))

  local barY = y - SEG_NAME_H - 2
  if v ~= nil then
    -- Balken: Spur über die volle Breite, Füllung = Prozent in der Wertfarbe
    row.track:ClearAllPoints()
    row.track:SetPoint("TOPLEFT", f, "TOPLEFT", PAD, barY)
    row.track:SetSize(TRACK_W, BAR_H)
    row.track:Show()
    local w = trackX(v)
    if w >= 1 then
      row.fill:ClearAllPoints()
      row.fill:SetPoint("TOPLEFT", row.track, "TOPLEFT", 0, 0)
      row.fill:SetSize(w, BAR_H)
      row.fill:SetVertexColor(pctRGB(v))
      row.fill:Show()
    else
      row.fill:Hide()
    end
    -- schmaler weißer Strich am Bestwert dieses Abschnitts
    if type(seg.best) == "number" then
      row.best:ClearAllPoints()
      row.best:SetPoint("TOPLEFT", row.track, "TOPLEFT", math.max(0, trackX(seg.best) - 1), 3)
      row.best:SetSize(2, BAR_H + 6)
      row.best:Show()
    else
      row.best:Hide()
    end
    row.hint:Hide()
  else
    -- unter 10 s (oder ohne Wert): "–" statt Balken, kurzer Hinweis
    row.track:Hide()
    row.fill:Hide()
    row.best:Hide()
    if seg.pct ~= nil and not seg.valid then
      row.hint:ClearAllPoints()
      row.hint:SetPoint("TOPLEFT", f, "TOPLEFT", PAD, barY + 4)
      row.hint:SetText(L["STATS_TOO_SHORT_CATEGORY"])
      row.hint:Show()
    else
      row.hint:Hide()
    end
  end

  local bottom = barY - BAR_H
  -- Maus-Frame über Name, Prozent und Balken
  row.hover:ClearAllPoints()
  row.hover:SetPoint("TOPLEFT", f, "TOPLEFT", PAD - 4, y + 2)
  row.hover:SetPoint("RIGHT", f, "RIGHT", -(PAD - 4), 0)
  row.hover:SetHeight(y + 2 - (bottom - 3))
  row.hover:Show()
  return bottom - SEG_GAP
end

local function applyWindowPosition(f)
  local pos = ns.db.profile.stats.windowPos
  f:ClearAllPoints()
  if pos and pos.point then
    f:SetPoint(pos.point, UIParent, pos.relPoint or pos.point, pos.x or 0, pos.y or 0)
  else
    f:SetPoint("CENTER", UIParent, "CENTER", 0, 120)
  end
end

-- Zeile "Bestwert · Schnitt · Läufe" (bei neuem Bestwert "Neuer Bestwert!" in Gold)
local function compareLine(result)
  local gray = "|cffaaaaaa"
  local parts = {}
  if result.newBest.total then
    parts[#parts + 1] = "|cffffd100" .. L["STATS_NEW_BEST"] .. "|r"
  elseif result.best.total then
    parts[#parts + 1] = gray .. L["STATS_LINE_BEST"]:format(formatPct(result.best.total)) .. "|r"
  end
  if result.avg.total then
    parts[#parts + 1] = gray .. L["STATS_LINE_AVG"]:format(formatPct(result.avg.total)) .. "|r"
  end
  if result.runs == 1 then
    parts[#parts + 1] = gray .. L["STATS_RUN_ONE"] .. "|r"
  elseif (result.runs or 0) > 1 then
    parts[#parts + 1] = gray .. L["STATS_RUNS"]:format(result.runs) .. "|r"
  end
  -- jeder Teil einzeln gefärbt, damit ein |r die Farbe der übrigen Teile nicht aufhebt
  return table.concat(parts, gray .. " · |r")
end

local function anchorFull(fs, f, y)
  fs:ClearAllPoints()
  fs:SetPoint("TOPLEFT", f, "TOPLEFT", PAD, y)
  fs:SetPoint("RIGHT", f, "RIGHT", -PAD, 0)
end

-- result: Tabelle aus EndRun (db.char.mplusLast). Rückgabe: true, wenn angezeigt.
function Stats:ShowWindow(result)
  if not result then
    ns.Print(L["STATS_NO_RUN"])
    return false
  end
  local ok, err = pcall(function()
    if not self.window then self.window = createWindow() end
    local f = self.window
    applyWindowPosition(f)

    local title = L["STATS_TITLE"]:format(result.name or L["STATS_UNKNOWN_DUNGEON"])
    if result.level then title = title .. " +" .. result.level end
    f.title:SetText(title)

    local y = -TOP

    -- Gesamtwert groß, daneben der erklärende Satz (Devourer: Reichweite von Verschlingen)
    local tv = result.valid.total and result.pct.total or nil
    f.hero:ClearAllPoints()
    f.hero:SetPoint("TOPLEFT", f, "TOPLEFT", PAD, y)
    f.hero:SetHeight(HERO_H)
    f.hero:SetText(coloredPct(tv))
    f.heroText:ClearAllPoints()
    f.heroText:SetPoint("LEFT", f.hero, "RIGHT", 10, 0)
    f.heroText:SetPoint("RIGHT", f, "RIGHT", -PAD, 0)
    f.heroText:SetHeight(HERO_H)
    f.heroText:SetText(result.devourer and L["STATS_HERO_DEVOURER"] or L["STATS_HERO_MELEE"])
    y = y - HERO_H - 2

    -- Bestwert · Schnitt · Anzahl Läufe
    anchorFull(f.compare, f, y)
    f.compare:SetText(compareLine(result))

    -- Maus-Frame über Gesamtzahl, Satz und Vergleichszeile (Tooltip mit den Gesamtwerten)
    if not f.heroHover then f.heroHover = createHover(f) end
    f.heroHover:ClearAllPoints()
    f.heroHover:SetPoint("TOPLEFT", f, "TOPLEFT", PAD - 4, y + HERO_H + 4)
    f.heroHover:SetPoint("RIGHT", f, "RIGHT", -(PAD - 4), 0)
    f.heroHover:SetHeight(HERO_H + 4 + LINE)
    f.heroHover.data = { result = result }
    f.heroHover:Show()
    y = y - LINE - 4

    -- Abschnitte in Laufreihenfolge (Läufe vor 3.2.0 haben keine)
    local used = 0
    for _, seg in ipairs(result.segments or {}) do
      used = used + 1
      local row = getRow(f, used)
      y = placeSegment(f, row, seg, y)
      row.hover.data = { result = result, seg = seg }
    end
    for i = used + 1, #f.rows do hideRow(f.rows[i]) end

    -- Trennlinie, Legende, Bosse · Trash · Kampfzeit
    y = y + SEG_GAP - 6
    f.separator:ClearAllPoints()
    f.separator:SetPoint("TOPLEFT", f, "TOPLEFT", PAD, y)
    f.separator:SetPoint("RIGHT", f, "RIGHT", -PAD, 0)
    f.separator:Show()
    y = y - 6

    if used > 0 then
      anchorFull(f.legend, f, y)
      f.legend:SetText(L["STATS_LEGEND"])
      f.legend:Show()
      y = y - 14
    else
      f.legend:Hide()
    end

    anchorFull(f.summary, f, y)
    local bv = result.valid.boss and result.pct.boss or nil
    local trv = result.valid.trash and result.pct.trash or nil
    f.summary:SetText(L["STATS_SUMMARY"]:format(coloredPct(bv), coloredPct(trv), formatDuration(result.countedTime)))
    y = y - 16

    local note
    if not result.completed then
      note = "|cffff8020" .. L["STATS_ABORTED"] .. "|r"
    elseif not result.rated then
      note = "|cffff8020" .. L["STATS_NOT_RATED_SHORT"] .. "|r"
    elseif result.firstRun then
      note = "|cff33ff99" .. L["STATS_FIRST_RUN"] .. "|r"
    end
    anchorFull(f.note, f, y - 2)
    f.note:SetText(note or "")
    if note then y = y - LINE - 4 end

    f:SetHeight(-y + 12)
    f:Show()
  end)
  if not ok then
    ns.Debug:Error("Stats:ShowWindow", err)
    return false
  end
  return true
end
