local _, ns = ...

ns.UI = ns.UI or {}

local Theme = ns.UI.Theme
local ArrowFrame = {}
ns.UI.ArrowFrame = ArrowFrame

local TWO_PI = math.pi * 2
local UPDATE_INTERVAL = 0.05
local DEFAULT_MAP_YARDS = 3200
local atan2 = math.atan2 or math.atan

local function NormalizeAngle(angle)
    angle = angle % TWO_PI
    if angle > math.pi then
        angle = angle - TWO_PI
    elseif angle < -math.pi then
        angle = angle + TWO_PI
    end
    return angle
end

local function NormalizeCoord(v)
    if not v then
        return nil
    end
    if v > 1 then
        return v / 100
    end
    return v
end

local function GetMapDisplayName(mapId, fallback)
    if mapId and C_Map and C_Map.GetMapInfo then
        local info = C_Map.GetMapInfo(mapId)
        if info and info.name then
            return info.name
        end
    end
    return fallback or (mapId and ("Zone #" .. tostring(mapId)) or "Unknown Zone")
end

local function EstimateMapSizeYards(mapId)
    if mapId and C_Map and C_Map.GetMapWorldSize then
        local w, h = C_Map.GetMapWorldSize(mapId)
        if w and h and w > 0 and h > 0 then
            return w, h
        end
    end
    return DEFAULT_MAP_YARDS, DEFAULT_MAP_YARDS * 0.667
end

local function MakeVector2D(x, y)
    if type(CreateVector2D) == "function" then
        return CreateVector2D(x, y)
    end
    return {
        x = x,
        y = y,
        GetXY = function(self) return self.x, self.y end,
    }
end

local function GetWorldPosition(mapId, nx, ny)
    if not mapId or not nx or not ny then
        return nil, nil, nil
    end
    if not (C_Map and type(C_Map.GetWorldPosFromMapPos) == "function") then
        return nil, nil, nil
    end
    local ok, contId, worldPos = pcall(C_Map.GetWorldPosFromMapPos, mapId, MakeVector2D(nx, ny))
    if not ok or not contId or not worldPos then
        return nil, nil, nil
    end
    local wx, wy
    if type(worldPos.GetXY) == "function" then
        wx, wy = worldPos:GetXY()
    elseif type(worldPos) == "table" then
        wx, wy = worldPos.x, worldPos.y
    end
    if type(wx) == "number" and type(wy) == "number" then
        return contId, wx, wy
    end
    return nil, nil, nil
end

local function FormatDistanceYards(distYards)
    if distYards >= 1000 then
        return string.format("%.1fk yds", distYards / 1000)
    end
    return string.format("%d yds", math.floor(distYards + 0.5))
end

