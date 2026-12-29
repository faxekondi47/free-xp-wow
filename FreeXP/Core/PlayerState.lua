local _, ns = ...
ns = ns or {}
ns.Core = ns.Core or {}

local PlayerState = {}
ns.PlayerState = PlayerState
ns.Core.PlayerState = PlayerState

-- Internal caches (used as combat-safe fallback for Secret Values and fast lookups)
PlayerState._cachedBuffs = {
    wellFed = false,
    sleepingBagStacks = 0,
    campTent = false,
}
PlayerState._cachedCompleted = {}
PlayerState._cachedActive = {}
PlayerState._lastSnapshot = nil
PlayerState._pendingTimer = false

-- Hearthstone item ID
local HEARTHSTONE_ITEM_ID = 6948

-- Known continent map IDs (Classic / Forever 1.60.1)
local CONTINENT_MAP_IDS = {
    [1415] = "EK",
    [1414] = "Kalimdor",
}

-- Fallback zone mapId -> continent lookup for standard Classic zones
local ZONE_TO_CONTINENT = {
    -- Eastern Kingdoms
    [1416] = "EK", [1417] = "EK", [1418] = "EK", [1419] = "EK", [1420] = "EK",
    [1421] = "EK", [1422] = "EK", [1423] = "EK", [1424] = "EK", [1425] = "EK",
    [1426] = "EK", [1427] = "EK", [1428] = "EK", [1429] = "EK", [1430] = "EK",
    [1431] = "EK", [1432] = "EK", [1433] = "EK", [1434] = "EK", [1435] = "EK",
    [1436] = "EK", [1437] = "EK", [1453] = "EK", [1455] = "EK", [1457] = "EK",
    -- Kalimdor
    [1411] = "Kalimdor", [1412] = "Kalimdor", [1413] = "Kalimdor",
    [1438] = "Kalimdor", [1439] = "Kalimdor", [1440] = "Kalimdor", [1441] = "Kalimdor",
    [1442] = "Kalimdor", [1443] = "Kalimdor", [1444] = "Kalimdor", [1445] = "Kalimdor",
    [1446] = "Kalimdor", [1447] = "Kalimdor", [1448] = "Kalimdor", [1449] = "Kalimdor",
    [1450] = "Kalimdor", [1451] = "Kalimdor", [1452] = "Kalimdor",
    [1454] = "Kalimdor", [1456] = "Kalimdor", [1458] = "Kalimdor",
}

-- Riding & mount spells for mountSpeed detection (1.0 | 1.6 | 2.0)
local EPIC_RIDING_SPELLS = {
    33391, -- Journeyman Riding (100%)
    90265, -- Master Riding (modern fallback)
    23214, -- Summon Charger (Paladin 100%)
    23161, -- Summon Dreadsteed (Warlock 100%)
}

local APPRENTICE_RIDING_SPELLS = {
    33388, -- Apprentice Riding (60%)
    13819, -- Summon Warhorse (Paladin 60%)
    5784,  -- Summon Felsteed (Warlock 60%)
}

-- ============================================================================
-- Midnight Secret Values Safety Helper
-- ============================================================================

local function IsSafeValue(val)
    if val == nil then return false end
    if type(_G.issecretvalue) == "function" and _G.issecretvalue(val) then
        return false
    end
    return true
end

local function SafeCall(fn, ...)
    if type(fn) ~= "function" then return nil end
    local ok, a, b, c, d = pcall(fn, ...)
    if not ok then return nil end
    return a, b, c, d
end

-- ============================================================================
-- Individual State Readers (Modern 12.x APIs Only)
-- ============================================================================

