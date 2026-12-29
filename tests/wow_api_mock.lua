-- Headless WoW: Forever (1.60.1 / Interface 16001) Lua API Mock
-- Simulates the modern 12.x Mainline UI API for automated testing of FreeXP.

local MockWoW = {}
local unpack = unpack or table.unpack

-- Default mutable world/player state
MockWoW.state = {
    level = 1,
    xp = 0,
    xpMax = 400,
    restedXP = 0,
    faction = "Alliance",
    race = "Human",
    raceFile = "Human",
    className = "Warrior",
    classFile = "WARRIOR",
    mapId = 1429, -- Elwynn Forest
    x = 48.0,
    y = 42.0,
    facing = 0.0,
    mountSpeed = 7.0, -- 7.0 = 100%, 11.2 = 160%, 14.0 = 200%
    isMounted = false,
    bindLocation = "Goldshire",
    hearthCDStart = 0,
    hearthCDDuration = 0,
    inCombat = false,
    shiftDown = false,
    time = 1000,
    completedQuests = {}, -- [questId] = true
    activeQuests = {},    -- [questId] = { title=..., level=..., isComplete=false, objectives={ {text, type, finished, numFulfilled, numRequired} } }
    auras = {},           -- list of { name=..., spellId=..., applications=1 }
    discoveredTaxiNodes = {},
    groupSize = 0,
    itemCounts = {},
    protectedViolations = {},
}

MockWoW.frames = {}
MockWoW.eventListeners = {} -- [event] = { frame1, frame2, ... }
MockWoW.timers = {}

-- Helper to reset mock state cleanly between test cases
function MockWoW.ResetState(overrides)
    MockWoW.state = {
        level = 1,
        xp = 0,
        xpMax = 400,
        restedXP = 0,
        faction = "Alliance",
        race = "Human",
        raceFile = "Human",
        className = "Warrior",
        classFile = "WARRIOR",
        mapId = 1429,
        x = 48.0,
        y = 42.0,
        facing = 0.0,
        mountSpeed = 7.0,
        isMounted = false,
        bindLocation = "Goldshire",
        hearthCDStart = 0,
        hearthCDDuration = 0,
        inCombat = false,
        shiftDown = false,
        time = 1000,
        completedQuests = {},
        activeQuests = {},
        auras = {},
        discoveredTaxiNodes = {},
        groupSize = 0,
        itemCounts = {},
        protectedViolations = {},
    }
    if overrides then
        for k, v in pairs(overrides) do
            MockWoW.state[k] = v
        end
    end
end

-- Helper to fire a WoW event to all registered frames
function MockWoW.FireEvent(event, ...)
    local list = MockWoW.eventListeners[event]
    if not list then return end
    for _, frame in ipairs(list) do
        local handler = frame._scripts and frame._scripts["OnEvent"]
        if handler then
            handler(frame, event, ...)
        end
    end
end

-- Helper to flush queued C_Timer.After callbacks (bounded to avoid infinite loops)
function MockWoW.FlushTimers(maxSteps)
    maxSteps = maxSteps or 500
    local steps = 0
    while #MockWoW.timers > 0 and steps < maxSteps do
        local batch = MockWoW.timers
        MockWoW.timers = {}
        for _, t in ipairs(batch) do
            steps = steps + 1
            if t.fn then t.fn() end
        end
    end
end

