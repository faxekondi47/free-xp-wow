-- Unit tests for FreeXP WoW: Forever XP Model (Core/XPModel.lua)
-- Run via: lua tests/test_xp_model.lua

package.path = "./?.lua;./tests/?.lua;" .. package.path
local MockWoW = require("wow_api_mock")
MockWoW.InstallGlobals()

local ns = {}
local function loadFile(path)
    local chunk, err = loadfile(path)
    assert(chunk, "Failed to load " .. path .. ": " .. tostring(err))
    chunk("FreeXP", ns)
end

loadFile("FreeXP/Core/Init.lua")
loadFile("FreeXP/Core/XPModel.lua")

local XP = ns.XPModel or (ns.Core and ns.Core.XPModel)
assert(XP, "XPModel not exported on ns.XPModel or ns.Core.XPModel")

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

local function assertNear(actual, expected, tol, msg)
    tol = tol or 1.0
    if math.abs(actual - expected) > tol then
        error(string.format("%s: expected ~%.3f (+/- %.3f), got %.3f", msg or "assertNear", expected, tol, actual))
    end
end

-- Helper to invoke method whether defined with : or .
local function callXP(methodName, ...)
    local fn = XP[methodName]
    assert(type(fn) == "function", "Missing XPModel method: " .. methodName)
    -- Try colon call (passing XP as self)
    return fn(XP, ...)
end

-- 1. Exact 1-60 XP Table (4,084,700 total)
test("XP table sums to exact 4,084,700 from level 1 to 60", function()
    local lv1 = callXP("GetXPToNextLevel", 1)
    local lv2 = callXP("GetXPToNextLevel", 2)
    local lv59 = callXP("GetXPToNextLevel", 59)
    local lv60 = callXP("GetXPToNextLevel", 60)

    assert(lv1 == 400, "Level 1 XP should be 400, got " .. tostring(lv1))
    assert(lv2 == 900, "Level 2 XP should be 900, got " .. tostring(lv2))
    assert(lv59 == 209800, "Level 59 XP should be 209800, got " .. tostring(lv59))
    assert(lv60 == 0, "Level 60 XP to next level should be 0, got " .. tostring(lv60))

    local total = 0
    for lvl = 1, 59 do
        local needed = callXP("GetXPToNextLevel", lvl)
        assert(type(needed) == "number" and needed > 0, "Invalid XP at level " .. lvl)
        total = total + needed
    end
    assert(total == 4084700, "Total 1-60 XP must be 4,084,700, got " .. tostring(total))
end)

-- 2. Equal-level mob XP, Forever green-mob penalty, and gray-mob 0 XP
test("Mob kill XP: equal-level base, Forever green penalty, and gray=0", function()
    local equalXP = callXP("GetMobKillXP", 20, 20, {})
    assertNear(equalXP, 145, 1, "Lv20 vs Lv20 base MXP should be 145")

    local greenXP = callXP("GetMobKillXP", 20, 16, {})
    assert(greenXP > 0 and greenXP < equalXP, "Lv20 vs Lv16 green mob should give reduced positive XP, got " .. tostring(greenXP))
    -- Classic Era Lv20 vs Lv16 with ZD=11 is 145 * (1 - 4/11) = ~92.27; Forever is steeper
    assert(greenXP < 95, "Forever green-mob penalty should be steeper than Classic equal-level, got " .. tostring(greenXP))

    local grayXP = callXP("GetMobKillXP", 20, 10, {})
    assert(grayXP == 0, "Gray mob (Lv20 vs Lv10) must give 0 XP, got " .. tostring(grayXP))
end)

-- 3. Quest XP Level Decay
test("Quest XP level decay (full <=+5, -20%/lvl, 10% floor, 0 at 60)", function()
    local q = { level = 20, xp = 1000, isDungeon = false }
    assertNear(callXP("GetQuestEffectiveXP", q, 20), 1000, 1, "Same level full XP")
    assertNear(callXP("GetQuestEffectiveXP", q, 25), 1000, 1, "+5 levels still full XP")
    assertNear(callXP("GetQuestEffectiveXP", q, 26), 800, 1, "+6 levels should be 80%")
    assertNear(callXP("GetQuestEffectiveXP", q, 27), 600, 1, "+7 levels should be 60%")
    assertNear(callXP("GetQuestEffectiveXP", q, 28), 400, 1, "+8 levels should be 40%")
    assertNear(callXP("GetQuestEffectiveXP", q, 29), 200, 1, "+9 levels should be 20%")
    assertNear(callXP("GetQuestEffectiveXP", q, 35), 100, 1, "Grey quest should floor at 10%")
    assertNear(callXP("GetQuestEffectiveXP", q, 60), 0, 0.1, "Level 60 cap gives 0 quest XP")
end)

