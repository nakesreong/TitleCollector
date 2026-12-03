local _, addon = ...

-- ============================================================================
-- TitleCollector — Arrow.lua
-- Автономная настраиваемая 3D-стрелка навигатора [TC]:
--   * 108-кадровый 3D-атлас с фасками (Textures\Arrow3D.tga) + стрелка прибытия (ArrowDown.tga)
--   * Фирменная плашка [TC • Цель] + дистанция в метрах/ярдах + плавный ETA подлёта
--   * Свободное перетаскивание (ЛКМ-drag), масштаб (85%..140% или Ctrl+Колёсико), блокировка позиции
--   * 100% бесконфликтная работа с TomTom (авто-уступка CrazyArrow или параллельный режим без дубля)
--   * 100% защита под WoW 12.x (Secret Values, скрытие в инстансах, свой кастомный тултип без тейнта)
-- ============================================================================

local pi = math.pi
local pi2 = math.pi * 2
local floor = math.floor
local sqrt = math.sqrt
local atan2 = math.atan2
local min = math.min
local max = math.max

local TEX_ARROW_3D   = "Interface\\AddOns\\TitleCollector\\Textures\\Arrow3D"
local TEX_ARROW_DOWN = "Interface\\AddOns\\TitleCollector\\Textures\\ArrowDown"
local ICON_CROWN     = "|T237537:12:12:0:0:64:64:5:59:5:59|t"

local SafeNotSecret = addon.SafeNotSecret or function(val)
    if val == nil then return false end
    if _G.issecretvalue and _G.issecretvalue(val) then return false end
    return true
end

local function TruncateUTF8(str, maxChars)
    if type(str) ~= "string" or str == "" then return "" end
    local len = #str
    local count = 0
    local idx = 1
    while idx <= len do
        count = count + 1
        if count > maxChars then
            return string.sub(str, 1, idx - 1) .. "…"
        end
        local b = string.byte(str, idx)
        if not b then break end
        if b < 128 then
            idx = idx + 1
        elseif b < 224 then
            idx = idx + 2
        elseif b < 240 then
            idx = idx + 3
        else
            idx = idx + 4
        end
    end
    return str
end

-- ----------------------------------------------------------------------------
-- Проверка активности внешней 3D-стрелки TomTom (нулевое вмешательство в TomTom!)
-- ----------------------------------------------------------------------------
function addon:IsTomTomCrazyArrowActive()
    local tt = _G.TomTom
    if type(tt) ~= "table" then return false end
    if type(tt.profile) == "table" and type(tt.profile.arrow) == "table" then
        if tt.profile.arrow.enable == false then
            return false
        end
    end
    return true
end

function addon:ShouldDisplay3DArrow(isDemo)
    if not self.db or not self.db.settings then return false end
    if self.db.settings.show3DArrow == false then return false end
    if IsInInstance and IsInInstance() then return false end
    if not isDemo and self.db.settings.hideArrowWithTomTom and self:IsTomTomCrazyArrowActive() then
        return false
    end
    return true
end

-- ----------------------------------------------------------------------------
-- Состояние активной цели стрелки (нулевые аллокации таблиц в OnUpdate!)
-- ----------------------------------------------------------------------------
local state = {
    active = false,
    demoUntil = nil,
    demoAngle = 0,
    mapID = nil,
    normX = nil,
    normY = nil,
    subMapID = nil,
    subNormX = nil,
    subNormY = nil,
    continentID = nil,
    worldNorth = nil,
    worldWest = nil,
    subContinentID = nil,
    subWorldNorth = nil,
    subWorldWest = nil,
    arrivalYards = 15,
    titleShort = "",
    titleFull = "",
    targetTitleName = "",
    currentCell = -1,
    isDownMode = false,
    downAnimAccum = 0,
    downCell = 0,
    lastDist = nil,
    lastSpeedSampleAt = 0,
    smoothedSpeed = 0,
    textAccum = 0,
}

