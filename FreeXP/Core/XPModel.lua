local _, ns = ...
ns = ns or {}
ns.Core = ns.Core or {}

local XPModel = {}
ns.XPModel = XPModel
ns.Core.XPModel = XPModel

-- ============================================================================
-- Constants (WoW: Forever 1.60.1 Verified Mechanics)
-- ============================================================================

XPModel.MAX_LEVEL = 60
XPModel.TOTAL_XP_TO_60 = 4084700

-- Dungeon rebalance constants
XPModel.DUNGEON_QUEST_XP_MULTIPLIER = 2.375
XPModel.DUNGEON_MOB_XP_MULTIPLIER = 0.60
XPModel.PARTY_LEVEL_GAP_CUTOFF = 13 -- 0 kill XP if highest party member is 13+ levels above mob

-- Forever green/lower-level mob extra penalty (up to 25% steeper than Classic)
XPModel.FOREVER_GREEN_MAX_EXTRA_PENALTY = 0.25

-- Buff & Rested constants
XPModel.RESTED_KILL_MULTIPLIER = 2.0
XPModel.BASE_RESTED_CAP_RATIO = 1.50        -- 150% of current level
XPModel.WELL_RESTED_PER_RANK_BONUS = 0.04   -- +4% per rank (up to 5 ranks => 150% * 1.20 = 180%)
XPModel.WELL_RESTED_MAX_RANKS = 5
XPModel.WELL_FED_KILL_XP_BONUS = 0.05       -- +5% kill XP (Cooking)
XPModel.SLEEPING_BAG_PER_STACK_BONUS = 0.01 -- +1% per stack up to 3 stacks (+3% XP)
XPModel.SLEEPING_BAG_MAX_STACKS = 3
XPModel.CAMP_TENT_RESTED_RATIO = 0.05       -- up to 5% of a level of field rested XP

-- Exact 1-60 Vanilla / WoW: Forever XP Table (Sum of 1..59 = 4,084,700)
XPModel.XP_TABLE = {
    [1] = 400,     [2] = 900,     [3] = 1400,    [4] = 2100,    [5] = 2800,
    [6] = 3600,    [7] = 4500,    [8] = 5400,    [9] = 6500,    [10] = 7600,
    [11] = 8800,   [12] = 10100,  [13] = 11400,  [14] = 12900,  [15] = 14400,
    [16] = 16000,  [17] = 17700,  [18] = 19400,  [19] = 21300,  [20] = 23200,
    [21] = 25200,  [22] = 27300,  [23] = 29400,  [24] = 31700,  [25] = 34000,
    [26] = 36400,  [27] = 38900,  [28] = 41400,  [29] = 44300,  [30] = 47400,
    [31] = 50800,  [32] = 54500,  [33] = 58600,  [34] = 62800,  [35] = 67100,
    [36] = 71600,  [37] = 76100,  [38] = 80800,  [39] = 85700,  [40] = 90700,
    [41] = 95800,  [42] = 101000, [43] = 106300, [44] = 111800, [45] = 117500,
    [46] = 123200, [47] = 129100, [48] = 135100, [49] = 141200, [50] = 147500,
    [51] = 153900, [52] = 160400, [53] = 167100, [54] = 173900, [55] = 180800,
    [56] = 187900, [57] = 195000, [58] = 202300, [59] = 209800, [60] = 0,
}

-- ============================================================================
-- Level & Table Helpers
-- ============================================================================

local function Clamp(val, lo, hi)
    if val < lo then return lo end
    if val > hi then return hi end
    return val
end

function XPModel:GetXPToNextLevel(lvl)
    if type(lvl) ~= "number" then return 0 end
    lvl = math.floor(lvl)
    if lvl < 1 or lvl >= self.MAX_LEVEL then
        return 0
    end
    return self.XP_TABLE[lvl] or 0
end

function XPModel:GetTotalXPTo60()
    return self.TOTAL_XP_TO_60
end

