-- FreeXP/Engine/StepTracker.lua
-- Active route state manager, event-driven auto-advancement, skip/replan, and UI query API.

local addonName, ns = ...
ns = ns or {}
ns.Engine = ns.Engine or {}

local StepTracker = {
    activeRoute = nil,
    currentStepIndex = 1,
    isPlanning = false,
    initialized = false,
    lastState = nil,
    skippedStepIds = {},
    skipHistory = {},
}

ns.StepTracker = StepTracker
ns.Engine.StepTracker = StepTracker

local math_sqrt = math.sqrt
local table_insert = table.insert
local table_sort = table.sort

local TRACKED_EVENTS = {
    "QUEST_ACCEPTED",
    "QUEST_TURNED_IN",
    "QUEST_LOG_UPDATE",
    "PLAYER_XP_UPDATE",
    "PLAYER_LEVEL_UP",
    "ZONE_CHANGED",
    "ZONE_CHANGED_INDOORS",
    "ZONE_CHANGED_NEW_AREA",
    "PLAYER_ENTERING_WORLD",
    "UNIT_SPELLCAST_SUCCEEDED",
    "BAG_UPDATE_COOLDOWN",
    "SPELL_UPDATE_COOLDOWN",
    "TAXIMAP_OPENED",
}

local HEARTH_SPELLS = {
    [8690] = true, -- Hearthstone
    [556]  = true, -- Astral Recall
}

local function FireEvent(eventName, ...)
    if ns.Fire then
        ns:Fire(eventName, ...)
    end
end

local function Dist2D(x1, y1, x2, y2)
    local dx = (x2 or 50) - (x1 or 50)
    local dy = (y2 or 50) - (y1 or 50)
    return math_sqrt(dx * dx + dy * dy)
end

local function EnsureCharDB()
    if type(_G.FreeXPCharDB) ~= "table" then
        _G.FreeXPCharDB = {}
    end
    local db = _G.FreeXPCharDB
    if type(db.pinnedGoals) ~= "table" then
        db.pinnedGoals = {}
    end
    if type(db.skippedQuests) ~= "table" then
        db.skippedQuests = {}
    end
    if type(db.constraints) ~= "table" then
        db.constraints = {
            soloOnly = false,
            hardcoreSafe = false,
            avoidZones = {},
            restedGrindThreshold = 0.5,
            includeDungeons = true,
            straightToDungeon = false,
        }
    end
    return db
end

local function GetSnapshot(overrideState)
    if overrideState then
        return overrideState
    end
    if ns.PlayerState and ns.PlayerState.Snapshot then
        return ns.PlayerState:Snapshot()
    end
    return {
        level = 1,
        xp = 0,
        xpMax = 400,
        restedXP = 0,
        restedRatio = 0,
        faction = "A",
        completedQuests = {},
        activeQuests = {},
        discoveredFPs = {},
    }
end