local function ResolveWorldCoords(mapID, normX, normY)
    if not mapID or not normX or not normY then return nil, nil, nil end
    if C_Map and C_Map.GetWorldPosFromMapPos and _G.CreateVector2D then
        local ok, contID, worldPos = pcall(C_Map.GetWorldPosFromMapPos, mapID, CreateVector2D(normX, normY))
        if ok and contID and worldPos and worldPos.GetXY then
            local wNorth, wWest = worldPos:GetXY()
            if SafeNotSecret(wNorth) and SafeNotSecret(wWest) and type(wNorth) == "number" and type(wWest) == "number" then
                return contID, wNorth, wWest
            end
        end
    end
    return nil, nil, nil
end

-- ----------------------------------------------------------------------------
-- UI-фрейм 3D-стрелки и изолированный безтейнтовый мини-тултип
-- ----------------------------------------------------------------------------
local arrowFrame = CreateFrame("Button", "TitleCollectorArrowFrame", UIParent)
arrowFrame:SetSize(64, 48)
arrowFrame:SetFrameStrata("HIGH")
arrowFrame:SetClampedToScreen(true)
arrowFrame:SetMovable(true)
arrowFrame:EnableMouse(true)
arrowFrame:EnableMouseWheel(false) -- Включается только при зажатом Ctrl, чтобы не мешать зуму камеры!
arrowFrame:RegisterForDrag("LeftButton")
arrowFrame:RegisterForClicks("LeftButtonUp", "RightButtonUp")
arrowFrame:Hide()

-- Верхний фирменный бейдж принадлежности: [TC • Имя цели]
local headerPill = CreateFrame("Frame", nil, arrowFrame, "BackdropTemplate")
headerPill:SetPoint("BOTTOM", arrowFrame, "TOP", 0, 2)
headerPill:SetSize(120, 18)
headerPill:SetBackdrop({
    bgFile = "Interface\\Buttons\\WHITE8x8",
    edgeFile = "Interface\\Buttons\\WHITE8x8",
    edgeSize = 1,
})
headerPill:SetBackdropColor(0.05, 0.06, 0.09, 0.80)
headerPill:SetBackdropBorderColor(0.92, 0.74, 0.18, 0.55)

local titleText = headerPill:CreateFontString(nil, "OVERLAY")
titleText:SetFont(STANDARD_TEXT_FONT, 10, "OUTLINE")
titleText:SetPoint("CENTER", headerPill, "CENTER", 0, 0)
titleText:SetJustifyH("CENTER")
titleText:SetText("")

-- Основная текстура 3D-стрелки
local arrowTex = arrowFrame:CreateTexture(nil, "ARTWORK")
arrowTex:SetAllPoints(arrowFrame)
arrowTex:SetTexture(TEX_ARROW_3D)
arrowTex:SetTexCoord(0, 56 / 512, 0, 42 / 512)

-- Нижний счётчик дистанции
local distText = arrowFrame:CreateFontString(nil, "OVERLAY")
distText:SetFont(STANDARD_TEXT_FONT, 13, "OUTLINE")
distText:SetPoint("TOP", arrowFrame, "BOTTOM", 0, -1)
distText:SetJustifyH("CENTER")
distText:SetText("")

-- Подстрочник ETA (~сек / мин)
local etaText = arrowFrame:CreateFontString(nil, "OVERLAY")
etaText:SetFont(STANDARD_TEXT_FONT, 10, "OUTLINE")
etaText:SetPoint("TOP", distText, "BOTTOM", 0, -1)
etaText:SetJustifyH("CENTER")
etaText:SetTextColor(0.80, 0.84, 0.90, 0.92)
etaText:SetText("")

-- Изолированный кастомный тултип (не трогает глобальный GameTooltip!)
local hoverTip = CreateFrame("Frame", "TitleCollectorArrowHoverTip", UIParent, "BackdropTemplate")
hoverTip:SetFrameStrata("TOOLTIP")
hoverTip:SetClampedToScreen(true)
hoverTip:SetBackdrop({
    bgFile = "Interface\\Buttons\\WHITE8x8",
    edgeFile = "Interface\\Buttons\\WHITE8x8",
    edgeSize = 1,
})
hoverTip:SetBackdropColor(0.06, 0.07, 0.10, 0.95)
hoverTip:SetBackdropBorderColor(0.88, 0.70, 0.18, 0.88)
hoverTip:Hide()

