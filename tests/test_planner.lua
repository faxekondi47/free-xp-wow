-- Integration tests for FreeXP TravelGraph, GoalResolver, RoutePlanner, StepTracker, and UI
-- Run via: lua tests/test_planner.lua

package.path = "./?.lua;./tests/?.lua;" .. package.path
local MockWoW = require("wow_api_mock")

local passed, failed = 0, 0
local function test(name, fn)
    local ok, err = pcall(fn)
    if ok then
        passed = passed + 1
        print("[PASS] " .. name)
    else
        failed = failed + 1
        print("[FAIL] " .. name .. ": " .. tostring(err))
    end
end

-- Helper to find a zone mapId by partial zone name from ns.Data.Hubs
local function findMapIdByZone(ns, substr)
    local target = substr:lower()
    for _, hub in pairs(ns.Data.Hubs) do
        local z = tostring(hub.zone or hub.name or ""):lower()
        if z:find(target, 1, true) then
            return hub.zoneMapId
        end
    end
    return nil
end

-- Helper to build a PlayerState snapshot cleanly for headless planner tests
local function makeState(ns, overrides)
    MockWoW.ResetState(overrides)
    local snap = ns.PlayerState:Snapshot()
    if overrides then
        for k, v in pairs(overrides) do
            if k == "faction" then
                snap.faction = (v == "Alliance" or v == "A") and "A" or "H"
            elseif k == "completedQuests" or k == "activeQuests" or k == "discoveredFPs" or k == "level" or k == "mapId" or k == "x" or k == "y" then
                snap[k] = v
            end
        end
    end
    return snap
end