function ArrowFrame:Init()
    if self.frame then
        return self.frame
    end

    local f = CreateFrame("Frame", "FreeXPArrowFrame", UIParent, "BackdropTemplate")
    f:SetSize(168, 86)
    f:SetPoint("TOP", UIParent, "TOP", 0, -140)
    f:SetMovable(true)
    f:EnableMouse(true)
    f:SetClampedToScreen(true)
    f:RegisterForDrag("LeftButton")
    Theme:ApplyBackdrop(f, Theme.Colors.panelBg, Theme.Colors.border)

    f:SetScript("OnDragStart", function(selfFrame)
        if not (FreeXPDB and FreeXPDB.locked) then
            selfFrame:StartMoving()
        end
    end)

    f:SetScript("OnDragStop", function(selfFrame)
        selfFrame:StopMovingOrSizing()
        ArrowFrame:SavePosition()
    end)

    -- Accent top bar
    local accent = f:CreateTexture(nil, "ARTWORK")
    accent:SetHeight(2)
    accent:SetPoint("TOPLEFT", f, "TOPLEFT", 1, -1)
    accent:SetPoint("TOPRIGHT", f, "TOPRIGHT", -1, -1)
    accent:SetColorTexture(Theme.Colors.gold[1], Theme.Colors.gold[2], Theme.Colors.gold[3], 0.9)
    f.accent = accent

    -- Directional arrow texture (upward-pointing chevron / minimap arrow)
    local arrowTex = f:CreateTexture(nil, "ARTWORK")
    arrowTex:SetSize(34, 34)
    arrowTex:SetPoint("LEFT", f, "LEFT", 12, 0)
    arrowTex:SetTexture("Interface\\Minimap\\MinimapArrow")
    f.arrowTex = arrowTex

    -- Step title
    local titleText = f:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    titleText:SetPoint("TOPLEFT", arrowTex, "TOPRIGHT", 10, 8)
    titleText:SetPoint("RIGHT", f, "RIGHT", -8, 0)
    titleText:SetJustifyH("LEFT")
    titleText:SetWordWrap(false)
    titleText:SetTextColor(Theme.Colors.textPrimary[1], Theme.Colors.textPrimary[2], Theme.Colors.textPrimary[3], 1)
    titleText:SetText("No Waypoint")
    f.titleText = titleText

    -- Distance / status text
    local distText = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    distText:SetPoint("TOPLEFT", titleText, "BOTTOMLEFT", 0, -4)
    distText:SetPoint("RIGHT", f, "RIGHT", -8, 0)
    distText:SetJustifyH("LEFT")
    distText:SetTextColor(Theme.Colors.gold[1], Theme.Colors.gold[2], Theme.Colors.gold[3], 1)
    distText:SetText("--")
    f.distText = distText

    -- Zone / coordinate subtext
    local zoneText = f:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    zoneText:SetPoint("TOPLEFT", distText, "BOTTOMLEFT", 0, -3)
    zoneText:SetPoint("RIGHT", f, "RIGHT", -8, 0)
    zoneText:SetJustifyH("LEFT")
    zoneText:SetWordWrap(false)
    zoneText:SetTextColor(Theme.Colors.textMuted[1], Theme.Colors.textMuted[2], Theme.Colors.textMuted[3], 1)
    zoneText:SetText("")
    f.zoneText = zoneText

    -- Tooltip on hover
    f:SetScript("OnEnter", function(selfFrame)
        if not GameTooltip or not ArrowFrame.target then
            return
        end
        local t = ArrowFrame.target
        GameTooltip:SetOwner(selfFrame, "ANCHOR_BOTTOM")
        GameTooltip:SetText(t.title or "FreeXP Waypoint", 0.94, 0.73, 0.25)
        local zoneName = GetMapDisplayName(t.mapId, t.zoneName)
        if t.x and t.y then
            GameTooltip:AddLine(string.format("%s (%.1f, %.1f)", zoneName, t.x, t.y), 0.9, 0.92, 0.95)
        else
            GameTooltip:AddLine(zoneName, 0.9, 0.92, 0.95)
        end
        GameTooltip:AddLine("Drag to move (when unlocked)", 0.6, 0.64, 0.7)
        GameTooltip:Show()
    end)

    f:SetScript("OnLeave", function()
        if GameTooltip then
            GameTooltip:Hide()
        end
    end)

    self.elapsed = 0
    f:SetScript("OnUpdate", function(_, dt)
        ArrowFrame.elapsed = ArrowFrame.elapsed + (dt or 0)
        if ArrowFrame.elapsed < UPDATE_INTERVAL then
            return
        end
        ArrowFrame.elapsed = 0
        ArrowFrame:UpdateArrow()
    end)

    self.frame = f
    self:RestorePosition()
    self:SyncVisibility()
    return f
end

function ArrowFrame:SavePosition()
    if not self.frame or not FreeXPDB then
        return
    end
    local point, _, relPoint, xOfs, yOfs = self.frame:GetPoint()
    if point then
        FreeXPDB.arrowPos = {
            point = point,
            relPoint = relPoint or point,
            x = xOfs or 0,
            y = yOfs or -140,
        }
    end
end

function ArrowFrame:RestorePosition()
    if not self.frame or not FreeXPDB or not FreeXPDB.arrowPos then
        return
    end
    local pos = FreeXPDB.arrowPos
    self.frame:ClearAllPoints()
    self.frame:SetPoint(pos.point or "TOP", UIParent, pos.relPoint or "TOP", pos.x or 0, pos.y or -140)
