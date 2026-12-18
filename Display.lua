local ADDON_NAME, ns = ...

-- Anzeige: Stufenlogik unverändert aus 2.1 (SPEC Abschnitt 2), gezeichnet in einem von
-- drei Stilen (Boxen, Stufenleiste, Ringe).
-- Werte, die geheim sein könnten, werden nie verglichen: Unit-Abfragen laufen über
-- safeCall, das bei Fehler oder Secret Value nil liefert.
--
-- Aufbau wie OwnDPS: Der Hauptframe gehört dem State Driver (Sichtbarkeitsregeln,
-- SPEC 3.5). Die Boxen liegen im inneren Frame "content", der nach den Zielregeln
-- (SPEC 3.6, 3.7) ein- und ausgeblendet wird. Beide Frames sind nicht geschützt,
-- Show/Hide von content ist daher auch im Kampf erlaubt.
--
-- Verschoben wird nur im WoW-Bearbeitungsmodus (EditMode.lua). Dort ist die Anzeige
-- immer sichtbar und zeigt den gewählten Stil als Muster in der Stufe "Nahkampf" (SPEC 3.4).

local Display = {}
ns.Display = Display

local issecret = issecretvalue or function() return false end

local BOX_COUNT = 3
local GAP = 4
local UPDATE_INTERVAL = 0.1
local MEDIA = "Interface\\AddOns\\" .. ADDON_NAME .. "\\media\\"

-- Anzeigestile (Einstellung "Anzeigestil"). Die Stufenlogik in Display:Update ist für
-- alle Stile gleich; ein Stil zeichnet nur den Zustand (0-3) mit der Farbe der Stufe.
Display.STYLES = { "boxes", "bar", "rings" }
local validStyle = { boxes = true, bar = true, rings = true }

local frame, content
local boxes = {}
local styles = {}       -- Container je Stil: styles.boxes, styles.bar, styles.rings
local flashGroups = {}  -- AnimationGroup je Stil für das Aufblinken
local currentStyle = "boxes"
local lastCount, lastColorKey, lastStyle  -- zuletzt gezeichneter Zustand

-- Ergebnis der letzten Aktualisierung, für das Debug-Log
Display.last = { state = 0 }

-- Ruft eine API geschützt auf. Rückgabe: Wert (nil bei Fehler/Secret), secret, failed
local function safeCall(where, fn, ...)
  local ok, v = pcall(fn, ...)
  if not ok then
    ns.Debug:Error(where, v)
    return nil, false, true
  end
  if issecret(v) then return nil, true, false end
  return v, false, false
end
Display.SafeBool = safeCall

function Display:GetFrame()
  return frame
end

function Display.GetStyle()
  return currentStyle
end

---------------------------------------------------------------------------
-- Zeichnen: activeCount = Zustand 0-3, colorKey = Farbe der Stufe (nil = keine)
---------------------------------------------------------------------------

-- Text der Stufenleiste je Zustand (ohne Ziel kein Text)
local BAR_TEXT = { [3] = "BAR_TEXT_MELEE", [2] = "BAR_TEXT_NEAR", [1] = "BAR_TEXT_FAR" }

local function paint(activeCount, colorKey)
  if activeCount == lastCount and colorKey == lastColorKey and currentStyle == lastStyle then return end
  local colors = ns.db.profile.colors
  local c   = colorKey and colors[colorKey] or colors.off
  local off = colors.off

  if currentStyle == "bar" then
    local bar = styles.bar
    if not bar then return end
    for i = 1, BOX_COUNT do
      local col = (i <= activeCount) and c or off
      bar.segs[i]:SetColorTexture(col.r, col.g, col.b, 1.0)
    end
    local key = BAR_TEXT[activeCount]
    bar.text:SetText(key and ns.L[key] or "")
    bar.text:SetTextColor(c.r, c.g, c.b, 1.0)
  elseif currentStyle == "rings" then
    local rings = styles.rings
    if not rings then return end
    -- ring1 = innen (Nahkampf, ab Zustand 3), ring3 = außen (ab Zustand 1)
    for i = 1, BOX_COUNT do
      local col = (activeCount >= BOX_COUNT + 1 - i) and c or off
      rings.ring[i]:SetVertexColor(col.r, col.g, col.b, 1.0)
    end
  else
    if not boxes[1] then return end
    for i = 1, BOX_COUNT do
      local col = (i <= activeCount) and c or off
      boxes[i].bg:SetColorTexture(col.r, col.g, col.b, 1.0)
    end
  end
  lastCount, lastColorKey, lastStyle = activeCount, colorKey, currentStyle
