-- FreeXP/Engine/GoalResolver.lua
-- Backward prerequisite DAG resolver for pinned dungeon and milestone goals.

local addonName, ns = ...
ns = ns or {}
ns.Engine = ns.Engine or {}

local GoalResolver = {}
ns.GoalResolver = GoalResolver
ns.Engine.GoalResolver = GoalResolver

local math_max = math.max
local table_insert = table.insert
local table_sort = table.sort

local function MatchesListOrSet(allowed, value)
    if not allowed then
        return true
    end
    -- Empty table means unrestricted
    if next(allowed) == nil then
        return true
    end
    if not value then
        return true
    end
    if allowed[value] == true then
        return true
    end
    for _, v in ipairs(allowed) do
        if v == value then
            return true
        end
    end
    return false
end

function GoalResolver:IsQuestEligibleForCharacter(quest, state)
    if not quest then
        return false
    end
    state = state or {}
    local faction = state.faction
    if quest.faction and quest.faction ~= "B" and quest.faction ~= "Both" and faction and quest.faction ~= faction then
        return false
    end
    if quest.races and not MatchesListOrSet(quest.races, state.race) then
        return false
    end
    if quest.classes and not MatchesListOrSet(quest.classes, state.class) then
        return false
    end
    return true
end

local function IsGoalEligibleForFaction(goal, faction)
    if not goal then
        return false
    end
    if goal.faction and goal.faction ~= "B" and goal.faction ~= "Both" and faction and goal.faction ~= faction then
        return false
    end
    return true
end

local function NormalizePinnedGoals(pinnedGoals)
    local keys = {}
    local seen = {}
    if not pinnedGoals then
        return keys
    end
    -- Support both set form { ZF = true } and array form { "ZF" }
    for k, v in pairs(pinnedGoals) do
        if type(k) == "string" and v then
            if not seen[k] then
                seen[k] = true
                table_insert(keys, k)
            end
        elseif type(k) == "number" and type(v) == "string" then
            if not seen[v] then
                seen[v] = true
                table_insert(keys, v)
            end
        end
    end
    table_sort(keys)
    return keys
end

local function ComputePriority(playerLevel, targetLevel, depth, category)
    playerLevel = playerLevel or 1
    targetLevel = targetLevel or playerLevel
    local delta = targetLevel - playerLevel
    local base = 100
    if category == "milestone" then
        base = 120
    end
    if delta <= 0 then
        -- At or past target level: urgent!
        return base + 200 + (depth * 25)
    elseif delta <= 6 then
        -- Approaching target level (e.g. lv 38-44 for ZF 44)
        return base + ((7 - delta) * 28) + (depth * 20)
    else
        return math_max(10, base - (delta * 4) + (depth * 10))
    end
end

