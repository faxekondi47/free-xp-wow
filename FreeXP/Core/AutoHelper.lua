local _, ns = ...
ns = ns or {}
ns.Core = ns.Core or {}

local AutoHelper = {}
ns.AutoHelper = AutoHelper
ns.Core.AutoHelper = AutoHelper

-- Explicit route quest set cache (updated via SetPlannedQuests or ROUTE_UPDATED event)
AutoHelper._plannedQuests = {}

-- ============================================================================
-- Route Membership & Safety Guards
-- ============================================================================

function AutoHelper:IsBypassed()
    if type(_G.IsShiftKeyDown) == "function" and _G.IsShiftKeyDown() then
        return true
    end
    if ns.InCombat and ns.InCombat() then
        return true
    end
    return false
end

function AutoHelper:SetPlannedQuests(questSetOrList)
    local set = {}
    if type(questSetOrList) == "table" then
        for k, v in pairs(questSetOrList) do
            if type(k) == "number" and v == true then
                set[k] = true
            elseif type(v) == "number" then
                set[v] = true
            elseif type(v) == "table" and type(v.questId) == "number" then
                set[v.questId] = true
            elseif type(v) == "table" and type(v.questID) == "number" then
                set[v.questID] = true
            end
        end
    end
    self._plannedQuests = set
    return set
end

function AutoHelper:GetPlannedQuestSet()
    local set = {}
    for qid, active in pairs(self._plannedQuests) do
        if active then
            set[qid] = true
        end
    end

    -- Also dynamically consult RoutePlanner / StepTracker if available
    local planner = ns.RoutePlanner or (ns.Engine and ns.Engine.RoutePlanner)
    if planner then
        if type(planner.GetPlannedQuestIds) == "function" then
            local ids = planner:GetPlannedQuestIds()
            if type(ids) == "table" then
                for k, v in pairs(ids) do
                    if type(k) == "number" and v then
                        set[k] = true
                    elseif type(v) == "number" then
                        set[v] = true
                    end
                end
            end
        else
            local plan = (type(planner.GetCurrentPlan) == "function" and planner:GetCurrentPlan())
                or planner.currentPlan
            if type(plan) == "table" then
                local steps = plan.steps or plan
                if type(steps) == "table" then
                    for i = 1, #steps do
                        local step = steps[i]
                        if type(step) == "table" then
                            local qid = step.questId or step.questID
                            if type(qid) == "number" then
                                set[qid] = true
                            end
                            if type(step.questIds) == "table" then
                                for j = 1, #step.questIds do
                                    if type(step.questIds[j]) == "number" then
                                        set[step.questIds[j]] = true
                                    end
                                end
                            end
                        end
                    end
                end
            end
        end
    end

    local tracker = ns.StepTracker or (ns.Engine and ns.Engine.StepTracker)
    if tracker then
        if type(tracker.GetCurrentStep) == "function" then
            local step = tracker:GetCurrentStep()
            if type(step) == "table" then
                local qid = step.questId or step.questID
                if type(qid) == "number" then
                    set[qid] = true
                end
            end
        end
        if type(tracker.GetUpcomingSteps) == "function" then
            local upcoming = tracker:GetUpcomingSteps(20)
            if type(upcoming) == "table" then
                for i = 1, #upcoming do
                    local step = upcoming[i]
                    if type(step) == "table" then
                        local qid = step.questId or step.questID
                        if type(qid) == "number" then
                            set[qid] = true
                        end
                    end
                end
            end
        end
    end

    return set
end

function AutoHelper:IsQuestOnRoute(questID)
    if type(questID) ~= "number" or questID <= 0 then
        return false
    end
    local set = self:GetPlannedQuestSet()
    return set[questID] == true
end

local function FindQuestIDByTitle(title)
    if type(title) ~= "string" or title == "" then return nil end
    if ns.Data and type(ns.Data.Quests) == "table" then
        for qid, q in pairs(ns.Data.Quests) do
            if q.name == title then
                return qid
            end
        end
    end
    return nil
