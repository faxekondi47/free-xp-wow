-- FreeXP/Engine/RoutePlanner.lua
-- Dynamic two-level leveling route planner (Macro Hub Optimizer + Micro TSP Step Generator)
-- Supports 1-60 drop-in anywhere, Forever XP modifiers, Goal DAG prioritization, and coroutine async planning.

local addonName, ns = ...
ns = ns or {}
ns.Engine = ns.Engine or {}

local RoutePlanner = {}
ns.RoutePlanner = RoutePlanner
ns.Engine.RoutePlanner = RoutePlanner

local math_sqrt = math.sqrt
local math_max = math.max
local math_min = math.min
local math_floor = math.floor
local math_abs = math.abs
local math_huge = math.huge
local string_lower = string.lower
local string_format = string.format
local table_insert = table.insert
local table_sort = table.sort

local MAX_MACRO_ITERATIONS = 16
local MAX_TOTAL_STEPS = 56
local MAX_GOAL_STEPS = 80
local ASYNC_BUDGET_MS = 4.0

-- Common zone abbreviation aliases for avoidZones matching
local ZONE_ALIASES = {
    stv = { "stranglethorn", "stranglethorn vale", "booty bay", "grom'gol", "nesingwary", "stv" },
    wpl = { "western plaguelands", "wpl" },
    epl = { "eastern plaguelands", "epl" },
    tanaris = { "tanaris", "gadgetzan" },
    hinterlands = { "hinterlands", "the hinterlands" },
    barrens = { "barrens", "the barrens", "crossroads" },
    riverglades = { "riverglades", "the riverglades" },
    hyjal = { "hyjal", "mount hyjal" },
    zephras = { "zephras", "zephras isle" },
    shendralas = { "shen'dralas", "shendralas" },
}

local function CopySet(tbl)
    local out = {}
    if tbl then
        for k, v in pairs(tbl) do
            if v then
                out[k] = v
            end
        end
    end
    return out
end

local function Dist2D(x1, y1, x2, y2)
    local dx = (x2 or 50) - (x1 or 50)
    local dy = (y2 or 50) - (y1 or 50)
    return math_sqrt(dx * dx + dy * dy)
end

local function GetQuestObjectiveMapId(q, fallbackMapId)
    if q and q.objectives and q.objectives[1] and q.objectives[1].mapId then
        return q.objectives[1].mapId
    end
    return (q and q.zoneMapId) or fallbackMapId
end

local function GetQuestTurninMapId(q, fallbackMapId)
    if q and q.turnin and q.turnin.mapId then
        return q.turnin.mapId
    end
    if q and q.pickup and q.pickup.mapId then
        return q.pickup.mapId
    end
    return (q and q.zoneMapId) or fallbackMapId
end

local function GetZoneNameByMapId(mapId, hubsDB, fallback)
    if mapId and hubsDB then
        for _, h in pairs(hubsDB) do
            if h.zoneMapId == mapId and h.zone and h.zone ~= "" then
                return h.zone
            end
        end
    end
    if mapId and C_Map and C_Map.GetMapInfo then
        local info = C_Map.GetMapInfo(mapId)
        if info and info.name and info.name ~= "" then
            return info.name
        end
    end
    return fallback or ""
end

local function GetActiveRemainingRatio(activeInfo)
    if not activeInfo or not activeInfo.objectives or #activeInfo.objectives == 0 then
        return 1.0
    end
    local totalReq = 0
    local totalRem = 0
    for _, obj in ipairs(activeInfo.objectives) do
        local req = (type(obj.required) == "number" and obj.required > 0) and obj.required or 1
        local ful = (type(obj.fulfilled) == "number" and obj.fulfilled >= 0) and obj.fulfilled or 0
        if obj.finished == true then
            ful = req
        end
        totalReq = totalReq + req
        totalRem = totalRem + math_max(0, req - ful)
    end
    if totalReq <= 0 then
        return 1.0
    end
    return math_max(0.15, totalRem / totalReq)
end

-- Safe XPModel wrappers with Forever-accurate fallbacks
local function GetXPToNextLevel(lvl)
    if ns.XPModel and ns.XPModel.GetXPToNextLevel then
        return ns.XPModel:GetXPToNextLevel(lvl)
    end
    return math_max(400, (lvl or 1) * 1800)
end

local function GetQuestEffectiveXP(quest, playerLevel, state)
    if not quest then
        return 0
    end
    if ns.XPModel then
        if ns.XPModel.GetQuestEffectiveXP then
            return ns.XPModel:GetQuestEffectiveXP(quest, playerLevel, state)
        elseif ns.XPModel.GetEffectiveQuestXP then
            return ns.XPModel:GetEffectiveQuestXP(quest, playerLevel, state)
        end
    end
    local baseXP = quest.xp or 0
    if quest.isDungeon then
        baseXP = baseXP * 2.375
    end
    local qLvl = quest.level or playerLevel or 1
    if (playerLevel or 1) >= 60 then
        return 0
    end
    local diff = (playerLevel or 1) - qLvl
    if diff <= 5 then
        return math_floor(baseXP)
    end
    local mult = math_max(0.10, 1.0 - (diff - 5) * 0.20)
    return math_floor(baseXP * mult)
end

-- Level-appropriateness weight: prefer yellow/green quests over orange/red quests
local function GetQuestLevelFactor(quest, playerLevel)
    if not quest then
        return 1.0
    end
    local qLvl = quest.level or playerLevel or 1
    local diff = qLvl - (playerLevel or 1)
    if diff <= 1 then
        return 1.0
    elseif diff == 2 then
        return 0.85
    elseif diff == 3 then
        return 0.55
    else
        return 0.30
    end
end

local function GetKillXPMultiplier(state)
    if ns.XPModel and ns.XPModel.GetKillXPMultiplier then
        return ns.XPModel:GetKillXPMultiplier(state)
    end
    local mult = 1.0
    if state and (state.restedXP or 0) > 0 then
        mult = mult * 2.0
    end
    local buffs = state and state.buffs
    if buffs then
        if buffs.wellFed then
            mult = mult * 1.05
        end
        local stacks = buffs.sleepingBagStacks or 0
        if stacks > 0 then
            mult = mult * (1.0 + math_min(3, stacks) * 0.01)
        end
    end
    return mult
end

local function EstimateObjectiveKillXP(quest, state)
    if not quest then
        return 0
    end
    if ns.XPModel and ns.XPModel.EstimateObjectiveKillXP then
        return ns.XPModel:EstimateObjectiveKillXP(quest, state)
    end
    local total = 0
    local pLvl = (state and state.level) or 1
    local mult = GetKillXPMultiplier(state)
    if quest.objectives then
        for _, obj in ipairs(quest.objectives) do
            if obj.type == "kill" or obj.type == "collect" then
                local count = obj.count or 6
                local mobLvl = obj.mobLevel or quest.level or pLvl
                if ns.XPModel and ns.XPModel.GetMobKillXP then
                    total = total + ns.XPModel:GetMobKillXP(pLvl, mobLvl, {
                        isDungeon = quest.isDungeon,
                        rested = (state and (state.restedXP or 0) > 0),
                        wellFed = state and state.buffs and state.buffs.wellFed,
                        sleepingBagStacks = state and state.buffs and state.buffs.sleepingBagStacks or 0,
                    }) * count
                else
                    local base = (pLvl * 5) + 45
                    if mobLvl < pLvl then
                        local delta = pLvl - mobLvl
                        if delta >= 7 then
                            base = 0
                        else
                            base = base * math_max(0.15, 1.0 - delta * 0.14)
                        end
                    end
                    if quest.isDungeon then
                        base = base * 0.60
                    end
                    total = total + math_floor(base * mult * count)
                end
            end
        end
    end
    return math_floor(total)
end

local function FormatBuffSummary(state)
    local parts = {}
    if state and (state.restedXP or 0) > 0 then
        table_insert(parts, "Rested 2x")
    end
    local buffs = state and state.buffs
    if buffs then
        if buffs.wellFed then
            table_insert(parts, "Well Fed +5%")
        end
        local stacks = buffs.sleepingBagStacks or 0
        if stacks > 0 then
            table_insert(parts, string_format("Sleeping Bag +%d%%", math_min(3, stacks)))
        end
    end
    if #parts == 0 then
        return nil
    end
    return table.concat(parts, ", ")
end