local hoverBody = hoverTip:CreateFontString(nil, "OVERLAY")
hoverBody:SetFont(STANDARD_TEXT_FONT, 11, "")
hoverBody:SetPoint("TOPLEFT", hoverTip, "TOPLEFT", 10, -8)
hoverBody:SetJustifyH("LEFT")
hoverBody:SetSpacing(3)

local function RefreshHoverTooltip()
    if not hoverTip:IsShown() then return end
    local lines = {}
    table.insert(lines, ICON_CROWN .. " " .. addon:L("ARROW_TT_HEADER"))
    if state.titleFull and state.titleFull ~= "" then
        table.insert(lines, "|cffffd100" .. state.titleFull .. "|r")
    end
    if state.targetTitleName and state.targetTitleName ~= "" and state.targetTitleName ~= state.titleFull then
        table.insert(lines, "|cff00ccff[" .. state.targetTitleName .. "]|r")
    end
    table.insert(lines, " ")
    local locked = addon.db and addon.db.settings and addon.db.settings.lockArrowPosition
    if not locked then
        table.insert(lines, addon:L("ARROW_TT_DRAG"))
    end
    local scalePct = floor(((addon.db and addon.db.settings and addon.db.settings.arrowScale) or 1.0) * 100 + 0.5)
    table.insert(lines, addon:L("ARROW_TT_WHEEL_SCALE_FMT", scalePct))
    if addon.activePortalRoute and addon.activePortalRoute.steps and #addon.activePortalRoute.steps > 1 then
        table.insert(lines, addon:L("ARROW_TT_NEXT_STEP"))
    end
    table.insert(lines, addon:L("ARROW_TT_CLEAR"))

    hoverBody:SetText(table.concat(lines, "\n"))
    local w = min(350, max(195, (hoverBody:GetStringWidth() or 180) + 20))
    local h = (hoverBody:GetStringHeight() or 60) + 16
    hoverTip:SetSize(w, h)
    hoverTip:ClearAllPoints()
    hoverTip:SetPoint("TOP", etaText, "BOTTOM", 0, -6)
end

local function UpdateHeaderPillText()
    local label = state.titleShort
    if label and label ~= "" then
        titleText:SetText(ICON_CROWN .. " |cffffd100TC|r |cff888888•|r |cffffeedd" .. label .. "|r")
    else
        titleText:SetText(ICON_CROWN .. " |cffffd100Title|r|cff00ccffCollector|r")
    end
    local w = min(244, max(68, (titleText:GetStringWidth() or 60) + 14))
    headerPill:SetWidth(w)
end

function addon:ApplyArrowScale()
    local s = self.db and self.db.settings
    local scale = (s and type(s.arrowScale) == "number") and s.arrowScale or 1.0
    scale = max(0.70, min(1.50, scale))
    arrowFrame:SetScale(scale)
end

function addon:SetArrowScale(newScale)
    if not self.db or not self.db.settings then return end
    local clamped = floor(max(0.70, min(1.50, tonumber(newScale) or 1.0)) * 100 + 0.5) / 100
    self.db.settings.arrowScale = clamped
    self:ApplyArrowScale()
    RefreshHoverTooltip()
    if self.RefreshSettingsPanel then
        self:RefreshSettingsPanel()
    end
end

function addon:ApplyArrowSavedPosition()
    self:ApplyArrowScale()
    arrowFrame:ClearAllPoints()
    local s = self.db and self.db.settings
    if s and type(s.arrowPoint) == "string" and type(s.arrowX) == "number" and type(s.arrowY) == "number" then
        arrowFrame:SetPoint(s.arrowPoint, UIParent, s.arrowRelPoint or s.arrowPoint, s.arrowX, s.arrowY)
    else
        arrowFrame:SetPoint("CENTER", UIParent, "CENTER", 0, 145)
    end
end

function addon:ResetArrowPosition(showDemo)
    if self.db and self.db.settings then
        self.db.settings.arrowPoint = "CENTER"
        self.db.settings.arrowRelPoint = "CENTER"
        self.db.settings.arrowX = 0
        self.db.settings.arrowY = 145
        self.db.settings.arrowScale = 1.0
        self.db.settings.lockArrowPosition = false
    end
    self:ApplyArrowSavedPosition()
    if self.RefreshSettingsPanel then
        self:RefreshSettingsPanel()
    end
    if showDemo and not state.active then
        self:ShowArrowDemo(6.0)
    end