end

-- ============================================================================
-- Auto-Accept & Auto-Turn-In Handlers (Modern 12.x APIs)
-- ============================================================================

function AutoHelper:HandleGossipShow()
    if self:IsBypassed() then return false end
    if ns.Init and ns.Init.EnsureDB then ns.Init:EnsureDB() end
    if not ns.db then return false end
    if not _G.C_GossipInfo then return false end

    -- 1. Turn in completed planned quests first
    if ns.db.autoTurnIn and type(_G.C_GossipInfo.GetActiveQuests) == "function"
        and type(_G.C_GossipInfo.SelectActiveQuest) == "function" then
        local activeQuests = _G.C_GossipInfo.GetActiveQuests() or {}
        for i = 1, #activeQuests do
            local q = activeQuests[i]
            if q and q.isComplete and self:IsQuestOnRoute(q.questID) then
                _G.C_GossipInfo.SelectActiveQuest(q.questID)
                return true
            end
        end
    end

    -- 2. Accept available planned quests
    if ns.db.autoAccept and type(_G.C_GossipInfo.GetAvailableQuests) == "function"
        and type(_G.C_GossipInfo.SelectAvailableQuest) == "function" then
        local availQuests = _G.C_GossipInfo.GetAvailableQuests() or {}
        for i = 1, #availQuests do
            local q = availQuests[i]
            if q and self:IsQuestOnRoute(q.questID) then
                _G.C_GossipInfo.SelectAvailableQuest(q.questID)
                return true
            end
        end
    end

    return false
end

