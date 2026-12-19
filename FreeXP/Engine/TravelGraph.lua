-- FreeXP/Engine/TravelGraph.lua
-- Dijkstra shortest-travel-time solver for World of Warcraft: Forever (1.60.1 / 16001)
-- Supports walking/riding, Flight Paths, Boats, Zeppelins, Forever Skyboats, Portals, and Hearthstone.

local addonName, ns = ...
ns = ns or {}
ns.Engine = ns.Engine or {}

local TravelGraph = {}
ns.TravelGraph = TravelGraph
ns.Engine.TravelGraph = TravelGraph

local math_sqrt = math.sqrt
local math_max = math.max
local math_min = math.min
local math_huge = math.huge
local string_lower = string.lower
local table_insert = table.insert

-- Seconds per 1 map coordinate unit (0-100 scale) at 100% base run speed (~35 yards/unit / 7 yd/s = 5.0s)
local WALK_SEC_PER_UNIT = 5.0
-- Base overland transition time per zone hop at 100% run speed (~8 min across adjacent zone hubs/borders)
local OVERLAND_CROSS_ZONE_BASE_SEC = 480.0
local CITY_HOP_BASE_SEC = 75.0
local TRAM_FIXED_SEC = 150.0
-- Hearthstone cast time in seconds
local HEARTHSTONE_TIME_SEC = 10.0

-- Classic / WoW: Forever overland zone adjacency graph
local ZONE_ADJACENCY = {}
local function AddZoneLink(a, b, cost, fixed, faction)
    ZONE_ADJACENCY[a] = ZONE_ADJACENCY[a] or {}
    ZONE_ADJACENCY[b] = ZONE_ADJACENCY[b] or {}
    table_insert(ZONE_ADJACENCY[a], { to = b, cost = cost or OVERLAND_CROSS_ZONE_BASE_SEC, fixed = fixed == true, faction = faction })
    table_insert(ZONE_ADJACENCY[b], { to = a, cost = cost or OVERLAND_CROSS_ZONE_BASE_SEC, fixed = fixed == true, faction = faction })
end