end

arrowFrame:SetScript("OnDragStart", function(self)
    if addon.db and addon.db.settings and addon.db.settings.lockArrowPosition then
        return
    end
    if self:IsMovable() then
        hoverTip:Hide()
        self:StartMoving()
    end
end)

arrowFrame:SetScript("OnDragStop", function(self)
    self:StopMovingOrSizing()
    local pt, _, relPt, x, y = self:GetPoint(1)
    if addon.db and addon.db.settings and pt and x and y then
        addon.db.settings.arrowPoint = pt
        addon.db.settings.arrowRelPoint = relPt or pt
        addon.db.settings.arrowX = floor(x * 10 + 0.5) / 10
        addon.db.settings.arrowY = floor(y * 10 + 0.5) / 10
    end
end)

arrowFrame:SetScript("OnMouseWheel", function(_, delta)
    if not IsControlKeyDown() then return end
    local cur = (addon.db and addon.db.settings and addon.db.settings.arrowScale) or 1.0
    addon:SetArrowScale(cur + (delta > 0 and 0.05 or -0.05))
end)

arrowFrame:SetScript("OnEnter", function(self)
    self:EnableMouseWheel(IsControlKeyDown())
    hoverTip:Show()
    RefreshHoverTooltip()
end)

arrowFrame:SetScript("OnLeave", function(self)
    self:EnableMouseWheel(false)
    hoverTip:Hide()
end)

arrowFrame:SetScript("OnClick", function(_, button)
    if button == "RightButton" then
        hoverTip:Hide()
        if state.demoUntil and not state.active then
            addon:HideArrowWaypoint()
        else
            if addon.ClearActivePortalRoute then
                addon:ClearActivePortalRoute()
            else
                addon:HideArrowWaypoint()
            end
            if C_Map and C_Map.HasUserWaypoint and C_Map.HasUserWaypoint() and C_Map.ClearUserWaypoint then
                addon.isSettingWaypoint = true
                pcall(C_Map.ClearUserWaypoint)
                addon.isSettingWaypoint = false
            end
        end
    elseif button == "LeftButton" and IsShiftKeyDown() then
        if addon.AdvancePortalRouteStep then
            addon:AdvancePortalRouteStep()
            RefreshHoverTooltip()
        end
    end
end)

-- ----------------------------------------------------------------------------
-- Цветовая кривая по курсу (0° = изумрудный, 90° = золотой, 180° = алый)
-- ----------------------------------------------------------------------------
local function ComputeHeadingColor(thetaCW)
    local diff = (thetaCW <= pi) and thetaCW or (pi2 - thetaCW)
    if diff <= 0.30 then
        return 0.22, 1.00, 0.45
    elseif diff <= 1.57 then
        local t = (diff - 0.30) / 1.27
        local r = 0.22 + (1.00 - 0.22) * t
        local g = 1.00 + (0.78 - 1.00) * t
        local b = 0.45 + (0.14 - 0.45) * t
        return r, g, b
    else
        local t = min(1.0, (diff - 1.57) / 1.57)
        local r = 1.00
        local g = 0.78 + (0.20 - 0.78) * t
        local b = 0.14 + (0.18 - 0.14) * t
        return r, g, b
    end
end

local function SetArrow3DCell(cell)
    if state.isDownMode then
        state.isDownMode = false
        arrowFrame:SetSize(64, 48)
        arrowTex:SetTexture(TEX_ARROW_3D)
        state.currentCell = -1
    end
    if cell ~= state.currentCell then
        state.currentCell = cell
        local col = cell % 9
        local row = floor(cell / 9)
        arrowTex:SetTexCoord(
            (col * 56) / 512,
            ((col + 1) * 56) / 512,
            (row * 42) / 512,
            ((row + 1) * 42) / 512
        )
    end
end

