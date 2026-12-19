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
-- Base overland transition time between two different zones on the same continent at 100% run speed
local OVERLAND_CROSS_ZONE_BASE_SEC = 210.0
-- Hearthstone cast time in seconds
local HEARTHSTONE_TIME_SEC = 10.0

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

function TravelGraph:EstimateRunTime(fromMapId, fromX, fromY, toMapId, toX, toY, mountSpeed)
    local speed = (mountSpeed and mountSpeed > 0) and mountSpeed or 1.0
    if fromMapId and toMapId and fromMapId == toMapId then
        local dist = self:Distance2D(fromX, fromY, toX, toY)
        return (dist * WALK_SEC_PER_UNIT) / speed
    end

    local c1 = self:GetMapContinent(fromMapId)
    local c2 = self:GetMapContinent(toMapId)
    if c1 and c2 and c1 == c2 then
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

    -- Build adjacency list: adj[u] = { { to, timeSec, mode, fromName, toName, mapId, x, y }, ... }
    local adj = {}
    local function AddEdge(u, v, timeSec, mode, fromName, toName, mapId, x, y)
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
            mapId = mapId,
            x = x,
            y = y,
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
    local directTime = self:EstimateRunTime(fromMapId, fromX, fromY, toMapId, toX, toY, mountSpeed)
    if directTime < math_huge then
        AddEdge(START, END, directTime, walkMode, "Current Location", destName, toMapId, toX, toY)
    end

    -- 2. Connect START -> eligible graph nodes and eligible graph nodes -> END
    for nodeId, node in pairs(nodes) do
        if FactionAllowed(node.faction, playerFaction) and not IsNodeAvoided(node) then
            local toNodeTime = self:EstimateRunTime(fromMapId, fromX, fromY, node.mapId, node.x, node.y, mountSpeed)
            if toNodeTime < math_huge then
                AddEdge(START, nodeId, toNodeTime, walkMode, "Current Location", node.name or nodeId, node.mapId, node.x, node.y)
            end

            local fromNodeTime = self:EstimateRunTime(node.mapId, node.x, node.y, toMapId, toX, toY, mountSpeed)
            if fromNodeTime < math_huge then
                AddEdge(nodeId, END, fromNodeTime, walkMode, node.name or nodeId, destName, toMapId, toX, toY)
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
                "Hearthstone to " .. (hearthNode.name or state.hearthBindZone),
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
                AddEdge(u, v, t, mode, uNode.name or u, vNode.name or v, vNode.mapId, vNode.x, vNode.y)
                if edge.bidirectional then
                    AddEdge(v, u, t, mode, vNode.name or v, uNode.name or u, uNode.mapId, uNode.x, uNode.y)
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
            table_insert(revLegs, {
                mode = e.mode,
                fromName = e.fromName,
                toName = e.toName,
                mapId = e.mapId,
                x = e.x,
                y = e.y,
                timeSec = e.timeSec,
            })
        end
        cur = prevNode[cur]
    end

    local legs = {}
    for i = #revLegs, 1, -1 do
        table_insert(legs, revLegs[i])
    end

    return {
        timeSec = dist[END],
        legs = legs,
        reachable = true,
    }
end

-- Fast travel-time query helper for macro hub scoring
function TravelGraph:EstimateTravelTime(fromMapId, fromX, fromY, toMapId, toX, toY, state)
    local res = self:FindPath(fromMapId, fromX, fromY, toMapId, toX, toY, state)
    return res.timeSec
end

return TravelGraph