function XPModel:GetRemainingXPToLevel(currentLevel, currentXP, targetLevel)
    currentLevel = math.floor(currentLevel or 1)
    currentXP = math.max(0, currentXP or 0)
    targetLevel = math.min(self.MAX_LEVEL, math.floor(targetLevel or self.MAX_LEVEL))
    if currentLevel >= targetLevel then
        return 0
    end
    local total = math.max(0, self:GetXPToNextLevel(currentLevel) - currentXP)
    for lvl = currentLevel + 1, targetLevel - 1 do
        total = total + self:GetXPToNextLevel(lvl)
    end
    return total
end

function XPModel:GetGrayLevel(playerLevel)
    playerLevel = math.floor(playerLevel or 1)
    if playerLevel <= 5 then
        return 0
    elseif playerLevel <= 39 then
        return playerLevel - math.floor(playerLevel / 10) - 5
    elseif playerLevel <= 59 then
        return playerLevel - math.floor(playerLevel / 5) - 1
    else
        return 51
    end
end

function XPModel:GetZeroDifference(playerLevel)
    playerLevel = math.floor(playerLevel or 1)
    if playerLevel <= 7 then return 5
    elseif playerLevel <= 9 then return 6
    elseif playerLevel <= 11 then return 7
    elseif playerLevel <= 15 then return 8
    elseif playerLevel <= 19 then return 9
    elseif playerLevel <= 29 then return 11
    elseif playerLevel <= 39 then return 12
    elseif playerLevel <= 44 then return 13
    elseif playerLevel <= 49 then return 14
    elseif playerLevel <= 54 then return 15
    elseif playerLevel <= 59 then return 16
    else return 17
    end
end

-- ============================================================================
-- Rested & Buff Multipliers
-- ============================================================================

function XPModel:GetRestedCapRatio(wellRestedRanks)
    local ranks = Clamp(math.floor(wellRestedRanks or 0), 0, self.WELL_RESTED_MAX_RANKS)
    return self.BASE_RESTED_CAP_RATIO * (1.0 + self.WELL_RESTED_PER_RANK_BONUS * ranks)
end

function XPModel:GetRestedCap(playerLevel, wellRestedRanks)
    local xpMax = self:GetXPToNextLevel(playerLevel)
    return math.floor(xpMax * self:GetRestedCapRatio(wellRestedRanks) + 0.5)
end

function XPModel:GetCampTentRestedBonus(playerLevel)
    local xpMax = self:GetXPToNextLevel(playerLevel)
    return math.floor(xpMax * self.CAMP_TENT_RESTED_RATIO + 0.5)
end

function XPModel:GetQuestXPMultiplier(state)
    if type(state) ~= "table" then
        return 1.0
    end
    local buffs = state.buffs or {}
    local stacks = Clamp(math.floor(buffs.sleepingBagStacks or 0), 0, self.SLEEPING_BAG_MAX_STACKS)
    return 1.0 + (stacks * self.SLEEPING_BAG_PER_STACK_BONUS)
end

function XPModel:GetKillXPMultiplier(state, includeRested)
    if type(state) ~= "table" then
        return 1.0
    end
    if includeRested == nil then
        includeRested = true
    end

    local buffs = state.buffs or {}
    local wellFedBonus = buffs.wellFed and self.WELL_FED_KILL_XP_BONUS or 0.0
    local stacks = Clamp(math.floor(buffs.sleepingBagStacks or 0), 0, self.SLEEPING_BAG_MAX_STACKS)
    local bagBonus = stacks * self.SLEEPING_BAG_PER_STACK_BONUS

    local isRested = false
    if includeRested then
        if (state.restedXP and state.restedXP > 0)
            or (state.restedRatio and state.restedRatio > 0)
            or buffs.campTent then
            isRested = true
        end
    end

    local restedMult = isRested and self.RESTED_KILL_MULTIPLIER or 1.0
    return restedMult * (1.0 + wellFedBonus + bagBonus)
end