-- Eastern Kingdoms overland links
AddZoneLink(1453, 1429, CITY_HOP_BASE_SEC)           -- Stormwind <-> Elwynn Forest
AddZoneLink(1453, 1455, TRAM_FIXED_SEC, true, "A")   -- Stormwind <-> Ironforge (Deeprun Tram)
AddZoneLink(1429, 1436, OVERLAND_CROSS_ZONE_BASE_SEC) -- Elwynn <-> Westfall
AddZoneLink(1429, 1431, OVERLAND_CROSS_ZONE_BASE_SEC) -- Elwynn <-> Duskwood
AddZoneLink(1429, 1433, OVERLAND_CROSS_ZONE_BASE_SEC) -- Elwynn <-> Redridge
AddZoneLink(1436, 1431, OVERLAND_CROSS_ZONE_BASE_SEC) -- Westfall <-> Duskwood
AddZoneLink(1431, 1433, OVERLAND_CROSS_ZONE_BASE_SEC) -- Duskwood <-> Redridge
AddZoneLink(1431, 1434, OVERLAND_CROSS_ZONE_BASE_SEC) -- Duskwood <-> Stranglethorn Vale
AddZoneLink(1431, 1430, 180.0)                        -- Duskwood <-> Deadwind Pass
AddZoneLink(1430, 1435, 180.0)                        -- Deadwind Pass <-> Swamp of Sorrows
AddZoneLink(1435, 1419, OVERLAND_CROSS_ZONE_BASE_SEC) -- Swamp of Sorrows <-> Blasted Lands
AddZoneLink(1435, 2548, OVERLAND_CROSS_ZONE_BASE_SEC) -- Swamp of Sorrows <-> The Riverglades
AddZoneLink(1433, 2548, OVERLAND_CROSS_ZONE_BASE_SEC) -- Redridge <-> The Riverglades
AddZoneLink(1433, 1428, OVERLAND_CROSS_ZONE_BASE_SEC) -- Redridge <-> Burning Steppes
AddZoneLink(1428, 1427, OVERLAND_CROSS_ZONE_BASE_SEC) -- Burning Steppes <-> Searing Gorge
AddZoneLink(1427, 1418, OVERLAND_CROSS_ZONE_BASE_SEC) -- Searing Gorge <-> Badlands
AddZoneLink(1418, 1432, OVERLAND_CROSS_ZONE_BASE_SEC) -- Badlands <-> Loch Modan
AddZoneLink(1432, 1426, OVERLAND_CROSS_ZONE_BASE_SEC) -- Loch Modan <-> Dun Morogh
AddZoneLink(1432, 1437, OVERLAND_CROSS_ZONE_BASE_SEC) -- Loch Modan <-> Wetlands
AddZoneLink(1426, 1455, CITY_HOP_BASE_SEC)            -- Dun Morogh <-> Ironforge
AddZoneLink(1437, 1417, OVERLAND_CROSS_ZONE_BASE_SEC) -- Wetlands <-> Arathi Highlands
AddZoneLink(1417, 1424, OVERLAND_CROSS_ZONE_BASE_SEC) -- Arathi Highlands <-> Hillsbrad Foothills
AddZoneLink(1424, 1416, 220.0)                        -- Hillsbrad Foothills <-> Alterac Mountains
AddZoneLink(1424, 1421, OVERLAND_CROSS_ZONE_BASE_SEC) -- Hillsbrad Foothills <-> Silverpine Forest
AddZoneLink(1424, 1425, OVERLAND_CROSS_ZONE_BASE_SEC) -- Hillsbrad Foothills <-> The Hinterlands
AddZoneLink(1416, 1422, OVERLAND_CROSS_ZONE_BASE_SEC) -- Alterac Mountains <-> Western Plaguelands
AddZoneLink(1425, 1422, OVERLAND_CROSS_ZONE_BASE_SEC) -- The Hinterlands <-> Western Plaguelands
AddZoneLink(1421, 1420, OVERLAND_CROSS_ZONE_BASE_SEC) -- Silverpine Forest <-> Tirisfal Glades
AddZoneLink(1420, 1458, CITY_HOP_BASE_SEC)            -- Tirisfal Glades <-> Undercity
AddZoneLink(1420, 1422, OVERLAND_CROSS_ZONE_BASE_SEC) -- Tirisfal Glades <-> Western Plaguelands
AddZoneLink(1422, 1423, OVERLAND_CROSS_ZONE_BASE_SEC) -- Western Plaguelands <-> Eastern Plaguelands