end

---------------------------------------------------------------------------
-- Aufblinken (Sound.lua entscheidet, wann). Je Stil eine AnimationGroup:
--   Boxen: weißer Puls (Alpha auf Overlay-Texturen, 0,6 s)
--   Leiste: seitliches Wackeln (Translation, 0,4 s)
--   Ringe: roter Ring wächst nach außen und verblasst (Scale + Alpha, 0,6 s)
-- API laut Blizzard_APIDocumentationGenerated (SimpleAnimGroup/Alpha/Scale/Translation).
---------------------------------------------------------------------------

-- Overlay-Frame, das in Ruhe unsichtbar ist und per Alpha-Animation aufleuchtet
local function createPulseFrame(parent)
  local pulse = CreateFrame("Frame", nil, parent)
  pulse:SetAllPoints(parent)
  pulse:SetFrameLevel(parent:GetFrameLevel() + 5)
  pulse:EnableMouse(false)
  pulse:SetAlpha(0)
  return pulse
end

local function alphaGroup(target, duration)
  local group = target:CreateAnimationGroup()
  group:SetToFinalAlpha(true)
  local fade = group:CreateAnimation("Alpha")
  fade:SetFromAlpha(1)
  fade:SetToAlpha(0)
  fade:SetDuration(duration)
  fade:SetSmoothing("OUT")
  fade:SetOrder(1)
  return group, fade
end

-- Animation geschützt anlegen: ein Fehler dort darf die Anzeige nicht verhindern
local function safeAnim(style, build)
  local ok, group = pcall(build)
  if ok then return group end
  ns.Debug:Error("Flash:" .. style, group)
  return nil
end

-- Spielt das Aufblinken des aktuellen Stils. Rückgabe: gespielt (bool), Grund falls nicht
function Display.Flash()
  if not frame or not content then return false, "noFrame" end
  local okVisible, visible = pcall(content.IsVisible, content)
  if not okVisible or visible ~= true then return false, "hidden" end
  local group = flashGroups[currentStyle]
  if not group then return false, "noAnimation" end
  local ok, err = pcall(function()
    group:Stop()
    group:Play()
  end)
  if not ok then
    ns.Debug:Error("Display:Flash", err)
    return false, "error"
  end
  return true
end

local function stopFlashes()
  for _, group in pairs(flashGroups) do pcall(group.Stop, group) end
end

---------------------------------------------------------------------------
-- Stil A: Boxen (Anzeige wie bisher)
---------------------------------------------------------------------------