-- Evaluate a single step's substeps and completion state against player state
local function EvaluateStep(step, state)
    if not step or not state then
        return false
    end
    local completed = state.completedQuests or {}
    local active = state.activeQuests or {}
    local stype = step.type

    if stype == "pickup" then
        local allDone = true
        if step.substeps and #step.substeps > 0 then
            for _, sub in ipairs(step.substeps) do
                if sub.questId then
                    sub.done = (completed[sub.questId] == true) or (active[sub.questId] ~= nil)
                end
                if not sub.done then
                    allDone = false
                end
            end
            return allDone
        elseif step.questId then
            return (completed[step.questId] == true) or (active[step.questId] ~= nil)
        end
        return false

    elseif stype == "objective" then
        local allDone = true
        if step.substeps and #step.substeps > 0 then
            for _, sub in ipairs(step.substeps) do
                local qid = sub.questId or step.questId
                if qid then
                    if completed[qid] then
                        sub.done = true
                    elseif active[qid] then
                        local info = active[qid]
                        if info.isComplete then
                            sub.done = true
                        elseif sub.objectiveIndex and info.objectives and info.objectives[sub.objectiveIndex] then
                            sub.done = info.objectives[sub.objectiveIndex].finished == true
                        end
                    end
                end
                if not sub.done then
                    allDone = false
                end
            end
            return allDone
        elseif step.questId then
            return (completed[step.questId] == true) or (active[step.questId] and active[step.questId].isComplete == true)
        end
        return false

    elseif stype == "turnin" or stype == "dungeon_ready" then
        local allDone = true
        if step.substeps and #step.substeps > 0 then
            for _, sub in ipairs(step.substeps) do
                if sub.questId then
                    sub.done = (completed[sub.questId] == true)
                end
                if not sub.done then
                    allDone = false
                end
            end
            return allDone
        elseif step.questId then
            return completed[step.questId] == true
        end
        return false

    elseif stype == "travel" then
        if step.travelMode == "get_fp" and step.fpNodeId then
            local discovered = state.discoveredFPs and state.discoveredFPs[step.fpNodeId] == true
            if discovered then
                if step.substeps then
                    for _, sub in ipairs(step.substeps) do
                        sub.done = true
                    end
                end
                return true
            end
            return false
        end

        if step.travelMode == "hearthstone" then
            local usedHearth = (state.hearthCD and state.hearthCD > 0)
            local atTarget = false
            if step.mapId and state.mapId and step.mapId == state.mapId then
                atTarget = true
                if step.x and step.y and state.x and state.y then
                    atTarget = Dist2D(state.x, state.y, step.x, step.y) <= 20
                end
            end
            if usedHearth or atTarget then
                if step.substeps then
                    for _, sub in ipairs(step.substeps) do
                        sub.done = true
                    end
                end
                return true
            end
            return false
        end

        if step.mapId and state.mapId and step.mapId == state.mapId then
            local closeEnough = true
            if not step.completeOnZoneEnter and step.x and step.y and state.x and state.y then
                closeEnough = Dist2D(state.x, state.y, step.x, step.y) <= 12
            end
            if closeEnough then
                if step.substeps then
                    for _, sub in ipairs(step.substeps) do
                        sub.done = true
                    end
                end
                return true
            end
        end
        return false

    elseif stype == "grind" then
        local targetLvl = step.targetLevel
        local targetXP = step.targetXP or 0
        local done = false
        if targetLvl then
            if (state.level or 1) > targetLvl then
                done = true
            elseif (state.level or 1) == targetLvl and (state.xp or 0) >= targetXP then
                done = true
            end
        end
        if done and step.substeps then
            for _, sub in ipairs(step.substeps) do
                sub.done = true
            end
        end
        return done
    end

    return false
end

function StepTracker:SetRoute(route, state)
    self.activeRoute = route
    self.currentStepIndex = 1
    self.skippedStepIds = {}
    if state then
        self.lastState = state
    end

    -- Auto-skip any leading steps that are already satisfied
    if route and route.steps and #route.steps > 0 then
        local st = state or self.lastState
        if st then
            while self.currentStepIndex <= #route.steps do
                local step = route.steps[self.currentStepIndex]
                if EvaluateStep(step, st) then
                    self.currentStepIndex = self.currentStepIndex + 1
                else
                    break
                end
            end
        end
    end

    FireEvent("ROUTE_UPDATED", self.activeRoute)
    local step, idx, total = self:GetCurrentStep()
    FireEvent("STEP_UPDATED", step, idx, total)
end

function StepTracker:GetRoute()
    return self.activeRoute
end

function StepTracker:GetCurrentStep()
    if not self.activeRoute or not self.activeRoute.steps then
        return nil, 0, 0
    end
    local steps = self.activeRoute.steps
    local total = #steps
    if total == 0 or self.currentStepIndex > total then
        return nil, self.currentStepIndex, total
    end
    return steps[self.currentStepIndex], self.currentStepIndex, total