function AutoHelper:HandleQuestGreeting()
    if self:IsBypassed() then return false end
    if ns.Init and ns.Init.EnsureDB then ns.Init:EnsureDB() end
    if not ns.db then return false end

    -- 1. Active (turn-in) quests
    if ns.db.autoTurnIn and type(_G.GetNumActiveQuests) == "function"
        and type(_G.SelectActiveQuest) == "function" then
        local numActive = _G.GetNumActiveQuests() or 0
        for i = 1, numActive do
            local title, isComplete = nil, nil
            if type(_G.GetActiveTitle) == "function" then
                title, isComplete = _G.GetActiveTitle(i)
            end
            local qid = (type(_G.GetActiveQuestID) == "function" and _G.GetActiveQuestID(i))
                or FindQuestIDByTitle(title)
            if qid and self:IsQuestOnRoute(qid) then
                -- If isComplete is nil (some clients don't return 2nd val), check PlayerState
                local ready = isComplete
                if ready == nil and ns.PlayerState and ns.PlayerState._cachedActive[qid] then
                    ready = ns.PlayerState._cachedActive[qid].isComplete
                end
                if ready then
                    _G.SelectActiveQuest(i)
                    return true
                end
            end
        end
    end

    -- 2. Available (pickup) quests
    if ns.db.autoAccept and type(_G.GetNumAvailableQuests) == "function"
        and type(_G.SelectAvailableQuest) == "function" then
        local numAvail = _G.GetNumAvailableQuests() or 0
        for i = 1, numAvail do
            local title = (type(_G.GetAvailableTitle) == "function") and _G.GetAvailableTitle(i) or nil
            local qid = nil
            if type(_G.GetAvailableQuestInfo) == "function" then
                local _, _, _, _, infoQuestID = _G.GetAvailableQuestInfo(i)
                if type(infoQuestID) == "number" then
                    qid = infoQuestID
                end
            end
            qid = qid or FindQuestIDByTitle(title)
            if qid and self:IsQuestOnRoute(qid) then
                _G.SelectAvailableQuest(i)
                return true
            end
        end
    end

    return false
end

function AutoHelper:HandleQuestDetail()
    if self:IsBypassed() then return false end
    if ns.Init and ns.Init.EnsureDB then ns.Init:EnsureDB() end
    if not (ns.db and ns.db.autoAccept) then return false end
    if type(_G.GetQuestID) ~= "function" or type(_G.AcceptQuest) ~= "function" then
        return false
    end

    local qid = _G.GetQuestID()
    if self:IsQuestOnRoute(qid) then
        _G.AcceptQuest()
        return true
    end
    return false
end

function AutoHelper:HandleQuestProgress()
    if self:IsBypassed() then return false end
    if ns.Init and ns.Init.EnsureDB then ns.Init:EnsureDB() end
    if not (ns.db and ns.db.autoTurnIn) then return false end
    if type(_G.GetQuestID) ~= "function" or type(_G.CompleteQuest) ~= "function" then
        return false
    end

    local qid = _G.GetQuestID()
    local completable = (type(_G.IsQuestCompletable) ~= "function") or _G.IsQuestCompletable()
    if completable and self:IsQuestOnRoute(qid) then
        _G.CompleteQuest()
        return true
    end
    return false
end

function AutoHelper:HandleQuestComplete()
    if self:IsBypassed() then return false end
    if ns.Init and ns.Init.EnsureDB then ns.Init:EnsureDB() end
    if not (ns.db and ns.db.autoTurnIn) then return false end
    if type(_G.GetQuestID) ~= "function" or type(_G.GetQuestReward) ~= "function" then
        return false
    end

    local qid = _G.GetQuestID()
    if not self:IsQuestOnRoute(qid) then
        return false
    end

    -- Never auto-choose when there are multiple reward choices
    local numChoices = (type(_G.GetNumQuestChoices) == "function" and _G.GetNumQuestChoices()) or 0
    if numChoices > 1 then
        ns:Debug("Quest", qid, "has", numChoices, "reward choices; awaiting manual selection.")
        return false
    end

    _G.GetQuestReward(1)
    return true
end

-- ============================================================================
-- Flight Path Discovery (TAXIMAP_OPENED)
-- ============================================================================

local function NormalizeName(name)
    if type(name) ~= "string" then return "" end
    -- Strip ", ZoneName" suffix if present and lowercase
    local base = name:match("^([^,]+)") or name
    return (base:lower():gsub("^%s+", ""):gsub("%s+$", ""))
end

local function GetPlayerFactionCode()
    if type(_G.UnitFactionGroup) == "function" then
        local ok, raw = pcall(_G.UnitFactionGroup, "player")
        if ok and type(raw) == "string" then
            if raw == "Horde" or raw == "H" then
                return "H"
            elseif raw == "Alliance" or raw == "A" then
                return "A"
            end
        end
    end
    return nil
end

local function MatchTravelFPNode(taxiName, playerFaction)
    if not (ns.Data and ns.Data.Travel and type(ns.Data.Travel.nodes) == "table") then
        return nil
    end
    local normTarget = NormalizeName(taxiName)
    if normTarget == "" then return nil end

    local fallbackMatch = nil
    for nodeId, node in pairs(ns.Data.Travel.nodes) do
        if node.type == "fp" then
            local factionOk = (not playerFaction) or (not node.faction) or node.faction == "B" or node.faction == "Both" or node.faction == playerFaction
            if factionOk then
                local normNode = NormalizeName(node.name)
                if normNode == normTarget then
                    return nodeId
                elseif not fallbackMatch and (normTarget:find(normNode, 1, true) or normNode:find(normTarget, 1, true)) then
                    fallbackMatch = nodeId
                end
            end
        end
    end
    return fallbackMatch
end

function AutoHelper:RecordFlightPaths()
    if ns.Init and ns.Init.EnsureDB then ns.Init:EnsureDB() end
    if not ns.charDB then return {} end
    ns.charDB.discoveredFPs = ns.charDB.discoveredFPs or {}

    local discoveredNames = {}
    local seenNames = {}
    local function AddName(name)
        if type(name) == "string" and name ~= "" and not seenNames[name] then
            seenNames[name] = true
            table.insert(discoveredNames, name)
        end
    end

    -- 1. Prefer modern C_TaxiMap API using GetTaxiMapID() (continent taxi map)
    if _G.C_TaxiMap and type(_G.C_TaxiMap.GetAllTaxiNodes) == "function" then
        local taxiMapId = (type(_G.GetTaxiMapID) == "function") and _G.GetTaxiMapID() or nil
        if not taxiMapId and _G.C_Map and type(_G.C_Map.GetBestMapForUnit) == "function" then
            taxiMapId = _G.C_Map.GetBestMapForUnit("player")
        end
        if taxiMapId then
            local ok, nodes = pcall(_G.C_TaxiMap.GetAllTaxiNodes, taxiMapId)
            if ok and type(nodes) == "table" then
                local curState = (_G.Enum and _G.Enum.FlightPathState and _G.Enum.FlightPathState.Current) or 0
                local reachState = (_G.Enum and _G.Enum.FlightPathState and _G.Enum.FlightPathState.Reachable) or 1
                for i = 1, #nodes do
                    local n = nodes[i]
                    if n and n.name and (n.state == curState or n.state == reachState) then
                        AddName(n.name)
                    end
                end
            end
        end
    end

    -- 2. Always supplement with standard Classic taxi node query so we never miss reachable nodes
    if type(_G.NumTaxiNodes) == "function"
        and type(_G.TaxiNodeName) == "function" and type(_G.TaxiNodeGetType) == "function" then
        local count = _G.NumTaxiNodes() or 0
        for i = 1, count do
            local nodeType = _G.TaxiNodeGetType(i)
            if nodeType == "CURRENT" or nodeType == "REACHABLE" then
                AddName(_G.TaxiNodeName(i))
            end
        end
    end

    local playerFaction = GetPlayerFactionCode()
    local newlyDiscovered = {}
    for i = 1, #discoveredNames do
        local nodeId = MatchTravelFPNode(discoveredNames[i], playerFaction)
        if nodeId and not ns.charDB.discoveredFPs[nodeId] then
            ns.charDB.discoveredFPs[nodeId] = true
            table.insert(newlyDiscovered, nodeId)
        end
    end

    if #newlyDiscovered > 0 then
        local totalKnown = 0
        for _, known in pairs(ns.charDB.discoveredFPs) do
            if known then
                totalKnown = totalKnown + 1
            end
        end
        ns:Print(string.format("Synced %d new flight path(s) (%d total known).", #newlyDiscovered, totalKnown))
        ns:Fire("FP_DISCOVERED", newlyDiscovered)
        ns:Fire("PLAYER_STATE_CHANGED", "FP_DISCOVERED")
    end

    return newlyDiscovered
end

-- ============================================================================
-- Event Registration
-- ============================================================================

-- Stay synced whenever RoutePlanner publishes a new plan
if ns.RegisterCallback then
    ns:RegisterCallback("ROUTE_UPDATED", function(plan)
        if type(plan) == "table" then
            local steps = plan.steps or plan
            if type(steps) == "table" then
                AutoHelper:SetPlannedQuests(steps)
            end
        end
    end)
end

if type(CreateFrame) == "function" then
    local frame = CreateFrame("Frame", "FreeXPAutoHelperFrame")
    AutoHelper.frame = frame

    local events = {
        "GOSSIP_SHOW",
        "QUEST_GREETING",
        "QUEST_DETAIL",
        "QUEST_PROGRESS",
        "QUEST_COMPLETE",
        "TAXIMAP_OPENED",
    }

    for i = 1, #events do
        frame:RegisterEvent(events[i])
    end

    frame:SetScript("OnEvent", function(_, event)
        if event == "GOSSIP_SHOW" then
            AutoHelper:HandleGossipShow()
        elseif event == "QUEST_GREETING" then
            AutoHelper:HandleQuestGreeting()
        elseif event == "QUEST_DETAIL" then
            AutoHelper:HandleQuestDetail()
        elseif event == "QUEST_PROGRESS" then
            AutoHelper:HandleQuestProgress()
        elseif event == "QUEST_COMPLETE" then
            AutoHelper:HandleQuestComplete()
        elseif event == "TAXIMAP_OPENED" then
            AutoHelper:RecordFlightPaths()
        end
    end)
end