local function BuildAvoidZoneMatchers(avoidZones)
    local matchers = {}
    if not avoidZones then
        return matchers
    end
    local function addEntry(raw)
        local key = string_lower(tostring(raw))
        matchers[key] = true
        local aliases = ZONE_ALIASES[key]
        if aliases then
            for _, a in ipairs(aliases) do
                matchers[a] = true
            end
        end
    end
    for k, v in pairs(avoidZones) do
        if type(k) == "string" and v then
            addEntry(k)
        elseif type(k) == "number" then
            if type(v) == "boolean" and v then
                addEntry(k)
            elseif type(v) == "string" or type(v) == "number" then
                addEntry(v)
            end
        end
    end
    return matchers
end

local function IsZoneAvoided(zoneName, hubId, mapId, avoidMatchers)
    if not avoidMatchers or next(avoidMatchers) == nil then
        return false
    end
    if mapId and avoidMatchers[string_lower(tostring(mapId))] then
        return true
    end
    local zLower = zoneName and string_lower(zoneName) or ""
    local hLower = hubId and string_lower(hubId) or ""
    for pattern in pairs(avoidMatchers) do
        if zLower ~= "" and (zLower == pattern or zLower:find(pattern, 1, true)) then
            return true
        end
        if hLower ~= "" and (hLower == pattern or hLower:find(pattern, 1, true)) then
            return true
        end
    end
    return false
end

local function IsFactionAllowed(entityFaction, playerFaction)
    if not entityFaction or entityFaction == "B" or entityFaction == "Both" or entityFaction == "" then
        return true
    end
    if not playerFaction or playerFaction == "" then
        return true
    end
    return entityFaction == playerFaction
end

local function ArePrereqsCompleted(quest, completedSet, state, activeSet)
    local questsDB = (ns.Data and ns.Data.Quests) or {}
    if quest.prereqs and #quest.prereqs > 0 then
        for _, pid in ipairs(quest.prereqs) do
            if not completedSet[pid] then
                local pq = questsDB[pid]
                -- Ignore prereqs that belong to the opposite faction/race/class
                if not pq or (ns.GoalResolver and ns.GoalResolver:IsQuestEligibleForCharacter(pq, state)) then
                    return false
                end
            end
        end
    end
    if quest.prereqsAny and #quest.prereqsAny > 0 then
        local anyEligible = false
        local anyDone = false
        for _, pid in ipairs(quest.prereqsAny) do
            if completedSet[pid] then
                anyDone = true
                break
            end
            local pq = questsDB[pid]
            if not pq or (ns.GoalResolver and ns.GoalResolver:IsQuestEligibleForCharacter(pq, state)) then
                anyEligible = true
            end
        end
        if anyEligible and not anyDone then
            return false
        end
    end
    if quest.exclusiveTo then
        for _, exId in ipairs(quest.exclusiveTo) do
            if completedSet[exId] or (activeSet and activeSet[exId] ~= nil) then
                return false
            end
        end
    end
    if quest.nextQuestInChain then
        if completedSet[quest.nextQuestInChain] or (activeSet and activeSet[quest.nextQuestInChain] ~= nil) then
            return false
        end
    end
    return true
end

local function IsQuestAllowedByConstraints(quest, state, constraints, skippedSet, avoidMatchers)
    if not quest then
        return false
    end
    if skippedSet[quest.id] then
        return false
    end
    if ns.GoalResolver and not ns.GoalResolver:IsQuestEligibleForCharacter(quest, state) then
        return false
    elseif not IsFactionAllowed(quest.faction, state.faction) then
        return false
    end
    if constraints.soloOnly then
        if quest.isGroup or quest.isElite or quest.isDungeon then
            return false
        end
    end
    if constraints.hardcoreSafe and quest.isHardcoreRisky then
        return false
    end
    if constraints.includeDungeons == false and quest.isDungeon then
        return false
    end
    if quest.zoneMapId and IsZoneAvoided(quest.zone, quest.hubId, quest.zoneMapId, avoidMatchers) then
        return false
    end
    return true
end

-- Nearest-neighbor + 2-opt TSP refinement over objective nodes
local function OptimizeObjectiveTour(nodes, startX, startY)
    local n = #nodes
    if n <= 1 then
        return nodes
    end

    -- 1. Nearest-neighbor initial tour
    local remaining = {}
    for i = 1, n do
        remaining[i] = nodes[i]
    end
    local tour = {}
    local curX, curY = startX or 50, startY or 50

    while #remaining > 0 do
        local bestIdx = 1
        local bestDist = math_huge
        for i = 1, #remaining do
            local node = remaining[i]
            local d = Dist2D(curX, curY, node.x, node.y)
            -- Slight tie-breaker for same questId or goal-required quests
            if node.goalKey then
                d = d * 0.92
            end
            if d < bestDist then
                bestDist = d
                bestIdx = i
            end
        end
        local chosen = table.remove(remaining, bestIdx)
        table_insert(tour, chosen)
        curX, curY = chosen.x or curX, chosen.y or curY
    end

    -- 2. 2-opt local refinement to untangle crossings
    if n >= 3 then
        local improved = true
        local passes = 0
        while improved and passes < 12 do
            improved = false
            passes = passes + 1
            for i = 1, n - 1 do
                for j = i + 1, n do
                    local prevX = (i == 1) and (startX or 50) or (tour[i - 1].x or 50)
                    local prevY = (i == 1) and (startY or 50) or (tour[i - 1].y or 50)
                    local a = tour[i]
                    local b = tour[j]
                    local nextNode = tour[j + 1]

                    local curCost = Dist2D(prevX, prevY, a.x, a.y)
                    local newCost = Dist2D(prevX, prevY, b.x, b.y)
                    if nextNode then
                        curCost = curCost + Dist2D(b.x, b.y, nextNode.x, nextNode.y)
                        newCost = newCost + Dist2D(a.x, a.y, nextNode.x, nextNode.y)
                    end

                    if newCost + 0.01 < curCost then
                        -- Reverse segment [i..j]
                        local left, right = i, j
                        while left < right do
                            tour[left], tour[right] = tour[right], tour[left]
                            left = left + 1
                            right = right - 1
                        end
                        improved = true
                    end
                end
            end
        end
    end

    return tour
end

-- Helper to advance simulated XP/level
local function AdvanceSimXP(simState, gainedXP)
    if not gainedXP or gainedXP <= 0 or simState.level >= 60 then
        return
    end
    simState.xp = (simState.xp or 0) + gainedXP
    local xpMax = GetXPToNextLevel(simState.level)
    while simState.level < 60 and simState.xp >= xpMax do
        simState.xp = simState.xp - xpMax
        simState.level = simState.level + 1
        xpMax = GetXPToNextLevel(simState.level)
    end
    simState.xpMax = xpMax
end

local function MakeTravelModeLabel(mode)
    if mode == "fp" then return "Fly"
    elseif mode == "boat" then return "Take Boat"
    elseif mode == "zeppelin" then return "Take Zeppelin"
    elseif mode == "skyboat" then return "Take Skyboat"
    elseif mode == "hearthstone" then return "Use Hearthstone"
    elseif mode == "portal" then return "Take Portal"
    elseif mode == "ride" then return "Ride"
    else return "Travel"
    end
end

-- Build a grind filler step from ns.Data.GrindSpots
local function SelectBestGrindSpot(simState, constraints, avoidMatchers, curMapId, curX, curY)
    local spots = ns.Data and ns.Data.GrindSpots
    if not spots or #spots == 0 then
        return nil
    end

    local pLvl = simState.level or 1
    local bestSpot = nil
    local bestScore = -1
    local bestTravel = 0

    for _, spot in ipairs(spots) do
        local ok = IsFactionAllowed(spot.faction, simState.faction)
        if ok and constraints.hardcoreSafe and spot.isHardcoreSafe == false then
            ok = false
        end
        if ok and IsZoneAvoided(spot.zone, spot.id, spot.mapId, avoidMatchers) then
            ok = false
        end
        if ok then
            local minL = spot.minLevel or 1
            local maxL = spot.maxLevel or 60
            local mobLvl = spot.mobLevel or math_floor((minL + maxL) / 2)
            -- Respect Forever's green-mob penalty: strongly prefer mobLevel >= pLvl - 1 and <= pLvl + 3
            if pLvl >= minL - 2 and pLvl <= maxL + 2 and mobLvl <= pLvl + 4 and mobLvl >= pLvl - 4 then
                local travelSec = 120
                if ns.TravelGraph then
                    travelSec = ns.TravelGraph:EstimateTravelTime(curMapId, curX, curY, spot.mapId, spot.x, spot.y, simState)
                end
                local baseXPH = spot.xpPerHourBase or (12000 + pLvl * 600)
                local mult = GetKillXPMultiplier(simState)
                -- Forever green-mob penalty discount
                local greenFactor = 1.0
                if mobLvl < pLvl then
                    greenFactor = math_max(0.25, 1.0 - (pLvl - mobLvl) * 0.16)
                elseif mobLvl > pLvl + 2 then
                    greenFactor = 0.75
                end
                local effXPH = baseXPH * mult * greenFactor
                local score = effXPH / (1.0 + travelSec / 600.0)
                if score > bestScore then
                    bestScore = score
                    bestSpot = spot
                    bestTravel = travelSec
                end
            end
        end
    end

    return bestSpot, bestTravel, bestScore