local function layoutBoxes(p, width)
  local size = p.boxSize
  local bs   = p.borderSize
  local bc   = p.colors.border
  local container = styles.boxes
  if not container then
    container = CreateFrame("Frame", nil, content)
    container:SetAllPoints(content)
    container:EnableMouse(false)
    styles.boxes = container
    container.pulse = createPulseFrame(container)
    flashGroups.boxes = safeAnim("boxes", function() return (alphaGroup(container.pulse, 0.6)) end)
  end
  container:Show()

  for i = 1, BOX_COUNT do
    if not boxes[i] then
      boxes[i] = CreateFrame("Frame", "DotRangeBox" .. i, container)
    end
    local box = boxes[i]
    box:SetSize(size, size)
    box:ClearAllPoints()
    box:SetPoint("LEFT", container, "LEFT", (i - 1) * (size + GAP), 0)
    box:Show()

    if not box.border then
      box.border = box:CreateTexture(nil, "BACKGROUND")
      box.border:SetAllPoints()
    end
    box.border:SetColorTexture(bc.r, bc.g, bc.b, 1.0)

    if not box.bg then
      box.bg = box:CreateTexture(nil, "ARTWORK")
    end
    box.bg:ClearAllPoints()
    box.bg:SetPoint("TOPLEFT",     box, "TOPLEFT",      bs, -bs)
    box.bg:SetPoint("BOTTOMRIGHT", box, "BOTTOMRIGHT", -bs,  bs)

    -- weißes Overlay für den Puls, liegt im Pulse-Frame über der Box
    local flash = container.pulse[i]
    if not flash then
      flash = container.pulse:CreateTexture(nil, "OVERLAY")
      flash:SetColorTexture(1, 1, 1, 0.85)
      container.pulse[i] = flash
    end
    flash:ClearAllPoints()
    flash:SetPoint("TOPLEFT",     box, "TOPLEFT",      bs, -bs)
    flash:SetPoint("BOTTOMRIGHT", box, "BOTTOMRIGHT", -bs,  bs)
  end
  return width, size
end

---------------------------------------------------------------------------
-- Stil B: Stufenleiste, 3 Segmente als eine Leiste, darunter optional die Stufe als Text
---------------------------------------------------------------------------

local BAR_SEG_GAP = 2

local function layoutBar(p, width)
  local size = p.boxSize
  local bs   = p.borderSize
  local bc   = p.colors.border
  local bar = styles.bar
  if not bar then
    bar = CreateFrame("Frame", nil, content)
    bar:EnableMouse(false)
    styles.bar = bar
    bar.border = bar:CreateTexture(nil, "BACKGROUND")
    bar.segs = {}
    for i = 1, BOX_COUNT do bar.segs[i] = bar:CreateTexture(nil, "ARTWORK") end
    bar.text = bar:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    bar.text:SetJustifyH("CENTER")
    bar.text:SetWordWrap(false)

    -- Wackeln: links, rechts, links, zurück (Summe 0), zusammen 0,4 s
    flashGroups.bar = safeAnim("bar", function()
      local group = bar:CreateAnimationGroup()
      for order, dx in ipairs({ -6, 11, -8, 3 }) do
        local move = group:CreateAnimation("Translation")
        move:SetOffset(dx, 0)
        move:SetDuration(0.1)
        move:SetOrder(order)
      end
      return group
    end)
  end
  bar:Show()

  local barH = math.max(6, math.floor(size * 0.5 + 0.5))
  bar.border:ClearAllPoints()
  bar.border:SetPoint("TOPLEFT", bar, "TOPLEFT", 0, 0)
  bar.border:SetSize(width, barH)
  bar.border:SetColorTexture(bc.r, bc.g, bc.b, 1.0)
  bar.border:SetShown(bs > 0)

  local segW = (width - 2 * bs - (BOX_COUNT - 1) * BAR_SEG_GAP) / BOX_COUNT
  local segH = math.max(1, barH - 2 * bs)
  for i = 1, BOX_COUNT do
    local seg = bar.segs[i]
    seg:ClearAllPoints()
    seg:SetPoint("TOPLEFT", bar, "TOPLEFT", bs + (i - 1) * (segW + BAR_SEG_GAP), -bs)
    seg:SetSize(segW, segH)
  end

  local height = barH
  if p.barText then
    local fontSize = math.max(9, math.floor(size * 0.55 + 0.5))
    -- Schrift der Vorlage (GameFontHighlight) in passender Größe
    if not bar.fontFile then
      local okGet, file, _, flags = pcall(bar.text.GetFont, bar.text)
      if okGet and file then bar.fontFile, bar.fontFlags = file, flags or "" end
    end
    if bar.fontFile then pcall(bar.text.SetFont, bar.text, bar.fontFile, fontSize, bar.fontFlags) end
    bar.text:ClearAllPoints()
    bar.text:SetPoint("TOP", bar, "TOP", 0, -(barH + 3))
    bar.text:SetWidth(width + 40)
    bar.text:Show()
    height = barH + 3 + fontSize + 2
  else
    bar.text:Hide()
  end

  bar:ClearAllPoints()
  bar:SetPoint("TOPLEFT", content, "TOPLEFT", 0, 0)
  bar:SetSize(width, height)
  return width, height