-- Kalimdor overland links (Teldrassil/Darnassus are an island connected via boat/FP)
AddZoneLink(1438, 1457, CITY_HOP_BASE_SEC)            -- Teldrassil <-> Darnassus
AddZoneLink(1439, 1440, OVERLAND_CROSS_ZONE_BASE_SEC) -- Darkshore <-> Ashenvale
AddZoneLink(1440, 1413, OVERLAND_CROSS_ZONE_BASE_SEC) -- Ashenvale <-> The Barrens
AddZoneLink(1440, 1442, OVERLAND_CROSS_ZONE_BASE_SEC) -- Ashenvale <-> Stonetalon Mountains
AddZoneLink(1440, 1448, OVERLAND_CROSS_ZONE_BASE_SEC) -- Ashenvale <-> Felwood
AddZoneLink(1440, 1447, OVERLAND_CROSS_ZONE_BASE_SEC) -- Ashenvale <-> Azshara
AddZoneLink(1448, 1450, 220.0)                        -- Felwood <-> Moonglade
AddZoneLink(1448, 1452, OVERLAND_CROSS_ZONE_BASE_SEC) -- Felwood <-> Winterspring
AddZoneLink(1448, 2482, OVERLAND_CROSS_ZONE_BASE_SEC) -- Felwood <-> Mount Hyjal
AddZoneLink(1450, 1452, 220.0)                        -- Moonglade <-> Winterspring
AddZoneLink(1452, 2482, OVERLAND_CROSS_ZONE_BASE_SEC) -- Winterspring <-> Mount Hyjal
AddZoneLink(1447, 1411, OVERLAND_CROSS_ZONE_BASE_SEC) -- Azshara <-> Durotar
AddZoneLink(1411, 1454, CITY_HOP_BASE_SEC)            -- Durotar <-> Orgrimmar
AddZoneLink(1411, 1413, OVERLAND_CROSS_ZONE_BASE_SEC) -- Durotar <-> The Barrens
AddZoneLink(1411, 2524, 180.0)                        -- Durotar <-> Darkspear Islands
AddZoneLink(1454, 1413, 220.0)                        -- Orgrimmar <-> The Barrens
AddZoneLink(1413, 1412, OVERLAND_CROSS_ZONE_BASE_SEC) -- The Barrens <-> Mulgore
AddZoneLink(1412, 1456, CITY_HOP_BASE_SEC)            -- Mulgore <-> Thunder Bluff
AddZoneLink(1413, 1442, OVERLAND_CROSS_ZONE_BASE_SEC) -- The Barrens <-> Stonetalon Mountains
AddZoneLink(1413, 1445, OVERLAND_CROSS_ZONE_BASE_SEC) -- The Barrens <-> Dustwallow Marsh
AddZoneLink(1413, 1441, OVERLAND_CROSS_ZONE_BASE_SEC) -- The Barrens <-> Thousand Needles
AddZoneLink(1442, 1443, OVERLAND_CROSS_ZONE_BASE_SEC) -- Stonetalon Mountains <-> Desolace
AddZoneLink(1443, 1444, OVERLAND_CROSS_ZONE_BASE_SEC) -- Desolace <-> Feralas
AddZoneLink(1444, 1441, OVERLAND_CROSS_ZONE_BASE_SEC) -- Feralas <-> Thousand Needles
AddZoneLink(1444, 2652, OVERLAND_CROSS_ZONE_BASE_SEC) -- Feralas <-> Shen'dralas
AddZoneLink(1441, 1446, OVERLAND_CROSS_ZONE_BASE_SEC) -- Thousand Needles <-> Tanaris
AddZoneLink(1446, 1449, OVERLAND_CROSS_ZONE_BASE_SEC) -- Tanaris <-> Un'Goro Crater
AddZoneLink(1449, 1451, OVERLAND_CROSS_ZONE_BASE_SEC) -- Un'Goro Crater <-> Silithus

-- Fallback continent lookup for common Classic + WoW: Forever mapIds
local FALLBACK_MAP_CONTINENT = {
    -- Eastern Kingdoms
    [1416] = "EK", [1417] = "EK", [1418] = "EK", [1419] = "EK", [1420] = "EK",
    [1421] = "EK", [1422] = "EK", [1423] = "EK", [1424] = "EK", [1425] = "EK",
    [1426] = "EK", [1427] = "EK", [1428] = "EK", [1429] = "EK", [1430] = "EK",
    [1431] = "EK", [1432] = "EK", [1433] = "EK", [1434] = "EK", [1435] = "EK",
    [1436] = "EK", [1437] = "EK", [1453] = "EK", [1455] = "EK", [1458] = "EK",
    -- Kalimdor
    [1411] = "Kalimdor", [1412] = "Kalimdor", [1413] = "Kalimdor", [1438] = "Kalimdor",
    [1439] = "Kalimdor", [1440] = "Kalimdor", [1441] = "Kalimdor", [1442] = "Kalimdor",
    [1443] = "Kalimdor", [1444] = "Kalimdor", [1445] = "Kalimdor", [1446] = "Kalimdor",
    [1447] = "Kalimdor", [1448] = "Kalimdor", [1449] = "Kalimdor", [1450] = "Kalimdor",
    [1451] = "Kalimdor", [1452] = "Kalimdor", [1454] = "Kalimdor", [1456] = "Kalimdor",
    [1457] = "Kalimdor",
    -- WoW: Forever new zones (fallbacks if not yet indexed from HubsDB)
    [2521] = "Zephras",  -- Zephras Isle
    [2524] = "Kalimdor", -- Darkspear Islands
    [2548] = "EK",       -- The Riverglades
    [2652] = "Kalimdor", -- Shen'dralas
    [2482] = "Kalimdor", -- Mount Hyjal
}