end

-- Core planner coroutine body
local function PlanCore(state, pinnedGoals, constraints, yieldFn)
    state = state or {}
    pinnedGoals = pinnedGoals or {}
    constraints = constraints or {}

    local questsDB = (ns.Data and ns.Data.Quests) or {}
    local hubsDB = (ns.Data and ns.Data.Hubs) or {}
    local goalsDB = (ns.Data and ns.Data.DungeonGoals) or {}

    local skippedSet = CopySet(constraints.skippedQuests)
    local avoidMatchers = BuildAvoidZoneMatchers(constraints.avoidZones)
    local avoidMapIds = nil
    if next(avoidMatchers) ~= nil then
        avoidMapIds = {}
        for pattern in pairs(avoidMatchers) do
            local num = tonumber(pattern)
            if num then
                avoidMapIds[num] = true
            end
        end
        for hubId, hub in pairs(hubsDB) do
            if hub.zoneMapId and IsZoneAvoided(hub.zone, hubId, hub.zoneMapId, avoidMatchers) then
                avoidMapIds[hub.zoneMapId] = true
            end
        end
    end

    -- 1. Resolve pinned goals via GoalResolver DAG
    local goalResult = { requiredQuests = {}, goalProgress = {} }
    if ns.GoalResolver then
        goalResult = ns.GoalResolver:Resolve(pinnedGoals, state)
    end
    local requiredQuests = goalResult.requiredQuests or {}
    local goalProgress = goalResult.goalProgress or {}

    if yieldFn then yieldFn() end

    -- Clone mutable simulation state for multi-hub lookahead
    local simState = {
        level = state.level or 1,
        xp = state.xp or 0,
        xpMax = state.xpMax or GetXPToNextLevel(state.level or 1),
        restedXP = state.restedXP or 0,
        restedRatio = state.restedRatio or ((state.xpMax and state.xpMax > 0) and ((state.restedXP or 0) / state.xpMax) or 0),
        faction = state.faction or "A",
        race = state.race,
        class = state.class,
        mountSpeed = state.mountSpeed or 1.0,
        hearthBindZone = state.hearthBindZone,
        hearthCD = state.hearthCD or 0,
        buffs = state.buffs or {},
        discoveredFPs = CopySet(state.discoveredFPs),
        assumeAllFPs = state.assumeAllFPs,
        avoidMapIds = avoidMapIds,
    }

    local simCompleted = CopySet(state.completedQuests)
    local simActive = {}
    if state.activeQuests then
        for qid, info in pairs(state.activeQuests) do
            simActive[qid] = info
        end
    end

    local curMapId = state.mapId
    local curX = state.x or 50
    local curY = state.y or 50

    local steps = {}
    local stepCounter = 0
    local totalEstXP = 0
    local totalEstTime = 0

    local function PushStep(step)
        stepCounter = stepCounter + 1
        step.id = step.id or ("step_" .. stepCounter)
        step.substeps = step.substeps or {}
        step.estXP = math_floor(step.estXP or 0)
        step.estTimeSec = math_floor(step.estTimeSec or 0)
        totalEstXP = totalEstXP + step.estXP
        totalEstTime = totalEstTime + step.estTimeSec
        table_insert(steps, step)
    end

    local buffStr = FormatBuffSummary(simState)

    local emittedDungeonReady = {}
    local function EmitReadyDungeons(progressMap)
        if constraints.soloOnly or constraints.includeDungeons == false or not progressMap then
            return
        end
        local keys = {}
        for goalKey in pairs(progressMap) do
            table_insert(keys, goalKey)
        end
        table_sort(keys)
        for _, goalKey in ipairs(keys) do
            local prog = progressMap[goalKey]
            local goal = goalsDB[goalKey]
            if not emittedDungeonReady[goalKey] and prog and prog.isReady and prog.category == "dungeon" and goal and simState.level >= (goal.minLevel or 1) then
                emittedDungeonReady[goalKey] = true
                local travelSec = 180
                if ns.TravelGraph and curMapId and goal.mapId then
                    travelSec = ns.TravelGraph:EstimateTravelTime(curMapId, curX, curY, goal.mapId, goal.x, goal.y, simState)
                end
                local dungeonXP = 0
                local substeps = {}
                for _, qid in ipairs(prog.readyQuests or {}) do
                    local q = questsDB[qid]
                    if q and not simCompleted[qid] then
                        dungeonXP = dungeonXP + GetQuestEffectiveXP(q, simState.level, simState)
                        table_insert(substeps, {
                            text = "Complete: " .. (q.name or ("Quest " .. tostring(qid))),
                            done = false,
                            questId = qid,
                            objectiveIndex = 0,
                        })
                    end
                end
                PushStep({
                    type = "dungeon_ready",
                    title = (prog.name or goalKey) .. " — READY TO RUN!",
                    subtitle = string_format("%d/%d quests ready (2.375x Forever dungeon quest XP)", prog.readyCount, prog.totalCount),
                    questId = prog.readyQuests and prog.readyQuests[1] or nil,
                    npcName = nil,
                    itemUse = nil,
                    mapId = goal.mapId,
                    x = goal.x or 50,
                    y = goal.y or 50,
                    estXP = dungeonXP,
                    estTimeSec = travelSec + 1800,
                    goalKey = goalKey,
                    reason = string_format("All %d quests for %s are ready! Forever dungeon quests pay 2.375x XP.", prog.totalCount, prog.name or goalKey),
                    substeps = substeps,
                })
            end
        end
    end

    -- 2. Emit "dungeon_ready" steps for any pinned dungeon goal that is already 100% prepped
    EmitReadyDungeons(goalProgress)

    -- Build candidate hub list (real hubs + synthetic hubs for any orphaned required goal quests)
    local visitedHubCount = {}

    local stepLimit = (next(requiredQuests) ~= nil) and MAX_GOAL_STEPS or MAX_TOTAL_STEPS

    for _ = 1, MAX_MACRO_ITERATIONS do
        if #steps >= stepLimit then
            break
        end
        if yieldFn then yieldFn() end

        -- Gather candidate hubs
        local candidates = {}
        local coveredQuests = {}

        -- Straight-to-Dungeon mode: when enabled and at least one pinned goal quest/prereq
        -- is currently actionable, skip unrelated open-world quests until all pinned goals are ready.
        local straightModeActive = false
        if constraints.straightToDungeon == true then
            for qid in pairs(requiredQuests) do
                if not simCompleted[qid] then
                    local rq = questsDB[qid]
                    if rq and IsQuestAllowedByConstraints(rq, simState, constraints, skippedSet, avoidMatchers) then
                        local isAct = simActive[qid] ~= nil
                        local isActComplete = isAct and (simActive[qid].isComplete == true)
                        local qMin = rq.minLevel or 1
                        if not (rq.isDungeon and isAct and not isActComplete)
                            and (isAct or (simState.level >= qMin and ArePrereqsCompleted(rq, simCompleted, simState, simActive))) then
                            straightModeActive = true
                            break
                        end
                    end
                end
            end
        end

        -- Map active quests whose objective or turn-in is in a different zone than their home hub
        -- to the nearest eligible hub in the target zone so they are routed with real travel cost.
        local foreignActiveByHub = {}
        local activeIds = {}
        for qid in pairs(simActive) do
            table_insert(activeIds, qid)
        end
        table_sort(activeIds)
        for _, qid in ipairs(activeIds) do
            local q = questsDB[qid]
            if q and not simCompleted[qid] and IsQuestAllowedByConstraints(q, simState, constraints, skippedSet, avoidMatchers)
                and (not straightModeActive or requiredQuests[qid] ~= nil) then
                local info = simActive[qid]
                local isActComplete = info and (info.isComplete == true)
                local targetMapId, tx, ty = nil, 50, 50
                if isActComplete then
                    local tLoc = q.turnin or q.pickup or {}
                    targetMapId = GetQuestTurninMapId(q, q.zoneMapId)
                    tx, ty = tLoc.x or 50, tLoc.y or 50
                elseif not q.isDungeon then
                    local oLoc = (q.objectives and q.objectives[1]) or {}
                    targetMapId = GetQuestObjectiveMapId(q, q.zoneMapId)
                    tx, ty = oLoc.x or 50, oLoc.y or 50
                end
                if targetMapId then
                    local homeHub = q.hubId and hubsDB[q.hubId]
                    local homeValid = homeHub and (homeHub.zoneMapId == targetMapId)
                        and ((visitedHubCount[q.hubId] or 0) < 2)
                        and IsFactionAllowed(homeHub.faction, simState.faction)
                        and not IsZoneAvoided(homeHub.zone, q.hubId, homeHub.zoneMapId, avoidMatchers)
                        and not (constraints.hardcoreSafe and homeHub.isPvPZone)
                    if not homeValid then
                        local bestHubId, bestDist = nil, math_huge
                        for hid, h in pairs(hubsDB) do
                            if h.zoneMapId == targetMapId
                                and ((visitedHubCount[hid] or 0) < 2)
                                and IsFactionAllowed(h.faction, simState.faction)
                                and not IsZoneAvoided(h.zone, hid, h.zoneMapId, avoidMatchers)
                                and not (constraints.hardcoreSafe and h.isPvPZone) then
                                local d = Dist2D(tx, ty, h.x, h.y)
                                if d < bestDist or (d == bestDist and (not bestHubId or hid < bestHubId)) then
                                    bestDist = d
                                    bestHubId = hid
                                end
                            end
                        end
                        if bestHubId then
                            foreignActiveByHub[bestHubId] = foreignActiveByHub[bestHubId] or {}
                            table_insert(foreignActiveByHub[bestHubId], qid)
                        end
                    end
                end
            end
        end

        for hubId, hub in pairs(hubsDB) do
            local visits = visitedHubCount[hubId] or 0
            local ok = (visits < 2) and IsFactionAllowed(hub.faction, simState.faction)
            if ok and IsZoneAvoided(hub.zone, hubId, hub.zoneMapId, avoidMatchers) then
                ok = false
            end
            if ok and constraints.hardcoreSafe and hub.isPvPZone then
                ok = false
            end

            if ok then
                local pickups = {}
                local actives = {}
                local turnins = {}
                local hubQuestXP = 0
                local hubKillXP = 0
                local goalBonus = 0
                local activeBonus = 0
                local topGoalKey = nil
                local estPickupTime = 0
                local estActiveTime = 0

                local hubQuestList = {}
                local seenInHub = {}
                if hub.questIds then
                    for _, qid in ipairs(hub.questIds) do
                        if not seenInHub[qid] then
                            seenInHub[qid] = true
                            table_insert(hubQuestList, qid)
                        end
                    end
                end
                if foreignActiveByHub[hubId] then
                    for _, qid in ipairs(foreignActiveByHub[hubId]) do
                        if not seenInHub[qid] then
                            seenInHub[qid] = true
                            table_insert(hubQuestList, qid)
                        end
                    end
                end

                for _, qid in ipairs(hubQuestList) do
                    local q = questsDB[qid]
                    if q and not simCompleted[qid] and IsQuestAllowedByConstraints(q, simState, constraints, skippedSet, avoidMatchers)
                        and (not straightModeActive or requiredQuests[qid] ~= nil) then
                        local req = requiredQuests[qid]
                        local isAct = simActive[qid] ~= nil
                        local isActComplete = isAct and (simActive[qid].isComplete == true)
                        local qMin = q.minLevel or 1
                        local qLvl = q.level or simState.level

                        local levelOk = isAct or (simState.level >= qMin and qLvl <= simState.level + 3 and simState.level <= qLvl + 10)
                        -- Allow pinned goal prereqs & dungeon pickups as long as minLevel is met (so ZF pre-quests always route!)
                        if req and simState.level >= qMin and (q.isDungeon or qLvl <= simState.level + 6) then
                            levelOk = true
                        end

                        if levelOk then
                            local addedAction = false
                            local lvlFactor = q.isDungeon and 1.0 or GetQuestLevelFactor(q, simState.level)

                            if isActComplete then
                                local turninMapId = GetQuestTurninMapId(q, hub.zoneMapId)
                                if turninMapId == hub.zoneMapId then
                                    table_insert(turnins, q)
                                    coveredQuests[qid] = true
                                    addedAction = true
                                    hubQuestXP = hubQuestXP + GetQuestEffectiveXP(q, simState.level, simState)
                                    activeBonus = activeBonus + 3500
                                end
                            elseif isAct then
                                if q.isDungeon then
                                    -- Active incomplete dungeon quest is already picked up and waiting for the dungeon run;
                                    -- never route it as a solo outdoor objective before prep is finished.
                                    coveredQuests[qid] = true
                                else
                                    local objMapId = GetQuestObjectiveMapId(q, hub.zoneMapId)
                                    if objMapId == hub.zoneMapId then
                                        local remRatio = GetActiveRemainingRatio(simActive[qid])
                                        table_insert(actives, q)
                                        coveredQuests[qid] = true
                                        addedAction = true
                                        estActiveTime = estActiveTime + math_max(30, math_floor(170 * remRatio))
                                        hubQuestXP = hubQuestXP + (GetQuestEffectiveXP(q, simState.level, simState) * lvlFactor)
                                        hubKillXP = hubKillXP + (EstimateObjectiveKillXP(q, simState) * lvlFactor * remRatio)
                                        activeBonus = activeBonus + (2500 * lvlFactor)
                                    end
                                end
                            elseif ArePrereqsCompleted(q, simCompleted, simState, simActive) then
                                -- Never route quests picked up inside a dungeon instance as outdoor pickups,
                                -- and never route unpinned dungeon quests as standalone open-world pickups.
                                local isInsideDungeonPickup = (q.pickup and q.pickup.insideDungeon == true)
                                local pickupMapId = (q.pickup and q.pickup.mapId) or hub.zoneMapId
                                if not isInsideDungeonPickup and pickupMapId == hub.zoneMapId and (not q.isDungeon or req) then
                                    local objMapId = GetQuestObjectiveMapId(q, hub.zoneMapId)
                                    local isLocalObj = (not q.isDungeon) and (objMapId == hub.zoneMapId)
                                    table_insert(pickups, q)
                                    coveredQuests[qid] = true
                                    addedAction = true
                                    if isLocalObj then
                                        estPickupTime = estPickupTime + 210
                                        hubQuestXP = hubQuestXP + (GetQuestEffectiveXP(q, simState.level, simState) * lvlFactor)
                                        hubKillXP = hubKillXP + (EstimateObjectiveKillXP(q, simState) * lvlFactor)
                                    else
                                        estPickupTime = estPickupTime + 30
                                        if q.isDungeon or req then
                                            hubQuestXP = hubQuestXP + (GetQuestEffectiveXP(q, simState.level, simState) * lvlFactor)
                                        else
                                            hubQuestXP = hubQuestXP + (GetQuestEffectiveXP(q, simState.level, simState) * lvlFactor * 0.15)
                                        end
                                    end
                                end
                            end

                            if req and addedAction then
                                local delta = (req.targetLevel or simState.level) - simState.level
                                if delta <= 6 then
                                    goalBonus = goalBonus + 18000 + (math_max(0, 6 - math_max(0, delta)) * 3500) + ((req.depth or 0) * 2500)
                                else
                                    goalBonus = goalBonus + 5000 + ((req.depth or 0) * 1200)
                                end
                                if not topGoalKey then
                                    topGoalKey = req.goalKey
                                end
                            end
                        end
                    end
                end

                local totalActionable = #pickups + #actives + #turnins
                if totalActionable > 0 then
                    local travelSec = 60
                    if ns.TravelGraph and curMapId and hub.zoneMapId then
                        travelSec = ns.TravelGraph:EstimateTravelTime(curMapId, curX, curY, hub.zoneMapId, hub.x, hub.y, simState)
                    end
                    local estObjTime = estPickupTime + estActiveTime + (#turnins * 45)
                    -- Overlap efficiency: doing multiple quests in one hub saves walking time
                    if (#pickups + #actives) >= 3 then
                        estObjTime = estObjTime * 0.78
                    end
                    local denom = math_max(60, travelSec + estObjTime)
                    local score = (hubQuestXP + hubKillXP + goalBonus + activeBonus) / denom

                    table_insert(candidates, {
                        hub = hub,
                        hubId = hubId,
                        pickups = pickups,
                        actives = actives,
                        turnins = turnins,
                        questXP = hubQuestXP,
                        killXP = hubKillXP,
                        goalBonus = goalBonus,
                        topGoalKey = topGoalKey,
                        travelSec = travelSec,
                        estObjTime = estObjTime,
                        score = score,
                    })
                end
            end
        end

        -- Synthesize virtual hubs for any actionable required goal quest not already covered by a hub
        for qid, req in pairs(requiredQuests) do
            if not coveredQuests[qid] and not simCompleted[qid] then
                local q = questsDB[qid]
                if q and IsQuestAllowedByConstraints(q, simState, constraints, skippedSet, avoidMatchers) then
                    local isAct = simActive[qid] ~= nil
                    local isActComplete = isAct and (simActive[qid].isComplete == true)
                    local qMin = q.minLevel or 1
                    -- Active incomplete dungeon quests are already in the quest log and ready for the dungeon run;
                    -- quests picked up inside a dungeon instance are never routed as outdoor pickups.
                    local isInsideDungeonPickup = (q.pickup and q.pickup.insideDungeon == true)
                    if not (q.isDungeon and isAct and not isActComplete)
                        and not (not isAct and isInsideDungeonPickup)
                        and (isAct or (simState.level >= qMin and ArePrereqsCompleted(q, simCompleted, simState, simActive))) then
                        local pLoc
                        if isActComplete then
                            pLoc = q.turnin or q.pickup or {}
                        elseif isAct then
                            pLoc = (q.objectives and q.objectives[1]) or q.pickup or q.turnin or {}
                        else
                            pLoc = q.pickup or q.turnin or {}
                        end
                        local mapId = pLoc.mapId or q.zoneMapId or curMapId
                        local hx = pLoc.x or 50
                        local hy = pLoc.y or 50
                        local travelSec = 90
                        if ns.TravelGraph and curMapId and mapId then
                            travelSec = ns.TravelGraph:EstimateTravelTime(curMapId, curX, curY, mapId, hx, hy, simState)
                        end
                        local qXP = GetQuestEffectiveXP(q, simState.level, simState)
                        local kXP = q.isDungeon and 0 or EstimateObjectiveKillXP(q, simState)
                        local delta = (req.targetLevel or simState.level) - simState.level
                        local gBonus = (delta <= 6) and (22000 + (req.depth or 0) * 3000) or 6000
                        local vHub = {
                            id = "goal_quest_" .. tostring(qid),
                            name = q.name or ("Goal Quest " .. tostring(qid)),
                            zone = GetZoneNameByMapId(mapId, hubsDB, q.zone or "Goal Location"),
                            zoneMapId = mapId,
                            x = hx,
                            y = hy,
                        }
                        local pickups = (not isAct) and { q } or {}
                        local actives = (isAct and not isActComplete and not q.isDungeon) and { q } or {}
                        local turnins = (isActComplete) and { q } or {}
                        local estObjTime = q.isDungeon and 30 or 200
                        table_insert(candidates, {
                            hub = vHub,
                            hubId = vHub.id,
                            pickups = pickups,
                            actives = actives,
                            turnins = turnins,
                            questXP = qXP,
                            killXP = kXP,
                            goalBonus = gBonus,
                            topGoalKey = req.goalKey,
                            travelSec = travelSec,
                            estObjTime = estObjTime,
                            score = (qXP + kXP + gBonus) / math_max(60, travelSec + estObjTime),
                        })
                    end
                end
            end
        end

        if #candidates == 0 then
            -- No eligible hub at current level -> emit a grind filler step to bridge the level gap
            local spot, spotTravel = SelectBestGrindSpot(simState, constraints, avoidMatchers, curMapId, curX, curY)
            if spot then
                local nextLvl = math_min(60, simState.level + 1)
                local xpNeeded = math_max(500, GetXPToNextLevel(simState.level) - (simState.xp or 0))
                local mult = GetKillXPMultiplier(simState)
                local estXPH = (spot.xpPerHourBase or 18000) * mult
                local estSec = math_max(300, math_floor((xpNeeded / math_max(1000, estXPH)) * 3600))
                if spotTravel and spotTravel > 30 and (curMapId ~= spot.mapId or Dist2D(curX, curY, spot.x, spot.y) > 15) then
                    PushStep({
                        type = "travel",
                        title = "Travel to " .. (spot.name or spot.zone or "Grind Spot"),
                        subtitle = spot.zone or "",
                        mapId = spot.mapId,
                        x = spot.x or 50,
                        y = spot.y or 50,
                        completeOnZoneEnter = (curMapId ~= spot.mapId),
                        estXP = 0,
                        estTimeSec = spotTravel,
                        reason = "Heading to best non-green grind spot to bridge level gap.",
                        substeps = { { text = "Arrive at " .. (spot.name or spot.zone or "Grind Spot"), done = false } },
                    })
                end
                PushStep({
                    type = "grind",
                    title = "Grind to Level " .. tostring(nextLvl) .. " at " .. (spot.name or spot.zone or "Grind Spot"),
                    subtitle = string_format("%s (Lv %d mobs%s)", spot.zone or "", spot.mobLevel or simState.level, buffStr and (", " .. buffStr) or ""),
                    mapId = spot.mapId,
                    x = spot.x or 50,
                    y = spot.y or 50,
                    estXP = xpNeeded,
                    estTimeSec = estSec,
                    targetLevel = nextLvl,
                    targetXP = 0,
                    reason = string_format("Best non-green grind spot (avoids Forever green-mob penalty)%s.", buffStr and (" with " .. buffStr) or ""),
                    substeps = {
                        { text = string_format("Grind ~%d XP to reach Level %d", xpNeeded, nextLvl), done = false },
                    },
                })
                AdvanceSimXP(simState, xpNeeded)
                curMapId, curX, curY = spot.mapId, spot.x or 50, spot.y or 50
            else
                break
            end
        else
            -- Pick highest-scoring hub
            table_sort(candidates, function(a, b)
                if a.score ~= b.score then
                    return a.score > b.score
                end
                return (a.hubId or "") < (b.hubId or "")
            end)
            local chosen = candidates[1]
            local hub = chosen.hub
            visitedHubCount[chosen.hubId] = (visitedHubCount[chosen.hubId] or 0) + 1

            -- Micro Step 1: Travel step(s) to hub if not already there.
            -- Skip same-zone hub-center travel when there are no pickups and we are heading
            -- straight to outdoor objectives (e.g. already in Tanaris with only active objectives).
            local needsHubVisit = (#chosen.pickups > 0) or (#chosen.actives == 0 and #chosen.turnins > 0)
            local shouldTravelToHub = hub.zoneMapId and (
                curMapId ~= hub.zoneMapId
                or (needsHubVisit and Dist2D(curX, curY, hub.x, hub.y) > 15)
            )
            if shouldTravelToHub then
                local travelNodes = (ns.Data and ns.Data.Travel and ns.Data.Travel.nodes) or {}
                local hubContinent = ns.TravelGraph and ns.TravelGraph:GetMapContinent(hub.zoneMapId)
                local canSuggestFPPickup = false
                if not simState.assumeAllFPs then
                    if (simState.level or 1) <= 15 then
                        canSuggestFPPickup = true
                    elseif simState.discoveredFPs and next(simState.discoveredFPs) ~= nil then
                        for nodeId, known in pairs(simState.discoveredFPs) do
                            if known then
                                local n = travelNodes[nodeId]
                                if n and (not hubContinent or not ns.TravelGraph or ns.TravelGraph:GetMapContinent(n.mapId) == hubContinent) then
                                    canSuggestFPPickup = true
                                    break
                                end
                            end
                        end
                    end
                end
                local function PushGetFPStep(fpNode, isOnTheWay)
                    if not canSuggestFPPickup or not fpNode or not fpNode.id or simState.discoveredFPs[fpNode.id] then
                        return
                    end
                    simState.discoveredFPs[fpNode.id] = true
                    PushStep({
                        type = "travel",
                        title = "Get Flight Path: " .. (fpNode.name or fpNode.id),
                        subtitle = isOnTheWay and ("On the way to " .. (hub.name or hub.zone or "destination")) or (hub.zone or ""),
                        mapId = fpNode.mapId,
                        x = fpNode.x or 50,
                        y = fpNode.y or 50,
                        estXP = 0,
                        estTimeSec = 20,
                        goalKey = chosen.topGoalKey,
                        travelMode = "get_fp",
                        fpNodeId = fpNode.id,
                        reason = isOnTheWay
                            and string_format("Pick up %s flight path while passing through so future routes can fly here.", fpNode.name or fpNode.id)
                            or string_format("Pick up %s flight path on arrival so future routes can fly here.", fpNode.name or fpNode.id),
                        substeps = {
                            { text = "Talk to Flight Master at " .. (fpNode.name or fpNode.id), done = false },
                        },
                    })
                end

                -- Prefer the first actual quest action's coordinates in this zone over generic hub center
                -- (avoids routing Alliance players into Horde towns like Kargath on shared hubs).
                local destX, destY = hub.x or 50, hub.y or 50
                local function TryPickDest(loc)
                    if loc and (not loc.mapId or loc.mapId == hub.zoneMapId) and loc.x and loc.y then
                        destX, destY = loc.x, loc.y
                        return true
                    end
                    return false
                end
                local pickedDest = false
                if #chosen.pickups > 0 then
                    pickedDest = TryPickDest(chosen.pickups[1].pickup)
                end
                if not pickedDest and #chosen.actives > 0 and chosen.actives[1].objectives and chosen.actives[1].objectives[1] then
                    pickedDest = TryPickDest(chosen.actives[1].objectives[1])
                end
                if not pickedDest and #chosen.turnins > 0 then
                    pickedDest = TryPickDest(chosen.turnins[1].turnin or chosen.turnins[1].pickup)
                end

                local path = ns.TravelGraph and ns.TravelGraph:FindPath(curMapId, curX, curY, hub.zoneMapId, destX, destY, simState)
                if path and path.legs and #path.legs > 0 then
                    local emittedAny = false
                    for legIdx, leg in ipairs(path.legs) do
                        local onTheWayFPs = {}
                        local destZoneFPs = {}
                        if (leg.mode == "walk" or leg.mode == "ride") and not simState.assumeAllFPs and ns.TravelGraph and ns.TravelGraph.FindUndiscoveredFPsOnLeg then
                            local preferredFp = (leg.mapId == hub.zoneMapId) and hub.fpNodeId or nil
                            local foundFPs = ns.TravelGraph:FindUndiscoveredFPsOnLeg(leg, simState.discoveredFPs, simState.faction, avoidMapIds, preferredFp)
                            for _, fp in ipairs(foundFPs) do
                                if fp.mapId ~= leg.mapId then
                                    table_insert(onTheWayFPs, fp)
                                else
                                    table_insert(destZoneFPs, fp)
                                end
                            end
                        end

                        for _, fp in ipairs(onTheWayFPs) do
                            PushGetFPStep(fp, true)
                            emittedAny = true
                        end

                        if leg.timeSec >= 15 or leg.mode == "fp" or leg.mode == "boat" or leg.mode == "zeppelin" or leg.mode == "skyboat" or leg.mode == "hearthstone" or leg.mode == "portal" then
                            local modeLabel = MakeTravelModeLabel(leg.mode)
                            local destName = leg.toName or hub.name or "Hub"
                            local isCrossZoneDest = (leg.fromMapId and leg.mapId and leg.fromMapId ~= leg.mapId)
                            local isFinalDestLeg = (leg.toNodeId == "__end__") or (legIdx == #path.legs and leg.mapId == hub.zoneMapId)
                            if (leg.mode == "walk" or leg.mode == "ride") and leg.mapId == hub.zoneMapId then
                                if isCrossZoneDest and hub.zone and hub.zone ~= "" then
                                    destName = hub.zone
                                elseif hub.name and hub.name ~= "" then
                                    destName = hub.name
                                end
                            end
                            local subtitle = hub.zone or ""
                            if leg.mode == "fp" and leg.fromName and leg.fromName ~= "" then
                                subtitle = "From " .. leg.fromName
                            end
                            PushStep({
                                type = "travel",
                                title = modeLabel .. " to " .. destName,
                                subtitle = subtitle,
                                mapId = leg.mapId or hub.zoneMapId,
                                x = leg.x or destX,
                                y = leg.y or destY,
                                completeOnZoneEnter = (isCrossZoneDest and isFinalDestLeg and leg.mode ~= "hearthstone"),
                                estXP = 0,
                                estTimeSec = leg.timeSec,
                                goalKey = chosen.topGoalKey,
                                travelMode = leg.mode,
                                itemUse = (leg.mode == "hearthstone") and 6948 or nil,
                                reason = chosen.topGoalKey
                                    and string_format("Traveling to %s to advance %s.", hub.name or hub.zone or "hub", (goalProgress[chosen.topGoalKey] and goalProgress[chosen.topGoalKey].name) or chosen.topGoalKey)
                                    or string_format("Fastest route to %s (%ds).", hub.zone or hub.name or "hub", math_floor(leg.timeSec)),
                                substeps = {
                                    { text = modeLabel .. " -> " .. destName, done = false },
                                },
                            })
                            if leg.mode == "hearthstone" then
                                simState.hearthCD = 3600
                            end
                            emittedAny = true
                        end

                        for _, fp in ipairs(destZoneFPs) do
                            PushGetFPStep(fp, false)
                            emittedAny = true
                        end
                    end
                    if not emittedAny then
                        PushStep({
                            type = "travel",
                            title = "Travel to " .. ((curMapId ~= hub.zoneMapId and hub.zone) or hub.name or hub.zone or "Hub"),
                            subtitle = hub.zone or "",
                            mapId = hub.zoneMapId,
                            x = destX,
                            y = destY,
                            completeOnZoneEnter = (curMapId ~= hub.zoneMapId),
                            estXP = 0,
                            estTimeSec = path.timeSec or 30,
                            goalKey = chosen.topGoalKey,
                            reason = "Moving to next optimal quest hub.",
                            substeps = { { text = "Arrive at " .. (hub.zone or hub.name or "Hub"), done = false } },
                        })
                    end
                end

                -- Ensure destination hub's own same-zone FP is picked up if not yet discovered
                if not simState.assumeAllFPs and hub.fpNodeId and not simState.discoveredFPs[hub.fpNodeId] then
                    local hubFp = travelNodes[hub.fpNodeId]
                    if hubFp and hubFp.type == "fp" and hubFp.mapId == hub.zoneMapId
                        and IsFactionAllowed(hubFp.faction, simState.faction) then
                        PushGetFPStep({
                            id = hub.fpNodeId,
                            name = hubFp.name or hub.fpNodeId,
                            mapId = hubFp.mapId,
                            x = hubFp.x,
                            y = hubFp.y,
                        }, false)
                    end
                end

                curMapId = hub.zoneMapId
                curX = hub.x or 50
                curY = hub.y or 50
            end

            -- Micro Step 2: Pickup batch (grouped by NPC, ordered spatially from arrival position)
            if #chosen.pickups > 0 then
                table_sort(chosen.pickups, function(a, b)
                    local ra = requiredQuests[a.id] and requiredQuests[a.id].priority or 0
                    local rb = requiredQuests[b.id] and requiredQuests[b.id].priority or 0
                    if ra ~= rb then return ra > rb end
                    return a.id < b.id
                end)

                local npcNodes = {}
                local byNpc = {}
                for _, q in ipairs(chosen.pickups) do
                    local npcName = (q.pickup and q.pickup.npcName) or (hub.name .. " Questgiver")
                    local req = requiredQuests[q.id]
                    if not byNpc[npcName] then
                        local loc = q.pickup or {}
                        local node = {
                            npcName = npcName,
                            loc = loc,
                            x = loc.x or hub.x or 50,
                            y = loc.y or hub.y or 50,
                            goalKey = req and req.goalKey or nil,
                            quests = {},
                        }
                        byNpc[npcName] = node
                        table_insert(npcNodes, node)
                    elseif req and not byNpc[npcName].goalKey then
                        byNpc[npcName].goalKey = req.goalKey
                    end
                    table_insert(byNpc[npcName].quests, q)
                end

                local orderedNpcNodes = OptimizeObjectiveTour(npcNodes, curX, curY)
                for _, group in ipairs(orderedNpcNodes) do
                    local npcName = group.npcName
                    local firstQ = group.quests[1]
                    local firstPickup = firstQ.pickup or {}
                    local pickupType = firstPickup.pickupType
                    local substeps = {}
                    local gKey = nil
                    for _, q in ipairs(group.quests) do
                        local req = requiredQuests[q.id]
                        if req and not gKey then gKey = req.goalKey end
                        local qPickup = q.pickup or {}
                        local subText
                        if qPickup.pickupType == "drop" then
                            local mob = qPickup.dropFrom or npcName
                            local item = qPickup.dropItem or "quest item"
                            if q.activeItemId then
                                subText = string_format("Kill %s -> loot %s", mob, item)
                            else
                                subText = string_format("Kill %s -> loot %s (use to accept %s)", mob, item, q.name or ("Quest " .. tostring(q.id)))
                            end
                        elseif qPickup.pickupType == "object" then
                            local obj = qPickup.objectName or npcName
                            subText = string_format("Click %s to accept: %s", obj, q.name or ("Quest " .. tostring(q.id)))
                        else
                            subText = "Accept: " .. (q.name or ("Quest " .. tostring(q.id)))
                        end
                        table_insert(substeps, {
                            text = subText,
                            done = false,
                            questId = q.id,
                            objectiveIndex = 0,
                        })
                    end

                    local dungeonPrepPrefix = ""
                    local dungeonPrepName = nil
                    if gKey and goalProgress[gKey] and goalProgress[gKey].category == "dungeon" then
                        dungeonPrepName = goalProgress[gKey].name or gKey
                        dungeonPrepPrefix = string_format("[%s Prep] ", dungeonPrepName)
                    end

                    local title, subtitle, stepNpcName, reason
                    if pickupType == "drop" and #group.quests == 1 then
                        local mob = firstPickup.dropFrom or npcName
                        local item = firstPickup.dropItem or "quest item"
                        title = string_format("Kill %s for %s", mob, item)
                        subtitle = string_format("%sQuest drop: %s%s", dungeonPrepPrefix, firstQ.name or ("Quest " .. tostring(firstQ.id)), hub.zone and (" — " .. hub.zone) or "")
                        stepNpcName = mob
                        if firstQ.activeItemId then
                            reason = string_format("Kill %s to loot %s for %s.", mob, item, dungeonPrepName or (gKey and goalProgress[gKey] and goalProgress[gKey].name) or (firstQ.name or "quest"))
                        else
                            reason = string_format("Drop-started quest: kill %s to loot %s and right-click it to accept %s.", mob, item, firstQ.name or ("Quest " .. tostring(firstQ.id)))
                        end
                    elseif pickupType == "object" and #group.quests == 1 then
                        local obj = firstPickup.objectName or npcName
                        title = string_format("Inspect %s: %s", obj, firstQ.name or ("Quest " .. tostring(firstQ.id)))
                        subtitle = dungeonPrepPrefix .. obj .. (hub.zone and (" — " .. hub.zone) or "")
                        stepNpcName = nil
                        reason = dungeonPrepName
                            and string_format("Dungeon pre-quest for %s: interact with %s before entering %s.", dungeonPrepName, obj, dungeonPrepName)
                            or (gKey
                                and string_format("Interact with %s for %s prep.", obj, (goalProgress[gKey] and goalProgress[gKey].name) or gKey)
                                or string_format("Interact with %s in %s to accept quest.", obj, hub.name or hub.zone or "zone"))
                    else
                        title = (#group.quests == 1)
                            and ("Accept: " .. (firstQ.name or ("Quest " .. tostring(firstQ.id))))
                            or string_format("Accept %d quests from %s", #group.quests, npcName)
                        subtitle = dungeonPrepPrefix .. npcName .. (hub.zone and (" — " .. hub.zone) or "")
                        stepNpcName = npcName
                        reason = dungeonPrepName
                            and string_format("Dungeon pre-quest for %s: pick up before entering %s.", dungeonPrepName, dungeonPrepName)
                            or (gKey
                                and string_format("Required for %s prep.", (goalProgress[gKey] and goalProgress[gKey].name) or gKey)
                                or string_format("Batch pickup in %s for overlapping loop.", hub.name or hub.zone or "hub"))
                    end

                    local pickupMapId = group.loc.mapId or hub.zoneMapId
                    local pickupX = group.loc.x or hub.x or 50
                    local pickupY = group.loc.y or hub.y or 50

                    PushStep({
                        type = "pickup",
                        title = title,
                        subtitle = subtitle,
                        questId = firstQ.id,
                        npcName = stepNpcName,
                        itemUse = nil,
                        mapId = pickupMapId,
                        x = pickupX,
                        y = pickupY,
                        estXP = 0,
                        estTimeSec = 20 * #group.quests,
                        goalKey = gKey,
                        reason = reason,
                        substeps = substeps,
                    })
                    curMapId = pickupMapId or curMapId
                    curX = pickupX
                    curY = pickupY
                end
            end

            -- Micro Step 3: Objective loop ordered via Nearest-Neighbor + 2-opt TSP
            -- Only execute objectives in this hub's zone; cross-zone objectives are deferred
            -- to their destination zone so they are routed with accurate travel steps and timing.
            local objNodes = {}
            local questsToComplete = {}
            local deferredPickups = {}
            for _, q in ipairs(chosen.actives) do
                if not q.isDungeon and GetQuestObjectiveMapId(q, hub.zoneMapId) == hub.zoneMapId then
                    table_insert(questsToComplete, q)
                end
            end
            for _, q in ipairs(chosen.pickups) do
                -- Dungeon-interior quests and cross-zone objectives are picked up here
                -- and completed later when in their target zone/dungeon.
                if q.isDungeon or GetQuestObjectiveMapId(q, hub.zoneMapId) ~= hub.zoneMapId then
                    table_insert(deferredPickups, q)
                else
                    table_insert(questsToComplete, q)
                end
            end

            for _, q in ipairs(questsToComplete) do
                local req = requiredQuests[q.id]
                local gKey = req and req.goalKey or nil
                if q.objectives and #q.objectives > 0 then
                    -- Compute centroid of this quest's objectives for clean grouped execution, or individual nodes if spread out
                    local firstObj = q.objectives[1]
                    local substeps = {}
                    local activeInfo = simActive[q.id]
                    local remRatio = GetActiveRemainingRatio(activeInfo)
                    for idx, obj in ipairs(q.objectives) do
                        local isDone = false
                        if activeInfo and activeInfo.objectives and activeInfo.objectives[idx] then
                            isDone = activeInfo.objectives[idx].finished == true
                        end
                        table_insert(substeps, {
                            text = obj.text or ("Objective " .. tostring(idx)),
                            done = isDone,
                            questId = q.id,
                            objectiveIndex = idx,
                        })
                    end
                    table_insert(objNodes, {
                        quest = q,
                        mapId = firstObj.mapId or q.zoneMapId or hub.zoneMapId,
                        x = firstObj.x or hub.x or 50,
                        y = firstObj.y or hub.y or 50,
                        goalKey = gKey,
                        substeps = substeps,
                        killXP = math_floor(EstimateObjectiveKillXP(q, simState) * remRatio),
                        estTimeSec = math_max(30, math_floor(180 * remRatio)),
                    })
                end
            end

            local orderedObjs = OptimizeObjectiveTour(objNodes, curX, curY)
            for _, node in ipairs(orderedObjs) do
                local q = node.quest
                local reasonParts = {}
                if node.goalKey then
                    local gp = goalProgress[node.goalKey]
                    table_insert(reasonParts, string_format("Advances %s (%d/%d ready)", (gp and gp.name) or node.goalKey, gp and gp.readyCount or 0, gp and gp.totalCount or 0))
                else
                    table_insert(reasonParts, string_format("TSP-optimized loop in %s", hub.name or hub.zone or "zone"))
                end
                if buffStr then
                    table_insert(reasonParts, buffStr)
                end
                PushStep({
                    type = "objective",
                    title = "Complete: " .. (q.name or ("Quest " .. tostring(q.id))),
                    subtitle = GetZoneNameByMapId(node.mapId, hubsDB, hub.zone or ""),
                    questId = q.id,
                    npcName = nil,
                    itemUse = q.itemUse,
                    mapId = node.mapId,
                    x = node.x,
                    y = node.y,
                    estXP = node.killXP,
                    estTimeSec = node.estTimeSec or 180,
                    goalKey = node.goalKey,
                    reason = table.concat(reasonParts, " — "),
                    substeps = node.substeps,
                })
                AdvanceSimXP(simState, node.killXP)
                curMapId, curX, curY = node.mapId, node.x, node.y
            end

            -- Micro Step 4: Turn-in batch (local completed active quests + newly completed quests whose turn-in is in this zone)
            local turninQuests = {}
            for _, q in ipairs(chosen.turnins) do
                if GetQuestTurninMapId(q, hub.zoneMapId) == hub.zoneMapId then
                    table_insert(turninQuests, q)
                end
            end
            for _, q in ipairs(questsToComplete) do
                if GetQuestTurninMapId(q, hub.zoneMapId) == hub.zoneMapId then
                    table_insert(turninQuests, q)
                else
                    -- Objective finished here, but turn-in is in another zone; defer turn-in until visiting that zone
                    simActive[q.id] = { isComplete = true, objectives = {} }
                end
            end

            if #turninQuests > 0 then
                local npcOrder = {}
                local byNpc = {}
                for _, q in ipairs(turninQuests) do
                    local tLoc = q.turnin or q.pickup or {}
                    local npcName = tLoc.npcName or (hub.name .. " Questgiver")
                    if not byNpc[npcName] then
                        byNpc[npcName] = { npcName = npcName, loc = tLoc, quests = {} }
                        table_insert(npcOrder, npcName)
                    end
                    table_insert(byNpc[npcName].quests, q)
                end

                for _, npcName in ipairs(npcOrder) do
                    local group = byNpc[npcName]
                    local firstQ = group.quests[1]
                    local substeps = {}
                    local batchXP = 0
                    local gKey = nil
                    for _, q in ipairs(group.quests) do
                        local qXP = GetQuestEffectiveXP(q, simState.level, simState)
                        batchXP = batchXP + qXP
                        local req = requiredQuests[q.id]
                        if req and not gKey then gKey = req.goalKey end
                        table_insert(substeps, {
                            text = string_format("Turn in: %s (+%d XP)", q.name or ("Quest " .. tostring(q.id)), qXP),
                            done = false,
                            questId = q.id,
                            objectiveIndex = 0,
                        })
                        simCompleted[q.id] = true
                        simActive[q.id] = nil
                    end

                    local title = (#group.quests == 1)
                        and ("Turn in: " .. (firstQ.name or ("Quest " .. tostring(firstQ.id))))
                        or string_format("Turn in %d quests to %s", #group.quests, npcName)

                    local turninMapId = group.loc.mapId or hub.zoneMapId
                    local turninZone = GetZoneNameByMapId(turninMapId, hubsDB, hub.zone or "")
                    PushStep({
                        type = "turnin",
                        title = title,
                        subtitle = npcName .. (turninZone ~= "" and (" — " .. turninZone) or ""),
                        questId = firstQ.id,
                        npcName = npcName,
                        itemUse = nil,
                        mapId = turninMapId,
                        x = group.loc.x or hub.x or 50,
                        y = group.loc.y or hub.y or 50,
                        estXP = batchXP,
                        estTimeSec = 25 * #group.quests,
                        goalKey = gKey,
                        reason = gKey
                            and string_format("Unlocks next step for %s (+%d XP).", (goalProgress[gKey] and goalProgress[gKey].name) or gKey, batchXP)
                            or string_format("Turn in batch for +%d XP.", batchXP),
                        substeps = substeps,
                    })
                    AdvanceSimXP(simState, batchXP)
                    curMapId = turninMapId or curMapId
                    curX = group.loc.x or curX
                    curY = group.loc.y or curY
                end
            end

            -- Mark picked-up dungeon and remote-objective quests as active in sim so they aren't re-picked
            for _, q in ipairs(deferredPickups) do
                simActive[q.id] = { isComplete = false, objectives = {} }
            end

            -- If simulated prep just finished all requirements for a pinned dungeon goal, emit dungeon_ready now!
            if ns.GoalResolver and next(goalProgress) ~= nil then
                local simGoalSnap = {
                    level = simState.level,
                    faction = simState.faction,
                    race = simState.race,
                    class = simState.class,
                    completedQuests = simCompleted,
                    activeQuests = simActive,
                }
                local simProgressMap = {}
                for goalKey in pairs(goalProgress) do
                    if not emittedDungeonReady[goalKey] then
                        local simProg = ns.GoalResolver:ResolveSingleGoal(goalKey, simGoalSnap)
                        if simProg and simProg.isReady then
                            simProgressMap[goalKey] = simProg
                        end
                    end
                end
                if next(simProgressMap) ~= nil then
                    EmitReadyDungeons(simProgressMap)
                end
            end
        end
    end

    -- Optional rested-XP grind bonus step if player has high rested XP and route is very short
    local restedThreshold = constraints.restedGrindThreshold or 0.5
    if #steps < 3 and (simState.restedRatio or 0) >= restedThreshold and simState.level < 60 then
        local spot, _ = SelectBestGrindSpot(simState, constraints, avoidMatchers, curMapId, curX, curY)
        if spot then
            local xpTarget = math_floor(math_min(simState.restedXP or 2000, GetXPToNextLevel(simState.level) * 0.5))
            PushStep({
                type = "grind",
                title = "Burn Rested XP at " .. (spot.name or spot.zone or "Grind Spot"),
                subtitle = string_format("%s (Lv %d mobs, 2x Rested)", spot.zone or "", spot.mobLevel or simState.level),
                mapId = spot.mapId,
                x = spot.x or 50,
                y = spot.y or 50,
                estXP = xpTarget,
                estTimeSec = 600,
                targetLevel = simState.level,
                targetXP = (simState.xp or 0) + xpTarget,
                reason = string_format("Rested XP is %.0f%% (>= %.0f%% threshold); non-green mobs maximize 2x kill XP.", (simState.restedRatio or 0) * 100, restedThreshold * 100),
                substeps = { { text = string_format("Grind ~%d rested XP", xpTarget), done = false } },
            })
        end
    end

    local estXPPerHour = 0
    if totalEstTime > 0 then
        estXPPerHour = math_floor((totalEstXP / totalEstTime) * 3600)
    end

    return {
        steps = steps,
        goalProgress = goalProgress,
        requiredQuests = requiredQuests,
        estTotalXP = totalEstXP,
        estTotalTimeSec = totalEstTime,
        estXPPerHour = estXPPerHour,
        generatedAt = (GetTime and GetTime()) or os.time(),
    }
end

-- Synchronous route planning (for unit tests and instant small replans)
function RoutePlanner:PlanSync(state, pinnedGoals, constraints)
    return PlanCore(state, pinnedGoals, constraints, nil)
end

-- Non-blocking coroutine-based route planning (~4ms/frame budget so WoW never stutters)
local activeAsyncId = 0

function RoutePlanner:CancelAsync()
    activeAsyncId = activeAsyncId + 1
end

function RoutePlanner:PlanAsync(state, pinnedGoals, constraints, onComplete)
    activeAsyncId = activeAsyncId + 1
    local myId = activeAsyncId

    -- If no WoW timer/frame scheduler exists (headless tests), run synchronously
    if not (C_Timer and C_Timer.After) and not CreateFrame then
        local route = PlanCore(state, pinnedGoals, constraints, nil)
        if onComplete then
            onComplete(route)
        end
        return route
    end

    local frameStart = 0
    local function NowMs()
        if debugprofilestop then
            return debugprofilestop()
        elseif GetTime then
            return GetTime() * 1000
        end
        return 0
    end

    local function YieldIfOverBudget()
        if (NowMs() - frameStart) >= ASYNC_BUDGET_MS then
            coroutine.yield()
        end
    end

    local co = coroutine.create(function()
        return PlanCore(state, pinnedGoals, constraints, YieldIfOverBudget)
    end)

    local function Tick()
        if myId ~= activeAsyncId then
            return
        end
        frameStart = NowMs()
        local ok, result = coroutine.resume(co)
        if not ok then
            -- Fallback: if coroutine errored, propagate safely or run sync
            if geterrorhandler then
                geterrorhandler()(result)
            end
            return
        end
        if coroutine.status(co) == "dead" then
            if myId == activeAsyncId and onComplete then
                onComplete(result)
            end
        else
            if C_Timer and C_Timer.After then
                C_Timer.After(0, Tick)
            end
        end
    end

    if C_Timer and C_Timer.After then
        C_Timer.After(0, Tick)
    else
        Tick()
    end
end

-- Convenience delegation helpers for Core/Init.lua (/fxp replan) and Core/AutoHelper.lua
function RoutePlanner:Replan(useSync)
    if ns.StepTracker and ns.StepTracker.ForceReplan then
        return ns.StepTracker:ForceReplan(useSync)
    end
    return nil
end

function RoutePlanner:GetCurrentPlan()
    if ns.StepTracker and ns.StepTracker.GetRoute then
        return ns.StepTracker:GetRoute()
    end
    return nil
end

function RoutePlanner:GetPlannedQuestIds()
    local ids = {}
    local plan = self:GetCurrentPlan()
    if not plan or not plan.steps then
        return ids
    end
    for _, step in ipairs(plan.steps) do
        if type(step.questId) == "number" then
            ids[step.questId] = true
        end
        if type(step.substeps) == "table" then
            for _, sub in ipairs(step.substeps) do
                if type(sub.questId) == "number" then
                    ids[sub.questId] = true
                end
            end
        end
    end
    return ids
end

return RoutePlanner