local function StepDownArrowAnim(elapsed)
    if not state.isDownMode then
        state.isDownMode = true
        state.currentCell = -1
        arrowFrame:SetSize(48, 48)
        arrowTex:SetTexture(TEX_ARROW_DOWN)
        arrowTex:SetVertexColor(0.25, 1.00, 0.50)
    end
    state.downAnimAccum = state.downAnimAccum + elapsed
    if state.downAnimAccum >= 0.035 then
        state.downAnimAccum = state.downAnimAccum - 0.035
        state.downCell = (state.downCell + 1) % 36
        local col = state.downCell % 6
        local row = floor(state.downCell / 6)
        arrowTex:SetTexCoord(
            (col * 42) / 256,
            ((col + 1) * 42) / 256,
            (row * 42) / 256,
            ((row + 1) * 42) / 256
        )
    end
end

-- ----------------------------------------------------------------------------
-- Кадровый цикл OnUpdate (лёгкая тригонометрия без аллокаций)
-- ----------------------------------------------------------------------------
arrowFrame:SetScript("OnUpdate", function(self, elapsed)
    local isDemoActive = (not state.active) and (state.demoUntil ~= nil)
    if not addon:ShouldDisplay3DArrow(isDemoActive) then
        hoverTip:Hide()
        self:Hide()
        return
    end

    local now = GetTime()

    -- Демо-режим (при сбросе позиции / тесте в настройках без активной точки)
    if not state.active then
        if state.demoUntil and now < state.demoUntil then
            state.demoAngle = (state.demoAngle + elapsed * 1.8) % pi2
            local cell = floor(state.demoAngle / pi2 * 108 + 0.5) % 108
            SetArrow3DCell(cell)
            local r, g, b = ComputeHeadingColor(state.demoAngle)
            arrowTex:SetVertexColor(r, g, b)
            distText:SetTextColor(r, g, b)
            distText:SetText("TC 3D")
            etaText:SetText(addon:L("ARROW_DEMO_SUB"))
            return
        else
            state.demoUntil = nil
            hoverTip:Hide()
            self:Hide()
            return
        end
    end

    local facing = GetPlayerFacing and GetPlayerFacing() or nil
    if not SafeNotSecret(facing) or type(facing) ~= "number" then
        hoverTip:Hide()
        self:Hide()
        return
    end

    local dNorth, dWest, distYards = nil, nil, nil

    -- 1. Основной расчёт по точным мировым координатам (UnitPosition vs GetWorldPosFromMapPos / RawWorld)
    if UnitPosition then
        local pNorth, pWest, _, pInstID = UnitPosition("player")
        if SafeNotSecret(pNorth) and SafeNotSecret(pWest) and type(pNorth) == "number" and type(pWest) == "number" then
            if state.subContinentID and pInstID == state.subContinentID and state.subWorldNorth and state.subWorldWest then
                dNorth = state.subWorldNorth - pNorth
                dWest  = state.subWorldWest - pWest
                distYards = sqrt(dNorth * dNorth + dWest * dWest)
            elseif state.continentID ~= nil and pInstID == state.continentID and state.worldNorth and state.worldWest then
                dNorth = state.worldNorth - pNorth
                dWest  = state.worldWest - pWest
                distYards = sqrt(dNorth * dNorth + dWest * dWest)
            end
        end
    end

    -- 2. Резервный расчёт по 2D-карте (для изолированных подзон/фаз, где instanceID отличается)
    if not dNorth and C_Map and C_Map.GetPlayerMapPosition then
        local checkMap = state.subMapID or state.mapID
        local tx = state.subMapID and state.subNormX or state.normX
        local ty = state.subMapID and state.subNormY or state.normY
        if checkMap and tx and ty then
            local okPos, pos = pcall(C_Map.GetPlayerMapPosition, checkMap, "player")
            if (not okPos or not pos) and state.subMapID and state.mapID then
                checkMap = state.mapID
                tx, ty = state.normX, state.normY
                okPos, pos = pcall(C_Map.GetPlayerMapPosition, checkMap, "player")
            end
            if okPos and pos and pos.GetXY then
                local rx, ry = pos:GetXY()
                if SafeNotSecret(rx) and SafeNotSecret(ry) and rx and ry and rx > 0 and ry > 0 then
                    dNorth = ry - ty
                    dWest  = rx - tx
                end
            end
        end
    end

    if not distYards and _G.C_Navigation and _G.C_Navigation.GetDistance then
        local okD, navD = pcall(_G.C_Navigation.GetDistance)
        if okD and SafeNotSecret(navD) and type(navD) == "number" and navD > 0 then
            distYards = navD
        end
    end

    if not dNorth or not dWest then
        hoverTip:Hide()
        self:Hide()
        return
    end

    if distYards and distYards <= state.arrivalYards then
        StepDownArrowAnim(elapsed)
        distText:SetTextColor(0.25, 1.00, 0.50)
        distText:SetFormattedText("%d %s", floor(distYards + 0.5), addon:L("ARROW_YD_SUFFIX"))
        etaText:SetText(addon:L("ARROW_ARRIVED"))
        return
    end

    local targetBearing = atan2(dWest, dNorth)
    local thetaCW = (facing - targetBearing) % pi2
    local cell = floor(thetaCW / pi2 * 108 + 0.5) % 108

    SetArrow3DCell(cell)
    local r, g, b = ComputeHeadingColor(thetaCW)
    arrowTex:SetVertexColor(r, g, b)
    distText:SetTextColor(r, g, b)

    state.textAccum = state.textAccum + elapsed
    if state.textAccum >= 0.15 then
        state.textAccum = 0
        if distYards then
            distText:SetFormattedText("%d %s", floor(distYards + 0.5), addon:L("ARROW_YD_SUFFIX"))
            local dt = now - state.lastSpeedSampleAt
            if dt >= 0.35 then
                if state.lastDist and state.lastDist > distYards then
                    local instSpeed = (state.lastDist - distYards) / dt
                    if instSpeed > 0.5 and instSpeed < 160 then
                        state.smoothedSpeed = (state.smoothedSpeed > 0)
                            and (state.smoothedSpeed * 0.70 + instSpeed * 0.30)
                            or instSpeed
                    end
                else
                    state.smoothedSpeed = state.smoothedSpeed * 0.75
                end
                state.lastDist = distYards
                state.lastSpeedSampleAt = now
            end

            if state.smoothedSpeed >= 3.5 and distYards > state.arrivalYards then
                local sec = floor(distYards / state.smoothedSpeed + 0.5)
                if sec > 0 and sec < 3600 then
                    if sec >= 60 then
                        etaText:SetFormattedText("~%d:%02d", floor(sec / 60), sec % 60)
                    else
                        etaText:SetFormattedText("~%d%s", sec, addon:L("ARROW_SEC_SUFFIX"))
                    end
                else
                    etaText:SetText("")
                end
            else
                etaText:SetText("")
            end
        else
            distText:SetText("TC")
            etaText:SetText("")
        end
    end
end)