-- ============================================================================
-- Quest XP Calculation (Level Decay + Forever 2.375x Dungeon Rebalance)
-- ============================================================================

function XPModel:GetQuestLevelDecayMultiplier(questLevel, playerLevel)
    playerLevel = math.floor(playerLevel or 1)
    if playerLevel >= self.MAX_LEVEL then
        return 0.0
    end
    questLevel = math.floor(questLevel or playerLevel)
    local diff = playerLevel - questLevel
    if diff <= 5 then
        return 1.0
    end
    local decayed = 1.0 - 0.2 * (diff - 5)
    if decayed < 0.1 then
        decayed = 0.1
    end
    return decayed
end

function XPModel:GetEffectiveQuestXP(quest, playerLevel, state)
    if type(quest) ~= "table" then
        return 0
    end
    local pLevel = playerLevel or (state and state.level) or 1
    if pLevel >= self.MAX_LEVEL then
        return 0
    end

    local baseXP = quest.xp or 0
    if baseXP <= 0 then
        return 0
    end

    -- Apply Forever 2.375x dungeon quest scaling unless DB entry is already pre-scaled
    if quest.isDungeon and not quest.xpAlreadyScaled and not quest.foreverScaled then
        baseXP = baseXP * self.DUNGEON_QUEST_XP_MULTIPLIER
    end

    local decay = self:GetQuestLevelDecayMultiplier(quest.level or pLevel, pLevel)
    local buffMult = state and self:GetQuestXPMultiplier(state) or 1.0

    return math.floor(baseXP * decay * buffMult + 0.5)
end

-- Alias matching both naming conventions in the API contract
XPModel.GetQuestEffectiveXP = XPModel.GetEffectiveQuestXP

-- ============================================================================
-- Mob Kill XP Calculation (Forever Green Penalty, Dungeon 60%, 13-Lvl Rule)
-- ============================================================================

function XPModel:GetBaseMobXP(playerLevel)
    playerLevel = math.floor(playerLevel or 1)
    if playerLevel < 1 or playerLevel >= self.MAX_LEVEL then
        return 0
    end
    return (playerLevel * 5) + 45
end

function XPModel:GetMobKillXP(playerLevel, mobLevel, modifiers)
    playerLevel = math.floor(playerLevel or 1)
    mobLevel = math.floor(mobLevel or playerLevel)
    modifiers = modifiers or {}

    if playerLevel >= self.MAX_LEVEL or playerLevel < 1 or mobLevel < 1 then
        return 0
    end

    -- Forever 13-level party rule: 0 kill XP if highest party member is 13+ levels above mob
    local highestPartyLevel = modifiers.highestPartyLevel
    if highestPartyLevel and (highestPartyLevel - mobLevel) >= self.PARTY_LEVEL_GAP_CUTOFF then
        return 0
    end

    local grayLevel = self:GetGrayLevel(playerLevel)
    if mobLevel <= grayLevel then
        return 0
    end

    local mxp = self:GetBaseMobXP(playerLevel)
    local xp

    if mobLevel == playerLevel then
        xp = mxp
    elseif mobLevel > playerLevel then
        local delta = math.min(mobLevel - playerLevel, 4)
        xp = mxp * (1.0 + 0.05 * delta)
    else
        -- Lower-level (green) mob: Classic linear ZD reduction * Forever steeper green penalty
        local delta = playerLevel - mobLevel
        local zd = self:GetZeroDifference(playerLevel)
        local classicFactor = 1.0 - (delta / zd)
        if classicFactor <= 0 then
            return 0
        end

        local maxGreenDelta = math.max(1, playerLevel - grayLevel - 1)
        local greenRatio = Clamp(delta / maxGreenDelta, 0.0, 1.0)
        local foreverGreenFactor = 1.0 - (self.FOREVER_GREEN_MAX_EXTRA_PENALTY * greenRatio)

        xp = mxp * classicFactor * foreverGreenFactor
    end

    if modifiers.isElite then
        xp = xp * 2.0
    end

    -- Forever dungeon mob rebalance: 60% of Classic Era mob kill XP
    if modifiers.isDungeon then
        xp = xp * self.DUNGEON_MOB_XP_MULTIPLIER
    end

    -- Optional party split (defaults to solo = 1)
    local partySize = modifiers.partySize
    if partySize and partySize > 1 then
        local groupBonus = 1.0
        if partySize == 3 then groupBonus = 1.166
        elseif partySize == 4 then groupBonus = 1.3
        elseif partySize >= 5 then groupBonus = 1.4
        end
        xp = (xp * groupBonus) / partySize
    end

    -- Apply XP buffs / rested state unless explicitly suppressed
    if not modifiers.ignoreBuffs then
        if modifiers.state then
            xp = xp * self:GetKillXPMultiplier(modifiers.state, modifiers.includeRested)
        else
            local mult = 1.0
            local wellFed = modifiers.wellFed and self.WELL_FED_KILL_XP_BONUS or 0.0
            local stacks = Clamp(math.floor(modifiers.sleepingBagStacks or 0), 0, self.SLEEPING_BAG_MAX_STACKS)
            local bag = stacks * self.SLEEPING_BAG_PER_STACK_BONUS
            if modifiers.rested then
                mult = self.RESTED_KILL_MULTIPLIER
            end
            xp = xp * mult * (1.0 + wellFed + bag)
        end
    end

    return math.max(0, math.floor(xp + 0.5))
