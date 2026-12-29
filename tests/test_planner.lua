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

-- 6. Regression: ZF Prep with active dungeon quests never routes into dungeon before all pre-quests
test("ZF Prep at Lv45 with active dungeon quests gathers all pre-quests before dungeon_ready", function()
    local state = makeState(ns, {
        level = 45,
        faction = "Alliance",
        mapId = 1446,
        x = 51.7,
        y = 28.4,
        activeQuests = {
            [2865] = { isComplete = false, objectives = {} }, -- Scarab Shells (dungeon)
            [3042] = { isComplete = false, objectives = {} }, -- Troll Temper (dungeon)
            [2768] = { isComplete = false, objectives = {} }, -- Divino-matic Rod (dungeon)
            [3520] = { isComplete = false, objectives = {} }, -- Screecher Spirits (pre-quest)
        },
    })

    local route = ns.RoutePlanner:PlanSync(state, { ZF = true }, {
        soloOnly = false,
        hardcoreSafe = false,
        avoidZones = {},
        includeDungeons = true,
    })
    assert(route and route.steps and #route.steps > 0, "RoutePlanner produced empty route for Lv45 ZF Prep")

    local dungeonReadyIdx = nil
    local seenPrepQuests = {}
    for idx, step in ipairs(route.steps) do
        if step.type == "objective" and step.questId then
            local q = ns.Data.Quests[step.questId]
            assert(not (q and q.isDungeon),
                string.format("Step %d prematurely routed dungeon-interior quest %d (%s) as outdoor objective!",
                    idx, step.questId, q and q.name or "?"))
        end
        if step.type == "dungeon_ready" and step.goalKey == "ZF" then
            dungeonReadyIdx = idx
        else
            if step.questId and not seenPrepQuests[step.questId] then
                seenPrepQuests[step.questId] = idx
            end
            if step.substeps then
                for _, sub in ipairs(step.substeps) do
                    if sub.questId and not seenPrepQuests[sub.questId] then
                        seenPrepQuests[sub.questId] = idx
                    end
                end
            end
        end
    end

    assert(dungeonReadyIdx, "Expected ZF dungeon_ready step after completing all pre-quests")
    assert(seenPrepQuests[3520] and seenPrepQuests[3520] < dungeonReadyIdx, "Screecher Spirits must be routed before dungeon_ready")
    assert(seenPrepQuests[3527] and seenPrepQuests[3527] < dungeonReadyIdx, "The Prophecy of Mosh'aru must be picked up before dungeon_ready")
    assert(seenPrepQuests[2846] and seenPrepQuests[2846] < dungeonReadyIdx, "Tiara of the Deep must be picked up before dungeon_ready")
    assert(seenPrepQuests[2770] and seenPrepQuests[2770] < dungeonReadyIdx, "Gahz'rilla must be picked up before dungeon_ready")
    assert(seenPrepQuests[29990] and seenPrepQuests[29990] < dungeonReadyIdx, "Mallet of Zul'Farrak must be completed before dungeon_ready")
end)

-- 7. Regression: Level-appropriate Tanaris routing at Lv45 does not send player to Lv49 Searing Gorge
test("Lv45 player in Tanaris routes level-appropriate Tanaris quests and avoids Lv49 Searing Gorge", function()
    local state = makeState(ns, {
        level = 45,
        faction = "Alliance",
        mapId = 1446,
        x = 51.7,
        y = 28.4,
        completedQuests = { [1690] = true },
        activeQuests = {
            [1691] = { isComplete = false, objectives = {} }, -- More Wastewander Justice
            [8365] = { isComplete = false, objectives = {} }, -- Pirate Hats Ahoy!
            [8366] = { isComplete = false, objectives = {} }, -- Southsea Shakedown
            [2875] = { isComplete = false, objectives = {} }, -- WANTED: Andre Firebeard
        },
    })

    local route = ns.RoutePlanner:PlanSync(state, {}, {
        soloOnly = false,
        hardcoreSafe = false,
        avoidZones = {},
        includeDungeons = true,
    })
    assert(route and route.steps and #route.steps > 0, "Expected non-empty Tanaris route at Lv45")
    assert(route.steps[1].mapId == 1446, "First step at Lv45 in Tanaris should stay in Tanaris, got map " .. tostring(route.steps[1].mapId))

    for _, step in ipairs(route.steps) do
        assert(step.questId ~= 7723, "Lv45 player should not be routed to Lv49 Searing Gorge quest 7723 (Curse These Fat Fingers)")
    end
end)

-- 8. StepTracker: UnskipLastStep() and ClearSkippedQuests() restore skipped steps cleanly
test("StepTracker: UnskipLastStep() and ClearSkippedQuests() restore skipped steps", function()
    MockWoW.ResetState({ level = 12, faction = "Alliance", mapId = 1436, x = 56, y = 52 })
    ns.StepTracker:ClearSkippedQuests()
    MockWoW.FlushTimers()
    local origStep = ns.StepTracker:GetCurrentStep()
    assert(origStep and origStep.questId, "Expected initial quest step")
    local origQuestId = origStep.questId

    assert(ns.StepTracker:SkipCurrentStep() == true, "SkipCurrentStep should return true")
    MockWoW.FlushTimers()
    assert(ns.StepTracker:GetSkippedCount() >= 1, "Expected skipped count >= 1 after skip")
    local afterSkip = ns.StepTracker:GetCurrentStep()
    assert(not afterSkip or afterSkip.questId ~= origQuestId, "Skipped quest should not remain current step")

    assert(ns.StepTracker:UnskipLastStep() == true, "UnskipLastStep should return true")
    MockWoW.FlushTimers()
    assert(ns.StepTracker:GetSkippedCount() == 0, "Expected skipped count == 0 after undoing only skip")
    local afterUndo = ns.StepTracker:GetCurrentStep()
    assert(afterUndo and afterUndo.questId == origQuestId, "Expected original quest step to be restored after UnskipLastStep()")

    -- Skip twice, then ClearSkippedQuests
    ns.StepTracker:SkipCurrentStep()
    ns.StepTracker:SkipCurrentStep()
    assert(ns.StepTracker:GetSkippedCount() >= 2, "Expected skipped count >= 2 after two skips")
    ns.StepTracker:ClearSkippedQuests()
    assert(ns.StepTracker:GetSkippedCount() == 0, "Expected skipped count == 0 after ClearSkippedQuests()")
end)

-- 9. Item-tracked quests: Sacred Mallet (9241) -> Mallet of Zul'Farrak (9240), Cozy Sleeping Bag (211527)
test("PlayerState tracks item-based quests (Mallet of Zul'Farrak & Cozy Sleeping Bag) via bag items", function()
    MockWoW.ResetState({ level = 45, faction = "Alliance", mapId = 1425, x = 49, y = 68 })

    -- Neither Sacred Mallet nor Mallet of Zul'Farrak: quest 29990 is neither active nor completed
    local snap0 = ns.PlayerState:Snapshot()
    assert(not snap0.activeQuests[29990], "Expected 29990 inactive without Sacred Mallet")
    assert(not snap0.completedQuests[29990], "Expected 29990 incomplete without Mallet of Zul'Farrak")

    -- Looting Sacred Mallet (9241) marks 29990 active (advances past Accept to Jintha'Alor)
    MockWoW.state.itemCounts[9241] = 1
    local snap1 = ns.PlayerState:Snapshot()
    assert(snap1.activeQuests[29990] ~= nil, "Expected 29990 active when Sacred Mallet (9241) is in bags")
    assert(not snap1.completedQuests[29990], "Expected 29990 still incomplete with only Sacred Mallet")
    assert(ns.PlayerState:IsQuestActive(29990) == true, "Expected IsQuestActive(29990) == true with Sacred Mallet")

    -- Crafting Mallet of Zul'Farrak (9240) marks 29990 completed and no longer active
    MockWoW.state.itemCounts[9241] = 0
    MockWoW.state.itemCounts[9240] = 1
    local snap2 = ns.PlayerState:Snapshot()
    assert(snap2.completedQuests[29990] == true, "Expected 29990 completed when Mallet of Zul'Farrak (9240) is owned")
    assert(snap2.activeQuests[29990] == nil, "Expected 29990 no longer active once Mallet of Zul'Farrak (9240) is owned")
    assert(ns.PlayerState:IsQuestCompleted(29990) == true, "Expected IsQuestCompleted(29990) == true with Mallet")

    local resolved = ns.GoalResolver:Resolve({ ZF = true }, snap2)
    assert(not resolved.requiredQuests[29990], "GoalResolver should not require 29990 once Mallet of Zul'Farrak is owned")

    -- Owning Cozy Sleeping Bag (211527) marks all SLEEPING_BAG milestone quests completed
    MockWoW.state.itemCounts[211527] = 1
    local snap3 = ns.PlayerState:Snapshot()
    for _, qid in ipairs({ 79007, 79008, 79192, 79974, 79975 }) do
        assert(snap3.completedQuests[qid] == true, "Expected Cozy Sleeping Bag quest " .. qid .. " completed when item 211527 is owned")
    end
end)

-- 10. Regression: No pointless same-zone hub-center travel when heading straight to outdoor objectives,
--     and same-zone hub travel uses hub name (e.g. Gadgetzan) instead of zone name (Tanaris)
test("Same-zone hub travel skips unnecessary hub detour and labels by hub name", function()
    local state = makeState(ns, {
        level = 45,
        faction = "A",
        mapId = 1446, -- Tanaris (Waterspring Field)
        x = 63.0,
        y = 36.6,
        completedQuests = {
            [1690] = true, [1691] = true, [2768] = true, [2865] = true, [3042] = true,
            [3520] = true, [3527] = true, [1707] = true, [2872] = true, [2945] = true,
        },
        activeQuests = {
            [8365] = { isComplete = false, objectives = {} }, -- Pirate Hats Ahoy!
            [8366] = { isComplete = false, objectives = {} }, -- Southsea Shakedown
            [2875] = { isComplete = false, objectives = {} }, -- WANTED: Andre Firebeard
        },
    })
    local route = ns.RoutePlanner:PlanSync(state, {}, {
        soloOnly = false,
        hardcoreSafe = false,
        avoidZones = {},
        includeDungeons = false,
    })
    assert(route and route.steps and #route.steps > 0, "Expected non-empty Tanaris route")
    assert(route.steps[1].type ~= "travel", "Should not emit a same-zone hub travel step when no pickups are needed, got: " .. tostring(route.steps[1].title))

    -- When a pickup IS needed in Gadgetzan from far away in Tanaris, travel step should say Gadgetzan, not Tanaris
    local pickupState = makeState(ns, {
        level = 45,
        faction = "A",
        mapId = 1446,
        x = 70.0,
        y = 50.0,
        completedQuests = {},
        activeQuests = {},
    })
    local pickupRoute = ns.RoutePlanner:PlanSync(pickupState, {}, {
        soloOnly = false,
        hardcoreSafe = false,
        avoidZones = {},
        includeDungeons = false,
    })
    assert(pickupRoute and pickupRoute.steps and #pickupRoute.steps > 0, "Expected non-empty pickup route")
    if pickupRoute.steps[1].type == "travel" then
        assert(pickupRoute.steps[1].title:find("Gadgetzan", 1, true), "Expected same-zone travel title to name hub 'Gadgetzan', got: " .. tostring(pickupRoute.steps[1].title))
    end
end)

-- 11. Straight to dungeon mode skips unrelated open-world quests until pinned dungeon is ready
test("Straight to dungeon mode routes only pinned dungeon prep quests before dungeon_ready", function()
    local state = makeState(ns, {
        level = 45,
        faction = "A",
        mapId = 1446, -- Tanaris
        x = 63.0,
        y = 36.6,
        completedQuests = { [29990] = true }, -- Mallet of Zul'Farrak owned
        activeQuests = {
            [2768] = { isComplete = false, objectives = {} }, -- Divino-matic Rod
            [2770] = { isComplete = false, objectives = {} }, -- Gahz'rilla
            [2846] = { isComplete = false, objectives = {} }, -- Tiara of the Deep
            [2865] = { isComplete = false, objectives = {} }, -- Scarab Shells
            [3042] = { isComplete = false, objectives = {} }, -- Troll Temper
            [3520] = { isComplete = false, objectives = {} }, -- Screecher Spirits (ZF prereq)
            -- Unrelated open-world Tanaris quests that should be skipped in Straight-to-Dungeon mode:
            [8365] = { isComplete = false, objectives = {} }, -- Pirate Hats Ahoy!
            [8366] = { isComplete = false, objectives = {} }, -- Southsea Shakedown
            [2875] = { isComplete = false, objectives = {} }, -- WANTED: Andre Firebeard
        },
    })
    local route = ns.RoutePlanner:PlanSync(state, { ZF = true }, {
        soloOnly = false,
        hardcoreSafe = false,
        avoidZones = {},
        includeDungeons = true,
        straightToDungeon = true,
    })
    assert(route and route.steps and #route.steps > 0, "Expected non-empty straightToDungeon route")

    local dungeonReadyIdx = nil
    local seenBeforeReady = {}
    for i, step in ipairs(route.steps) do
        if step.type == "dungeon_ready" and step.goalKey == "ZF" then
            dungeonReadyIdx = i
            break
        end
        if step.questId then
            seenBeforeReady[step.questId] = true
        end
        if step.substeps then
            for _, sub in ipairs(step.substeps) do
                if sub.questId then
                    seenBeforeReady[sub.questId] = true
                end
            end
        end
    end
    assert(dungeonReadyIdx, "Expected ZF dungeon_ready step in straightToDungeon mode")
    assert(seenBeforeReady[3520], "Expected Screecher Spirits (3520) before dungeon_ready")
    assert(seenBeforeReady[3527], "Expected The Prophecy of Mosh'aru (3527) before dungeon_ready")
    assert(seenBeforeReady[96770], "Expected The Witch Doctor's Head (96770) before dungeon_ready")
    assert(seenBeforeReady[2991], "Expected Nekrum's Medallion (2991) before dungeon_ready")
    for _, unrelatedQid in ipairs({ 8365, 8366, 2875 }) do
        assert(not seenBeforeReady[unrelatedQid], "Unrelated open-world quest " .. unrelatedQid .. " should not be routed before dungeon_ready in straightToDungeon mode")
    end
end)

-- 12. Hearthstone step advances and replans route immediately when used
test("Hearthstone completion triggers route replan and clears hearthstone step", function()
    MockWoW.ResetState({
        level = 30,
        faction = "Alliance",
        mapId = 1446, -- Tanaris (far from EK)
        x = 50,
        y = 50,
        bindLocation = "Southshore",
        hearthCDStart = 0,
        hearthCDDuration = 0,
        time = 1000,
    })

    -- Simulate a route whose current step is a Hearthstone step to Southshore
    local mockRoute = {
        steps = {
            {
                id = "step_hearth_1",
                type = "travel",
                travelMode = "hearthstone",
                title = "Use Hearthstone to Southshore Inn",
                mapId = 1424,
                x = 51.2,
                y = 58.9,
                itemUse = 6948,
                substeps = { { text = "Use Hearthstone -> Southshore Inn", done = false } },
            },
            {
                id = "step_after_2",
                type = "travel",
                travelMode = "walk",
                title = "Travel to Southshore",
                mapId = 1424,
                x = 49.3,
                y = 52.3,
                substeps = {},
            },
        },
        goalProgress = {},
    }
    ns.StepTracker:SetRoute(mockRoute, ns.PlayerState:Snapshot())
    local cur = ns.StepTracker:GetCurrentStep()
    assert(cur and cur.travelMode == "hearthstone", "Expected current step to be hearthstone before casting")

    -- Player uses Hearthstone: arrives in Hillsbrad (even slightly >12 units from inn coords) and Hearthstone goes on cooldown
    MockWoW.state.mapId = 1424
    MockWoW.state.x = 51.0
    MockWoW.state.y = 58.5
    MockWoW.state.hearthCDStart = 1000
    MockWoW.state.hearthCDDuration = 3600

    MockWoW.FireEvent("UNIT_SPELLCAST_SUCCEEDED", "player", "cast-guid-1", 8690)
    MockWoW.FireEvent("ZONE_CHANGED")
    MockWoW.FlushTimers()

    local afterStep = ns.StepTracker:GetCurrentStep()
    assert(afterStep, "Expected a replanned step after using Hearthstone")
    assert(afterStep.travelMode ~= "hearthstone", "Route should have replanned past Hearthstone step once Hearthstone is on cooldown, got: " .. tostring(afterStep.title))

    -- Also verify TravelGraph never emits "Hearthstone to Hearthstone to ..."
    local hsPath = ns.TravelGraph:FindPath(1446, 50, 50, 1424, 49.3, 52.3, {
        faction = "A",
        mountSpeed = 1.6,
        hearthBindZone = "Southshore",
        hearthCD = 0,
        discoveredFPs = {},
    })
    assert(hsPath and hsPath.legs and #hsPath.legs > 0, "Expected hearthstone path from Tanaris to Southshore")
    assert(hsPath.legs[1].mode == "hearthstone", "Expected first leg to be hearthstone")
    assert(not tostring(hsPath.legs[1].toName):find("Hearthstone to", 1, true),
        "Hearthstone leg toName should not repeat 'Hearthstone to', got: " .. tostring(hsPath.legs[1].toName))
end)

-- 13. Cross-zone ArrowFrame shows direction & distance on same continent (Southshore -> Dalaran)
test("ArrowFrame shows live direction and distance across zone borders on the same continent", function()
    local arrow = ns.UI.ArrowFrame
    arrow:Init()

    -- Mock world positions: Southshore (1424) at (X=100, Y=200), Dalaran/Alterac (1416) at (X=900, Y=200) -> 800 yds due North on EK (contId 0)
    MockWoW.ResetState({
        level = 32,
        faction = "Alliance",
        mapId = 1424, -- Hillsbrad Foothills (Southshore)
        x = 49.3,
        y = 52.3,
        facing = 0.0, -- Facing North
        worldPosResolver = function(mapId, pos)
            if mapId == 1424 then
                return 0, { x = 100, y = 200, GetXY = function(s) return s.x, s.y end }
            elseif mapId == 1416 then
                return 0, { x = 900, y = 200, GetXY = function(s) return s.x, s.y end }
            elseif mapId == 1446 then
                return 1, { x = -7000, y = -3500, GetXY = function(s) return s.x, s.y end }
            end
            return nil, nil
        end,
    })

    arrow:SetTarget({
        type = "objective",
        title = "Dalaran City",
        mapId = 1416, -- Alterac Mountains
        x = 20.4,
        y = 78.2,
        zoneName = "Alterac Mountains",
    })

    local distText = arrow.frame.distText:GetText()
    assert(distText == "800 yds", "Expected cross-zone same-continent distance '800 yds', got: " .. tostring(distText))
    assert(math.abs((arrow.frame.arrowTex._rotation or 99)) < 0.01,
        "Expected arrow pointing due North (rotation ~0), got: " .. tostring(arrow.frame.arrowTex._rotation))

    -- Now test target on a different continent (Kalimdor, contId 1)
    arrow:SetTarget({
        type = "objective",
        title = "Gadgetzan",
        mapId = 1446, -- Tanaris
        x = 51.0,
        y = 29.3,
        zoneName = "Tanaris",
    })
    local otherContText = arrow.frame.distText:GetText()
    assert(otherContText == "Other Continent", "Expected 'Other Continent' for cross-continent target, got: " .. tostring(otherContText))
end)

-- 14. Flight path routing & discovery: uses known FPs (merges multi-hop) instead of riding across continent
test("TravelGraph uses known flight paths (merged single flight) and AutoHelper records all reachable FPs", function()
    -- Test AutoHelper:RecordFlightPaths with GetTaxiMapID() + NumTaxiNodes()
    MockWoW.ResetState({
        level = 40,
        faction = "Alliance",
        mapId = 1424, -- Hillsbrad
        taxiMapId = 1415, -- EK continent taxi map
        taxiMapNodes = {
            [1415] = {
                { name = "Southshore, Hillsbrad", state = 0 }, -- Current
                { name = "Ironforge, Dun Morogh", state = 1 }, -- Reachable
                { name = "Light's Hope Chapel, Eastern Plaguelands", state = 2 }, -- Unreachable
            },
        },
        discoveredTaxiNodes = {
            { name = "Thelsamar, Loch Modan", type = "REACHABLE" },
        },
    })
    FreeXPCharDB.discoveredFPs = {}
    local newly = ns.AutoHelper:RecordFlightPaths()
    assert(#newly == 3, "Expected 3 newly discovered FPs (Southshore, Ironforge, Thelsamar), got " .. #newly)
    assert(FreeXPCharDB.discoveredFPs["fp_southshore"] == true, "Expected fp_southshore recorded")
    assert(FreeXPCharDB.discoveredFPs["fp_ironforge"] == true, "Expected fp_ironforge recorded")
    assert(FreeXPCharDB.discoveredFPs["fp_thelsamar"] == true, "Expected fp_thelsamar recorded")
    assert(not FreeXPCharDB.discoveredFPs["fp_lightshope"], "Unreachable FP should not be recorded")

    -- Test TravelGraph: Southshore -> Badlands (1418) with 60% mount and known FPs should fly Southshore -> Thelsamar (merged), then ride to Badlands
    local path = ns.TravelGraph:FindPath(1424, 49.3, 52.3, 1418, 53.8, 43.3, {
        faction = "A",
        mountSpeed = 1.6,
        discoveredFPs = {
            fp_southshore = true,
            fp_ironforge = true,
            fp_thelsamar = true,
        },
    })
    assert(path and path.reachable and path.legs and #path.legs >= 2, "Expected multi-leg FP + ride path to Badlands")

    local fpLegs = {}
    for _, leg in ipairs(path.legs) do
        if leg.mode == "fp" then
            table.insert(fpLegs, leg)
        end
    end
    assert(#fpLegs == 1, "Expected consecutive flight hops (Southshore -> Ironforge -> Thelsamar) to merge into 1 FP leg, got " .. #fpLegs)
    assert(fpLegs[1].toName == "Thelsamar", "Expected merged flight to land at Thelsamar, got: " .. tostring(fpLegs[1].toName))
    assert(path.legs[#path.legs].mapId == 1418, "Expected final leg to end in Badlands (1418)")
end)

-- 15. First-time overland travel emits Get Flight Path steps on the way and completes on FP discovery
test("Overland travel without FPs emits Get Flight Path steps on the way and completes on discovery", function()
    -- Alliance running from Ironforge (1455) to Badlands (1418) with NO discovered FPs should pass through Loch Modan (1432) and pick up Thelsamar FP
    local stateNoFPs = {
        faction = "A",
        mountSpeed = 1.6,
        discoveredFPs = {},
    }
    local path = ns.TravelGraph:FindPath(1455, 55.6, 47.8, 1418, 53.8, 43.3, stateNoFPs)
    assert(path and path.legs and #path.legs >= 1, "Expected overland path from Ironforge to Badlands")
    local firstLeg = path.legs[1]
    local fpsOnWay = ns.TravelGraph:FindUndiscoveredFPsOnLeg(firstLeg, {}, "A", nil, nil)
    local foundThelsamar = false
    for _, fp in ipairs(fpsOnWay) do
        if fp.id == "fp_thelsamar" then
            foundThelsamar = true
            break
        end
    end
    assert(foundThelsamar, "Expected fp_thelsamar to be detected as an undiscovered FP on the way from Ironforge to Badlands")

    -- Verify StepTracker completes a get_fp step as soon as the FP is discovered
    local fpRoute = {
        steps = {
            {
                id = "step_get_fp_thelsamar",
                type = "travel",
                travelMode = "get_fp",
                fpNodeId = "fp_thelsamar",
                title = "Get Flight Path: Thelsamar",
                mapId = 1432,
                x = 33.9,
                y = 50.9,
                substeps = { { text = "Talk to Flight Master at Thelsamar", done = false } },
            },
            {
                id = "step_ride_badlands",
                type = "travel",
                travelMode = "ride",
                title = "Ride to Badlands",
                mapId = 1418,
                x = 53.8,
                y = 43.3,
                substeps = {},
            },
        },
        goalProgress = {},
    }
    MockWoW.ResetState({ level = 38, faction = "Alliance", mapId = 1432, x = 33.9, y = 50.9 })
    FreeXPCharDB.discoveredFPs = {}
    ns.StepTracker:SetRoute(fpRoute, ns.PlayerState:Snapshot())
    local stepBefore = ns.StepTracker:GetCurrentStep()
    assert(stepBefore and stepBefore.fpNodeId == "fp_thelsamar", "Expected get_fp step to remain active before discovering FP")

    -- Discover fp_thelsamar and evaluate progress
    FreeXPCharDB.discoveredFPs["fp_thelsamar"] = true
    ns.StepTracker:EvaluateProgress(ns.PlayerState:Snapshot())
    local stepAfter = ns.StepTracker:GetCurrentStep()
    assert(stepAfter and stepAfter.id == "step_ride_badlands", "Expected StepTracker to advance past get_fp step once fp_thelsamar is discovered")
end)

-- 16. World Map Pin shows waypoint on both zone map and continent map, hides on unrelated map
test("MapPin displays waypoint on WorldMapFrame for zone and continent maps", function()
    local mapPin = ns.UI.MapPin
    assert(mapPin, "ns.UI.MapPin missing")

    MockWoW.ResetState({
        level = 32,
        faction = "Alliance",
        mapId = 1424,
        worldPosResolver = function(mapId, pos)
            if mapId == 1416 then
                return 0, { x = 900, y = 200, GetXY = function(s) return s.x, s.y end }
            end
            return nil, nil
        end,
        mapPosResolver = function(contId, worldPos, displayMapId)
            if contId == 0 and displayMapId == 1415 then -- Eastern Kingdoms continent map
                return 1415, { x = 0.44, y = 0.38, GetXY = function(s) return s.x, s.y end }
            end
            return nil, nil
        end,
    })

    mapPin:Init()
    WorldMapFrame:SetMapID(1416) -- Alterac Mountains
    mapPin:SetTarget({
        type = "objective",
        title = "Dalaran City",
        subtitle = "Alterac Mountains",
        mapId = 1416,
        x = 20.4,
        y = 78.2,
    })
    assert(mapPin.pin and mapPin.pin:IsShown(), "Expected MapPin to be visible when viewing target zone map")
    local _, _, _, px, py = mapPin.pin:GetPoint(1)
    assert(math.abs(px - 204) < 1 and math.abs(py - (-78.2 * 6.67)) < 2,
        string.format("Unexpected zone pin coords: (%.1f, %.1f)", px or 0, py or 0))

    -- Switching World Map to Eastern Kingdoms (1415) should project pin onto continent map
    WorldMapFrame:SetMapID(1415)
    assert(mapPin.pin:IsShown(), "Expected MapPin to remain visible when viewing parent continent map (1415)")
    local _, _, _, cx, cy = mapPin.pin:GetPoint(1)
    assert(math.abs(cx - 440) < 1, "Expected continent pin X ~440, got " .. tostring(cx))

    -- Switching to an unrelated map (Kalimdor 1414) should hide the pin
    WorldMapFrame:SetMapID(1414)
    assert(not mapPin.pin:IsShown(), "Expected MapPin to hide when viewing unrelated continent map (1414)")
end)

-- 17. Drop-started and object-started quests show clear kill/loot and interact instructions
test("Drop-started and object-started quests show clear mob-drop and interact instructions", function()
    -- Lv45 Alliance in Hinterlands with ZF pinned and without Sacred Mallet -> should tell player to Kill Qiaga the Keeper for Sacred Mallet
    local state = makeState(ns, {
        level = 45,
        faction = "Alliance",
        mapId = 1425, -- The Hinterlands
        x = 49.0,
        y = 68.0,
        completedQuests = {},
        activeQuests = {},
    })
    local route = ns.RoutePlanner:PlanSync(state, { ZF = true }, {
        soloOnly = false,
        hardcoreSafe = false,
        avoidZones = {},
        includeDungeons = true,
        straightToDungeon = true,
    })
    local malletPickup = nil
    for _, step in ipairs(route.steps) do
        if step.type == "pickup" and step.questId == 29990 then
            malletPickup = step
            break
        end
    end
    assert(malletPickup, "Expected pickup step for Mallet of Zul'Farrak (29990)")
    assert(malletPickup.title:find("Kill Qiaga the Keeper", 1, true),
        "Expected drop pickup title to say 'Kill Qiaga the Keeper...', got: " .. tostring(malletPickup.title))
    assert(malletPickup.npcName == "Qiaga the Keeper",
        "Expected drop pickup npcName to be clean mob name 'Qiaga the Keeper', got: " .. tostring(malletPickup.npcName))
    assert(malletPickup.substeps[1] and malletPickup.substeps[1].text:find("Kill Qiaga the Keeper", 1, true),
        "Expected substep to clearly instruct killing mob for drop, got: " .. tostring(malletPickup.substeps[1] and malletPickup.substeps[1].text))

    -- Wanted Poster quest (2875 WANTED: Andre Firebeard) in Tanaris should show Inspect Wanted Poster and nil npcName
    local tanarisState = makeState(ns, {
        level = 45,
        faction = "Alliance",
        mapId = 1446,
        x = 51.5,
        y = 28.0,
        completedQuests = {},
        activeQuests = {},
    })
    local tanarisRoute = ns.RoutePlanner:PlanSync(tanarisState, {}, {
        soloOnly = false,
        hardcoreSafe = false,
        avoidZones = {},
        includeDungeons = false,
    })
    local posterPickup = nil
    for _, step in ipairs(tanarisRoute.steps) do
        if step.type == "pickup" and step.questId == 2875 then
            posterPickup = step
            break
        end
    end
    assert(posterPickup, "Expected pickup step for WANTED: Andre Firebeard (2875)")
    assert(posterPickup.title:find("Inspect Wanted Poster", 1, true),
        "Expected object pickup title to say 'Inspect Wanted Poster...', got: " .. tostring(posterPickup.title))
    assert(posterPickup.npcName == nil, "Object pickup should not set targetable npcName")
end)

-- 18. Regression: Never route unpinned dungeon quests or inside-dungeon pickups as outdoor steps
test("Unpinned dungeon quests and inside-dungeon pickups are never routed as outdoor pickups", function()
    -- Exact screenshot scenario: Lv46 Alliance in Badlands with NO pinned goals
    local badlandsState = makeState(ns, {
        level = 46,
        faction = "Alliance",
        mapId = 1418, -- Badlands
        x = 46.8,
        y = 13.2,
        completedQuests = {},
        activeQuests = {},
    })
    local unpinnedRoute = ns.RoutePlanner:PlanSync(badlandsState, {}, {
        soloOnly = false,
        hardcoreSafe = false,
        avoidZones = {},
        includeDungeons = true,
    })
    assert(unpinnedRoute and unpinnedRoute.steps and #unpinnedRoute.steps > 0, "Expected non-empty route in Badlands")
    for _, step in ipairs(unpinnedRoute.steps) do
        if step.type == "pickup" and step.questId then
            local q = ns.Data.Quests[step.questId]
            assert(not (q and q.isDungeon),
                string.format("Unpinned dungeon quest %d (%s) should not be routed without pinning its dungeon goal!",
                    step.questId, q and q.name or "?"))
        end
    end

    -- Now pin Uldaman (ULDA): outdoor pre-quests should be labeled [Uldaman Prep],
    -- while inside-dungeon pickups (2198 Shattered Necklace, 2278 Platinum Discs, 2240 Hidden Chamber, 722 Amulet of Secrets)
    -- must NEVER be routed as outdoor pickups!
    local uldaRoute = ns.RoutePlanner:PlanSync(badlandsState, { ULDA = true }, {
        soloOnly = false,
        hardcoreSafe = false,
        avoidZones = {},
        includeDungeons = true,
        straightToDungeon = true,
    })
    assert(uldaRoute and uldaRoute.steps and #uldaRoute.steps > 0, "Expected non-empty Uldaman prep route")
    local forbiddenInside = { [2198] = true, [2278] = true, [2240] = true, [722] = true }
    local sawUldaPrepLabel = false
    for _, step in ipairs(uldaRoute.steps) do
        if step.type == "pickup" then
            assert(not forbiddenInside[step.questId],
                "Inside-dungeon pickup quest " .. tostring(step.questId) .. " must never be routed as an outdoor pickup!")
            if step.subtitle and step.subtitle:find("[Uldaman Prep]", 1, true) then
                sawUldaPrepLabel = true
            end
        end
    end
    assert(sawUldaPrepLabel, "Expected Uldaman outdoor pre-quest pickups to be clearly labeled '[Uldaman Prep]'")
end)

-- 19. Regression: Cross-zone travel step completes immediately on entering target zone (never forces riding into Kargath)
test("Cross-zone travel completes immediately on entering destination zone and targets faction quest coords", function()
    -- Alliance player in Loch Modan (1432) heading to Badlands (1418) for Uldaman prep
    local lochState = makeState(ns, {
        level = 42,
        faction = "Alliance",
        mapId = 1432, -- Loch Modan
        x = 45.0,
        y = 85.0,
        discoveredFPs = { fp_thelsamar = true },
        completedQuests = {},
        activeQuests = {},
    })
    local route = ns.RoutePlanner:PlanSync(lochState, { ULDA = true }, {
        soloOnly = false,
        hardcoreSafe = false,
        avoidZones = {},
        includeDungeons = true,
        straightToDungeon = true,
    })
    local badlandsTravel = nil
    for _, step in ipairs(route.steps) do
        if step.type == "travel" and step.mapId == 1418 and step.travelMode ~= "get_fp" then
            badlandsTravel = step
            break
        end
    end
    assert(badlandsTravel, "Expected a cross-zone travel step into Badlands (1418)")
    assert(badlandsTravel.completeOnZoneEnter == true, "Cross-zone destination travel step must set completeOnZoneEnter = true")
    assert(not (badlandsTravel.x <= 6 and badlandsTravel.y >= 40 and badlandsTravel.y <= 50),
        string.format("Alliance travel into Badlands should not target Horde Kargath (4.0, 44.8), got (%.1f, %.1f)",
            badlandsTravel.x or 0, badlandsTravel.y or 0))

    -- Entering Badlands anywhere (e.g. northern border 53, 10 — far from step coords) immediately advances past the travel step
    local testRoute = {
        steps = {
            badlandsTravel,
            {
                id = "step_after_badlands",
                type = "pickup",
                questId = 2418,
                title = "Accept: Power Stones",
                mapId = 1418,
                x = 42.4,
                y = 52.8,
                substeps = { { text = "Accept: Power Stones", done = false, questId = 2418 } },
            },
        },
        goalProgress = {},
    }
    MockWoW.ResetState({ level = 42, faction = "Alliance", mapId = 1432, x = 45, y = 85 })
    ns.StepTracker:SetRoute(testRoute, ns.PlayerState:Snapshot())
    assert(ns.StepTracker:GetCurrentStep().type == "travel", "Expected travel step active while still in Loch Modan")

    -- Cross border into Badlands at (53, 10)
    MockWoW.state.mapId = 1418
    MockWoW.state.x = 53.0
    MockWoW.state.y = 10.0
    MockWoW.FireEvent("ZONE_CHANGED_NEW_AREA")
    local nextStep = ns.StepTracker:GetCurrentStep()
    assert(nextStep and nextStep.id == "step_after_badlands",
        "Expected travel step to complete immediately upon entering Badlands, still on: " .. tostring(nextStep and nextStep.title))
end)

-- 20. Regression: Prefer destination-zone FP (Nijel's Point) over adjacent-zone FP (Thalanaar) and order pickups spatially
test("Theramore to Desolace flies to Nijel's Point (not Thalanaar) and picks up local quests before Twisted Evils", function()
    local fps = {
        fp_theramore = true,
        fp_thalanaar = true,
        fp_nijel = true,
        fp_feathermoon = true,
        fp_gadgetzan = true,
        fp_auberdine = true,
        fp_stonetalon_peak = true,
    }
    local state = makeState(ns, {
        level = 46,
        faction = "Alliance",
        mapId = 1445, -- Dustwallow Marsh (Theramore)
        x = 67.5,
        y = 51.3,
        mountSpeed = 1.6,
        discoveredFPs = fps,
        completedQuests = {},
        activeQuests = {
            [7070] = { isComplete = false, objectives = {} }, -- Shadowshard Fragments already picked up
        },
    })

    -- Direct TravelGraph check to Willow (62.2, 39.6) in Desolace
    local path = ns.TravelGraph:FindPath(1445, 67.5, 51.3, 1443, 62.2, 39.6, state)
    assert(path and path.legs and #path.legs >= 1, "Expected valid path from Theramore to Desolace")
    assert(path.legs[1].mode == "fp" and path.legs[1].toNodeId == "fp_nijel",
        "Expected flight to fp_nijel instead of adjacent-zone fp_thalanaar, got: " .. tostring(path.legs[1].toNodeId))

    -- Full route check: Nijel's Point pickups (7041, 7065) must come BEFORE Twisted Evils (7028, far south)
    local route = ns.RoutePlanner:PlanSync(state, { MARA = true }, {
        soloOnly = false,
        hardcoreSafe = false,
        avoidZones = {},
        includeDungeons = true,
        straightToDungeon = true,
    })
    assert(route and route.steps and #route.steps > 0, "Expected Maraudon prep route")
    local idx7041, idx7065, idx7028 = nil, nil, nil
    for i, step in ipairs(route.steps) do
        if step.type == "travel" and step.travelMode == "fp" then
            assert(not (step.title and step.title:find("Thalanaar", 1, true)),
                "Should not fly to Thalanaar when Nijel's Point is known: " .. tostring(step.title))
        end
        if step.type == "pickup" then
            if step.questId == 7041 then idx7041 = i
            elseif step.questId == 7065 then idx7065 = i
            elseif step.questId == 7028 then idx7028 = i
            end
        end
    end
    assert(idx7041 and idx7065 and idx7028, "Expected all three Desolace Maraudon pickups (7041, 7065, 7028)")
    assert(idx7041 < idx7028 and idx7065 < idx7028,
        string.format("Expected Nijel's Point pickups (7041@%d, 7065@%d) before south Twisted Evils (7028@%d)", idx7041, idx7065, idx7028))
end)

-- 21. Regression: AutoHelper FP sync message reports both newly synced count and total known count
test("AutoHelper RecordFlightPaths reports both new and total known flight paths", function()
    ns.charDB.discoveredFPs = { fp_stormwind = true, fp_ironforge = true }
    local printed = nil
    local origPrint = ns.Print
    ns.Print = function(_, msg) printed = tostring(msg) end

    local origC_TaxiMap = _G.C_TaxiMap
    local origNumTaxiNodes = _G.NumTaxiNodes
    local origTaxiNodeName = _G.TaxiNodeName
    local origTaxiNodeGetType = _G.TaxiNodeGetType

    _G.C_TaxiMap = nil
    _G.NumTaxiNodes = function() return 3 end
    local mockNodes = {
        { name = "Stormwind, Elwynn", typ = "REACHABLE" },
        { name = "Theramore, Dustwallow Marsh", typ = "CURRENT" },
        { name = "Nijel's Point, Desolace", typ = "REACHABLE" },
    }
    _G.TaxiNodeName = function(i) return mockNodes[i].name end
    _G.TaxiNodeGetType = function(i) return mockNodes[i].typ end

    local added = ns.AutoHelper:RecordFlightPaths()

    ns.Print = origPrint
    _G.C_TaxiMap = origC_TaxiMap
    _G.NumTaxiNodes = origNumTaxiNodes
    _G.TaxiNodeName = origTaxiNodeName
    _G.TaxiNodeGetType = origTaxiNodeGetType

    assert(#added == 2, "Expected 2 newly synced FPs, got " .. tostring(#added))
    assert(printed and printed:find("2 new", 1, true) and printed:find("4 total", 1, true),
        "Expected sync message to report '2 new' and '4 total', got: " .. tostring(printed))
end)

-- 22. /fxp bug opens copyable modal with addon version & full state dump, and /fxp debug includes version
test("/fxp bug modal and /fxp debug include addon version and full state snapshot", function()
    MockWoW.ResetState({
        level = 42,
        xp = 12345,
        xpMax = 95800,
        restedXP = 47900,
        faction = "Alliance",
        race = "Human",
        className = "Mage",
        classFile = "MAGE",
        mapId = 1446,
        x = 52.4,
        y = 28.1,
        bindLocation = "Gadgetzan",
    })
    ns.charDB.pinnedGoals = { ZF = true }
    ns.charDB.skippedQuests = { [2768] = true }
    ns.charDB.constraints.soloOnly = true
    ns.charDB.constraints.avoidZones = { STV = true }
    ns.StepTracker.activeRoute = {
        steps = {
            {
                type = "pickup",
                title = "Pick up Tiara of the Deep",
                questId = 2846,
                mapId = 1446,
                x = 51.5,
                y = 26.8,
                hubId = "gadgetzan",
            },
        },
    }
    ns.StepTracker.currentStepIndex = 1

    -- Invoke /fxp bug
    ns.Init:HandleSlashCommand("bug")
    local bugUI = ns.UI.BugReportFrame
    assert(bugUI and bugUI.frame and bugUI.frame:IsShown(), "Expected /fxp bug to show BugReportFrame")
    assert(bugUI.editBox and bugUI.editBox._focused, "Expected /fxp bug EditBox to be focused")
    assert(bugUI.editBox._highlighted ~= nil, "Expected /fxp bug EditBox text to be highlighted for Ctrl+C")

    local dump = bugUI.editBox:GetText()
    assert(dump:find("FreeXP Version: " .. ns:GetAddonVersion(), 1, true), "Missing FreeXP Version in dump: " .. dump)
    assert(dump:find("Lv42", 1, true), "Missing player level in dump: " .. dump)
    assert(dump:find("Map 1446", 1, true), "Missing mapId in dump: " .. dump)
    assert(dump:find("Pinned Goals: ZF", 1, true), "Missing pinned goals in dump: " .. dump)
    assert(dump:find("soloOnly=true", 1, true), "Missing constraints in dump: " .. dump)
    assert(dump:find("avoidZones=[STV]", 1, true), "Missing avoidZones in dump: " .. dump)
    assert(dump:find("Skipped Quests: 2768", 1, true), "Missing skipped quests in dump: " .. dump)
    assert(dump:find("Active Route: Step 1/1", 1, true), "Missing active route in dump: " .. dump)
    assert(dump:find("questId=2846", 1, true), "Missing current step questId in dump: " .. dump)

    -- Invoke /fxp debug (ensure toggling on prints version)
    ns.db.debug = false
    local debugMessages = {}
    local origPrint = ns.Print
    ns.Print = function(_, ...)
        local parts = {}
        for i = 1, select("#", ...) do parts[i] = tostring(select(i, ...)) end
        table.insert(debugMessages, table.concat(parts, " "))
    end
    ns.Init:HandleSlashCommand("debug")
    ns.Print = origPrint

    local combined = table.concat(debugMessages, "\n")
    assert(combined:find("v" .. ns:GetAddonVersion(), 1, true), "Expected /fxp debug output to include addon version: " .. combined)
    ns.db.debug = false
    bugUI:Hide()
end)

-- 23. Regression: Local Tanaris objectives & turn-ins finish before cross-continent objectives (The Ancient Egg)
test("Tanaris local objectives & turn-ins complete before cross-continent The Ancient Egg", function()
    -- Mark other Gadgetzan pickups as completed so we focus cleanly on the player's active quest log
    local completed = {
        [992] = true, [1690] = true, [1691] = true, [1707] = true,
        [2875] = true, [8365] = true, [8366] = true, [3444] = true,
        [3520] = true, [3527] = true, [3446] = true, [3447] = true,
        [3528] = true, [2865] = true, [3042] = true, [2768] = true,
    }
    local state = makeState(ns, {
        level = 48,
        faction = "Horde",
        mapId = 1446, -- Tanaris (Thistleshrub Valley)
        x = 28.1,
        y = 67.1,
        completedQuests = completed,
        activeQuests = {
            [3362] = { -- Thistleshrub Valley (6/8, 6/8)
                isComplete = false,
                objectives = {
                    { text = "6/8 Gnarled Thistleshrub slain", fulfilled = 6, required = 8, finished = false },
                    { text = "6/8 Thistleshrub Rootshaper slain", fulfilled = 6, required = 8, finished = false },
                },
            },
            [82] = { isComplete = false, objectives = { { fulfilled = 0, required = 5, finished = false } } }, -- Noxious Lair Investigation
            [97536] = { isComplete = false, objectives = { { fulfilled = 0, required = 5, finished = false } } }, -- Gnomish Garbage
            [2605] = { isComplete = true, objectives = {} }, -- The Thirsty Goblin
            [5863] = { isComplete = true, objectives = {} }, -- The Dunemaul Compound
            [97530] = { isComplete = true, objectives = {} }, -- Dunemaul Dues
            [3161] = { isComplete = true, objectives = {} }, -- Gahz'ridian
            [351] = { isComplete = true, objectives = {} }, -- Find OOX-17/TN!
            [2874] = { isComplete = true, objectives = {} }, -- Deliver to MacKinley (turn-in in Booty Bay, STV 1434)
            [4787] = { isComplete = false, objectives = { { fulfilled = 0, required = 1, finished = false } } }, -- The Ancient Egg (Hinterlands 1425)
        },
    })

    local route = ns.RoutePlanner:PlanSync(state, {}, {
        soloOnly = false,
        hardcoreSafe = false,
        avoidZones = {},
        includeDungeons = true,
    })
    assert(route and route.steps and #route.steps > 0, "Expected non-empty route for Tanaris Lv48 scenario")

    -- Step 1 must finish Thistleshrub Valley right where the player is standing (not cross-continent Ancient Egg!)
    assert(route.steps[1].type == "objective" and route.steps[1].questId == 3362,
        "Expected Step 1 to finish Thistleshrub Valley (3362), got: " .. tostring(route.steps[1].type) .. " / " .. tostring(route.steps[1].title))
    assert(route.steps[1].mapId == 1446, "Expected Step 1 in Tanaris (1446), got mapId " .. tostring(route.steps[1].mapId))

    local firstNonTanarisIdx = nil
    local seenLocalTurnin = {}
    for idx, step in ipairs(route.steps) do
        if step.mapId ~= 1446 and not firstNonTanarisIdx then
            firstNonTanarisIdx = idx
        end
        if step.type == "objective" and step.questId == 4787 then
            assert(step.mapId == 1425, "The Ancient Egg objective must be on Hinterlands mapId 1425")
            assert(step.subtitle == "The Hinterlands", "The Ancient Egg subtitle must be The Hinterlands, got: " .. tostring(step.subtitle))
        end
        if step.type == "turnin" then
            for _, sub in ipairs(step.substeps or {}) do
                if sub.questId then
                    seenLocalTurnin[sub.questId] = { idx = idx, mapId = step.mapId }
                end
            end
        end
    end

    -- All local Tanaris turn-ins must occur in Tanaris BEFORE leaving Tanaris
    for _, qid in ipairs({ 3362, 2605, 5863, 97530, 3161, 351 }) do
        local rec = seenLocalTurnin[qid]
        assert(rec, "Expected Tanaris turn-in for quest " .. tostring(qid))
        assert(rec.mapId == 1446, "Expected quest " .. tostring(qid) .. " turned in at Tanaris (1446), got " .. tostring(rec.mapId))
        if firstNonTanarisIdx then
            assert(rec.idx < firstNonTanarisIdx,
                "Expected Tanaris turn-in for quest " .. tostring(qid) .. " (step " .. tostring(rec.idx) .. ") before leaving Tanaris (step " .. tostring(firstNonTanarisIdx) .. ")")
        end
    end

    -- Deliver to MacKinley (2874) must never be turned in at Tanaris
    if seenLocalTurnin[2874] then
        assert(seenLocalTurnin[2874].mapId == 1434, "Deliver to MacKinley must turn in at STV (1434), got " .. tostring(seenLocalTurnin[2874].mapId))
    end
end)

-- 24. QuestieBridge: live QuestieDB (contract 8) indexing, lazy hydration, and diagnostics
test("QuestieBridge indexes QuestieDB quests into hubs and hydrates on demand", function()
    assert(ns.QuestieBridge and ns.QuestieBridge:IsReady(), "Expected QuestieBridge to be initialized from GetLibQuestieDB")
    local st = ns.QuestieBridge:GetStatus()
    assert(st.hasLibQuestieDB == true, "Expected QuestieBridge status hasLibQuestieDB=true")
    assert(st.indexedQuests >= 300, "Expected at least 300 indexed quests from QuestieDB, got " .. tostring(st.indexedQuests))

    -- Verify Tanaris hub dynamically received QuestieDB quests (including Classic + Forever quests)
    local tanarisHub = ns.Data.Hubs["tanaris_gadgetzan"]
    assert(tanarisHub and tanarisHub.questIds and #tanarisHub.questIds >= 20, "Expected tanaris_gadgetzan to have dynamically indexed quests")

    -- Lazy hydration of Classic & Forever quests from QuestieDB
    local qThistle = ns.Data.Quests[3362]
    assert(qThistle and qThistle.name == "Thistleshrub Valley" and qThistle.xp == 4850 and qThistle.zoneMapId == 1446,
        "Expected Thistleshrub Valley (3362) hydrated from QuestieDB")
    local qDues = ns.Data.Quests[97530]
    assert(qDues and qDues.name == "Dunemaul Dues" and qDues.zoneMapId == 1446,
        "Expected Forever quest Dunemaul Dues (97530) hydrated from QuestieDB")

    -- Special non-quest item step (Mallet of Zul'Farrak) remains available via SpecialQuests
    local qMallet = ns.Data.Quests[29990]
    assert(qMallet and qMallet.activeItemId == 9241 and qMallet.completionItemId == 9240,
        "Expected Mallet of Zul'Farrak (29990) available via SpecialQuests")

    -- Bug report dump includes QuestieDB connection diagnostics
    ns.Init:HandleSlashCommand("bug")
    local dump = ns.UI.BugReportFrame.editBox:GetText()
    assert(dump:find("QuestieDB: connected=true", 1, true), "Expected QuestieDB status in bug report dump: " .. dump)
    ns.UI.BugReportFrame:Hide()
end)

print(string.format("\nPlanner & UI Test Summary: %d passed, %d failed", passed, failed))
if failed > 0 then os.exit(1) end