end

function ArrowFrame:SyncVisibility()
    if not self.frame then
        return
    end
    local enabled = true
    if FreeXPDB and FreeXPDB.showArrow == false then
        enabled = false
    end
    if enabled and self.target and self.target.mapId then
        self.frame:Show()
    else
        self.frame:Hide()
    end
end

function ArrowFrame:SetVisible(shown)
    if FreeXPDB then
        FreeXPDB.showArrow = shown and true or false
    end
    self:SyncVisibility()
end

function ArrowFrame:ClearTomTom()
    if self.tomtomUid and _G.TomTom and _G.TomTom.RemoveWaypoint then
        pcall(_G.TomTom.RemoveWaypoint, _G.TomTom, self.tomtomUid)
    end
    self.tomtomUid = nil
end

function ArrowFrame:SyncTomTom(target)
    self:ClearTomTom()
    if not target or not target.mapId or not target.x or not target.y then
        return
    end
    if not (FreeXPDB and FreeXPDB.useTomTom) then
        return
    end
    if _G.TomTom and _G.TomTom.AddWaypoint then
        local tx = NormalizeCoord(target.x)
        local ty = NormalizeCoord(target.y)
        if tx and ty then
            local ok, uid = pcall(_G.TomTom.AddWaypoint, _G.TomTom, target.mapId, tx, ty, {
                title = target.title or "FreeXP",
                persistent = false,
                minimap = true,
                world = true,
            })
            if ok then
                self.tomtomUid = uid
            end
        end
    end
end

function ArrowFrame:SetTarget(step)
    if not self.frame then
        self:Init()
    end

    if not step or not step.mapId or not step.x or not step.y then
        self.target = nil
        self:ClearTomTom()
        self:SyncVisibility()
        return
    end

    self.target = {
        mapId = step.mapId,
        x = step.x,
        y = step.y,
        title = step.title or "Next Step",
        zoneName = step.zoneName,
        stepType = step.type,
    }

    local style = Theme:GetStepStyle(step.type)
    if self.frame.accent then
        self.frame.accent:SetColorTexture(style.color[1], style.color[2], style.color[3], 0.95)
    end
    if self.frame.titleText then
        self.frame.titleText:SetText(self.target.title)
    end

    self:SyncTomTom(self.target)
    self:SyncVisibility()
    self:UpdateArrow()
end

function ArrowFrame:ClearTarget()
    self:SetTarget(nil)
end