-- Create a mock WoW Widget/Frame supporting 12.x BackdropTemplate & SecureActionButtonTemplate
local function createMockObject(objType, name, parent, template)
    local obj = {
        _type = objType,
        _name = name,
        _parent = parent,
        _template = template or "",
        _shown = true,
        _alpha = 1.0,
        _scale = 1.0,
        _width = 200,
        _height = 200,
        _points = {},
        _scripts = {},
        _events = {},
        _attributes = {},
        _children = {},
        _text = "",
        _checked = false,
        _value = 0,
        _minVal = 0,
        _maxVal = 100,
        _enabled = true,
        _id = 0,
        _backdrop = nil,
    }

    if parent and parent._children then
        table.insert(parent._children, obj)
    end

    function obj:GetObjectType() return self._type end
    function obj:GetName() return self._name end
    function obj:GetParent() return self._parent end
    function obj:SetParent(p) self._parent = p end
    function obj:SetID(id) self._id = id end
    function obj:GetID() return self._id end

    function obj:Show() self._shown = true end
    function obj:Hide() self._shown = false end
    function obj:SetShown(v) self._shown = not not v end
    function obj:IsShown() return self._shown end
    function obj:IsVisible() return self._shown end
    function obj:SetAlpha(a) self._alpha = a end
    function obj:GetAlpha() return self._alpha end
    function obj:SetScale(s) self._scale = s end
    function obj:GetScale() return self._scale end

    function obj:SetSize(w, h) self._width = w; self._height = h end
    function obj:SetWidth(w) self._width = w end
    function obj:SetHeight(h) self._height = h end
    function obj:GetWidth() return self._width end
    function obj:GetHeight() return self._height end
    function obj:GetSize() return self._width, self._height end

    function obj:SetPoint(...) table.insert(self._points, { ... }) end
    function obj:ClearAllPoints() self._points = {} end
    function obj:SetAllPoints(target) self._points = { { "ALL", target } } end
    function obj:GetPoint(i)
        local p = self._points[i or 1]
        if p then return unpack(p) end
        return "CENTER", nil, "CENTER", 0, 0
    end
    function obj:GetNumPoints() return #self._points end

    function obj:SetFrameStrata(s) self._strata = s end
    function obj:GetFrameStrata() return self._strata or "MEDIUM" end
    function obj:SetFrameLevel(l) self._frameLevel = l end
    function obj:GetFrameLevel() return self._frameLevel or 1 end
    function obj:Raise() end
    function obj:Lower() end

    function obj:EnableMouse(v) self._mouse = v end
    function obj:EnableMouseWheel(v) self._mouseWheel = v end
    function obj:SetMovable(v) self._movable = v end
    function obj:SetResizable(v) self._resizable = v end
    function obj:SetResizeBounds(minW, minH, maxW, maxH) self._minW, self._minH, self._maxW, self._maxH = minW, minH, maxW, maxH end
    function obj:SetMinResize(minW, minH) self._minW, self._minH = minW, minH end
    function obj:SetMaxResize(maxW, maxH) self._maxW, self._maxH = maxW, maxH end
    function obj:SetClampedToScreen(v) self._clamped = v end
    function obj:RegisterForDrag(...) end
    function obj:RegisterForClicks(...) end
    function obj:StartMoving() end
    function obj:StopMovingOrSizing() end
    function obj:StartSizing() end
    function obj:SetClipsChildren(v) self._clips = v end

    function obj:SetScript(scriptType, fn) self._scripts[scriptType] = fn end
    function obj:GetScript(scriptType) return self._scripts[scriptType] end
    function obj:HookScript(scriptType, fn)
        local orig = self._scripts[scriptType]
        if orig then
            self._scripts[scriptType] = function(...)
                orig(...)
                fn(...)
            end
        else
            self._scripts[scriptType] = fn
        end
    end

    function obj:RegisterEvent(event)
        if not self._events[event] then
            self._events[event] = true
            MockWoW.eventListeners[event] = MockWoW.eventListeners[event] or {}
            table.insert(MockWoW.eventListeners[event], self)
        end
    end
    function obj:UnregisterEvent(event)
        self._events[event] = nil
        local list = MockWoW.eventListeners[event]
        if list then
            for i = #list, 1, -1 do
                if list[i] == self then table.remove(list, i) end
            end
        end
    end
    function obj:UnregisterAllEvents()
        for ev in pairs(self._events) do
            self:UnregisterEvent(ev)
        end
    end

    -- BackdropTemplate methods
    function obj:SetBackdrop(bd) self._backdrop = bd end
    function obj:GetBackdrop() return self._backdrop end
    function obj:SetBackdropColor(r, g, b, a) self._bgColor = { r, g, b, a } end
    function obj:SetBackdropBorderColor(r, g, b, a) self._borderColor = { r, g, b, a } end

    -- SecureActionButtonTemplate attribute guard check
    function obj:SetAttribute(k, v)
        if MockWoW.state.inCombat then
            table.insert(MockWoW.state.protectedViolations, {
                frame = self._name or self._type,
                key = k,
                value = v,
            })
            error("ADDON_ACTION_BLOCKED: SetAttribute called during InCombatLockdown()!")
        end
        self._attributes[k] = v
    end
    function obj:GetAttribute(k) return self._attributes[k] end

    -- FontString & Text methods
    function obj:CreateFontString(fsName, layer, inherits)
        local fs = createMockObject("FontString", fsName, self, inherits)
        return fs
    end
    function obj:CreateTexture(texName, layer, inherits)
        local tex = createMockObject("Texture", texName, self, inherits)
        return tex
    end
    function obj:SetText(t) self._text = tostring(t or "") end
    function obj:GetText() return self._text end
    function obj:SetFormattedText(fmt, ...) self._text = string.format(fmt, ...) end
    function obj:SetTextColor(r, g, b, a) self._textColor = { r, g, b, a } end
    function obj:SetFont(font, size, flags) self._font = { font, size, flags } end
    function obj:GetFont() return "Fonts\\FRIZQT__.TTF", 12, "" end
    function obj:SetFontObject(fo) self._fontObject = fo end
    function obj:SetNormalFontObject(fo) self._normalFontObject = fo end
    function obj:SetHighlightFontObject(fo) self._highlightFontObject = fo end
    function obj:SetDisabledFontObject(fo) self._disabledFontObject = fo end
    function obj:SetJustifyH(j) self._justifyH = j end
    function obj:SetJustifyV(j) self._justifyV = j end
    function obj:SetWordWrap(v) self._wordWrap = v end
    function obj:SetNonSpaceWrap(v) self._nonSpaceWrap = v end
    function obj:SetMaxLines(n) self._maxLines = n end
    function obj:GetStringHeight() return 14 end
    function obj:GetStringWidth() return #self._text * 6 end
    function obj:SetShadowOffset(x, y) end
    function obj:SetShadowColor(r, g, b, a) end
    function obj:GetFontString()
        if not self._fontString then
            self._fontString = self:CreateFontString(nil, "OVERLAY")
        end
        return self._fontString
    end

    -- Texture methods
    function obj:SetTexture(t) self._texture = t end
    function obj:GetTexture() return self._texture end
    function obj:SetColorTexture(r, g, b, a) self._colorTexture = { r, g, b, a } end
    function obj:SetTexCoord(...) self._texCoord = { ... } end
    function obj:SetVertexColor(r, g, b, a) self._vertexColor = { r, g, b, a } end
    function obj:SetRotation(rad) self._rotation = rad end
    function obj:SetBlendMode(m) self._blendMode = m end
    function obj:SetAtlas(a) self._atlas = a end

    -- Button / CheckButton methods
    function obj:SetNormalTexture(t) self._normalTex = t end
    function obj:SetHighlightTexture(t) self._highlightTex = t end
    function obj:SetPushedTexture(t) self._pushedTex = t end
    function obj:SetCheckedTexture(t) self._checkedTex = t end
    function obj:SetDisabledTexture(t) self._disabledTex = t end
    function obj:GetNormalTexture() return self:CreateTexture() end
    function obj:GetHighlightTexture() return self:CreateTexture() end
    function obj:GetPushedTexture() return self:CreateTexture() end
    function obj:SetPushedTextOffset(x, y) end
    function obj:SetChecked(v) self._checked = not not v end
    function obj:GetChecked() return self._checked end
    function obj:SetEnabled(v) self._enabled = not not v end
    function obj:Enable() self._enabled = true end
    function obj:Disable() self._enabled = false end
    function obj:IsEnabled() return self._enabled end
    function obj:Click()
        local fn = self._scripts["OnClick"]
        if fn then fn(self, "LeftButton") end
    end

    -- StatusBar / Slider / ScrollFrame methods
    function obj:SetMinMaxValues(mn, mx) self._minVal = mn; self._maxVal = mx end
    function obj:GetMinMaxValues() return self._minVal, self._maxVal end
    function obj:SetValue(v) self._value = v end
    function obj:GetValue() return self._value end
    function obj:SetValueStep(s) self._step = s end
    function obj:SetObeyStepOnDrag(v) self._obeyStep = v end
    function obj:SetOrientation(o) self._orientation = o end
    function obj:SetThumbTexture(t) self._thumbTex = t end
    function obj:SetStatusBarTexture(t) self._sbTex = t end
    function obj:SetStatusBarColor(r, g, b, a) self._sbColor = { r, g, b, a } end
    function obj:GetStatusBarTexture() return self:CreateTexture() end
    function obj:SetScrollChild(c) self._scrollChild = c end
    function obj:GetScrollChild() return self._scrollChild end
    function obj:SetVerticalScroll(v) self._vScroll = v end
    function obj:GetVerticalScroll() return self._vScroll or 0 end
    function obj:GetVerticalScrollRange() return 200 end
    function obj:UpdateScrollChildRect() end

    -- Tooltip methods
    function obj:SetOwner(owner, anchor) self._owner = owner end
    function obj:AddLine(text, r, g, b, wrap) end
    function obj:AddDoubleLine(l, r) end
    function obj:ClearLines() end

    -- EditBox methods
    function obj:SetMultiLine(v) self._multiLine = not not v end
    function obj:SetAutoFocus(v) self._autoFocus = not not v end
    function obj:HighlightText(s, e) self._highlighted = { s or 0, e or -1 } end
    function obj:SetFocus() self._focused = true end
    function obj:ClearFocus() self._focused = false end
    function obj:SetCursorPosition(pos) self._cursorPos = pos end

    -- Common sub-properties for CheckButton/Slider templates
    if objType == "CheckButton" then
        obj.Text = obj:CreateFontString(name and (name .. "Text") or nil, "ARTWORK")
    elseif objType == "Slider" then
        obj.Text = obj:CreateFontString(name and (name .. "Text") or nil, "ARTWORK")
        obj.Low = obj:CreateFontString(name and (name .. "Low") or nil, "ARTWORK")
        obj.High = obj:CreateFontString(name and (name .. "High") or nil, "ARTWORK")
    end

    if name then
        _G[name] = obj
    end
    table.insert(MockWoW.frames, obj)
    return obj