end

---------------------------------------------------------------------------
-- Stil C: Ringe um einen Mittelpunkt, innen = Nahkampf. Eigene weiße Grafiken
-- (media/ring1-3.png, dot.png, je 128x128 mit gemeinsamem Mittelpunkt, erzeugt mit
-- docs/tools/make_rings.py), eingefärbt per SetVertexColor.
---------------------------------------------------------------------------

local function ringTexture(parent, layer, subLevel, file)
  local tex = parent:CreateTexture(nil, layer, nil, subLevel)
  tex:SetTexture(MEDIA .. file)
  tex:SetAllPoints(parent)
  return tex
end

local function layoutRings(p, width)
  local bs = p.borderSize
  local bc = p.colors.border
  local rings = styles.rings
  if not rings then
    rings = CreateFrame("Frame", nil, content)
    rings:EnableMouse(false)
    styles.rings = rings
    rings.ring, rings.border = {}, {}
    for i = 1, BOX_COUNT do
      rings.border[i] = ringTexture(rings, "BACKGROUND", 1, "ring" .. i .. "_border.png")
      rings.ring[i] = ringTexture(rings, "ARTWORK", 1, "ring" .. i .. ".png")
    end
    rings.dotBorder = ringTexture(rings, "ARTWORK", 2, "dot_border.png")
    rings.dot = ringTexture(rings, "ARTWORK", 3, "dot.png")

    -- Signal: roter Ring wächst von innen nach außen und verblasst
    rings.pulse = createPulseFrame(rings)
    local pulseTex = ringTexture(rings.pulse, "OVERLAY", 1, "ring3.png")
    pulseTex:SetVertexColor(1, 0.29, 0.24, 1)
    flashGroups.rings = safeAnim("rings", function()
      local group = alphaGroup(rings.pulse, 0.6)
      local grow = group:CreateAnimation("Scale")
      grow:SetScaleFrom(0.35, 0.35)
      grow:SetScaleTo(1.25, 1.25)
      grow:SetOrigin("CENTER", 0, 0)
      grow:SetDuration(0.6)
      grow:SetSmoothing("OUT")
      grow:SetOrder(1)
      return group
    end)
  end
  rings:Show()

  -- quadratisch, so breit wie die Boxen
  rings:ClearAllPoints()
  rings:SetPoint("TOPLEFT", content, "TOPLEFT", 0, 0)
  rings:SetSize(width, width)
  for i = 1, BOX_COUNT do
    rings.border[i]:SetVertexColor(bc.r, bc.g, bc.b, 1.0)
    rings.border[i]:SetShown(bs > 0)
  end
  rings.dotBorder:SetVertexColor(bc.r, bc.g, bc.b, 1.0)
  rings.dotBorder:SetShown(bs > 0)
  local mid = p.colors.medium
  rings.dot:SetVertexColor(mid.r, mid.g, mid.b, 1.0)
  return width, width
end

local LAYOUTS = { boxes = layoutBoxes, bar = layoutBar, rings = layoutRings }

local function rebuild()
  local p = ns.db.profile
  local style = validStyle[p.style] and p.style or "boxes"
  if style ~= currentStyle then stopFlashes() end
  currentStyle = style

  -- Breite wie die bisherigen Boxen, damit alle Stile gleich breit sind
  local width = (p.boxSize * BOX_COUNT) + (GAP * (BOX_COUNT - 1))
  local w, h = LAYOUTS[style](p, width)
  for name, container in pairs(styles) do
    if name ~= style then container:Hide() end
  end

  frame:SetSize(w, h)
  frame:SetScale(p.scale)
  frame:SetAlpha(p.alpha)

  -- Farben neu zeichnen erzwingen
  local count, key = lastCount or 0, lastColorKey
  lastCount, lastColorKey, lastStyle = nil, nil, nil
  paint(count, key)