-- 1. Full addon & UI load test under WoW 16001 mock
local ns, loadedFiles
test("Full FreeXP addon (Data, Core, Engine, UI) loads cleanly in WoW 16001 mock", function()
    MockWoW.ResetState({ level = 1, faction = "Alliance", mapId = 1429, x = 48, y = 42 })
    ns, loadedFiles = MockWoW.LoadAddon("FreeXP")
    assert(ns.Data and ns.Data.Quests, "ns.Data.Quests missing")
    assert(ns.Data.Hubs, "ns.Data.Hubs missing")
    assert(ns.Data.Travel, "ns.Data.Travel missing")
    assert(ns.Data.DungeonGoals, "ns.Data.DungeonGoals missing")
    assert(ns.Data.GrindSpots, "ns.Data.GrindSpots missing")
    assert(ns.XPModel, "ns.XPModel missing")
    assert(ns.PlayerState, "ns.PlayerState missing")
    assert(ns.TravelGraph, "ns.TravelGraph missing")
    assert(ns.GoalResolver, "ns.GoalResolver missing")
    assert(ns.RoutePlanner, "ns.RoutePlanner missing")
    assert(ns.StepTracker, "ns.StepTracker missing")
    assert(ns.UI, "ns.UI missing")
    assert(#loadedFiles >= 14, "Expected at least 14 Lua files in TOC, loaded " .. #loadedFiles)
end)

-- 2. Zul'Farrak Prep at Level 42 with partial prereqs completed
test("Zul'Farrak Prep at Lv42 resolves remaining cross-zone prereqs & routes them", function()
    local zf = ns.Data.DungeonGoals["ZF"]
    assert(zf and zf.questIds and #zf.questIds > 0, "ZF goal missing from DungeonGoalsDB")

    -- Mark one prerequisite quest as already completed to simulate partial progress
    local partialCompleted = {}
    local firstPrereq = nil
    for _, qid in ipairs(zf.questIds) do
        local q = ns.Data.Quests[qid]
        if q and q.prereqs and #q.prereqs > 0 then
            firstPrereq = q.prereqs[1]
            break
        end
    end
    if firstPrereq then
        partialCompleted[firstPrereq] = true
    end

    local tanarisMap = findMapIdByZone(ns, "tanaris") or 1446
    local state = makeState(ns, {
        level = 42,
        faction = "Alliance",
        mapId = tanarisMap,
        x = 52,
        y = 28,
        completedQuests = partialCompleted,
    })

    local resolved = ns.GoalResolver:Resolve({ ZF = true }, state)
    assert(resolved and resolved.requiredQuests, "GoalResolver:Resolve returned invalid table")
    assert(resolved.goalProgress and resolved.goalProgress["ZF"], "GoalResolver missing ZF goalProgress")

    local reqCount = 0
    for qid, info in pairs(resolved.requiredQuests) do
        assert(not partialCompleted[qid], "Already completed prereq should not be in requiredQuests: " .. tostring(qid))
        reqCount = reqCount + 1
    end
    assert(reqCount > 0, "Expected remaining ZF required quests to be > 0")

    local route = ns.RoutePlanner:PlanSync(state, { ZF = true }, {
        soloOnly = false,
        hardcoreSafe = false,
        avoidZones = {},
        includeDungeons = true,
    })
    assert(route and route.steps and #route.steps > 0, "RoutePlanner produced empty route for Lv42 ZF Prep")

    -- Verify at least one step is tagged with ZF goalKey or references a ZF required quest
    local hasZFStep = false
    for _, step in ipairs(route.steps) do
        if step.goalKey == "ZF" or (step.questId and resolved.requiredQuests[step.questId]) then
            hasZFStep = true
            break
        end
    end
    assert(hasZFStep, "RoutePlanner did not route any ZF Prep quests into the step list at Lv42")
end)

-- 3. Drop-In Anywhere at levels 1, 18, 36 (Riverglades), 42 (ZF Prep), 56 (Hyjal) for Alliance & Horde
test("Drop-In Anywhere at levels 1, 18, 36 (Riverglades), 42 (ZF), 56 (Hyjal) for Alliance & Horde", function()
    local rivergladesMap = findMapIdByZone(ns, "riverglades") or 1440
    local tanarisMap = findMapIdByZone(ns, "tanaris") or 1446
    local hyjalMap = findMapIdByZone(ns, "hyjal") or 1451

    local scenarios = {
        { level = 1,  label = "Lv1 Starter",       mapA = 1429, mapH = 1411, goals = {} },
        { level = 18, label = "Lv18 Mid-Low",      mapA = 1436, mapH = 1413, goals = {} },
        { level = 36, label = "Lv36 Riverglades",  mapA = rivergladesMap, mapH = rivergladesMap, goals = {} },
        { level = 42, label = "Lv42 ZF Prep",      mapA = tanarisMap, mapH = tanarisMap, goals = { ZF = true } },
        { level = 56, label = "Lv56 Mount Hyjal",  mapA = hyjalMap, mapH = hyjalMap, goals = {} },
    }

    for _, faction in ipairs({ "Alliance", "Horde" }) do
        for _, sc in ipairs(scenarios) do
            local mapId = (faction == "Alliance") and sc.mapA or sc.mapH
            local state = makeState(ns, {
                level = sc.level,
                faction = faction,
                mapId = mapId,
                x = 50,
                y = 50,
            })
            local route = ns.RoutePlanner:PlanSync(state, sc.goals, {
                soloOnly = false,
                hardcoreSafe = false,
                avoidZones = {},
                includeDungeons = true,
            })
            assert(route and route.steps and #route.steps > 0,
                string.format("Empty route for %s %s", faction, sc.label))

            for idx, step in ipairs(route.steps) do
                assert(type(step.type) == "string" and step.type ~= "",
                    string.format("Step %d missing type for %s %s", idx, faction, sc.label))
                assert(type(step.title) == "string" and step.title ~= "",
                    string.format("Step %d missing title for %s %s", idx, faction, sc.label))
            end
        end
    end
end)

-- 4. Constraints: soloOnly, hardcoreSafe, avoidZones = { STV }
test("Constraints: soloOnly, hardcoreSafe, and avoidZones (STV) are strictly respected", function()
    local stvMap = findMapIdByZone(ns, "stranglethorn") or 1434

    -- soloOnly + hardcoreSafe at Lv35
    local state = makeState(ns, {
        level = 35,
        faction = "Alliance",
        mapId = stvMap,
        x = 35,
        y = 10,
    })

    local route = ns.RoutePlanner:PlanSync(state, {}, {
        soloOnly = true,
        hardcoreSafe = true,
        avoidZones = { [stvMap] = true },
        includeDungeons = false,
    })
    assert(route and route.steps and #route.steps > 0, "Constrained route should still produce valid steps outside STV")

    for _, step in ipairs(route.steps) do
        assert(step.mapId ~= stvMap, "avoidZones violated: routed step into STV (mapId " .. tostring(stvMap) .. ")")
        if step.questId then
            local q = ns.Data.Quests[step.questId]
            if q then
                assert(not q.isGroup, "soloOnly violated: group quest " .. tostring(q.id))
                assert(not q.isElite, "soloOnly violated: elite quest " .. tostring(q.id))
                assert(not q.isHardcoreRisky, "hardcoreSafe violated: risky quest " .. tostring(q.id))
            end
        end
    end
end)

-- 5. StepTracker: SkipCurrentStep() triggers clean replan & combat lockdown safety
test("StepTracker: SkipCurrentStep() replans cleanly & UI respects InCombatLockdown()", function()
    MockWoW.ResetState({ level = 12, faction = "Alliance", mapId = 1436, x = 56, y = 52 })
    ns.StepTracker:ForceReplan(true)
    MockWoW.FlushTimers()
    local beforeStep = ns.StepTracker:GetCurrentStep()
    assert(beforeStep, "Expected an active current step after ForceReplan")

    -- Test UI update during combat lockdown does NOT call SetAttribute
    MockWoW.state.inCombat = true
    MockWoW.state.protectedViolations = {}
    ns.StepTracker:SkipCurrentStep()
    MockWoW.FlushTimers()
    assert(#MockWoW.state.protectedViolations == 0,
        "UI violated InCombatLockdown() by calling SetAttribute during combat!")

    -- Exiting combat should cleanly flush deferred updates
    MockWoW.state.inCombat = false
    MockWoW.FireEvent("PLAYER_REGEN_ENABLED")

    local afterStep = ns.StepTracker:GetCurrentStep()
    assert(afterStep, "Expected a valid current step after SkipCurrentStep()")
end)

print(string.format("\nPlanner & UI Test Summary: %d passed, %d failed", passed, failed))
if failed > 0 then os.exit(1) end