local continentCache = nil

local function BuildContinentCache()
    local cache = {}
    for mapId, cont in pairs(FALLBACK_MAP_CONTINENT) do
        cache[mapId] = cont
    end
    local hubs = ns.Data and ns.Data.Hubs
    if hubs then
        for _, hub in pairs(hubs) do
            if hub.zoneMapId and hub.continent then
                cache[hub.zoneMapId] = hub.continent
            end
        end
    end
    local travel = ns.Data and ns.Data.Travel
    if travel and travel.nodes then
        for _, node in pairs(travel.nodes) do
            if node.mapId and node.continent then
                cache[node.mapId] = node.continent
            end
        end
    end
    continentCache = cache
    return cache
end

function TravelGraph:InvalidateCache()
    continentCache = nil
end

function TravelGraph:GetMapContinent(mapId)
    if not mapId then
        return nil
    end
    if not continentCache then
        BuildContinentCache()
    end
    return continentCache[mapId]
end

local function FactionAllowed(entityFaction, playerFaction)
    if not entityFaction or entityFaction == "B" or entityFaction == "Both" or entityFaction == "" then
        return true
    end
    if not playerFaction or playerFaction == "" then
        return true
    end
    return entityFaction == playerFaction
end

function TravelGraph:Distance2D(x1, y1, x2, y2)
    local dx = (x2 or 50) - (x1 or 50)
    local dy = (y2 or 50) - (y1 or 50)
    return math_sqrt(dx * dx + dy * dy)
end

function TravelGraph:GetOverlandZonePath(fromMapId, toMapId, mountSpeed, playerFaction, avoidMapIds)
    if not fromMapId or not toMapId then
        return math_huge, nil
    end
    if fromMapId == toMapId then
        return 0, { fromMapId }
    end
    if not ZONE_ADJACENCY[fromMapId] or not ZONE_ADJACENCY[toMapId] then
        return nil, nil
    end

    local speed = (mountSpeed and mountSpeed > 0) and mountSpeed or 1.0
    local dist = { [fromMapId] = 0 }
    local prev = {}
    local visited = {}

    while true do
        local bestU = nil
        local bestD = math_huge
        for mapId, d in pairs(dist) do
            if not visited[mapId] and d < bestD then
                bestD = d
                bestU = mapId
            end
        end
        if not bestU or bestU == toMapId then
            break
        end
        visited[bestU] = true

        local neighbors = ZONE_ADJACENCY[bestU]
        if neighbors then
            for i = 1, #neighbors do
                local edge = neighbors[i]
                local v = edge.to
                local avoided = avoidMapIds and v ~= toMapId and avoidMapIds[v] == true
                if not visited[v] and not avoided and FactionAllowed(edge.faction, playerFaction) then
                    local stepSec = edge.fixed and edge.cost or (edge.cost / speed)
                    local alt = bestD + stepSec
                    if alt < (dist[v] or math_huge) then
                        dist[v] = alt
                        prev[v] = bestU
                    end
                end
            end
        end
    end

    if not dist[toMapId] or dist[toMapId] >= math_huge then
        return math_huge, nil
    end

    local rev = {}
    local cur = toMapId
    while cur do
        table_insert(rev, cur)
        if cur == fromMapId then break end
        cur = prev[cur]
    end
    local zones = {}
    for i = #rev, 1, -1 do
        table_insert(zones, rev[i])
    end
    return dist[toMapId], zones