end

---------------------------------------------------------------------------
-- Position des aktiven Bearbeitungsmodus-Layouts (EditMode.lua), sonst Profil-Position
---------------------------------------------------------------------------

function Display:ApplyPosition()
  if not frame then return end
  local pos = ns.EditMode:GetPosition()
  frame:ClearAllPoints()
  frame:SetPoint(pos.point or "CENTER", UIParent, pos.relPoint or pos.point or "CENTER", pos.x or 0, pos.y or 0)
end

---------------------------------------------------------------------------
-- Zielregeln (SPEC 3.6, 3.7): Rückgabe des Grundes, content auszublenden, sonst nil.
-- Ist ein Ergebnis unklar (Fehler, Secret Value), wird nicht ausgeblendet.
---------------------------------------------------------------------------

local function hiddenReason(p, exists)
  if not ns.Spells.available then return "noSpells" end
  if p.hideNoTarget and exists ~= true then return "noTarget" end
  if p.hostileOnly and exists == true then
    local canAttack, secret, failed = safeCall("UnitCanAttack", UnitCanAttack, "player", "target")
    if not secret and not failed and canAttack ~= true then return "notHostile" end
  end
  return nil
end

---------------------------------------------------------------------------
-- Aktualisierung
---------------------------------------------------------------------------

-- Berechnet den Zustand (0-3) und zeichnet ihn. Rückgabe: Zustand
function Display:Update()
  if not frame then return 0 end
  local p = ns.db.profile
  local last = self.last

  -- Bearbeitungsmodus: Muster in der Stufe "Nahkampf", unabhängig von Ziel und Regeln
  if self.editMode then
    last.hidden = false
    last.uncertain = false
    content:Show()
    paint(3, "melee")
    last.state = 3
    return 3
  end

  -- last.uncertain: "secret"/"error", wenn unklar ist, ob das Ziel in Nahkampfreichweite
  -- ist (Ziel, Spieler-Prüfung oder Nahkampfzauber geheim bzw. pcall fehlgeschlagen).
  -- Nur für Sound.lua; die Anzeige-Logik selbst ist unverändert.
  local exists, existsSecret, existsFailed = safeCall("UnitExists", UnitExists, "target")
  last.uncertain = (existsSecret and "secret") or (existsFailed and "error") or false

  local reason = hiddenReason(p, exists)
  last.hidden = reason or false
  if reason then
    content:Hide()
    last.state = 0
    return 0
  end
  content:Show()

  local isPlayer
  if exists then
    local isPlayerSecret, isPlayerFailed
    isPlayer, isPlayerSecret, isPlayerFailed = safeCall("UnitIsUnit", UnitIsUnit, "target", "player")
    if isPlayerSecret then last.uncertain = "secret" elseif isPlayerFailed then last.uncertain = "error" end
  end
  local Spells = ns.Spells
  local state, colorKey
  local inMelee = false
  if exists == true and isPlayer ~= true then
    local meleeUncertain
    inMelee, meleeUncertain = Spells:AnyInRange(Spells.melee, "target")
    if meleeUncertain then last.uncertain = meleeUncertain end
  end

  if exists ~= true or isPlayer == true then
    state, colorKey = 0, nil
  elseif inMelee then
    -- Nahkampf: alle 3 Boxen
    state, colorKey = 3, "melee"
  elseif Spells:AnyInRange(Spells.near, "target") then
    -- Mittlere Distanz: 2 Boxen
    state, colorKey = 2, "near"
  elseif Spells:AnyInRange(Spells.far, "target") then
    -- Eigene Fernstufe einer Spezialisierung (z. B. Verschlinger): 1 Box
    state, colorKey = 1, "medium"
  elseif Spells.visibleFallback and safeCall("UnitIsVisible", UnitIsVisible, "target") == true then
    -- Sichtbar aber weit weg: 1 Box (nicht bei Specs mit eigener Fernstufe)
    state, colorKey = 1, "medium"
  else
    -- Nicht sichtbar / kein Ziel
    state, colorKey = 0, nil
  end

  paint(state, colorKey)
  last.state = state
  return state
