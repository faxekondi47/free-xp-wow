local _, ns = ...

ns.UI = ns.UI or {}

local Theme = ns.UI.Theme
local MapPin = {}
ns.UI.MapPin = MapPin

local function NormalizeCoord(v)
    if not v then
        return nil
    end
    if v > 1 then
        return v / 100
    end
    return v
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

local function GetMapDisplayName(mapId, fallback)
    if mapId and C_Map and C_Map.GetMapInfo then
        local info = C_Map.GetMapInfo(mapId)
        if info and info.name then
            return info.name
        end
    end
    return fallback or (mapId and ("Zone #" .. tostring(mapId)) or "Unknown Zone")
end

-- Project a target (targetMapId, nx, ny) onto displayedMapId (0..1 canvas coordinates).
-- Works for both same-zone display AND parent/continent maps via world-position projection.
function MapPin:ProjectToMap(targetMapId, nx, ny, displayedMapId)
    if not targetMapId or not nx or not ny or not displayedMapId then
        return nil, nil
    end

    if targetMapId == displayedMapId then
        return nx, ny
    end

    if C_Map and type(C_Map.GetWorldPosFromMapPos) == "function"
        and type(C_Map.GetMapPosFromWorldPos) == "function" then
        local ok1, contId, worldPos = pcall(C_Map.GetWorldPosFromMapPos, targetMapId, MakeVector2D(nx, ny))
        if ok1 and contId and worldPos then
            local ok2, _, mapPos = pcall(C_Map.GetMapPosFromWorldPos, contId, worldPos, displayedMapId)
            if ok2 and mapPos then
                local mx, my
                if type(mapPos.GetXY) == "function" then
                    mx, my = mapPos:GetXY()
                elseif type(mapPos) == "table" then
                    mx, my = mapPos.x, mapPos.y
                end
                if type(mx) == "number" and type(my) == "number" and mx >= 0 and mx <= 1 and my >= 0 and my <= 1 then
                    return mx, my
                end
            end
        end
    end

    return nil, nil
end

function MapPin:Init()
    if self.pin then
        return self.pin
    end

    local mapFrame = _G.WorldMapFrame
    if not mapFrame or type(CreateFrame) ~= "function" then
        return nil
    end

    local canvas = (type(mapFrame.GetCanvas) == "function" and mapFrame:GetCanvas()) or mapFrame
    local pin = CreateFrame("Button", "FreeXPWorldMapPin", canvas, "BackdropTemplate")
    pin:SetSize(22, 22)
    if pin.SetFrameStrata then
        pin:SetFrameStrata("HIGH")
    end
    if pin.SetFrameLevel then
        pin:SetFrameLevel(2000)
    end
    pin:EnableMouse(true)
    Theme:ApplyBackdrop(pin, Theme.StepTypes.objective.bg, Theme.Colors.borderGold)

    local badgeText = pin:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    badgeText:SetPoint("CENTER", pin, "CENTER", 0, 0)
    badgeText:SetText("*")
    pin.badgeText = badgeText

    pin:SetScript("OnEnter", function(selfPin)
        if not GameTooltip or not MapPin.target then
            return
        end
        local t = MapPin.target
        GameTooltip:SetOwner(selfPin, "ANCHOR_RIGHT")
        GameTooltip:SetText("FreeXP Waypoint", 0.94, 0.73, 0.25)
        GameTooltip:AddLine(t.title or "Next Step", 0.95, 0.96, 0.98, true)
        if t.subtitle and t.subtitle ~= "" then
            GameTooltip:AddLine(t.subtitle, 0.75, 0.80, 0.88, true)
        end
        local zoneName = GetMapDisplayName(t.mapId, t.zoneName)
        if t.x and t.y then
            GameTooltip:AddLine(string.format("%s (%.1f, %.1f)", zoneName, t.x, t.y), 0.60, 0.66, 0.74)
        end
        GameTooltip:Show()
    end)

    pin:SetScript("OnLeave", function()
        if GameTooltip then
            GameTooltip:Hide()
        end
    end)

    pin:Hide()
    self.pin = pin
    self.canvas = canvas
    self.mapFrame = mapFrame

    -- Refresh pin whenever the World Map opens or switches zones/continents
    if type(mapFrame.HookScript) == "function" then
        mapFrame:HookScript("OnShow", function()
            MapPin:Refresh()
        end)
    end
    if type(_G.hooksecurefunc) == "function" and type(mapFrame.OnMapChanged) == "function" then
        _G.hooksecurefunc(mapFrame, "OnMapChanged", function()
            MapPin:Refresh()
        end)
    end
    if type(_G.hooksecurefunc) == "function" and type(mapFrame.SetMapID) == "function" then
        _G.hooksecurefunc(mapFrame, "SetMapID", function()
            MapPin:Refresh()
        end)
    end

    self:Refresh()
    return pin