function ArrowFrame:UpdateArrow()
    if not self.frame or not self.target then
        return
    end

    local target = self.target
    local playerMapId = C_Map and C_Map.GetBestMapForUnit and C_Map.GetBestMapForUnit("player")
    local targetZoneName = GetMapDisplayName(target.mapId, target.zoneName)

    local pos = playerMapId and C_Map and C_Map.GetPlayerMapPosition and C_Map.GetPlayerMapPosition(playerMapId, "player")
    local px, py
    if pos and pos.GetXY then
        px, py = pos:GetXY()
    elseif type(pos) == "table" then
        px, py = pos.x, pos.y
    end

    local tx = NormalizeCoord(target.x)
    local ty = NormalizeCoord(target.y)

    local dxYards, dyYards
    local differentZone = (playerMapId and target.mapId and playerMapId ~= target.mapId)

    -- Prefer exact world-space coordinates (works seamlessly across zone borders on the same continent!)
    if playerMapId and target.mapId and px and py and tx and ty then
        local pContId, pWorldX, pWorldY = GetWorldPosition(playerMapId, px, py)
        local tContId, tWorldX, tWorldY = GetWorldPosition(target.mapId, tx, ty)
        if pContId and tContId then
            if pContId ~= tContId then
                if self.frame.arrowTex then
                    if self.frame.arrowTex.SetRotation then
                        self.frame.arrowTex:SetRotation(0)
                    end
                    self.frame.arrowTex:SetVertexColor(Theme.Colors.warning[1], Theme.Colors.warning[2], Theme.Colors.warning[3], 1)
                end
                self.frame.distText:SetTextColor(Theme.Colors.warning[1], Theme.Colors.warning[2], Theme.Colors.warning[3], 1)
                self.frame.distText:SetText("Other Continent")
                self.frame.zoneText:SetText("Go to: " .. targetZoneName)
                return
            end
            -- WoW world coords: +X is North, +Y is West (so +East is -Y)
            dxYards = pWorldY - tWorldY
            dyYards = tWorldX - pWorldX
        end
    end

    -- Fallback when world position is unavailable
    if not dxYards or not dyYards then
        if differentZone then
            if self.frame.arrowTex then
                if self.frame.arrowTex.SetRotation then
                    self.frame.arrowTex:SetRotation(0)
                end
                self.frame.arrowTex:SetVertexColor(Theme.Colors.warning[1], Theme.Colors.warning[2], Theme.Colors.warning[3], 1)
            end
            self.frame.distText:SetTextColor(Theme.Colors.warning[1], Theme.Colors.warning[2], Theme.Colors.warning[3], 1)
            self.frame.distText:SetText("Wrong Zone")
            self.frame.zoneText:SetText("Go to: " .. targetZoneName)
            return
        end

        if not px or not py or not tx or not ty then
            self.frame.distText:SetTextColor(Theme.Colors.textMuted[1], Theme.Colors.textMuted[2], Theme.Colors.textMuted[3], 1)
            self.frame.distText:SetText(string.format("%.1f, %.1f", target.x or 0, target.y or 0))
            self.frame.zoneText:SetText(targetZoneName)
            return
        end

        local mapW, mapH = EstimateMapSizeYards(target.mapId)
        dxYards = (tx - px) * mapW
        dyYards = (py - ty) * mapH -- +North
    end

    local distYards = math.sqrt(dxYards * dxYards + dyYards * dyYards)

    local facing = (GetPlayerFacing and GetPlayerFacing()) or 0
    local targetAngle = atan2(-dxYards, dyYards)
    local relAngle = NormalizeAngle(targetAngle - facing)

    if self.frame.arrowTex then
        if self.frame.arrowTex.SetRotation then
            self.frame.arrowTex:SetRotation(relAngle)
        end
        local absRel = math.abs(relAngle)
        if distYards <= 12 and not differentZone then
            self.frame.arrowTex:SetVertexColor(Theme.Colors.success[1], Theme.Colors.success[2], Theme.Colors.success[3], 1)
        elseif absRel < 0.35 then
            self.frame.arrowTex:SetVertexColor(Theme.Colors.success[1], Theme.Colors.success[2], Theme.Colors.success[3], 1)
        elseif absRel < 1.2 then
            self.frame.arrowTex:SetVertexColor(Theme.Colors.gold[1], Theme.Colors.gold[2], Theme.Colors.gold[3], 1)
        else
            self.frame.arrowTex:SetVertexColor(Theme.Colors.danger[1], Theme.Colors.danger[2], Theme.Colors.danger[3], 1)
        end
    end

    if distYards <= 12 and not differentZone then
        self.frame.distText:SetTextColor(Theme.Colors.success[1], Theme.Colors.success[2], Theme.Colors.success[3], 1)
        self.frame.distText:SetText("Arrived!")
    else
        self.frame.distText:SetTextColor(Theme.Colors.textPrimary[1], Theme.Colors.textPrimary[2], Theme.Colors.textPrimary[3], 1)
        self.frame.distText:SetText(FormatDistanceYards(distYards))
    end

    self.frame.zoneText:SetText(string.format("%s (%.1f, %.1f)", targetZoneName, target.x, target.y))
end

-- Auto-wire to FreeXP event bus if available
if ns.RegisterCallback then
    ns:RegisterCallback("STEP_UPDATED", function(step)
        ArrowFrame:SetTarget(step)
    end)
    ns:RegisterCallback("ROUTE_UPDATED", function(route)
        if ns.StepTracker and ns.StepTracker.GetCurrentStep then
            ArrowFrame:SetTarget(ns.StepTracker:GetCurrentStep())
        elseif route and route.steps and route.steps[1] then
            ArrowFrame:SetTarget(route.steps[1])
        end
    end)
end