end

function TravelGraph:EstimateRunTime(fromMapId, fromX, fromY, toMapId, toX, toY, mountSpeed, playerFaction, avoidMapIds)
    local speed = (mountSpeed and mountSpeed > 0) and mountSpeed or 1.0
    if fromMapId and toMapId and fromMapId == toMapId then
        local dist = self:Distance2D(fromX, fromY, toX, toY)
        return (dist * WALK_SEC_PER_UNIT) / speed
    end

    local c1 = self:GetMapContinent(fromMapId)
    local c2 = self:GetMapContinent(toMapId)
    if c1 and c2 and c1 == c2 then
        local overlandSec = self:GetOverlandZonePath(fromMapId, toMapId, speed, playerFaction, avoidMapIds)
        if overlandSec ~= nil then
            return overlandSec
        end
        local dist = self:Distance2D(fromX, fromY, toX, toY)
        return (OVERLAND_CROSS_ZONE_BASE_SEC + dist * 2.5) / speed
    end

    return math_huge
end

local function FindHearthNode(hearthBindZone, nodes, playerFaction)
    if not hearthBindZone or hearthBindZone == "" or not nodes then
        return nil
    end
    -- Direct nodeId match
    if nodes[hearthBindZone] and FactionAllowed(nodes[hearthBindZone].faction, playerFaction) then
        return hearthBindZone, nodes[hearthBindZone]
    end

    local targetLower = string_lower(tostring(hearthBindZone))
    local targetNum = tonumber(hearthBindZone)

    -- Match by hubId -> innNodeId or zoneMapId
    local hubs = ns.Data and ns.Data.Hubs
    if hubs then
        local hub = hubs[hearthBindZone]
        if hub and hub.innNodeId and nodes[hub.innNodeId] then
            return hub.innNodeId, nodes[hub.innNodeId]
        end
        for _, h in pairs(hubs) do
            if FactionAllowed(h.faction, playerFaction) then
                if (h.name and string_lower(h.name) == targetLower)
                    or (h.zone and string_lower(h.zone) == targetLower)
                    or (targetNum and h.zoneMapId == targetNum) then
                    if h.innNodeId and nodes[h.innNodeId] then
                        return h.innNodeId, nodes[h.innNodeId]
                    end
                    if h.fpNodeId and nodes[h.fpNodeId] then
                        return h.fpNodeId, nodes[h.fpNodeId]
                    end
                end
            end
        end
    end

    -- Match by node name or mapId (prefer inn nodes)
    local fallbackId, fallbackNode = nil, nil
    for nodeId, node in pairs(nodes) do
        if FactionAllowed(node.faction, playerFaction) then
            local nameMatch = node.name and string_lower(node.name):find(targetLower, 1, true)
            local mapMatch = targetNum and node.mapId == targetNum
            if nameMatch or mapMatch then
                if node.type == "inn" then
                    return nodeId, node
                elseif not fallbackId then
                    fallbackId, fallbackNode = nodeId, node
                end
            end
        end
    end

    return fallbackId, fallbackNode
end

local function GetMapName(mapId)
    local hubs = ns.Data and ns.Data.Hubs
    if hubs and mapId then
        for _, hub in pairs(hubs) do
            if hub.zoneMapId == mapId and hub.zone then
                return hub.zone
            end
        end
    end
    return mapId and ("Map " .. tostring(mapId)) or "Destination"
end