-- ----------------------------------------------------------------------------
-- Публичный API для Navigation.lua и UI.lua
-- ----------------------------------------------------------------------------
function addon:SetArrowWaypoint(mapID, normX, normY, labelText, targetTitleName, arrivalYards, subMapID, subNormX, subNormY)
    if not mapID or not normX or not normY then return end
    local nx = (normX > 1) and (normX / 100.0) or normX
    local ny = (normY > 1) and (normY / 100.0) or normY
    local snx = subNormX and ((subNormX > 1) and (subNormX / 100.0) or subNormX) or nil
    local sny = subNormY and ((subNormY > 1) and (subNormY / 100.0) or subNormY) or nil

    state.active = true
    state.demoUntil = nil
    state.mapID = mapID
    state.normX = nx
    state.normY = ny
    state.subMapID = subMapID
    state.subNormX = snx
    state.subNormY = sny
    state.continentID, state.worldNorth, state.worldWest = ResolveWorldCoords(mapID, nx, ny)
    if subMapID and snx and sny then
        state.subContinentID, state.subWorldNorth, state.subWorldWest = ResolveWorldCoords(subMapID, snx, sny)
    else
        state.subContinentID, state.subWorldNorth, state.subWorldWest = nil, nil, nil
    end

    local cleanLabel = (type(labelText) == "string" and labelText ~= "") and labelText or (targetTitleName or "")
    cleanLabel = cleanLabel:gsub("^TitleCollector:%s*", ""):gsub("^%[TitleCollector%]%s*", "")
    state.titleFull = cleanLabel
    state.titleShort = TruncateUTF8(cleanLabel, 24)
    state.targetTitleName = targetTitleName or ""
    state.arrivalYards = arrivalYards or 15
    state.lastDist = nil
    state.smoothedSpeed = 0
    state.lastSpeedSampleAt = GetTime()
    state.textAccum = 1.0

    self:ApplyArrowSavedPosition()
    UpdateHeaderPillText()

    if self:ShouldDisplay3DArrow(false) then
        arrowFrame:Show()
    else
        arrowFrame:Hide()
    end