-- Resolves a single goal key and returns progress + per-goal required quest entries
function GoalResolver:ResolveSingleGoal(goalKey, state)
    state = state or {}
    local questsDB = (ns.Data and ns.Data.Quests) or {}
    local goalsDB = (ns.Data and ns.Data.DungeonGoals) or {}
    local goal = goalsDB[goalKey]
    if not goal then
        return nil, {}
    end

    local completedQuests = state.completedQuests or {}
    local activeQuests = state.activeQuests or {}
    local playerLevel = state.level or 1
    local targetLevel = goal.targetLevel or goal.minLevel or 1
    local category = goal.category or "dungeon"

    local readyQuests = {}
    local missingPrereqs = {}
    local missingPrereqsSeen = {}
    local missingQuests = {}
    local missingQuestsSeen = {}
    local perGoalRequired = {}

    local totalCount = 0
    local readyCount = 0

    -- Backward DFS over prereqs with explicit cycle guard (visiting table)
    local function WalkPrereqs(qid, depth, visiting)
        if not qid or completedQuests[qid] then
            return
        end
        if visiting[qid] then
            -- Cycle guard: break cleanly without infinite recursion
            return
        end
        local q = questsDB[qid]
        if not q or not self:IsQuestEligibleForCharacter(q, state) then
            return
        end

        visiting[qid] = true

        -- Recurse into prerequisites first so deepest prereqs are recorded in topological order
        if q.prereqs then
            for _, pid in ipairs(q.prereqs) do
                if pid and not completedQuests[pid] then
                    WalkPrereqs(pid, depth + 1, visiting)
                end
            end
        end
        if q.prereqsAny and #q.prereqsAny > 0 then
            local anyDone = false
            local firstEligible = nil
            for _, pid in ipairs(q.prereqsAny) do
                if completedQuests[pid] then
                    anyDone = true
                    break
                end
                if not firstEligible then
                    local pq = questsDB[pid]
                    if pq and self:IsQuestEligibleForCharacter(pq, state) then
                        firstEligible = pid
                    end
                end
            end
            if not anyDone and firstEligible then
                WalkPrereqs(firstEligible, depth + 1, visiting)
            end
        end

        visiting[qid] = nil

        -- Quests picked up inside a dungeon instance are obtained during the run, never as outdoor pre-quests
        if q.pickup and q.pickup.insideDungeon == true then
            return
        end

        local prio = ComputePriority(playerLevel, targetLevel, depth, category)
        local existing = perGoalRequired[qid]
        if not existing or depth > existing.depth or prio > existing.priority then
            perGoalRequired[qid] = {
                questId = qid,
                goalKey = goalKey,
                depth = depth,
                targetLevel = targetLevel,
                priority = prio,
                isGoalQuest = (depth == 0),
            }
        end

        if depth > 0 and not missingPrereqsSeen[qid] then
            missingPrereqsSeen[qid] = true
            table_insert(missingPrereqs, qid)
        end
        if not missingQuestsSeen[qid] then
            missingQuestsSeen[qid] = true
            table_insert(missingQuests, qid)
        end
    end

    if goal.questIds then
        for _, qid in ipairs(goal.questIds) do
            local q = questsDB[qid]
            if q and self:IsQuestEligibleForCharacter(q, state) then
                totalCount = totalCount + 1
                local isCompleted = completedQuests[qid] == true
                local isActive = activeQuests[qid] ~= nil
                local isInsidePickup = (q.pickup and q.pickup.insideDungeon == true)

                if isCompleted then
                    readyCount = readyCount + 1
                    table_insert(readyQuests, qid)
                elseif isActive and category == "dungeon" and q.isDungeon then
                    -- Dungeon quest is already in the player's quest log, ready to run!
                    readyCount = readyCount + 1
                    table_insert(readyQuests, qid)
                elseif isInsidePickup and category == "dungeon" then
                    -- Inside-dungeon pickup: only require its outdoor prereqs (if any), never an outdoor pickup
                    local hasMissingOutdoorPrereq = false
                    if q.prereqs then
                        for _, pid in ipairs(q.prereqs) do
                            local pq = questsDB[pid]
                            if pid and not completedQuests[pid] and pq and self:IsQuestEligibleForCharacter(pq, state)
                                and not (pq.pickup and pq.pickup.insideDungeon == true) then
                                hasMissingOutdoorPrereq = true
                                WalkPrereqs(pid, 1, {})
                            end
                        end
                    end
                    if not hasMissingOutdoorPrereq then
                        readyCount = readyCount + 1
                        table_insert(readyQuests, qid)
                    end
                else
                    -- Needs prereqs completed and/or quest picked up (or milestone completed)
                    WalkPrereqs(qid, 0, {})
                end
            end
        end
    end

    local progress = {
        key = goalKey,
        name = goal.name or goalKey,
        category = category,
        zone = goal.zone,
        mapId = goal.mapId,
        x = goal.x,
        y = goal.y,
        minLevel = goal.minLevel or 1,
        maxLevel = goal.maxLevel or 60,
        targetLevel = targetLevel,
        description = goal.description,
        readyCount = readyCount,
        totalCount = totalCount,
        missingPrereqs = missingPrereqs,
        missingQuests = missingQuests,
        readyQuests = readyQuests,
        isReady = (totalCount > 0 and readyCount >= totalCount),
    }

    return progress, perGoalRequired
end

-- Main API:
-- Returns { requiredQuests = { [questId] = { goalKey, depth, targetLevel, priority } },
--           goalProgress   = { [goalKey] = { name, readyCount, totalCount, missingPrereqs, readyQuests, isReady } } }
function GoalResolver:Resolve(pinnedGoals, state)
    state = state or {}
    local goalsDB = (ns.Data and ns.Data.DungeonGoals) or {}
    local requiredQuests = {}
    local goalProgress = {}

    local pinnedList = NormalizePinnedGoals(pinnedGoals)
    for _, goalKey in ipairs(pinnedList) do
        local goal = goalsDB[goalKey]
        if goal and IsGoalEligibleForFaction(goal, state.faction) then
            local progress, perGoalReq = self:ResolveSingleGoal(goalKey, state)
            if progress then
                goalProgress[goalKey] = progress
                for qid, info in pairs(perGoalReq) do
                    local existing = requiredQuests[qid]
                    if not existing
                        or info.priority > existing.priority
                        or (info.priority == existing.priority and info.depth > existing.depth) then
                        requiredQuests[qid] = info
                    end
                end
            end
        end
    end

    return {
        requiredQuests = requiredQuests,
        goalProgress = goalProgress,
    }
end

-- Helper for GoalsFrame UI: returns progress for all faction-eligible goals in DungeonGoalsDB
function GoalResolver:GetAllGoalProgress(state, pinnedGoals)
    state = state or {}
    pinnedGoals = pinnedGoals or {}
    local goalsDB = (ns.Data and ns.Data.DungeonGoals) or {}
    local results = {}

    for goalKey, goal in pairs(goalsDB) do
        if IsGoalEligibleForFaction(goal, state.faction) then
            local progress = self:ResolveSingleGoal(goalKey, state)
            if progress then
                progress.pinned = (pinnedGoals[goalKey] == true)
                table_insert(results, progress)
            end
        end
    end

    table_sort(results, function(a, b)
        if (a.targetLevel or 0) ~= (b.targetLevel or 0) then
            return (a.targetLevel or 0) < (b.targetLevel or 0)
        end
        return (a.name or a.key) < (b.name or b.key)
    end)

    return results
end

return GoalResolver