end

function StepTracker:GetUpcomingSteps(n)
    n = n or 5
    local out = {}
    if not self.activeRoute or not self.activeRoute.steps then
        return out
    end
    local steps = self.activeRoute.steps
    local startIdx = self.currentStepIndex + 1
    local endIdx = math.min(#steps, startIdx + n - 1)
    for i = startIdx, endIdx do
        table_insert(out, steps[i])
    end
    return out
end

function StepTracker:GetGoalSummaries()
    local summaries = {}
    local gp = self.activeRoute and self.activeRoute.goalProgress
    if not gp then
        return summaries
    end
    for key, info in pairs(gp) do
        local gKey = info.key or key
        summaries[gKey] = {
            key = gKey,
            name = info.name or gKey,
            category = info.category or "dungeon",
            targetLevel = info.targetLevel or 1,
            readyCount = info.readyCount or 0,
            totalCount = info.totalCount or 0,
            missingPrereqs = info.missingPrereqs or {},
            readyQuests = info.readyQuests or {},
            isReady = info.isReady == true,
        }
    end
    return summaries
end

function StepTracker:IsQuestOnRoute(questId)
    if not questId or not self.activeRoute or not self.activeRoute.steps then
        return false
    end
    for _, step in ipairs(self.activeRoute.steps) do
        if step.questId == questId then
            return true
        end
        if step.substeps then
            for _, sub in ipairs(step.substeps) do
                if sub.questId == questId then
                    return true
                end
            end
        end
    end
    return false
end

function StepTracker:EvaluateProgress(overrideState)
    if not self.activeRoute or not self.activeRoute.steps then
        return false
    end
    local state = GetSnapshot(overrideState)
    self.lastState = state

    local steps = self.activeRoute.steps
    local total = #steps
    if total == 0 then
        return false
    end

    local prevIdx = self.currentStepIndex
    local advanced = false

    while self.currentStepIndex <= total do
        local step = steps[self.currentStepIndex]
        if self.skippedStepIds[step.id] or EvaluateStep(step, state) then
            self.currentStepIndex = self.currentStepIndex + 1
            advanced = true
        else
            break
        end
    end

    if self.currentStepIndex > total then
        -- Completed all steps in current route; replan for next segment
        self:ForceReplan(false, state)
        return true
    end

    -- Always fire STEP_UPDATED so UI refreshes substep checkmarks even if step index stayed same
    local curStep, idx, tot = self:GetCurrentStep()
    FireEvent("STEP_UPDATED", curStep, idx, tot)
    return advanced or (prevIdx ~= self.currentStepIndex)
end

function StepTracker:SkipCurrentStep(overrideState)
    local step = self:GetCurrentStep()
    if not step then
        return false
    end

    local db = EnsureCharDB()
    local recordedQuest = false
    local entry = { questIds = {}, stepId = nil }
    local seen = {}

    if step.questId then
        db.skippedQuests[step.questId] = true
        if not seen[step.questId] then
            seen[step.questId] = true
            table_insert(entry.questIds, step.questId)
        end
        recordedQuest = true
    end
    if step.substeps then
        for _, sub in ipairs(step.substeps) do
            if sub.questId then
                db.skippedQuests[sub.questId] = true
                if not seen[sub.questId] then
                    seen[sub.questId] = true
                    table_insert(entry.questIds, sub.questId)
                end
                recordedQuest = true
            end
        end
    end

    if recordedQuest then
        table_insert(self.skipHistory, entry)
        -- Replan synchronously so UI and headless tests immediately see the new route
        self:ForceReplan(true, overrideState)
    else
        -- Non-quest step (e.g. travel or grind): advance past it
        self.skippedStepIds[step.id] = true
        entry.stepId = step.id
        table_insert(self.skipHistory, entry)
        self.currentStepIndex = self.currentStepIndex + 1
        local nextStep, idx, total = self:GetCurrentStep()
        if not nextStep then
            self:ForceReplan(true, overrideState)
        else
            FireEvent("STEP_UPDATED", nextStep, idx, total)
        end
    end

    return true
end

function StepTracker:GetSkippedCount()
    local db = EnsureCharDB()
    local count = 0
    if db.skippedQuests then
        for _, v in pairs(db.skippedQuests) do
            if v then
                count = count + 1
            end
        end
    end
    if self.skippedStepIds then
        for _, v in pairs(self.skippedStepIds) do
            if v then
                count = count + 1
            end
        end
    end
    return count
end

function StepTracker:UnskipLastStep(overrideState)
    local db = EnsureCharDB()
    if self.skipHistory and #self.skipHistory > 0 then
        local entry = table.remove(self.skipHistory)
        if entry.questIds then
            for _, qid in ipairs(entry.questIds) do
                db.skippedQuests[qid] = nil
            end
        end
        if entry.stepId then
            self.skippedStepIds[entry.stepId] = nil
        end
        self:ForceReplan(true, overrideState)
        return true
    end

    -- Fallback for persisted skips from a previous session (after /reload)
    local keys = {}
    if db.skippedQuests then
        for qid, v in pairs(db.skippedQuests) do
            if v then
                table_insert(keys, qid)
            end
        end
    end
    if #keys > 0 then
        table_sort(keys)
        db.skippedQuests[keys[#keys]] = nil
        self:ForceReplan(true, overrideState)
        return true
    end

    if self.skippedStepIds and next(self.skippedStepIds) ~= nil then
        self.skippedStepIds = {}
        self:ForceReplan(true, overrideState)
        return true
    end

    return false
end

function StepTracker:ClearSkippedQuests(overrideState)
    local db = EnsureCharDB()
    db.skippedQuests = {}
    self.skippedStepIds = {}
    self.skipHistory = {}
    self:ForceReplan(true, overrideState)
    return true
end

function StepTracker:ForceReplan(useSync, overrideState, overridePinned, overrideConstraints)
    if not ns.RoutePlanner then
        return nil
    end

    local db = EnsureCharDB()
    local state = GetSnapshot(overrideState)
    self.lastState = state

    local pinnedGoals = overridePinned or db.pinnedGoals or {}
    local baseConstraints = overrideConstraints or db.constraints or {}
    local constraints = {}
    for k, v in pairs(baseConstraints) do
        constraints[k] = v
    end
    -- Merge persisted skippedQuests
    local skipped = {}
    if db.skippedQuests then
        for qid, v in pairs(db.skippedQuests) do
            if v then skipped[qid] = true end
        end
    end
    if baseConstraints.skippedQuests then
        for qid, v in pairs(baseConstraints.skippedQuests) do
            if v then skipped[qid] = true end
        end
    end
    constraints.skippedQuests = skipped

    if useSync or not (C_Timer and C_Timer.After) then
        self.isPlanning = false
        local route = ns.RoutePlanner:PlanSync(state, pinnedGoals, constraints)
        self:SetRoute(route, state)
        return route
    end

    self.isPlanning = true
    ns.RoutePlanner:PlanAsync(state, pinnedGoals, constraints, function(route)
        self.isPlanning = false
        self:SetRoute(route, state)
    end)
    return nil
end

-- Event dispatcher for in-game WoW events
function StepTracker:OnEvent(event, ...)
    if event == "PLAYER_ENTERING_WORLD" then
        self:ForceReplan(false)
    elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
        local unit, _, spellID = ...
        if unit == "player" and spellID and HEARTH_SPELLS[spellID] then
            if C_Timer and C_Timer.After then
                if not self._hearthReplanPending then
                    self._hearthReplanPending = true
                    C_Timer.After(0.4, function()
                        StepTracker._hearthReplanPending = false
                        StepTracker:ForceReplan(false)
                    end)
                end
            else
                self:ForceReplan(false)
            end
        end
    elseif event == "BAG_UPDATE_COOLDOWN" or event == "SPELL_UPDATE_COOLDOWN" then
        local curStep = self:GetCurrentStep()
        if curStep and curStep.type == "travel" and curStep.travelMode == "hearthstone" then
            local state = GetSnapshot()
            if state.hearthCD and state.hearthCD > 0 then
                self:ForceReplan(false, state)
            end
        end
    elseif event == "PLAYER_LEVEL_UP" or event == "QUEST_TURNED_IN" then
        -- Level up or turn-in may unlock new quests/prereqs; evaluate and replan if needed
        local state = GetSnapshot()
        if not self.activeRoute then
            self:ForceReplan(false, state)
        else
            self:EvaluateProgress(state)
            -- Refresh goal progress & potential newly unlocked follow-ups
            self:ForceReplan(false, state)
        end
    elseif event == "ZONE_CHANGED" or event == "ZONE_CHANGED_INDOORS" or event == "ZONE_CHANGED_NEW_AREA" then
        local state = GetSnapshot()
        if not self.activeRoute then
            self:ForceReplan(false, state)
        else
            local curStep = self:GetCurrentStep()
            if curStep and curStep.type == "travel" and curStep.travelMode == "hearthstone"
                and ((state.hearthCD and state.hearthCD > 0) or EvaluateStep(curStep, state)) then
                self:ForceReplan(false, state)
            else
                self:EvaluateProgress(state)
            end
        end
    elseif event == "TAXIMAP_OPENED" then
        if self.activeRoute then
            self:EvaluateProgress()
        end
    elseif event == "QUEST_ACCEPTED" or event == "QUEST_LOG_UPDATE" or event == "PLAYER_XP_UPDATE" then
        if not self.activeRoute then
            self:ForceReplan(false)
        else
            self:EvaluateProgress()
        end
    end
end

function StepTracker:Init()
    if self.initialized then
        return
    end
    self.initialized = true
    EnsureCharDB()

    if CreateFrame then
        local frame = CreateFrame("Frame", "FreeXPStepTrackerEventFrame")
        for _, ev in ipairs(TRACKED_EVENTS) do
            pcall(frame.RegisterEvent, frame, ev)
        end
        frame:SetScript("OnEvent", function(_, event, ...)
            StepTracker:OnEvent(event, ...)
        end)
        self.eventFrame = frame
    end

    if C_Timer and C_Timer.NewTicker then
        self.travelTicker = C_Timer.NewTicker(0.5, function()
            if StepTracker.isPlanning or not StepTracker.activeRoute then
                return
            end
            local curStep = StepTracker:GetCurrentStep()
            if curStep and curStep.type == "travel" and curStep.travelMode ~= "get_fp" then
                local state = GetSnapshot()
                if curStep.travelMode == "hearthstone" and state.hearthCD and state.hearthCD > 0 then
                    StepTracker:ForceReplan(false, state)
                elseif EvaluateStep(curStep, state) then
                    StepTracker:EvaluateProgress(state)
                end
            end
        end)
    end

    -- Listen to core initialization and reset/replan requests
    if ns.RegisterCallback then
        ns:RegisterCallback("ADDON_READY", function()
            StepTracker:ForceReplan(false)
        end)
        ns:RegisterCallback("FP_DISCOVERED", function()
            StepTracker:ForceReplan(false)
        end)
        ns:RegisterCallback("ROUTE_REPLAN_REQUESTED", function(reason)
            if reason == "reset" then
                StepTracker.skippedStepIds = {}
                StepTracker.skipHistory = {}
            end
            StepTracker:ForceReplan(false)
        end)
    end
end

-- Auto-initialize when loaded inside WoW
if CreateFrame then
    StepTracker:Init()
end

return StepTracker