end

-- Прямой режим по сырым мировым координатам UnitPosition (для ниш Зала порталов Штормграда!)
function addon:SetArrowRawWorldWaypoint(instID, worldNorth, worldWest, labelText, targetTitleName, arrivalYards)
    if instID == nil or not worldNorth or not worldWest then return end

    state.active = true
    state.demoUntil = nil
    state.mapID = nil
    state.normX = nil
    state.normY = nil
    state.subMapID = nil
    state.subNormX = nil
    state.subNormY = nil
    state.continentID = instID
    state.worldNorth = worldNorth
    state.worldWest = worldWest
    state.subContinentID, state.subWorldNorth, state.subWorldWest = nil, nil, nil

    local cleanLabel = (type(labelText) == "string" and labelText ~= "") and labelText or (targetTitleName or "")
    state.titleFull = cleanLabel
    state.titleShort = TruncateUTF8(cleanLabel, 24)
    state.targetTitleName = targetTitleName or ""
    state.arrivalYards = arrivalYards or 8
    state.lastDist = nil
    state.smoothedSpeed = 0
    state.lastSpeedSampleAt = GetTime()
    state.textAccum = 1.0

    self:ApplyArrowSavedPosition()
    UpdateHeaderPillText()

    if self:ShouldDisplay3DArrow(false) then
        arrowFrame:Show()
    else
        arrowFrame:Hide()
    end
end

function addon:HideArrowWaypoint()
    state.active = false
    state.demoUntil = nil
    hoverTip:Hide()
    arrowFrame:Hide()
end

function addon:ShowArrowDemo(durationSec)
    if not self.db or not self.db.settings or self.db.settings.show3DArrow == false then
        return
    end
    self:ApplyArrowSavedPosition()
    if state.active and self:ShouldDisplay3DArrow(false) then
        arrowFrame:Show()
        return
    end
    state.demoUntil = GetTime() + (durationSec or 6.0)
    state.titleFull = self:L("ARROW_DEMO_TITLE")
    state.titleShort = self:L("ARROW_DEMO_TITLE")
    state.targetTitleName = ""
    UpdateHeaderPillText()
    if self:ShouldDisplay3DArrow(true) then
        arrowFrame:Show()
    end
end

function addon:RefreshArrowVisibility()
    if not self:ShouldDisplay3DArrow(state.demoUntil ~= nil and not state.active) then
        hoverTip:Hide()
        arrowFrame:Hide()
        return
    end
    self:ApplyArrowSavedPosition()
    UpdateHeaderPillText()
    if state.active or (state.demoUntil and GetTime() < state.demoUntil) then
        arrowFrame:Show()
    end
    if hoverTip:IsShown() then
        RefreshHoverTooltip()
    end
end

local arrowEventFrame = CreateFrame("Frame")
arrowEventFrame:RegisterEvent("PLAYER_ENTERING_WORLD")
arrowEventFrame:RegisterEvent("ZONE_CHANGED_NEW_AREA")
arrowEventFrame:RegisterEvent("MODIFIER_STATE_CHANGED")
arrowEventFrame:SetScript("OnEvent", function(_, event)
    if event == "MODIFIER_STATE_CHANGED" then
        if arrowFrame:IsShown() and arrowFrame:IsMouseOver() then
            arrowFrame:EnableMouseWheel(IsControlKeyDown())
        else
            arrowFrame:EnableMouseWheel(false)
        end
        return
    end
    if state.active then
        addon:RefreshArrowVisibility()
    end
end)