end

-- Install global WoW 16001 APIs
function MockWoW.InstallGlobals()
    -- Standard WoW Lua string/table utilities
    _G.tinsert = table.insert
    _G.tremove = table.remove
    _G.format = string.format
    _G.strmatch = string.match
    _G.strfind = string.find
    _G.strsub = string.sub
    _G.strlower = string.lower
    _G.strupper = string.upper
    _G.strsplit = function(delim, str, pieces)
        local result = {}
        if not str or str == "" then return "" end
        local pattern = string.format("([^%s]+)", delim)
        local count = 0
        for part in string.gmatch(str, pattern) do
            count = count + 1
            table.insert(result, part)
            if pieces and count >= pieces then break end
        end
        return unpack(result)
    end
    _G.strtrim = function(s)
        if not s then return "" end
        return (s:gsub("^%s*(.-)%s*$", "%1"))
    end
    _G.wipe = function(t)
        for k in pairs(t) do t[k] = nil end
        return t
    end
    _G.CopyTable = function(t)
        if type(t) ~= "table" then return t end
        local copy = {}
        for k, v in pairs(t) do
            copy[k] = _G.CopyTable(v)
        end
        return copy
    end
    _G.CreateColor = function(r, g, b, a)
        return { r = r, g = g, b = b, a = a or 1, GetRGBA = function(self) return self.r, self.g, self.b, self.a end }
    end

    -- Core globals
    _G.UIParent = createMockObject("Frame", "UIParent", nil)
    _G.UIParent:SetSize(1920, 1080)
    local wmCanvas = createMockObject("Frame", "WorldMapCanvasMock", _G.UIParent)
    wmCanvas:SetSize(1000, 667)
    _G.WorldMapFrame = createMockObject("Frame", "WorldMapFrame", _G.UIParent)
    _G.WorldMapFrame._mapId = 1429
    _G.WorldMapFrame._canvas = wmCanvas
    function _G.WorldMapFrame:GetCanvas() return self._canvas end
    function _G.WorldMapFrame:GetMapID() return self._mapId end
    function _G.WorldMapFrame:SetMapID(id) self._mapId = id end
    function _G.WorldMapFrame:OnMapChanged() end
    _G.hooksecurefunc = function(tbl, fnName, hookFn)
        if type(tbl) == "table" and type(tbl[fnName]) == "function" then
            local orig = tbl[fnName]
            tbl[fnName] = function(...)
                local r1, r2, r3 = orig(...)
                hookFn(...)
                return r1, r2, r3
            end
        end
    end
    _G.GameTooltip = createMockObject("GameTooltip", "GameTooltip", _G.UIParent)
    _G.SlashCmdList = {}
    _G.DEFAULT_CHAT_FRAME = { AddMessage = function() end }
    _G.BackdropTemplateMixin = {}

    _G.CreateFrame = function(frameType, name, parent, template)
        return createMockObject(frameType, name, parent or _G.UIParent, template)
    end

    _G.GetBuildInfo = function()
        return "1.60.1", "16001", "Dec 19 2026", 16001
    end
    _G.GetTime = function() return MockWoW.state.time end
    _G.InCombatLockdown = function() return MockWoW.state.inCombat end
    _G.IsShiftKeyDown = function() return MockWoW.state.shiftDown end
    _G.IsControlKeyDown = function() return false end
    _G.IsAltKeyDown = function() return false end

    -- Player Unit APIs
    _G.UnitLevel = function(unit)
        if unit == "player" or unit == nil then return MockWoW.state.level end
        return MockWoW.state.level
    end
    _G.UnitXP = function() return MockWoW.state.xp end
    _G.UnitXPMax = function() return MockWoW.state.xpMax end
    _G.GetXPExhaustion = function() return MockWoW.state.restedXP end
    _G.UnitFactionGroup = function()
        local f = MockWoW.state.faction
        if f == "A" or f == "Alliance" then return "Alliance", "Alliance" end
        return "Horde", "Horde"
    end
    _G.UnitRace = function() return MockWoW.state.race, MockWoW.state.raceFile end
    _G.UnitClass = function() return MockWoW.state.className, MockWoW.state.classFile, 1 end
    _G.UnitName = function(unit) return unit == "player" and "TestHero" or "NPC" end
    _G.GetUnitSpeed = function() return MockWoW.state.mountSpeed end
    _G.IsMounted = function() return MockWoW.state.isMounted end
    _G.GetBindLocation = function() return MockWoW.state.bindLocation end
    _G.GetPlayerFacing = function() return MockWoW.state.facing end
    _G.GetNumGroupMembers = function() return MockWoW.state.groupSize end
    _G.IsInGroup = function() return MockWoW.state.groupSize > 0 end
    _G.IsInRaid = function() return false end

    -- Taxi / Flight Path APIs
    _G.NumTaxiNodes = function() return #MockWoW.state.discoveredTaxiNodes end
    _G.TaxiNodeName = function(i) return MockWoW.state.discoveredTaxiNodes[i] and MockWoW.state.discoveredTaxiNodes[i].name or "" end
    _G.TaxiNodeGetType = function(i) return MockWoW.state.discoveredTaxiNodes[i] and MockWoW.state.discoveredTaxiNodes[i].type or "REACHABLE" end
    _G.TaxiNodePosition = function(i)
        local n = MockWoW.state.discoveredTaxiNodes[i]
        return n and n.x or 0, n and n.y or 0
    end
    _G.GetTaxiMapID = function() return MockWoW.state.taxiMapId end
    _G.C_TaxiMap = {
        GetAllTaxiNodes = function(mapId)
            if MockWoW.state.taxiMapNodes and MockWoW.state.taxiMapNodes[mapId] then
                return MockWoW.state.taxiMapNodes[mapId]
            end
            return {}
        end,
    }

    -- Modern 12.x C_QuestLog
    _G.C_QuestLog = {
        IsQuestFlaggedCompleted = function(questId)
            return MockWoW.state.completedQuests[questId] == true
        end,
        GetNumQuestLogEntries = function()
            local count = 0
            for _ in pairs(MockWoW.state.activeQuests) do count = count + 1 end
            return count, count
        end,
        GetInfo = function(index)
            local i = 0
            for qid, q in pairs(MockWoW.state.activeQuests) do
                i = i + 1
                if i == index then
                    return {
                        title = q.title or ("Quest " .. qid),
                        questID = qid,
                        level = q.level or MockWoW.state.level,
                        isHeader = false,
                        isCollapsed = false,
                        isComplete = q.isComplete or false,
                        questLogIndex = index,
                    }
                end
            end
            return nil
        end,
        GetQuestObjectives = function(questId)
            local q = MockWoW.state.activeQuests[questId]
            return q and q.objectives or {}
        end,
        GetLogIndexForQuestID = function(questId)
            local i = 0
            for qid in pairs(MockWoW.state.activeQuests) do
                i = i + 1
                if qid == questId then return i end
            end
            return nil
        end,
        IsOnQuest = function(questId)
            return MockWoW.state.activeQuests[questId] ~= nil
        end,
        IsComplete = function(questId)
            local q = MockWoW.state.activeQuests[questId]
            return q ~= nil and q.isComplete == true
        end,
    }

    -- Modern 12.x C_Map
    _G.C_Map = {
        GetBestMapForUnit = function(unit)
            return MockWoW.state.mapId
        end,
        GetPlayerMapPosition = function(mapId, unit)
            if mapId ~= MockWoW.state.mapId then
                return nil
            end
            return {
                x = MockWoW.state.x / 100.0,
                y = MockWoW.state.y / 100.0,
                GetXY = function(self) return self.x, self.y end,
            }
        end,
        GetMapInfo = function(mapId)
            return { mapID = mapId, name = "Zone " .. tostring(mapId), parentMapID = 947 }
        end,
        GetWorldPosFromMapPos = function(mapId, mapPos)
            if MockWoW.state.worldPosResolver then
                return MockWoW.state.worldPosResolver(mapId, mapPos)
            end
            return nil, nil
        end,
        GetMapPosFromWorldPos = function(contId, worldPos, mapId)
            if MockWoW.state.mapPosResolver then
                return MockWoW.state.mapPosResolver(contId, worldPos, mapId)
            end
            return nil, nil
        end,
    }

    -- Modern 12.x C_UnitAuras
    _G.C_UnitAuras = {
        GetAuraDataByIndex = function(unit, index, filter)
            return MockWoW.state.auras[index]
        end,
        GetPlayerAuraBySpellID = function(spellId)
            for _, a in ipairs(MockWoW.state.auras) do
                if a.spellId == spellId then return a end
            end
            return nil
        end,
        GetAuraDataBySpellName = function(unit, spellName, filter)
            for _, a in ipairs(MockWoW.state.auras) do
                if a.name == spellName then return a end
            end
            return nil
        end,
    }

    -- Modern 12.x C_Container & C_Item
    _G.C_Container = {
        GetItemCooldown = function(itemId)
            if itemId == 6948 then
                return MockWoW.state.hearthCDStart, MockWoW.state.hearthCDDuration, 1
            end
            return 0, 0, 1
        end,
        GetItemCount = function(itemId)
            return MockWoW.state.itemCounts[itemId] or 0
        end,
    }
    _G.C_Item = {
        GetItemCooldown = _G.C_Container.GetItemCooldown,
        GetItemCount = _G.C_Container.GetItemCount,
        GetItemInfo = function(itemId)
            return "Item " .. tostring(itemId), nil, 1, 1, 1, "Quest", "Quest", 1, "", 134400
        end,
    }
    _G.GetItemCount = _G.C_Container.GetItemCount
    _G.GetItemCooldown = _G.C_Container.GetItemCooldown

    -- Modern 12.x C_GossipInfo
    _G.C_GossipInfo = {
        GetAvailableQuests = function() return {} end,
        GetActiveQuests = function() return {} end,
        SelectAvailableQuest = function() end,
        SelectActiveQuest = function() end,
    }

    -- Quest accept/turnin globals
    _G.AcceptQuest = function() end
    _G.CompleteQuest = function() end
    _G.GetQuestReward = function() end
    _G.GetQuestID = function() return 0 end
    _G.GetTitleText = function() return "" end
    _G.IsQuestCompletable = function() return false end
    _G.GetNumAvailableQuests = function() return 0 end
    _G.GetAvailableTitle = function() return "" end
    _G.SelectAvailableQuest = function() end
    _G.GetNumActiveQuests = function() return 0 end
    _G.GetActiveTitle = function() return "" end
    _G.SelectActiveQuest = function() end

    -- Modern 12.x C_Timer
    _G.C_Timer = {
        After = function(delay, fn)
            table.insert(MockWoW.timers, { delay = delay, fn = fn })
        end,
        NewTicker = function(interval, fn)
            local ticker = { cancelled = false }
            function ticker:Cancel() self.cancelled = true end
            return ticker
        end,
    }

    -- QuestieDB contract 8 mock backed by tests/questiedb_fixture.lua
    local RACE_FILE_TO_BIT = {
        Human = 1, Orc = 2, Dwarf = 4, NightElf = 8,
        Scourge = 16, Tauren = 32, Gnome = 64, Troll = 128,
        Goblin = 256, BloodElf = 512, Draenei = 1024,
    }
    local CLASS_FILE_TO_BIT = {
        WARRIOR = 1, PALADIN = 2, HUNTER = 4, ROGUE = 8,
        PRIEST = 16, SHAMAN = 64, MAGE = 128, WARLOCK = 256, DRUID = 1024,
    }
    local ALL_ALLIANCE = 77
    local ALL_HORDE = 178

    if not MockWoW._questieDB then
        local fixtureChunk = loadfile("tests/questiedb_fixture.lua")
        local fixture = fixtureChunk and fixtureChunk() or {}

        local quests = {}
        local questIds = {}
        local npcs = {}
        local objects = {}
        local items = {}
        local areaIdToUiMap = {}
        local dungeons = {}
        local questXp = {}

        local nextNpcId = 800000
        local nextObjId = 900000
        local nextItemId = 950000

        local function registerArea(mapId)
            if mapId then
                areaIdToUiMap[mapId] = mapId
            end
        end

        local function registerDungeonArea(mapId, x, y)
            local dArea = 500000 + (mapId or 0)
            if not dungeons[dArea] then
                dungeons[dArea] = {
                    "Dungeon " .. tostring(mapId),
                    nil,
                    mapId,
                    { { mapId, x or 50, y or 50 } },
                }
            end
            return dArea
        end

        local function addNpc(name, mapId, x, y, level, rank, insideDungeon)
            nextNpcId = nextNpcId + 1
            local id = nextNpcId
            registerArea(mapId)
            local areaId = insideDungeon and registerDungeonArea(mapId, x, y) or mapId
            npcs[id] = {
                name = name or ("NPC " .. tostring(id)),
                minLevel = level or 1,
                maxLevel = level or 1,
                rank = rank or 0,
                spawns = areaId and { [areaId] = { { x or 50, y or 50 } } } or nil,
                zoneID = areaId or 0,
                friendlyToFaction = "AH",
            }
            return id
        end

        local function addObject(name, mapId, x, y, insideDungeon)
            nextObjId = nextObjId + 1
            local id = nextObjId
            registerArea(mapId)
            local areaId = insideDungeon and registerDungeonArea(mapId, x, y) or mapId
            objects[id] = {
                name = name or ("Object " .. tostring(id)),
                spawns = areaId and { [areaId] = { { x or 50, y or 50 } } } or nil,
                zoneID = areaId or 0,
            }
            return id
        end

        local function addItem(name, dropNpcId, dropObjId)
            nextItemId = nextItemId + 1
            local id = nextItemId
            items[id] = {
                name = name or ("Item " .. tostring(id)),
                npcDrops = dropNpcId and { dropNpcId } or nil,
                objectDrops = dropObjId and { dropObjId } or nil,
            }
            return id
        end

        for qid, q in pairs(fixture) do
            -- Skip non-quest synthetic item step 29990 (provided by QuestieBridge.SPECIAL_QUESTS)
            if qid ~= 29990 then
                table.insert(questIds, qid)
                registerArea(q.zoneMapId)

                -- Race & class bitmasks
                local reqRaces = 0
                if q.races and #q.races > 0 then
                    for _, r in ipairs(q.races) do
                        reqRaces = reqRaces + (RACE_FILE_TO_BIT[r] or 0)
                    end
                elseif q.faction == "A" then
                    reqRaces = ALL_ALLIANCE
                elseif q.faction == "H" then
                    reqRaces = ALL_HORDE
                end

                local reqClasses = 0
                if q.classes and #q.classes > 0 then
                    for _, c in ipairs(q.classes) do
                        reqClasses = reqClasses + (CLASS_FILE_TO_BIT[c] or 0)
                    end
                end

                -- Starter
                local startedBy = { nil, nil, nil }
                local p = q.pickup or {}
                if p.pickupType == "object" then
                    local oid = addObject(p.objectName or p.npcName, p.mapId or q.zoneMapId, p.x, p.y, p.insideDungeon)
                    startedBy[2] = { oid }
                elseif p.pickupType == "drop" then
                    local mobId = addNpc(p.dropFrom or p.npcName, p.mapId or q.zoneMapId, p.x, p.y, q.level, q.isElite and 1 or 0, p.insideDungeon)
                    local iid = addItem(p.dropItem or p.npcName, mobId, nil)
                    startedBy[3] = { iid }
                else
                    local nid = addNpc(p.npcName, p.mapId or q.zoneMapId, p.x, p.y, q.level, 0, p.insideDungeon)
                    startedBy[1] = { nid }
                end

                -- Finisher
                local finishedBy = { nil, nil }
                local t = q.turnin or p
                local tNid = addNpc(t.npcName, t.mapId or q.zoneMapId, t.x, t.y, q.level, 0, false)
                finishedBy[1] = { tNid }

                -- Objectives
                local creatureObjs, objectObjs, itemObjs = {}, {}, {}
                local objRank = (q.isElite or q.isGroup) and 1 or 0
                for _, obj in ipairs(q.objectives or {}) do
                    registerArea(obj.mapId)
                    if obj.type == "kill" then
                        local nid = addNpc(obj.text, obj.mapId or q.zoneMapId, obj.x, obj.y, obj.mobLevel or q.level, objRank, false)
                        table.insert(creatureObjs, { nid, obj.text })
                    elseif obj.type == "collect" then
                        local nid = addNpc(obj.text, obj.mapId or q.zoneMapId, obj.x, obj.y, obj.mobLevel or q.level, objRank, false)
                        local iid = addItem(obj.text, nid, nil)
                        table.insert(itemObjs, { iid, obj.text })
                    else
                        local oid = addObject(obj.text, obj.mapId or q.zoneMapId, obj.x, obj.y, false)
                        table.insert(objectObjs, { oid, obj.text })
                    end
                end
                local rawObjs = {
                    (#creatureObjs > 0) and creatureObjs or nil,
                    (#objectObjs > 0) and objectObjs or nil,
                    (#itemObjs > 0) and itemObjs or nil,
                }

                local zoneOrSort = q.zoneMapId
                if q.isDungeon then
                    zoneOrSort = registerDungeonArea(q.zoneMapId, p.x, p.y)
                end

                quests[qid] = {
                    name = q.name,
                    startedBy = startedBy,
                    finishedBy = finishedBy,
                    requiredLevel = q.minLevel or 1,
                    questLevel = q.level or 1,
                    requiredRaces = reqRaces,
                    requiredClasses = reqClasses,
                    objectivesText = nil,
                    triggerEnd = nil,
                    objectives = rawObjs,
                    sourceItemId = q.itemUse or 0,
                    preQuestGroup = (q.prereqs and #q.prereqs > 0) and q.prereqs or nil,
                    preQuestSingle = nil,
                    exclusiveTo = nil,
                    zoneOrSort = zoneOrSort,
                    nextQuestInChain = 0,
                    questFlags = 0,
                    specialFlags = 0,
                    requiredSkill = nil,
                }
                questXp[qid] = { q.level or 1, q.xp or 0 }
            end
        end
        table.sort(questIds)

        local function makeEntity(store, idList)
            local entity = {}
            function entity.Exists(id)
                return store[id] ~= nil
            end
            function entity.GetAllIds(asMap)
                if asMap then
                    local m = {}
                    for k in pairs(store) do m[k] = true end
                    return m
                end
                return idList
            end
            function entity.GetAll(id, keys)
                local row = store[id]
                if not row then return nil end
                local out = { n = #keys }
                for i = 1, #keys do
                    out[i] = row[keys[i]]
                end
                return out
            end
            setmetatable(entity, {
                __index = function(_, field)
                    return function(id)
                        local row = store[id]
                        return row and row[field] or nil
                    end
                end,
            })
            return entity
        end

        local areaParts = { "return {" }
        for k, v in pairs(areaIdToUiMap) do
            table.insert(areaParts, "[" .. tostring(k) .. "]=" .. tostring(v) .. ",")
        end
        table.insert(areaParts, "}")
        local areaLuaStr = table.concat(areaParts, "")

        MockWoW._questieDB = {
            contractVersion = 8,
            Quest = makeEntity(quests, questIds),
            Npc = makeEntity(npcs, {}),
            Object = makeEntity(objects, {}),
            Item = makeEntity(items, {}),
            Enum = {
                factionRaceMasks = { Alliance = ALL_ALLIANCE, Horde = ALL_HORDE },
            },
            Support = {
                Get = function(name)
                    if name == "ZoneDB" then
                        return {
                            private = {
                                areaIdToUiMapId = areaLuaStr,
                                areaIdToUiMapIdOverride = "return {}",
                                subZoneToParentZone = "return {}",
                                subZoneToParentZoneOverride = "return {}",
                            },
                            dungeons = dungeons,
                        }
                    elseif name == "QuestXP" then
                        return { db = questXp }
                    end
                    return nil
                end,
            },
        }
    end

    _G.GetLibQuestieDB = function(contract, consumerName)
        if type(contract) == "number" and contract >= 6 and contract <= 8 then
            return MockWoW._questieDB
        end
        return nil, "Unsupported mock contract"
    end
end

-- Load FreeXP addon in exact TOC order into a shared namespace
function MockWoW.LoadAddon(addonDir)
    MockWoW.InstallGlobals()
    MockWoW.frames = {}
    MockWoW.eventListeners = {}
    MockWoW.timers = {}
    _G.FreeXPDB = nil
    _G.FreeXPCharDB = nil

    local tocPath = addonDir .. "/FreeXP.toc"
    local f = assert(io.open(tocPath, "r"), "Could not open TOC file: " .. tocPath)
    local files = {}
    for line in f:lines() do
        local trimmed = line:match("^%s*(.-)%s*$")
        if trimmed ~= "" and not trimmed:match("^#") then
            -- Normalize backslashes to forward slashes for Linux
            local rel = trimmed:gsub("\\", "/")
            table.insert(files, rel)
        end
    end
    f:close()

    local ns = {}
    for _, rel in ipairs(files) do
        local fullPath = addonDir .. "/" .. rel
        local chunk, err = loadfile(fullPath)
        assert(chunk, "Failed to load " .. fullPath .. ": " .. tostring(err))
        local ok, runErr = pcall(chunk, "FreeXP", ns)
        assert(ok, "Runtime error loading " .. fullPath .. ": " .. tostring(runErr))
    end

    -- Fire ADDON_LOADED and PLAYER_LOGIN so Init and UI initialize cleanly
    MockWoW.FireEvent("ADDON_LOADED", "FreeXP")
    MockWoW.FireEvent("PLAYER_LOGIN")
    MockWoW.FireEvent("PLAYER_ENTERING_WORLD", true, false)

    return ns, files
end

return MockWoW