function PlayerState:DetectContinent(mapId)
    if not mapId then return "EK" end

    -- 1. Check direct continent map IDs
    if CONTINENT_MAP_IDS[mapId] then
        return CONTINENT_MAP_IDS[mapId]
    end

    -- 2. Check loaded HubsDB (covers all custom WoW: Forever zones like Zephras Isle, Riverglades, Shen'dralas, Hyjal)
    if ns.Data and type(ns.Data.Hubs) == "table" then
        for _, hub in pairs(ns.Data.Hubs) do
            if hub.zoneMapId == mapId and hub.continent then
                return hub.continent
            end
        end
    end

    -- 3. Check static Classic lookup
    if ZONE_TO_CONTINENT[mapId] then
        return ZONE_TO_CONTINENT[mapId]
    end

    -- 4. Walk C_Map parent hierarchy in WoW client
    if _G.C_Map and type(_G.C_Map.GetMapInfo) == "function" then
        local curId = mapId
        for _ = 1, 6 do
            local info = SafeCall(_G.C_Map.GetMapInfo, curId)
            if not info then break end
            if CONTINENT_MAP_IDS[info.mapID] then
                return CONTINENT_MAP_IDS[info.mapID]
            end
            if type(info.name) == "string" then
                local lower = info.name:lower()
                if lower:find("zephras", 1, true) then
                    return "Zephras"
                elseif lower:find("kalimdor", 1, true) then
                    return "Kalimdor"
                elseif lower:find("eastern kingdoms", 1, true) then
                    return "EK"
                end
            end
            if not info.parentMapID or info.parentMapID == 0 or info.parentMapID == curId then
                break
            end
            curId = info.parentMapID
        end
    end

    return "EK"
end

function PlayerState:DetectMountSpeed(level)
    local isKnown = _G.IsSpellKnown or _G.IsPlayerSpell
    if type(isKnown) == "function" then
        for i = 1, #EPIC_RIDING_SPELLS do
            if SafeCall(isKnown, EPIC_RIDING_SPELLS[i]) then
                return 2.0
            end
        end
        for i = 1, #APPRENTICE_RIDING_SPELLS do
            if SafeCall(isKnown, APPRENTICE_RIDING_SPELLS[i]) then
                return 1.6
            end
        end
    end

    -- Fallback: check active mounted speed if IsMounted + GetUnitSpeed exist
    if type(_G.IsMounted) == "function" and SafeCall(_G.IsMounted) and type(_G.GetUnitSpeed) == "function" then
        local speed = SafeCall(_G.GetUnitSpeed, "player")
        if IsSafeValue(speed) and type(speed) == "number" then
            -- Base run speed in WoW is 7.0 yd/s; 60% mount = 11.2, 100% mount = 14.0
            if speed >= 13.5 then
                return 2.0
            elseif speed >= 10.5 then
                return 1.6
            end
        end
    end

    return 1.0
end

function PlayerState:GetHearthstoneCooldown()
    local startTime, duration = 0, 0
    if _G.C_Container and type(_G.C_Container.GetItemCooldown) == "function" then
        startTime, duration = SafeCall(_G.C_Container.GetItemCooldown, HEARTHSTONE_ITEM_ID)
    elseif _G.C_Item and type(_G.C_Item.GetItemCooldown) == "function" then
        startTime, duration = SafeCall(_G.C_Item.GetItemCooldown, HEARTHSTONE_ITEM_ID)
    elseif type(_G.GetItemCooldown) == "function" then
        startTime, duration = SafeCall(_G.GetItemCooldown, HEARTHSTONE_ITEM_ID)
    end

    if not IsSafeValue(startTime) or not IsSafeValue(duration) then
        return 0
    end
    startTime = startTime or 0
    duration = duration or 0
    if startTime > 0 and duration > 0 and type(_G.GetTime) == "function" then
        local now = SafeCall(_G.GetTime) or 0
        local remaining = (startTime + duration) - now
        return remaining > 0 and remaining or 0
    end
    return 0
end

function PlayerState:ScanBuffs()
    local inCombat = ns.InCombat()
    -- During Midnight/Forever combat lockdown, aura data can be secret values.
    -- Return cached pre-combat buff state safely if combat blocks inspection.
    if not (_G.C_UnitAuras and type(_G.C_UnitAuras.GetAuraDataByIndex) == "function") then
        return {
            wellFed = self._cachedBuffs.wellFed,
            sleepingBagStacks = self._cachedBuffs.sleepingBagStacks,
            campTent = self._cachedBuffs.campTent,
        }
    end

    local wellFed = false
    local sleepingBagStacks = 0
    local campTent = false
    local encounteredSecret = false

    for i = 1, 40 do
        local aura = SafeCall(_G.C_UnitAuras.GetAuraDataByIndex, "player", i, "HELPFUL")
        if not aura then
            break
        end
        local name = aura.name
        local apps = aura.applications
        if not IsSafeValue(name) then
            encounteredSecret = true
        else
            local lower = tostring(name):lower()
            if lower:find("well fed", 1, true) then
                wellFed = true
            elseif lower:find("well-rested", 1, true) or lower:find("cozy sleeping bag", 1, true) then
                local stacks = 1
                if IsSafeValue(apps) and type(apps) == "number" and apps > 0 then
                    stacks = apps
                end
                if stacks > 3 then stacks = 3 end
                if stacks > sleepingBagStacks then
                    sleepingBagStacks = stacks
                end
            elseif lower:find("camp tent", 1, true) or lower:find("cozy camp", 1, true) or lower:find("tent", 1, true) then
                campTent = true
            end
        end
    end

    if inCombat and encounteredSecret then
        return {
            wellFed = self._cachedBuffs.wellFed,
            sleepingBagStacks = self._cachedBuffs.sleepingBagStacks,
            campTent = self._cachedBuffs.campTent,
        }
    end

    self._cachedBuffs.wellFed = wellFed
    self._cachedBuffs.sleepingBagStacks = sleepingBagStacks
    self._cachedBuffs.campTent = campTent

    return {
        wellFed = wellFed,
        sleepingBagStacks = sleepingBagStacks,
        campTent = campTent,
    }
end

local function HasItem(itemId)
    if not itemId then return false end
    local count = 0
    if _G.C_Item and type(_G.C_Item.GetItemCount) == "function" then
        count = SafeCall(_G.C_Item.GetItemCount, itemId, true) or 0
    elseif type(_G.GetItemCount) == "function" then
        count = SafeCall(_G.GetItemCount, itemId, true) or 0
    end
    return type(count) == "number" and count > 0
end

function PlayerState:ScanActiveQuests()
    local active = {}
    if _G.C_QuestLog and type(_G.C_QuestLog.GetNumQuestLogEntries) == "function"
        and type(_G.C_QuestLog.GetInfo) == "function" then
        local numEntries = SafeCall(_G.C_QuestLog.GetNumQuestLogEntries) or 0
        for i = 1, numEntries do
            local info = SafeCall(_G.C_QuestLog.GetInfo, i)
            if info and not info.isHeader and info.questID and info.questID > 0 then
                local qid = info.questID
                local objectives = {}
                if type(_G.C_QuestLog.GetQuestObjectives) == "function" then
                    local rawObjs = SafeCall(_G.C_QuestLog.GetQuestObjectives, qid)
                    if type(rawObjs) == "table" then
                        for j = 1, #rawObjs do
                            local o = rawObjs[j]
                            if type(o) == "table" then
                                objectives[j] = {
                                    text = o.text or "",
                                    type = o.type or "unknown",
                                    fulfilled = o.numFulfilled or 0,
                                    required = o.numRequired or 0,
                                    finished = o.finished and true or false,
                                }
                            end
                        end
                    end
                end
                local isComplete = false
                if type(_G.C_QuestLog.IsComplete) == "function" then
                    isComplete = SafeCall(_G.C_QuestLog.IsComplete, qid) and true or false
                elseif info.isComplete ~= nil then
                    isComplete = info.isComplete and true or false
                end
                local rewardXP = nil
                if type(_G.GetQuestLogRewardXP) == "function" then
                    local rxp = SafeCall(_G.GetQuestLogRewardXP, qid)
                    if type(rxp) == "number" and rxp > 0 then
                        rewardXP = rxp
                    end
                end
                active[qid] = {
                    objectives = objectives,
                    isComplete = isComplete,
                    rewardXP = rewardXP,
                }
            end
        end
    end

    -- Item-tracked quests (e.g. Sacred Mallet -> Mallet of Zul'Farrak):
    -- treat as active when the intermediate item is in bags/bank and the
    -- completion item has not yet been obtained.
    local specialQuests = ns.Data and ns.Data.SpecialQuests
    if type(specialQuests) == "table" then
        for qid, q in pairs(specialQuests) do
            if not active[qid] and q.activeItemId and HasItem(q.activeItemId) then
                if not (q.completionItemId and HasItem(q.completionItemId)) then
                    active[qid] = {
                        objectives = {},
                        isComplete = false,
                    }
                end
            end
        end
    end

    self._cachedActive = active
    return active
end

function PlayerState:ScanCompletedQuests()
    local completed = {}

    if _G.C_QuestLog then
        -- Prefer bulk query if available on 12.x/16001 client
        if type(_G.C_QuestLog.GetAllCompletedQuestIDs) == "function" then
            local allIds = SafeCall(_G.C_QuestLog.GetAllCompletedQuestIDs)
            if type(allIds) == "table" then
                for i = 1, #allIds do
                    local qid = allIds[i]
                    if qid then
                        completed[qid] = true
                    end
                end
            end
        elseif type(_G.C_QuestLog.IsQuestFlaggedCompleted) == "function"
            and ns.Data and type(ns.Data.Hubs) == "table" then
            -- Fallback when bulk query is unavailable: check indexed hub quests
            for _, hub in pairs(ns.Data.Hubs) do
                if type(hub.questIds) == "table" then
                    for i = 1, #hub.questIds do
                        local qid = hub.questIds[i]
                        if qid and not completed[qid] and SafeCall(_G.C_QuestLog.IsQuestFlaggedCompleted, qid) then
                            completed[qid] = true
                        end
                    end
                end
            end
        end
    end

    -- Item-tracked completion (e.g. Mallet of Zul'Farrak, Cozy Sleeping Bag):
    -- mark completed if the player already owns the reward/crafted item in bags or bank.
    local specialQuests = ns.Data and ns.Data.SpecialQuests
    if type(specialQuests) == "table" then
        for qid, q in pairs(specialQuests) do
            if not completed[qid] and q.completionItemId and HasItem(q.completionItemId) then
                completed[qid] = true
            end
        end
    end
    local itemOverrides = ns.Data and ns.Data.ItemCompletionOverrides
    if type(itemOverrides) == "table" then
        for qid, itemId in pairs(itemOverrides) do
            if not completed[qid] and itemId and HasItem(itemId) then
                completed[qid] = true
            end
        end
    end

    self._cachedCompleted = completed
    return completed
end

-- ============================================================================
-- Public Quest Status Helpers (WoW + Headless Mock Compatible)
-- ============================================================================

function PlayerState:IsQuestCompleted(questID)
    if not questID then return false end
    if _G.C_QuestLog and type(_G.C_QuestLog.IsQuestFlaggedCompleted) == "function" then
        if SafeCall(_G.C_QuestLog.IsQuestFlaggedCompleted, questID) then
            self._cachedCompleted[questID] = true
            return true
        end
    end
    local q = ns.Data and ns.Data.Quests and ns.Data.Quests[questID]
    if q and q.completionItemId and HasItem(q.completionItemId) then
        self._cachedCompleted[questID] = true
        return true
    end
    return self._cachedCompleted[questID] == true
end

function PlayerState:IsQuestActive(questID)
    if not questID then return false end
    local q = ns.Data and ns.Data.Quests and ns.Data.Quests[questID]
    if q and q.activeItemId and HasItem(q.activeItemId) then
        if not (q.completionItemId and HasItem(q.completionItemId)) then
            return true
        end
    end
    if _G.C_QuestLog then
        if type(_G.C_QuestLog.IsOnQuest) == "function" then
            if SafeCall(_G.C_QuestLog.IsOnQuest, questID) then
                return true
            end
        elseif type(_G.C_QuestLog.GetLogIndexForQuestID) == "function" then
            if SafeCall(_G.C_QuestLog.GetLogIndexForQuestID, questID) ~= nil then
                return true
            end
        elseif type(_G.C_QuestLog.GetNumQuestLogEntries) == "function"
            and type(_G.C_QuestLog.GetInfo) == "function" then
            local numEntries = SafeCall(_G.C_QuestLog.GetNumQuestLogEntries) or 0
            for i = 1, numEntries do
                local info = SafeCall(_G.C_QuestLog.GetInfo, i)
                if info and not info.isHeader and info.questID == questID then
                    return true
                end
            end
            return false
        end
    end
    return self._cachedActive[questID] ~= nil
end

-- ============================================================================
-- Snapshot Builder
-- ============================================================================

function PlayerState:Snapshot()
    if ns.Init and ns.Init.EnsureDB then
        ns.Init:EnsureDB()
    end

    local level = SafeCall(_G.UnitLevel, "player") or 1
    local xp = SafeCall(_G.UnitXP, "player") or 0
    local xpMax = SafeCall(_G.UnitXPMax, "player")
    if not xpMax or xpMax <= 0 then
        xpMax = (ns.XPModel and ns.XPModel:GetXPToNextLevel(level)) or 0
    end

    local restedXP = SafeCall(_G.GetXPExhaustion) or 0
    if restedXP < 0 then restedXP = 0 end
    local restedRatio = (xpMax > 0) and (restedXP / xpMax) or 0

    local rawFaction = SafeCall(_G.UnitFactionGroup, "player")
    local faction = "A"
    if type(rawFaction) == "string" then
        if rawFaction == "Horde" or rawFaction == "H" then
            faction = "H"
        else
            faction = "A"
        end
    end

    local _, raceFile = SafeCall(_G.UnitRace, "player")
    local raceName = SafeCall(_G.UnitRace, "player")
    local race = raceFile or raceName or "Human"

    local _, classFile = SafeCall(_G.UnitClass, "player")
    local className = SafeCall(_G.UnitClass, "player")
    local class = classFile or className or "WARRIOR"

    local mapId = nil
    local x, y = 0, 0
    if _G.C_Map and type(_G.C_Map.GetBestMapForUnit) == "function" then
        mapId = SafeCall(_G.C_Map.GetBestMapForUnit, "player")
        if mapId and type(_G.C_Map.GetPlayerMapPosition) == "function" then
            local pos = SafeCall(_G.C_Map.GetPlayerMapPosition, mapId, "player")
            if pos and type(pos.GetXY) == "function" then
                local px, py = SafeCall(pos.GetXY, pos)
                if px and py then
                    -- Normalize to 0..100 scale to match FreeXP/Data/*.lua coordinates
                    x = px * 100
                    y = py * 100
                end
            elseif type(pos) == "table" and pos.x and pos.y then
                x = (pos.x <= 1 and pos.y <= 1) and (pos.x * 100) or pos.x
                y = (pos.x <= 1 and pos.y <= 1) and (pos.y * 100) or pos.y
            end
        end
    end

    local continent = self:DetectContinent(mapId)
    local mountSpeed = self:DetectMountSpeed(level)
    local hearthBindZone = SafeCall(_G.GetBindLocation) or ""
    local hearthCD = self:GetHearthstoneCooldown()
    local buffs = self:ScanBuffs()
    local completedQuests = self:ScanCompletedQuests()
    local activeQuests = self:ScanActiveQuests()

    local discoveredFPs = {}
    if ns.charDB and type(ns.charDB.discoveredFPs) == "table" then
        for nodeId, known in pairs(ns.charDB.discoveredFPs) do
            if known then
                discoveredFPs[nodeId] = true
            end
        end
    end

    local snapshot = {
        level = level,
        xp = xp,
        xpMax = xpMax,
        restedXP = restedXP,
        restedRatio = restedRatio,
        faction = faction,
        race = race,
        class = class,
        mapId = mapId,
        x = x,
        y = y,
        continent = continent,
        mountSpeed = mountSpeed,
        hearthBindZone = hearthBindZone,
        hearthCD = hearthCD,
        buffs = buffs,
        completedQuests = completedQuests,
        activeQuests = activeQuests,
        discoveredFPs = discoveredFPs,
        inCombat = ns.InCombat(),
    }

    self._lastSnapshot = snapshot
    return snapshot
end

function PlayerState:GetLastSnapshot()
    return self._lastSnapshot or self:Snapshot()
end

-- ============================================================================
-- Event Listener (Debounced State Updates via C_Timer.After)
-- ============================================================================

local function NotifyStateChanged(reason)
    if _G.C_Timer and type(_G.C_Timer.After) == "function" then
        if PlayerState._pendingTimer then return end
        PlayerState._pendingTimer = true
        _G.C_Timer.After(0.1, function()
            PlayerState._pendingTimer = false
            local snap = PlayerState:Snapshot()
            ns:Fire("PLAYER_STATE_CHANGED", reason, snap)
        end)
    else
        local snap = PlayerState:Snapshot()
        ns:Fire("PLAYER_STATE_CHANGED", reason, snap)
    end
end

if type(CreateFrame) == "function" then
    local frame = CreateFrame("Frame", "FreeXPPlayerStateFrame")
    PlayerState.frame = frame

    local events = {
        "PLAYER_XP_UPDATE",
        "PLAYER_LEVEL_UP",
        "UPDATE_EXHAUSTION",
        "QUEST_LOG_UPDATE",
        "QUEST_ACCEPTED",
        "QUEST_TURNED_IN",
        "QUEST_REMOVED",
        "ZONE_CHANGED",
        "ZONE_CHANGED_NEW_AREA",
        "PLAYER_ENTERING_WORLD",
        "UNIT_AURA",
        "BAG_UPDATE_DELAYED",
        "PLAYER_REGEN_DISABLED",
        "PLAYER_REGEN_ENABLED",
    }

    for i = 1, #events do
        frame:RegisterEvent(events[i])
    end

    frame:SetScript("OnEvent", function(_, event, arg1)
        if event == "UNIT_AURA" and arg1 ~= "player" then
            return
        end
        if event == "QUEST_TURNED_IN" and arg1 then
            PlayerState._cachedCompleted[arg1] = true
            PlayerState._cachedActive[arg1] = nil
        elseif event == "QUEST_REMOVED" and arg1 then
            PlayerState._cachedActive[arg1] = nil
        end
        NotifyStateChanged(event)
    end)
end