end

-- ============================================================================
-- Quest Objective Kill XP Estimator
-- ============================================================================

function XPModel:EstimateObjectiveKillXP(quest, state)
    if type(quest) ~= "table" or type(quest.objectives) ~= "table" then
        return 0
    end

    local playerLevel = (state and state.level) or quest.level or 1
    if playerLevel >= self.MAX_LEVEL then
        return 0
    end

    -- Track remaining rested XP pool across kills for accuracy
    local remainingRested = 0
    if state then
        if type(state.restedXP) == "number" and state.restedXP > 0 then
            remainingRested = state.restedXP
        elseif type(state.restedRatio) == "number" and state.restedRatio > 0 then
            remainingRested = state.restedRatio * self:GetXPToNextLevel(playerLevel)
        end
        if state.buffs and state.buffs.campTent and remainingRested <= 0 then
            remainingRested = self:GetCampTentRestedBonus(playerLevel)
        end
    end

    local totalKillXP = 0
    local nonRestedMult = state and self:GetKillXPMultiplier(state, false) or 1.0

    for i = 1, #quest.objectives do
        local obj = quest.objectives[i]
        if type(obj) == "table" then
            local objType = obj.type
            local expectedKills = 0

            if objType == "kill" then
                expectedKills = math.max(0, math.floor(obj.count or 1))
            elseif objType == "collect" then
                if obj.killsPerItem ~= nil then
                    expectedKills = math.ceil((obj.count or 1) * obj.killsPerItem)
                else
                    local dropRate = obj.dropRate or 0.60
                    if dropRate > 0 then
                        expectedKills = math.ceil((obj.count or 1) / dropRate)
                    end
                end
            end

            if expectedKills > 0 then
                local mobLevel = obj.mobLevel or quest.level or playerLevel
                local basePerKill = self:GetMobKillXP(playerLevel, mobLevel, {
                    isDungeon = quest.isDungeon,
                    isElite = obj.isElite or (quest.isElite and not quest.isDungeon),
                    ignoreBuffs = true,
                })

                if basePerKill > 0 then
                    local unRestedXP = basePerKill * nonRestedMult
                    for _ = 1, expectedKills do
                        if remainingRested > 0 then
                            local bonus = math.min(unRestedXP, remainingRested)
                            totalKillXP = totalKillXP + unRestedXP + bonus
                            remainingRested = remainingRested - bonus
                        else
                            totalKillXP = totalKillXP + unRestedXP
                        end
                    end
                end
            end
        end
    end

    return math.floor(totalKillXP + 0.5)
end