-- 4. Dungeon XP Rebalance: 2.375x dungeon quests, 60% dungeon mobs, 13-level party rule
test("Dungeon rebalance: 2.375x dungeon quests, 60% dungeon mobs, 13-level rule", function()
    local normalQ = { level = 44, xp = 2000, isDungeon = false }
    local dungeonQ = { level = 44, xp = 2000, isDungeon = true }
    local normalXP = callXP("GetQuestEffectiveXP", normalQ, 44)
    local dungeonXP = callXP("GetQuestEffectiveXP", dungeonQ, 44)
    assertNear(dungeonXP, normalXP * 2.375, 2, "Dungeon quest should pay 2.375x base XP")

    local openMob = callXP("GetMobKillXP", 44, 44, { inDungeon = false, isDungeon = false })
    local dungMob = callXP("GetMobKillXP", 44, 44, { inDungeon = true, isDungeon = true })
    assertNear(dungMob, openMob * 0.60, 2, "Dungeon mob kill should pay 60% of open-world XP")

    local boostedMob = callXP("GetMobKillXP", 20, 20, {
        inDungeon = true,
        isDungeon = true,
        maxPartyLevel = 33,
        highestPartyLevel = 33,
    })
    assert(boostedMob == 0, "13-level party rule (Lv33 with Lv20 mob) must yield 0 XP, got " .. tostring(boostedMob))
end)

-- 5. Stacking Forever XP Buffs: Rested (2x), Well Fed (+5%), Cozy Sleeping Bag (+1-3%)
test("Stacking Forever XP buffs (Rested, Well Fed +5%, Cozy Sleeping Bag +1-3%)", function()
    local baseMult = callXP("GetKillXPMultiplier", {
        restedXP = 0,
        buffs = { wellFed = false, sleepingBagStacks = 0 },
    })
    assertNear(baseMult, 1.0, 0.01, "Base multiplier should be 1.0")

    local fedMult = callXP("GetKillXPMultiplier", {
        restedXP = 0,
        buffs = { wellFed = true, sleepingBagStacks = 0 },
    })
    assertNear(fedMult, 1.05, 0.01, "Well Fed should grant +5% XP")

    local bag1Mult = callXP("GetKillXPMultiplier", {
        restedXP = 0,
        buffs = { wellFed = false, sleepingBagStacks = 1 },
    })
    assertNear(bag1Mult, 1.01, 0.01, "Sleeping Bag 1 stack should grant +1% XP")

    local bag3Mult = callXP("GetKillXPMultiplier", {
        restedXP = 0,
        buffs = { wellFed = false, sleepingBagStacks = 3 },
    })
    assertNear(bag3Mult, 1.03, 0.01, "Sleeping Bag 3 stacks should grant +3% XP")

    local restedMult = callXP("GetKillXPMultiplier", {
        restedXP = 5000,
        restedRatio = 0.5,
        buffs = { wellFed = false, sleepingBagStacks = 0 },
    })
    assert(restedMult >= 1.99, "Rested XP should double kill XP (>= 2.0), got " .. tostring(restedMult))

    local stackedMult = callXP("GetKillXPMultiplier", {
        restedXP = 5000,
        restedRatio = 0.5,
        buffs = { wellFed = true, sleepingBagStacks = 3 },
    })
    assert(stackedMult > restedMult, "Stacked Rested + Well Fed + Sleeping Bag must exceed Rested alone")
end)

-- 6. Rested XP Cap (150% base / 180% with Legacy Well Rested) & Camp Tent (5%)
test("Rested cap (150% base, 180% Legacy Well Rested) and Camp Tent (5%)", function()
    local baseCapRatio = callXP("GetRestedCapRatio", 0)
    assertNear(baseCapRatio, 1.50, 0.001, "Base rested cap ratio should be 1.50 (150%)")

    local legacyCapRatio = callXP("GetRestedCapRatio", 5)
    assertNear(legacyCapRatio, 1.80, 0.001, "Legacy Well Rested (5 ranks) cap ratio should be 1.80 (180%)")

    local lv20XP = callXP("GetXPToNextLevel", 20)
    local tentBonus = callXP("GetCampTentRestedBonus", 20)
    assertNear(tentBonus, lv20XP * 0.05, 1, "Camp Tent should grant 5% of level rested XP")
end)

print(string.format("\nXPModel Test Summary: %d passed, %d failed", passed, failed))
if failed > 0 then os.exit(1) end
