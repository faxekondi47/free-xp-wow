-- FreeXP/Data/QuestieBridge.lua
-- Live QuestieDB (contract 8) adapter and dynamic hub quest indexer.
-- Replaces the static hardcoded QuestsDB with live Classic + WoW: Forever quest data
-- from the standalone QuestieDB addon (GetLibQuestieDB).

local addonName, ns = ...
addonName = addonName or "FreeXP"
ns = ns or {}
ns.Data = ns.Data or {}

local QuestieBridge = {}
ns.QuestieBridge = QuestieBridge
ns.Data.QuestieBridge = QuestieBridge

local math_floor = math.floor
local math_max = math.max
local math_min = math.min
local math_sqrt = math.sqrt
local table_insert = table.insert
local table_sort = table.sort

-- Lua 5.1 bitwise AND (uses WoW's built-in bit.band with pure-Lua fallback for headless lua5.1)
local bit_band
if type(bit) == "table" and type(bit.band) == "function" then
    bit_band = bit.band
elseif type(bit32) == "table" and type(bit32.band) == "function" then
    bit_band = bit32.band
else
    bit_band = function(a, b)
        a = math_floor(a or 0)
        b = math_floor(b or 0)
        local res, p = 0, 1
        while a > 0 and b > 0 do
            local ra = a % 2
            local rb = b % 2
            if ra == 1 and rb == 1 then
                res = res + p
            end
            a = math_floor(a / 2)
            b = math_floor(b / 2)
            p = p * 2
        end
        return res
    end
end

-- QuestFlags / SpecialFlags bitmasks (CMaNGOS / QuestieDB)
local SPECIAL_FLAG_REPEATABLE = 1
local SPECIAL_FLAG_MONTHLY    = 8
local QUEST_FLAG_DAILY        = 4096
local QUEST_FLAG_WEEKLY       = 32768

-- Negative zoneOrSort values (QuestSort IDs) to exclude from normal leveling routes
-- (holidays, seasonal events, battlegrounds, professions, epic/raid-only sorts)
local EXCLUDED_QUEST_SORTS = {
    [-22]  = true, -- Seasonal
    [-24]  = true, -- Herbalism
    [-25]  = true, -- Battlegrounds
    [-101] = true, -- Fishing
    [-121] = true, -- Blacksmithing
    [-181] = true, -- Alchemy
    [-182] = true, -- Leatherworking
    [-201] = true, -- Engineering
    [-241] = true, -- Tournament
    [-264] = true, -- Tailoring
    [-304] = true, -- Cooking
    [-324] = true, -- First Aid
    [-364] = true, -- Darkmoon Faire
    [-365] = true, -- Ahn'Qiraj War Effort
    [-366] = true, -- Lunar Festival
    [-367] = true, -- Reputation
    [-368] = true, -- Invasion
    [-369] = true, -- Midsummer
    [-370] = true, -- Brewfest
    [-374] = true, -- Noblegarden
    [-375] = true, -- Pilgrim's Bounty
    [-376] = true, -- Love is in the Air
}

-- Standard WoW race bitmask -> UnitRace() English raceFile
local RACE_BIT_TO_FILE = {
    [1]    = "Human",
    [2]    = "Orc",
    [4]    = "Dwarf",
    [8]    = "NightElf",
    [16]   = "Scourge",
    [32]   = "Tauren",
    [64]   = "Gnome",
    [128]  = "Troll",
    [256]  = "Goblin",
    [512]  = "BloodElf",
    [1024] = "Draenei",
}

-- Standard WoW class bitmask -> UnitClass() English classFile
local CLASS_BIT_TO_FILE = {
    [1]    = "WARRIOR",
    [2]    = "PALADIN",
    [4]    = "HUNTER",
    [8]    = "ROGUE",
    [16]   = "PRIEST",
    [64]   = "SHAMAN",
    [128]  = "MAGE",
    [256]  = "WARLOCK",
    [1024] = "DRUID",
}

-- Fallback Classic/Forever base quest XP by quest level (used only when QuestXP.db has no entry)
local FALLBACK_XP_BY_LEVEL = {
    [1] = 40, [2] = 170, [3] = 250, [4] = 360, [5] = 450,
    [6] = 550, [7] = 625, [8] = 700, [9] = 775, [10] = 840,
    [11] = 875, [12] = 910, [13] = 950, [14] = 980, [15] = 1050,
    [16] = 1150, [17] = 1250, [18] = 1350, [19] = 1450, [20] = 1550,
    [21] = 1650, [22] = 1750, [23] = 1850, [24] = 1950, [25] = 2050,
    [26] = 2150, [27] = 2250, [28] = 2300, [29] = 2400, [30] = 2450,
    [31] = 2550, [32] = 2600, [33] = 2700, [34] = 2750, [35] = 2850,
    [36] = 2900, [37] = 3000, [38] = 3100, [39] = 3150, [40] = 3300,
    [41] = 3400, [42] = 3500, [43] = 3650, [44] = 3800, [45] = 3900,
    [46] = 4050, [47] = 4200, [48] = 4400, [49] = 4550, [50] = 4850,
    [51] = 5050, [52] = 5250, [53] = 5450, [54] = 5650, [55] = 5800,
    [56] = 5950, [57] = 6100, [58] = 6300, [59] = 6450, [60] = 6600,
}

-- Special non-quest item steps (not real quests in QuestieDB, e.g. Mallet of Zul'Farrak)
local SPECIAL_QUESTS = {
    [29990] = {
        id = 29990,
        name = "Mallet of Zul'Farrak (Sacred Mallet)",
        level = 46,
        minLevel = 40,
        faction = "B",
        xp = 0,
        isDungeon = false,
        isElite = true,
        isGroup = true,
        isHardcoreRisky = true,
        dungeon = "ZF",
        hubId = "hinterlands_aerie",
        zoneMapId = 1425,
        prereqs = {},
        pickup = {
            npcId = 7796,
            npcName = "Qiaga the Keeper",
            pickupType = "drop",
            dropFrom = "Qiaga the Keeper",
            dropItem = "Sacred Mallet",
            mapId = 1425,
            x = 49.0,
            y = 68.4,
        },
        turnin = {
            npcId = 7796,
            npcName = "Altar of Zul",
            mapId = 1425,
            x = 59.0,
            y = 79.4,
        },
        objectives = {
            {
                type = "interact",
                text = "Take Sacred Mallet to the Altar atop Jintha'Alor to forge Mallet of Zul'Farrak",
                mapId = 1425,
                x = 59.0,
                y = 79.4,
                mobLevel = 48,
                count = 1,
            },
        },
        activeItemId = 9241,
        completionItemId = 9240,
    },
}

-- Item-completion overlays for real QuestieDB quests (e.g. Cozy Sleeping Bag chain)
local ITEM_COMPLETION_OVERRIDES = {
    [79007] = 211527,
    [79008] = 211527,
    [79192] = 211527,
    [79974] = 211527,
    [79975] = 211527,
    [79976] = 211527,
    [79980] = 211527,
}

-- Export special item-tracked quest definitions so PlayerState can check bag/bank items in O(1)
ns.Data.SpecialQuests = SPECIAL_QUESTS
ns.Data.ItemCompletionOverrides = ITEM_COMPLETION_OVERRIDES

-- Internal runtime state
local lib = nil
local areaIdToUiMapId = {}
local subZoneToParentZone = {}
local dungeonAreaInfo = {} -- [areaId] = { name, parentZone, dungeonLocations }
local questXpDB = {}
local goalQuestToKey = {} -- [questId] = goalKey
local hubsByMapId = {}    -- [uiMapId] = { hub1, hub2, ... }
local questCache = {}     -- [questId] = adapted FreeXP quest table (or false if unknown)
local indexedQuestCount = 0
local initialized = false

local function EvalLuaTableString(str)
    if type(str) == "table" then
        return str
    end
    if type(str) ~= "string" or str == "" then
        return nil
    end
    local loader = loadstring or load
    if type(loader) ~= "function" then
        return nil
    end
    local fn = loader(str)
    if type(fn) ~= "function" then
        return nil
    end
    local ok, tbl = pcall(fn)
    if ok and type(tbl) == "table" then
        return tbl
    end
    return nil
end

local function Dist2D(x1, y1, x2, y2)
    local dx = (x2 or 50) - (x1 or 50)
    local dy = (y2 or 50) - (y1 or 50)
    return math_sqrt(dx * dx + dy * dy)
end

local function EstimateFallbackXP(questLevel)
    local lvl = math_max(1, math_min(60, math_floor(questLevel or 1)))
    return FALLBACK_XP_BY_LEVEL[lvl] or (40 + lvl * 95)
end

local function AreaIdToUiMapId(areaId)
    if not areaId or areaId <= 0 then
        return nil
    end
    local mapId = areaIdToUiMapId[areaId]
    if mapId and mapId > 0 then
        return mapId
    end
    local dInfo = dungeonAreaInfo[areaId]
    if dInfo and dInfo.parentZone then
        local pMap = areaIdToUiMapId[dInfo.parentZone]
        if pMap and pMap > 0 then
            return pMap
        end
    end
    local cur = areaId
    for _ = 1, 5 do
        local parent = subZoneToParentZone[cur]
        if not parent or parent == cur then
            break
        end
        local pMap = areaIdToUiMapId[parent]
        if pMap and pMap > 0 then
            return pMap
        end
        cur = parent
    end
    return nil
end

local function IsDungeonArea(areaId)
    return areaId ~= nil and dungeonAreaInfo[areaId] ~= nil
end

-- Extract a representative (mapId, x, y, insideDungeon) from a QuestieDB spawns table:
-- spawns = { [areaId] = { {x, y, ...}, ... } }
local function ResolveSpawns(spawns, preferredMapId)
    if type(spawns) ~= "table" then
        return nil, nil, nil, false
    end

    local bestMapId, bestX, bestY, bestInside = nil, nil, nil, false
    local sortedAreas = {}
    for areaId in pairs(spawns) do
        if type(areaId) == "number" then
            table_insert(sortedAreas, areaId)
        end
    end
    table_sort(sortedAreas)

    for _, areaId in ipairs(sortedAreas) do
        local coords = spawns[areaId]
        if type(coords) == "table" and #coords > 0 then
            local insideDungeon = IsDungeonArea(areaId)
            local mapId = AreaIdToUiMapId(areaId)
            local x, y = nil, nil

            if insideDungeon and dungeonAreaInfo[areaId] and dungeonAreaInfo[areaId].dungeonLocations then
                local loc = dungeonAreaInfo[areaId].dungeonLocations[1]
                if loc then
                    mapId = AreaIdToUiMapId(loc[1]) or mapId
                    x = loc[2]
                    y = loc[3]
                end
            end

            if not x or not y then
                -- Pick first valid coordinate in [0, 100]
                for _, pt in ipairs(coords) do
                    if type(pt) == "table" and type(pt[1]) == "number" and type(pt[2]) == "number" then
                        if pt[1] >= 0 and pt[1] <= 100 and pt[2] >= 0 and pt[2] <= 100 then
                            x = pt[1]
                            y = pt[2]
                            break
                        end
                    end
                end
            end

            if mapId and x and y then
                if preferredMapId and mapId == preferredMapId then
                    return mapId, x, y, insideDungeon
                end
                if not bestMapId then
                    bestMapId, bestX, bestY, bestInside = mapId, x, y, insideDungeon
                end
            end
        end
    end

    return bestMapId, bestX, bestY, bestInside
end

local function DecodeRacesAndFaction(requiredRaces, startedByNpcIds)
    local allA = 77   -- Classic Alliance default
    local allH = 178  -- Classic Horde default
    if lib and lib.Enum and lib.Enum.factionRaceMasks then
        allA = lib.Enum.factionRaceMasks.Alliance or allA
        allH = lib.Enum.factionRaceMasks.Horde or allH
    end

    local faction = "B"
    local races = nil

    if type(requiredRaces) == "number" and requiredRaces > 0 then
        local hasA = bit_band(requiredRaces, allA) ~= 0
        local hasH = bit_band(requiredRaces, allH) ~= 0
        if hasA and not hasH then
            faction = "A"
        elseif hasH and not hasA then
            faction = "H"
        else
            faction = "B"
        end

        -- Only emit explicit races list when restricted to a subset of a faction's races
        local isFullFaction = (requiredRaces == allA) or (requiredRaces == allH) or (requiredRaces == (allA + allH))
        if not isFullFaction then
            local list = {}
            for bitVal, raceFile in pairs(RACE_BIT_TO_FILE) do
                if bit_band(requiredRaces, bitVal) ~= 0 then
                    table_insert(list, raceFile)
                end
            end
            if #list > 0 then
                table_sort(list)
                races = list
            end
        end
    elseif lib and startedByNpcIds and startedByNpcIds[1] then
        -- Infer faction from starter NPC friendliness when requiredRaces is 0
        local friendly = lib.Npc.friendlyToFaction(startedByNpcIds[1])
        if friendly == "A" then
            faction = "A"
        elseif friendly == "H" then
            faction = "H"
        end
    end

    return faction, races
end

local function DecodeClasses(requiredClasses)
    if type(requiredClasses) ~= "number" or requiredClasses <= 0 then
        return nil
    end
    local list = {}
    for bitVal, classFile in pairs(CLASS_BIT_TO_FILE) do
        if bit_band(requiredClasses, bitVal) ~= 0 then
            table_insert(list, classFile)
        end
    end
    if #list == 0 then
        return nil
    end
    table_sort(list)
    return list
end

local function FindNearestHubForLocation(mapId, x, y, faction)
    if not mapId then
        return nil
    end
    local candidates = hubsByMapId[mapId]
    if not candidates or #candidates == 0 then
        return nil
    end

    local bestHub = nil
    local bestDist = 1e9
    for _, hub in ipairs(candidates) do
        local fOk = (not faction or faction == "B" or hub.faction == "B" or hub.faction == faction)
        if fOk then
            local d = Dist2D(x or 50, y or 50, hub.x or 50, hub.y or 50)
            if d < bestDist or (d == bestDist and (not bestHub or hub.id < bestHub.id)) then
                bestDist = d
                bestHub = hub
            end
        end
    end

    -- Fallback to any hub on the map if faction-matched hub wasn't found
    if not bestHub then
        bestHub = candidates[1]
    end
    return bestHub
end

local function ResolveNpcLocation(npcId, preferredMapId)
    if not lib or not npcId then
        return nil
    end
    local name = lib.Npc.name(npcId)
    local spawns = lib.Npc.spawns(npcId)
    local mapId, x, y, insideDungeon = ResolveSpawns(spawns, preferredMapId)
    if not mapId then
        local z = lib.Npc.zoneID(npcId)
        if z and z > 0 then
            insideDungeon = IsDungeonArea(z)
            mapId = AreaIdToUiMapId(z)
            if insideDungeon and dungeonAreaInfo[z] and dungeonAreaInfo[z].dungeonLocations then
                local loc = dungeonAreaInfo[z].dungeonLocations[1]
                if loc then
                    mapId = AreaIdToUiMapId(loc[1]) or mapId
                    x, y = loc[2], loc[3]
                end
            end
        end
    end
    return {
        npcId = npcId,
        npcName = name or ("NPC " .. tostring(npcId)),
        mapId = mapId,
        x = x or 50,
        y = y or 50,
        insideDungeon = insideDungeon and true or nil,
    }
end

local function ResolveObjectLocation(objId, preferredMapId)
    if not lib or not objId then
        return nil
    end
    local name = lib.Object.name(objId)
    local spawns = lib.Object.spawns(objId)
    local mapId, x, y, insideDungeon = ResolveSpawns(spawns, preferredMapId)
    if not mapId then
        local z = lib.Object.zoneID(objId)
        if z and z > 0 then
            insideDungeon = IsDungeonArea(z)
            mapId = AreaIdToUiMapId(z)
        end
    end
    return {
        npcId = objId,
        npcName = name or ("Object " .. tostring(objId)),
        objectName = name or ("Object " .. tostring(objId)),
        pickupType = "object",
        mapId = mapId,
        x = x or 50,
        y = y or 50,
        insideDungeon = insideDungeon and true or nil,
    }
end

local function ResolveItemDropLocation(itemId, preferredMapId)
    if not lib or not itemId then
        return nil
    end
    local itemName = lib.Item.name(itemId) or ("Item " .. tostring(itemId))
    local npcDrops = lib.Item.npcDrops(itemId)
    if type(npcDrops) == "table" and npcDrops[1] then
        local loc = ResolveNpcLocation(npcDrops[1], preferredMapId)
        if loc then
            loc.pickupType = "drop"
            loc.dropFrom = loc.npcName
            loc.dropItem = itemName
            return loc
        end
    end
    local objDrops = lib.Item.objectDrops(itemId)
    if type(objDrops) == "table" and objDrops[1] then
        local loc = ResolveObjectLocation(objDrops[1], preferredMapId)
        if loc then
            loc.pickupType = "drop"
            loc.dropFrom = loc.objectName
            loc.dropItem = itemName
            return loc
        end
    end
    return {
        npcId = itemId,
        npcName = itemName,
        pickupType = "drop",
        dropFrom = "creatures",
        dropItem = itemName,
        mapId = preferredMapId,
        x = 50,
        y = 50,
    }
end

-- Hydrate a single QuestieDB quest ID into FreeXP's quest schema
local function AdaptQuest(qid)
    if SPECIAL_QUESTS[qid] then
        return SPECIAL_QUESTS[qid]
    end
    if not lib or not lib.Quest or not lib.Quest.Exists(qid) then
        return nil
    end

    local vals = lib.Quest.GetAll(qid, {
        "name",
        "startedBy",
        "finishedBy",
        "requiredLevel",
        "questLevel",
        "requiredRaces",
        "requiredClasses",
        "objectivesText",
        "triggerEnd",
        "objectives",
        "sourceItemId",
        "preQuestGroup",
        "preQuestSingle",
        "exclusiveTo",
        "zoneOrSort",
        "nextQuestInChain",
        "questFlags",
        "specialFlags",
    })
    if not vals then
        return nil
    end

    local name = vals[1]
    local startedBy = vals[2]
    local finishedBy = vals[3]
    local requiredLevel = vals[4] or 0
    local questLevel = vals[5] or 0
    local requiredRaces = vals[6] or 0
    local requiredClasses = vals[7] or 0
    local objectivesText = vals[8]
    local triggerEnd = vals[9]
    local rawObjectives = vals[10]
    local sourceItemId = vals[11]
    local preQuestGroup = vals[12]
    local preQuestSingle = vals[13]
    local exclusiveTo = vals[14]
    local zoneOrSort = vals[15] or 0
    local nextQuestInChain = vals[16]
    local questFlags = vals[17] or 0
    local specialFlags = vals[18] or 0

    if not name or name == "" then
        return nil
    end

    local level = (questLevel and questLevel > 0) and questLevel or math_max(1, requiredLevel or 1)
    local minLevel = (requiredLevel and requiredLevel > 0) and requiredLevel or math_max(1, level - 5)

    local starterNpcs = (type(startedBy) == "table") and startedBy[1] or nil
    local starterObjs = (type(startedBy) == "table") and startedBy[2] or nil
    local starterItems = (type(startedBy) == "table") and startedBy[3] or nil

    local finisherNpcs = (type(finishedBy) == "table") and finishedBy[1] or nil
    local finisherObjs = (type(finishedBy) == "table") and finishedBy[2] or nil

    local faction, races = DecodeRacesAndFaction(requiredRaces, starterNpcs)
    local classes = DecodeClasses(requiredClasses)

    -- Zone & dungeon detection
    local isDungeon = IsDungeonArea(zoneOrSort)
    local goalKey = goalQuestToKey[qid]
    local goalsDB = ns.Data and ns.Data.DungeonGoals
    if goalKey and goalsDB and goalsDB[goalKey] and goalsDB[goalKey].category == "dungeon" then
        isDungeon = true
    end

    local sortMapId = (zoneOrSort and zoneOrSort > 0) and AreaIdToUiMapId(zoneOrSort) or nil

    -- Resolve pickup location
    local pickup = nil
    if type(starterNpcs) == "table" and starterNpcs[1] then
        pickup = ResolveNpcLocation(starterNpcs[1], sortMapId)
    elseif type(starterObjs) == "table" and starterObjs[1] then
        pickup = ResolveObjectLocation(starterObjs[1], sortMapId)
    elseif type(starterItems) == "table" and starterItems[1] then
        pickup = ResolveItemDropLocation(starterItems[1], sortMapId)
    end

    -- Resolve turn-in location
    local turnin = nil
    if type(finisherNpcs) == "table" and finisherNpcs[1] then
        turnin = ResolveNpcLocation(finisherNpcs[1], (pickup and pickup.mapId) or sortMapId)
    elseif type(finisherObjs) == "table" and finisherObjs[1] then
        turnin = ResolveObjectLocation(finisherObjs[1], (pickup and pickup.mapId) or sortMapId)
    end

    local zoneMapId = (pickup and pickup.mapId) or sortMapId or (turnin and turnin.mapId)
    if not pickup then
        pickup = {
            npcId = 0,
            npcName = "Questgiver",
            mapId = zoneMapId,
            x = (turnin and turnin.x) or 50,
            y = (turnin and turnin.y) or 50,
        }
    elseif not pickup.mapId then
        pickup.mapId = zoneMapId
    end
    if not turnin then
        turnin = {
            npcId = pickup.npcId,
            npcName = pickup.npcName,
            mapId = pickup.mapId or zoneMapId,
            x = pickup.x or 50,
            y = pickup.y or 50,
        }
    elseif not turnin.mapId then
        turnin.mapId = zoneMapId
    end

    -- Resolve objectives & detect elite mobs
    local objectives = {}
    local isElite = isDungeon
    local objPreferredMap = sortMapId or zoneMapId

    if type(rawObjectives) == "table" then
        -- [1] Creature kill objectives: { { npcId, text? }, ... }
        if type(rawObjectives[1]) == "table" then
            for _, entry in ipairs(rawObjectives[1]) do
                local npcId = type(entry) == "table" and entry[1] or entry
                if type(npcId) == "number" then
                    local loc = ResolveNpcLocation(npcId, objPreferredMap)
                    local rank = lib.Npc.rank(npcId) or 0
                    if rank >= 1 then
                        isElite = true
                    end
                    local minL = lib.Npc.minLevel(npcId) or 0
                    local maxL = lib.Npc.maxLevel(npcId) or minL
                    local mobLvl = (minL > 0) and math_floor((minL + maxL) / 2) or level
                    local text = (type(entry) == "table" and entry[2]) or (loc and (loc.npcName .. " slain")) or "Slay target"
                    table_insert(objectives, {
                        type = "kill",
                        text = text,
                        mapId = (loc and loc.mapId) or objPreferredMap,
                        x = (loc and loc.x) or 50,
                        y = (loc and loc.y) or 50,
                        mobLevel = mobLvl,
                        count = 6,
                    })
                end
            end
        end

        -- [2] Object interact objectives: { { objectId, text? }, ... }
        if type(rawObjectives[2]) == "table" then
            for _, entry in ipairs(rawObjectives[2]) do
                local objId = type(entry) == "table" and entry[1] or entry
                if type(objId) == "number" then
                    local loc = ResolveObjectLocation(objId, objPreferredMap)
                    local text = (type(entry) == "table" and entry[2]) or (loc and loc.objectName) or "Interact with object"
                    table_insert(objectives, {
                        type = "interact",
                        text = text,
                        mapId = (loc and loc.mapId) or objPreferredMap,
                        x = (loc and loc.x) or 50,
                        y = (loc and loc.y) or 50,
                        mobLevel = level,
                        count = 1,
                    })
                end
            end
        end

        -- [3] Item collect objectives: { { itemId, text? }, ... }
        if type(rawObjectives[3]) == "table" then
            for _, entry in ipairs(rawObjectives[3]) do
                local itemId = type(entry) == "table" and entry[1] or entry
                if type(itemId) == "number" then
                    local loc = ResolveItemDropLocation(itemId, objPreferredMap)
                    local npcDrops = lib.Item.npcDrops(itemId)
                    local mobLvl = level
                    if type(npcDrops) == "table" and npcDrops[1] then
                        local rank = lib.Npc.rank(npcDrops[1]) or 0
                        if rank >= 1 then
                            isElite = true
                        end
                        local minL = lib.Npc.minLevel(npcDrops[1]) or 0
                        local maxL = lib.Npc.maxLevel(npcDrops[1]) or minL
                        if minL > 0 then
                            mobLvl = math_floor((minL + maxL) / 2)
                        end
                    end
                    local text = (type(entry) == "table" and entry[2]) or (loc and loc.dropItem) or "Collect quest item"
                    table_insert(objectives, {
                        type = "collect",
                        text = text,
                        mapId = (loc and loc.mapId) or objPreferredMap,
                        x = (loc and loc.x) or 50,
                        y = (loc and loc.y) or 50,
                        mobLevel = mobLvl,
                        count = 5,
                    })
                end
            end
        end

        -- [5] Kill credit objectives: { { { npcIds... }, rootNpcId, text? }, ... }
        if type(rawObjectives[5]) == "table" then
            for _, entry in ipairs(rawObjectives[5]) do
                if type(entry) == "table" then
                    local firstNpc = (type(entry[1]) == "table" and entry[1][1]) or entry[2]
                    local loc = firstNpc and ResolveNpcLocation(firstNpc, objPreferredMap) or nil
                    local text = entry[3] or (loc and (loc.npcName .. " slain")) or "Slay target"
                    table_insert(objectives, {
                        type = "kill",
                        text = text,
                        mapId = (loc and loc.mapId) or objPreferredMap,
                        x = (loc and loc.x) or 50,
                        y = (loc and loc.y) or 50,
                        mobLevel = level,
                        count = 6,
                    })
                end
            end
        end
    end

    -- Trigger-end / exploration objective
    if #objectives == 0 and type(triggerEnd) == "table" then
        local tText = triggerEnd[1] or "Complete objective"
        local tMap, tx, ty = ResolveSpawns(triggerEnd[2], objPreferredMap)
        table_insert(objectives, {
            type = "explore",
            text = tText,
            mapId = tMap or objPreferredMap or turnin.mapId,
            x = tx or turnin.x or 50,
            y = ty or turnin.y or 50,
            mobLevel = level,
            count = 1,
        })
    end

    -- Delivery / talk-to fallback objective
    if #objectives == 0 then
        local fallbackText = (type(objectivesText) == "table" and objectivesText[1])
            or ("Speak with " .. (turnin.npcName or "Questgiver"))
        table_insert(objectives, {
            type = "interact",
            text = fallbackText,
            mapId = turnin.mapId or zoneMapId,
            x = turnin.x or 50,
            y = turnin.y or 50,
            mobLevel = level,
            count = 1,
        })
    end

    -- Quest XP from QuestieDB Support QuestXP.db (Classic + Forever traces), with level-curve fallback
    local xp = 0
    local xpEntry = questXpDB[qid]
    if type(xpEntry) == "table" and type(xpEntry[2]) == "number" and xpEntry[2] > 0 then
        xp = xpEntry[2]
    elseif type(xpEntry) == "number" and xpEntry > 0 then
        xp = xpEntry
    else
        xp = EstimateFallbackXP(level)
    end

    -- Assign to nearest hub in pickup zone (fallback to objective/turn-in zone)
    local hub = FindNearestHubForLocation(zoneMapId, pickup.x, pickup.y, faction)
        or FindNearestHubForLocation(turnin.mapId, turnin.x, turnin.y, faction)
    local hubId = hub and hub.id or nil
    if not zoneMapId and hub then
        zoneMapId = hub.zoneMapId
    end

    -- Prerequisites
    local prereqs = {}
    if type(preQuestGroup) == "table" then
        for _, pid in ipairs(preQuestGroup) do
            if type(pid) == "number" then
                table_insert(prereqs, pid)
            end
        end
    end
    local prereqsAny = nil
    if type(preQuestSingle) == "table" and #preQuestSingle > 0 then
        if #preQuestSingle == 1 then
            table_insert(prereqs, preQuestSingle[1])
        else
            prereqsAny = {}
            for _, pid in ipairs(preQuestSingle) do
                if type(pid) == "number" then
                    table_insert(prereqsAny, pid)
                end
            end
        end
    end

    return {
        id = qid,
        name = name,
        level = level,
        minLevel = minLevel,
        faction = faction,
        races = races,
        classes = classes,
        xp = xp,
        isDungeon = isDungeon,
        isElite = isElite,
        isGroup = isElite,
        isHardcoreRisky = isElite,
        dungeon = goalKey,
        hubId = hubId,
        zoneMapId = zoneMapId,
        prereqs = prereqs,
        prereqsAny = prereqsAny,
        exclusiveTo = (type(exclusiveTo) == "table" and #exclusiveTo > 0) and exclusiveTo or nil,
        nextQuestInChain = (type(nextQuestInChain) == "number" and nextQuestInChain > 0) and nextQuestInChain or nil,
        pickup = pickup,
        turnin = turnin,
        objectives = objectives,
        itemUse = (type(sourceItemId) == "number" and sourceItemId > 0) and sourceItemId or nil,
        completionItemId = ITEM_COMPLETION_OVERRIDES[qid],
        isRepeatable = (bit_band(specialFlags, SPECIAL_FLAG_REPEATABLE) ~= 0)
            or (bit_band(specialFlags, SPECIAL_FLAG_MONTHLY) ~= 0)
            or (bit_band(questFlags, QUEST_FLAG_DAILY) ~= 0)
            or (bit_band(questFlags, QUEST_FLAG_WEEKLY) ~= 0),
    }
end

-- Create lazy-hydrating proxy table for ns.Data.Quests
local QuestsProxy = {}
setmetatable(QuestsProxy, {
    __index = function(_, qid)
        if type(qid) ~= "number" then
            return nil
        end
        local cached = questCache[qid]
        if cached ~= nil then
            return cached ~= false and cached or nil
        end
        local adapted = AdaptQuest(qid)
        questCache[qid] = adapted or false
        return adapted
    end,
})
ns.Data.Quests = QuestsProxy

function QuestieBridge:GetQuest(qid)
    return ns.Data.Quests[qid]
end

function QuestieBridge:IsReady()
    return initialized and lib ~= nil
end

function QuestieBridge:GetStatus()
    return {
        initialized = initialized,
        hasLibQuestieDB = lib ~= nil,
        indexedQuests = indexedQuestCount,
        cachedQuests = (function()
            local n = 0
            for _, v in pairs(questCache) do
                if v then n = n + 1 end
            end
            return n
        end)(),
    }
end

function QuestieBridge:ResetCache()
    questCache = {}
end

-- Acquire LibQuestieDB, load support tables, and dynamically index all quests into ns.Data.Hubs
function QuestieBridge:Initialize()
    -- 1. Acquire LibQuestieDB via official GetLibQuestieDB contract getter
    lib = nil
    if type(_G.GetLibQuestieDB) == "function" then
        lib = _G.GetLibQuestieDB(8, addonName)
        if not lib then
            lib = _G.GetLibQuestieDB(6, addonName)
        end
    end

    if not lib then
        if ns.Print then
            ns:Print("|cffff5555QuestieDB is required.|r Install or update |cffffff00QuestieDB|r (WoW: Forever) to enable quest routing.")
        end
        initialized = false
        return false
    end

    ns.LibQuestieDB = lib
    questCache = {}
    areaIdToUiMapId = {}
    subZoneToParentZone = {}
    dungeonAreaInfo = {}
    questXpDB = {}
    goalQuestToKey = {}
    hubsByMapId = {}

    -- 2. Load Support tables (ZoneDB & QuestXP)
    if lib.Support and type(lib.Support.Get) == "function" then
        local zoneDB = lib.Support.Get("ZoneDB")
        if type(zoneDB) == "table" then
            if type(zoneDB.private) == "table" then
                local baseMap = EvalLuaTableString(zoneDB.private.areaIdToUiMapId)
                if baseMap then
                    for k, v in pairs(baseMap) do
                        areaIdToUiMapId[k] = v
                    end
                end
                local ovrMap = EvalLuaTableString(zoneDB.private.areaIdToUiMapIdOverride)
                if ovrMap then
                    for k, v in pairs(ovrMap) do
                        areaIdToUiMapId[k] = v
                    end
                end
                local baseSub = EvalLuaTableString(zoneDB.private.subZoneToParentZone)
                if baseSub then
                    for k, v in pairs(baseSub) do
                        subZoneToParentZone[k] = v
                    end
                end
                local ovrSub = EvalLuaTableString(zoneDB.private.subZoneToParentZoneOverride)
                if ovrSub then
                    for k, v in pairs(ovrSub) do
                        subZoneToParentZone[k] = v
                    end
                end
            end
            if type(zoneDB.dungeons) == "table" then
                for areaId, entry in pairs(zoneDB.dungeons) do
                    if type(entry) == "table" then
                        local info = {
                            name = entry[1],
                            parentZone = entry[3],
                            dungeonLocations = entry[4],
                        }
                        dungeonAreaInfo[areaId] = info
                        if type(entry[2]) == "table" then
                            for _, altId in ipairs(entry[2]) do
                                dungeonAreaInfo[altId] = info
                            end
                        end
                    end
                end
            end
        end

        local qxp = lib.Support.Get("QuestXP")
        if type(qxp) == "table" and type(qxp.db) == "table" then
            questXpDB = qxp.db
        end
    end

    -- 3. Build goalQuestToKey from DungeonGoalsDB
    local goalsDB = ns.Data and ns.Data.DungeonGoals
    if type(goalsDB) == "table" then
        for gkey, goal in pairs(goalsDB) do
            if type(goal) == "table" and type(goal.questIds) == "table" then
                for _, qid in ipairs(goal.questIds) do
                    goalQuestToKey[qid] = gkey
                end
            end
        end
    end

    -- 4. Build uiMapId -> hubs lookup and clear stale hub.questIds
    local hubsDB = ns.Data and ns.Data.Hubs
    if type(hubsDB) == "table" then
        for _, hub in pairs(hubsDB) do
            hub.questIds = {}
            if hub.zoneMapId then
                hubsByMapId[hub.zoneMapId] = hubsByMapId[hub.zoneMapId] or {}
                table_insert(hubsByMapId[hub.zoneMapId], hub)
            end
        end
        for _, list in pairs(hubsByMapId) do
            table_sort(list, function(a, b) return (a.id or "") < (b.id or "") end)
        end
    end

    -- 5. Dynamically index all eligible QuestieDB quests into hubs
    indexedQuestCount = 0
    local hubSeen = {}
    local function AttachToHub(hub, qid)
        if not hub then return end
        hubSeen[hub.id] = hubSeen[hub.id] or {}
        if not hubSeen[hub.id][qid] then
            hubSeen[hub.id][qid] = true
            table_insert(hub.questIds, qid)
            indexedQuestCount = indexedQuestCount + 1
        end
    end

    local allIds = lib.Quest.GetAllIds and lib.Quest.GetAllIds() or {}
    local indexKeys = { "startedBy", "requiredRaces", "zoneOrSort", "questFlags", "specialFlags", "requiredSkill" }

    for i = 1, #allIds do
        local qid = allIds[i]
        local vals = lib.Quest.GetAll(qid, indexKeys)
        if vals then
            local startedBy = vals[1]
            local requiredRaces = vals[2] or 0
            local zoneOrSort = vals[3] or 0
            local questFlags = vals[4] or 0
            local specialFlags = vals[5] or 0
            local requiredSkill = vals[6]

            local isGoalQuest = goalQuestToKey[qid] ~= nil
            local isExcluded = false

            if not isGoalQuest then
                if bit_band(specialFlags, SPECIAL_FLAG_REPEATABLE) ~= 0
                    or bit_band(specialFlags, SPECIAL_FLAG_MONTHLY) ~= 0
                    or bit_band(questFlags, QUEST_FLAG_DAILY) ~= 0
                    or bit_band(questFlags, QUEST_FLAG_WEEKLY) ~= 0 then
                    isExcluded = true
                elseif zoneOrSort < 0 and EXCLUDED_QUEST_SORTS[zoneOrSort] then
                    isExcluded = true
                elseif type(requiredSkill) == "table" and requiredSkill[1] and requiredSkill[1] > 0 then
                    -- Skip profession-gated quests from general leveling routes
                    isExcluded = true
                elseif type(startedBy) ~= "table" then
                    isExcluded = true
                end
            end

            if not isExcluded then
                local starterNpcs = type(startedBy) == "table" and startedBy[1] or nil
                local starterObjs = type(startedBy) == "table" and startedBy[2] or nil
                local starterItems = type(startedBy) == "table" and startedBy[3] or nil

                local sortMapId = (zoneOrSort > 0) and AreaIdToUiMapId(zoneOrSort) or nil
                local mapId, px, py = nil, 50, 50

                if type(starterNpcs) == "table" and starterNpcs[1] then
                    local spawns = lib.Npc.spawns(starterNpcs[1])
                    mapId, px, py = ResolveSpawns(spawns, sortMapId)
                    if not mapId then
                        local z = lib.Npc.zoneID(starterNpcs[1])
                        mapId = z and AreaIdToUiMapId(z) or nil
                    end
                elseif type(starterObjs) == "table" and starterObjs[1] then
                    local spawns = lib.Object.spawns(starterObjs[1])
                    mapId, px, py = ResolveSpawns(spawns, sortMapId)
                    if not mapId then
                        local z = lib.Object.zoneID(starterObjs[1])
                        mapId = z and AreaIdToUiMapId(z) or nil
                    end
                elseif type(starterItems) == "table" and starterItems[1] then
                    local npcDrops = lib.Item.npcDrops(starterItems[1])
                    if type(npcDrops) == "table" and npcDrops[1] then
                        local spawns = lib.Npc.spawns(npcDrops[1])
                        mapId, px, py = ResolveSpawns(spawns, sortMapId)
                    end
                end

                mapId = mapId or sortMapId
                if mapId then
                    local faction = DecodeRacesAndFaction(requiredRaces, starterNpcs)
                    local hub = FindNearestHubForLocation(mapId, px, py, faction)
                    if hub then
                        AttachToHub(hub, qid)
                    end
                end
            end
        end
    end

    -- 6. Attach special non-quest item steps (e.g. Mallet of Zul'Farrak)
    if type(hubsDB) == "table" then
        for qid, sq in pairs(SPECIAL_QUESTS) do
            local hub = sq.hubId and hubsDB[sq.hubId]
            if hub then
                AttachToHub(hub, qid)
            end
        end
    end

    initialized = true
    return true
end

-- Auto-initialize when loaded in WoW (after HubsDB & DungeonGoalsDB are loaded by TOC)
if type(_G.GetLibQuestieDB) == "function" then
    QuestieBridge:Initialize()
end

return QuestieBridge