end

function MapPin:SetTarget(step)
    if not step or not step.mapId or not step.x or not step.y then
        self.target = nil
        if self.pin then
            self.pin:Hide()
        end
        return
    end

    self.target = {
        mapId = step.mapId,
        x = step.x,
        y = step.y,
        title = step.title or "Next Step",
        subtitle = step.subtitle,
        zoneName = step.zoneName,
        stepType = step.type,
        travelMode = step.travelMode,
    }

    if not self.pin then
        self:Init()
    end
    self:Refresh()
end

function MapPin:ClearTarget()
    self:SetTarget(nil)
end

function MapPin:Refresh()
    if not self.pin then
        if not self:Init() then
            return
        end
    end

    local t = self.target
    if not t or not t.mapId or not t.x or not t.y then
        self.pin:Hide()
        return
    end

    local mapFrame = self.mapFrame or _G.WorldMapFrame
    if not mapFrame then
        self.pin:Hide()
        return
    end

    local displayedMapId = (type(mapFrame.GetMapID) == "function") and mapFrame:GetMapID() or nil
    if not displayedMapId then
        self.pin:Hide()
        return
    end

    local tx = NormalizeCoord(t.x)
    local ty = NormalizeCoord(t.y)
    local mx, my = self:ProjectToMap(t.mapId, tx, ty, displayedMapId)
    if not mx or not my then
        self.pin:Hide()
        return
    end

    local canvas = (type(mapFrame.GetCanvas) == "function" and mapFrame:GetCanvas()) or self.canvas or mapFrame
    if canvas ~= self.canvas then
        self.canvas = canvas
        if self.pin.SetParent then
            self.pin:SetParent(canvas)
        end
    end

    local w = (type(canvas.GetWidth) == "function" and canvas:GetWidth()) or 0
    local h = (type(canvas.GetHeight) == "function" and canvas:GetHeight()) or 0
    if w <= 0 or h <= 0 then
        self.pin:Hide()
        return
    end

    local style = Theme:GetStepStyle(t.stepType)
    local badge = (t.travelMode == "get_fp") and "FP" or style.badge
    Theme:ApplyBackdrop(self.pin, style.bg, style.color)
    if self.pin.badgeText then
        self.pin.badgeText:SetText(Theme:ColorText(style.hex, badge))
    end

    self.pin:ClearAllPoints()
    self.pin:SetPoint("CENTER", canvas, "TOPLEFT", mx * w, -(my * h))
    self.pin:Show()
end

-- Auto-wire to FreeXP event bus
if ns.RegisterCallback then
    ns:RegisterCallback("STEP_UPDATED", function(step)
        MapPin:SetTarget(step)
    end)
    ns:RegisterCallback("ROUTE_UPDATED", function(route)
        if ns.StepTracker and ns.StepTracker.GetCurrentStep then
            MapPin:SetTarget(ns.StepTracker:GetCurrentStep())
        elseif route and route.steps and route.steps[1] then
            MapPin:SetTarget(route.steps[1])
        end
    end)
end