-- Dijkstra shortest-travel-time solver
-- Returns { timeSec, legs = { { mode, fromName, toName, mapId, x, y, timeSec }, ... }, reachable = bool }
function TravelGraph:FindPath(fromMapId, fromX, fromY, toMapId, toX, toY, state)
    state = state or {}
    fromX = fromX or 50
    fromY = fromY or 50
    toX = toX or 50
    toY = toY or 50

    local mountSpeed = (state.mountSpeed and state.mountSpeed > 0) and state.mountSpeed or 1.0
    local playerFaction = state.faction
    local discoveredFPs = state.discoveredFPs or {}
    local assumeAllFPs = state.assumeAllFPs == true
    local hearthCD = state.hearthCD or 0

    -- Fast path: very close on the same map
    if fromMapId and toMapId and fromMapId == toMapId then
        local directWalk = self:EstimateRunTime(fromMapId, fromX, fromY, toMapId, toX, toY, mountSpeed)
        if directWalk <= 45 then
            local legs = {}
            if directWalk > 1 then
                table_insert(legs, {
                    mode = mountSpeed > 1.0 and "ride" or "walk",
                    fromName = "Current Location",
                    toName = GetMapName(toMapId),
                    mapId = toMapId,
                    x = toX,
                    y = toY,
                    timeSec = directWalk,
                })
            end
            return { timeSec = directWalk, legs = legs, reachable = true }
        end
    end

    local travel = ns.Data and ns.Data.Travel
    local nodes = (travel and travel.nodes) or {}
    local edges = (travel and travel.edges) or {}

    -- Build adjacency list: adj[u] = { { to, timeSec, mode, fromName, toName, fromMapId, mapId, x, y, fromNodeId, toNodeId }, ... }
    local adj = {}
    local function AddEdge(u, v, timeSec, mode, fromName, toName, fromMap, mapId, x, y)
        if not timeSec or timeSec >= math_huge or timeSec < 0 then
            return
        end
        if not adj[u] then
            adj[u] = {}
        end
        table_insert(adj[u], {
            to = v,
            timeSec = timeSec,
            mode = mode,
            fromName = fromName,
            toName = toName,
            fromMapId = fromMap,
            mapId = mapId,
            x = x,
            y = y,
            fromNodeId = u,
            toNodeId = v,
        })
    end

    local avoidMapIds = state.avoidMapIds
    local function IsNodeAvoided(node)
        if not avoidMapIds or not node or not node.mapId then
            return false
        end
        if node.mapId == fromMapId or node.mapId == toMapId then
            return false
        end
        return avoidMapIds[node.mapId] == true
    end

    local START = "__start__"
    local END = "__end__"
    local walkMode = mountSpeed > 1.0 and "ride" or "walk"
    local destName = GetMapName(toMapId)

    -- 1. Direct walk/ride edge between start and end (same map or same continent overland)
    local directTime = self:EstimateRunTime(fromMapId, fromX, fromY, toMapId, toX, toY, mountSpeed, playerFaction, avoidMapIds)
    if directTime < math_huge then
        AddEdge(START, END, directTime, walkMode, "Current Location", destName, fromMapId, toMapId, toX, toY)
    end

    -- 2. Connect START -> eligible graph nodes and eligible graph nodes -> END
    for nodeId, node in pairs(nodes) do
        if FactionAllowed(node.faction, playerFaction) and not IsNodeAvoided(node) then
            local toNodeTime = self:EstimateRunTime(fromMapId, fromX, fromY, node.mapId, node.x, node.y, mountSpeed, playerFaction, avoidMapIds)
            if toNodeTime < math_huge then
                AddEdge(START, nodeId, toNodeTime, walkMode, "Current Location", node.name or nodeId, fromMapId, node.mapId, node.x, node.y)
            end

            local fromNodeTime = self:EstimateRunTime(node.mapId, node.x, node.y, toMapId, toX, toY, mountSpeed, playerFaction, avoidMapIds)
            if fromNodeTime < math_huge then
                AddEdge(nodeId, END, fromNodeTime, walkMode, node.name or nodeId, destName, node.mapId, toMapId, toX, toY)
            end
        end
    end

    -- 3. Hearthstone edge if off cooldown and bound to a known node/zone
    if state.hearthBindZone and hearthCD <= 0 then
        local hearthNodeId, hearthNode = FindHearthNode(state.hearthBindZone, nodes, playerFaction)
        if hearthNodeId and hearthNode and not IsNodeAvoided(hearthNode) then
            AddEdge(
                START,
                hearthNodeId,
                HEARTHSTONE_TIME_SEC,
                "hearthstone",
                "Current Location",
                hearthNode.name or state.hearthBindZone,
                fromMapId,
                hearthNode.mapId,
                hearthNode.x,
                hearthNode.y
            )
        end
    end

    -- 4. Add travel network edges (FP, boat, zeppelin, skyboat, portal, walk)
    for _, edge in ipairs(edges) do
        local u = edge.from
        local v = edge.to
        local uNode = nodes[u]
        local vNode = nodes[v]
        if uNode and vNode
            and not IsNodeAvoided(uNode)
            and not IsNodeAvoided(vNode)
            and FactionAllowed(edge.faction, playerFaction)
            and FactionAllowed(uNode.faction, playerFaction)
            and FactionAllowed(vNode.faction, playerFaction) then

            local fpAllowed = true
            if edge.requiresFP and not assumeAllFPs then
                fpAllowed = (discoveredFPs[u] == true) and (discoveredFPs[v] == true)
            end

            if fpAllowed then
                local t = edge.timeSec or 60
                if edge.mode == "walk" then
                    t = t / mountSpeed
                end
                local mode = edge.mode or "walk"
                AddEdge(u, v, t, mode, uNode.name or u, vNode.name or v, uNode.mapId, vNode.mapId, vNode.x, vNode.y)
                if edge.bidirectional then
                    AddEdge(v, u, t, mode, vNode.name or v, uNode.name or u, vNode.mapId, uNode.mapId, uNode.x, uNode.y)
                end
            end
        end
    end

    -- 5. Dijkstra's algorithm (simple priority scan; graph has ~50-200 nodes so O(V^2) is < 0.2ms in Lua)
    local dist = { [START] = 0 }
    local prevEdge = {}
    local prevNode = {}
    local visited = {}

    while true do
        local bestU = nil
        local bestD = math_huge
        for nodeId, d in pairs(dist) do
            if not visited[nodeId] and d < bestD then
                bestD = d
                bestU = nodeId
            end
        end

        if not bestU or bestU == END then
            break
        end

        visited[bestU] = true
        local outEdges = adj[bestU]
        if outEdges then
            for i = 1, #outEdges do
                local e = outEdges[i]
                if not visited[e.to] then
                    local alt = bestD + e.timeSec
                    if alt < (dist[e.to] or math_huge) then
                        dist[e.to] = alt
                        prevNode[e.to] = bestU
                        prevEdge[e.to] = e
                    end
                end
            end
        end
    end

    if not dist[END] or dist[END] >= math_huge then
        -- Fallback estimate if disconnected
        return {
            timeSec = 600,
            legs = {
                {
                    mode = "travel",
                    fromName = "Current Location",
                    toName = destName,
                    mapId = toMapId,
                    x = toX,
                    y = toY,
                    timeSec = 600,
                },
            },
            reachable = false,
        }
    end

    -- Reconstruct legs in forward order
    local revLegs = {}
    local cur = END
    while cur and cur ~= START do
        local e = prevEdge[cur]
        if not e then
            break
        end
        if e.timeSec > 0.5 then
            local leg = {
                mode = e.mode,
                fromName = e.fromName,
                toName = e.toName,
                fromMapId = e.fromMapId,
                mapId = e.mapId,
                x = e.x,
                y = e.y,
                timeSec = e.timeSec,
                fromNodeId = e.fromNodeId,
                toNodeId = e.toNodeId,
            }
            if (e.mode == "walk" or e.mode == "ride") and e.fromMapId and e.mapId and e.fromMapId ~= e.mapId then
                local _, zones = self:GetOverlandZonePath(e.fromMapId, e.mapId, mountSpeed, playerFaction, avoidMapIds)
                if zones and #zones > 0 then
                    leg.overlandZones = zones
                end
            end
            table_insert(revLegs, leg)
        end
        cur = prevNode[cur]
    end

    local legs = {}
    for i = #revLegs, 1, -1 do
        local leg = revLegs[i]
        local prevLeg = legs[#legs]
        -- Merge consecutive flight path hops into a single continuous flight
        if prevLeg and prevLeg.mode == "fp" and leg.mode == "fp" then
            prevLeg.toName = leg.toName
            prevLeg.mapId = leg.mapId
            prevLeg.x = leg.x
            prevLeg.y = leg.y
            prevLeg.timeSec = prevLeg.timeSec + leg.timeSec
            prevLeg.toNodeId = leg.toNodeId
        else
            table_insert(legs, leg)
        end
    end

    return {
        timeSec = dist[END],
        legs = legs,
        reachable = true,
    }
end

-- Find undiscovered faction-eligible Flight Paths along an overland walk/ride leg
-- Returns ordered list of { id, name, mapId, x, y } for intermediate zones and destination zone.
function TravelGraph:FindUndiscoveredFPsOnLeg(leg, discoveredFPs, playerFaction, avoidMapIds, preferredDestFpId)
    local out = {}
    if not leg or (leg.mode ~= "walk" and leg.mode ~= "ride") then
        return out
    end
    local travel = ns.Data and ns.Data.Travel
    local nodes = (travel and travel.nodes) or {}
    discoveredFPs = discoveredFPs or {}

    local zonesToCheck = {}
    if leg.overlandZones and #leg.overlandZones >= 2 then
        -- Check intermediate zones and destination zone (skip starting zone so we don't backtrack)
        for i = 2, #leg.overlandZones do
            table_insert(zonesToCheck, leg.overlandZones[i])
        end
    elseif leg.fromMapId and leg.mapId and leg.fromMapId ~= leg.mapId then
        table_insert(zonesToCheck, leg.mapId)
    elseif leg.mapId and preferredDestFpId then
        table_insert(zonesToCheck, leg.mapId)
    end

    local seen = {}
    for _, zMapId in ipairs(zonesToCheck) do
        local isDestZone = (zMapId == leg.mapId)
        local chosenId, chosenNode = nil, nil

        if isDestZone and preferredDestFpId then
            local pref = nodes[preferredDestFpId]
            if pref and pref.type == "fp" and pref.mapId == zMapId
                and FactionAllowed(pref.faction, playerFaction)
                and not (avoidMapIds and avoidMapIds[pref.mapId]) then
                chosenId, chosenNode = preferredDestFpId, pref
            end
        end

        if not chosenId then
            local refX = isDestZone and (leg.x or 50) or 50
            local refY = isDestZone and (leg.y or 50) or 50
            local bestDist = math_huge
            for nodeId, node in pairs(nodes) do
                if node.type == "fp" and node.mapId == zMapId
                    and FactionAllowed(node.faction, playerFaction)
                    and not (avoidMapIds and avoidMapIds[node.mapId]) then
                    local d = self:Distance2D(refX, refY, node.x, node.y)
                    if d < bestDist then
                        bestDist = d
                        chosenId = nodeId
                        chosenNode = node
                    end
                end
            end
        end

        if chosenId and chosenNode and not discoveredFPs[chosenId] and not seen[chosenId] then
            seen[chosenId] = true
            table_insert(out, {
                id = chosenId,
                name = chosenNode.name or chosenId,
                mapId = chosenNode.mapId,
                x = chosenNode.x,
                y = chosenNode.y,
            })
        end
    end

    return out
end

-- Fast travel-time query helper for macro hub scoring
function TravelGraph:EstimateTravelTime(fromMapId, fromX, fromY, toMapId, toX, toY, state)
    local res = self:FindPath(fromMapId, fromX, fromY, toMapId, toX, toY, state)
    return res.timeSec
end

return TravelGraph