end

---------------------------------------------------------------------------
-- Sichtbarkeit (SPEC 3.5) über den State Driver "visibility", wie OwnDPS (getestet).
-- Haustierkampf immer aus, Fahrzeug optional. Für Instanzen gibt es keine
-- Macro-Bedingung, daher wird IsInInstance() bei Zonenwechseln ausgewertet und der
-- Treiber neu gesetzt. RegisterStateDriver wird nie im Kampf aufgerufen, sondern
-- bis Kampfende zurückgestellt.
---------------------------------------------------------------------------

local function inInstance()
  local ok, isIn = pcall(IsInInstance)
  return ok and isIn == true
end

function Display:BuildVisibilityMacro()
  if self.editMode then return "show" end   -- im Bearbeitungsmodus immer sichtbar
  local p = ns.db.profile
  local parts = { "[petbattle] hide" }
  if p.hideInVehicle then parts[#parts + 1] = "[vehicleui] hide" end
  local mode = p.visibility
  if mode == "combat" then
    parts[#parts + 1] = "[combat] show"
    parts[#parts + 1] = "hide"
  elseif mode == "group" then
    parts[#parts + 1] = "[group] show"
    parts[#parts + 1] = "hide"
  elseif mode == "instance" then
    parts[#parts + 1] = inInstance() and "show" or "hide"
  else
    parts[#parts + 1] = "show"
  end
  return table.concat(parts, "; ")
end

-- Rückgabe true, wenn der Treiber aktuell ist; false, wenn bis Kampfende verschoben
function Display:UpdateVisibility()
  if not frame then return false end
  local macro = self:BuildVisibilityMacro()
  if macro == self.visibilityMacro then
    self.visibilityPending = false
    return true
  end
  if InCombatLockdown() then
    self.visibilityPending = true
    return false
  end
  local ok, err = pcall(RegisterStateDriver, frame, "visibility", macro)
  if ok then
    self.visibilityMacro = macro
    self.visibilityPending = false
    ns.Debug:Add("visibility", { macro = macro })
  else
    ns.Debug:Error("RegisterStateDriver", err)
  end
  return ok
end

function Display:SetEditMode(on)
  self.editMode = on and true or false
  self:UpdateVisibility()
  if ns.SafeUpdate then ns.SafeUpdate() end   -- Muster sofort zeigen bzw. entfernen
end

-- Einstellungen sofort anwenden
function Display:ApplySettings()
  if not frame then return end
  rebuild()
  self:ApplyPosition()
end

---------------------------------------------------------------------------
-- Erzeugen (bei PLAYER_LOGIN)
---------------------------------------------------------------------------

function Display:Create()
  if frame then return end
  -- Keine Maus: Klicks gehen immer durch die Anzeige hindurch. Verschoben wird im
  -- Bearbeitungsmodus über den Auswahl-Frame von LibEditMode.
  frame = CreateFrame("Frame", "DotRangeAnchor", UIParent)
  frame:SetClampedToScreen(true)
  frame:EnableMouse(false)

  content = CreateFrame("Frame", nil, frame)
  content:SetAllPoints(frame)
  content:EnableMouse(false)

  local elapsed = 0
  frame:SetScript("OnUpdate", function(_, delta)
    elapsed = elapsed + delta
    if elapsed < UPDATE_INTERVAL then return end
    elapsed = 0
    ns.SafeUpdate()
  end)

  self:ApplySettings()
  self:UpdateVisibility()
end
