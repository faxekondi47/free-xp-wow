local addonName, ns = ...
addonName = addonName or "FreeXP"
ns = ns or {}

-- Public namespace contract
ns.Name = addonName
ns.Version = "1.0.0"
ns.Interface = 16001

ns.Data = ns.Data or {}
ns.Core = ns.Core or {}
ns.Engine = ns.Engine or {}
ns.UI = ns.UI or {}
ns.Events = ns.Events or {}

-- ============================================================================
-- Simple Pub/Sub Event Bus
-- ============================================================================

local callbacks = {}

function ns:RegisterCallback(event, fn, owner)
    if type(event) ~= "string" or type(fn) ~= "function" then
        return nil
    end
    if not callbacks[event] then
        callbacks[event] = {}
    end
    local entry = { fn = fn, owner = owner }
    table.insert(callbacks[event], entry)
    return entry
end

function ns:UnregisterCallback(event, fnOrEntry)
    local list = callbacks[event]
    if not list then return end
    for i = #list, 1, -1 do
        local entry = list[i]
        if entry == fnOrEntry or entry.fn == fnOrEntry or (fnOrEntry ~= nil and entry.owner == fnOrEntry) then
            table.remove(list, i)
        end
    end
end

function ns:Fire(event, ...)
    local list = callbacks[event]
    if not list or #list == 0 then return end
    -- Snapshot to allow safe registration/unregistration during dispatch
    local snapshot = {}
    for i = 1, #list do
        snapshot[i] = list[i]
    end
    for i = 1, #snapshot do
        local entry = snapshot[i]
        local ok, err
        if entry.owner then
            ok, err = pcall(entry.fn, entry.owner, event, ...)
        else
            ok, err = pcall(entry.fn, ...)
        end
        if not ok then
            ns:Print("|cffff5555Event error (" .. tostring(event) .. "):|r " .. tostring(err))
        end
    end
end

-- Mirror pub/sub helpers on ns.Events for convenience
ns.Events.RegisterCallback = function(_, event, fn, owner)
    return ns:RegisterCallback(event, fn, owner)
end
ns.Events.UnregisterCallback = function(_, event, fnOrEntry)
    return ns:UnregisterCallback(event, fnOrEntry)
end
ns.Events.Fire = function(_, event, ...)
    return ns:Fire(event, ...)
end

-- ============================================================================
-- Utilities & Combat Safety
-- ============================================================================

function ns.InCombat()
    if type(InCombatLockdown) == "function" then
        return InCombatLockdown() and true or false
    end
    return false
end

function ns:Print(...)
    local parts = {}
    for i = 1, select("#", ...) do
        parts[i] = tostring(select(i, ...))
    end
    local msg = "|cff33ccff[FreeXP]|r " .. table.concat(parts, " ")
    if DEFAULT_CHAT_FRAME and DEFAULT_CHAT_FRAME.AddMessage then
        DEFAULT_CHAT_FRAME:AddMessage(msg)
    elseif print then
        print(msg)
    end
end

function ns:Debug(...)
    if self.db and self.db.debug then
        self:Print("|cffaaaaaa[Debug]|r", ...)
    end
end

function ns:GetAddonVersion()
    local ver = nil
    if C_AddOns and type(C_AddOns.GetAddOnMetadata) == "function" then
        local ok, meta = pcall(C_AddOns.GetAddOnMetadata, self.Name or "FreeXP", "Version")
        if ok and type(meta) == "string" and meta ~= "" and meta ~= "@project-version@" then
            ver = meta
        end
    elseif type(GetAddOnMetadata) == "function" then
        local ok, meta = pcall(GetAddOnMetadata, self.Name or "FreeXP", "Version")
        if ok and type(meta) == "string" and meta ~= "" and meta ~= "@project-version@" then
            ver = meta
        end
    end
    return ver or self.Version or "unknown"
end

-- ============================================================================
-- SavedVariables Defaults & Initialization
-- ============================================================================

local Init = {}
ns.Init = Init
ns.Core.Init = Init

Init.DB_DEFAULTS = {
    scale = 1.0,
    locked = false,
    autoAccept = true,
    autoTurnIn = true,
    showArrow = true,
    useTomTom = true,
    visible = true,
    debug = false,
    windowPos = nil,
    arrowPos = nil,
}

Init.CHAR_DB_DEFAULTS = {
    pinnedGoals = {},
    skippedQuests = {},
    discoveredFPs = {},
    constraints = {
        soloOnly = false,
        hardcoreSafe = false,
        avoidZones = {},
        restedGrindThreshold = 0.5,
        includeDungeons = true,
        straightToDungeon = false,
    },
    activeStepIndex = 1,
}

local function DeepCopy(src)
    if type(src) ~= "table" then return src end
    local copy = {}
    for k, v in pairs(src) do
        copy[k] = DeepCopy(v)
    end
    return copy
end

function Init:ApplyDefaults(target, defaults)
    if type(target) ~= "table" then
        target = {}
    end
    for k, v in pairs(defaults) do
        if target[k] == nil then
            target[k] = DeepCopy(v)
        elseif type(v) == "table" and type(target[k]) == "table" then
            self:ApplyDefaults(target[k], v)
        end
    end
    return target
end

function Init:InitializeDB()
    _G.FreeXPDB = self:ApplyDefaults(_G.FreeXPDB, self.DB_DEFAULTS)
    _G.FreeXPCharDB = self:ApplyDefaults(_G.FreeXPCharDB, self.CHAR_DB_DEFAULTS)

    ns.db = _G.FreeXPDB
    ns.charDB = _G.FreeXPCharDB
    self._dbInitialized = true
    return ns.db, ns.charDB
end

function Init:EnsureDB()
    if not self._dbInitialized or not ns.db or not ns.charDB then
        return self:InitializeDB()
    end
    return ns.db, ns.charDB
end

function Init:ResetDB(fullReset)
    self:EnsureDB()
    ns.db.windowPos = nil
    ns.db.arrowPos = nil
    ns.db.scale = self.DB_DEFAULTS.scale
    ns.db.locked = false
    ns.db.visible = true

    ns.charDB.skippedQuests = {}
    ns.charDB.activeStepIndex = 1

    if fullReset then
        ns.charDB.pinnedGoals = {}
        ns.charDB.constraints = DeepCopy(self.CHAR_DB_DEFAULTS.constraints)
    end

    ns:Fire("DB_RESET", fullReset and true or false)
    ns:Fire("ROUTE_REPLAN_REQUESTED", "reset")
end

-- ============================================================================
-- Slash Commands (/fxp, /freexp)
-- ============================================================================

local function Trim(s)
    if type(s) ~= "string" then return "" end
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

function Init:HandleSlashCommand(msg)
    self:EnsureDB()
    local raw = Trim(msg or "")
    local cmd, rest = raw:match("^(%S+)%s*(.-)$")
    cmd = cmd and cmd:lower() or ""
    rest = Trim(rest or "")

    if cmd == "" or cmd == "show" then
        ns.db.visible = true
        ns:Fire("UI_SHOW")
        if ns.UI.MainFrame and ns.UI.MainFrame.Show and not ns.InCombat() then
            ns.UI.MainFrame:Show()
        end
    elseif cmd == "hide" then
        ns.db.visible = false
        ns:Fire("UI_HIDE")
        if ns.UI.MainFrame and ns.UI.MainFrame.Hide and not ns.InCombat() then
            ns.UI.MainFrame:Hide()
        end
    elseif cmd == "goals" then
        ns:Fire("UI_TOGGLE_GOALS")
        if ns.UI.GoalsFrame and ns.UI.GoalsFrame.Toggle and not ns.InCombat() then
            ns.UI.GoalsFrame:Toggle()
        end
    elseif cmd == "replan" then
        ns:Print("Replanning optimal route...")
        ns:Fire("ROUTE_REPLAN_REQUESTED", "slash")
        local tracker = ns.StepTracker or (ns.Engine and ns.Engine.StepTracker)
        local planner = ns.RoutePlanner or (ns.Engine and ns.Engine.RoutePlanner)
        if tracker and tracker.ForceReplan then
            tracker:ForceReplan()
        elseif planner and planner.Replan then
            planner:Replan()
        end
    elseif cmd == "unskip" then
        local tracker = ns.StepTracker or (ns.Engine and ns.Engine.StepTracker)
        if rest:lower() == "all" then
            if tracker and tracker.ClearSkippedQuests then
                tracker:ClearSkippedQuests()
            else
                ns.charDB.skippedQuests = {}
                ns:Fire("ROUTE_REPLAN_REQUESTED", "unskip_all")
            end
            ns:Print("Cleared all skipped steps/quests and replanned route.")
        else
            local undone = tracker and tracker.UnskipLastStep and tracker:UnskipLastStep()
            if undone then
                ns:Print("Undid last skipped step and replanned route.")
            else
                ns:Print("No skipped steps to undo.")
            end
        end
    elseif cmd == "reset" then
        local full = (rest:lower() == "all")
        self:ResetDB(full)
        if full then
            ns:Print("Reset all settings, pinned goals, constraints, and skipped quests.")
        else
            ns:Print("Reset window positions and skipped quests. Use '/fxp reset all' to clear goals & constraints.")
        end
    elseif cmd == "debug" then
        ns.db.debug = not ns.db.debug
        ns:Print("Debug mode " .. (ns.db.debug and "|cff00ff00enabled|r" or "|cffff5555disabled|r") .. ".")
        if ns.db.debug and ns.PlayerState and ns.PlayerState.Snapshot then
            local snap = ns.PlayerState:Snapshot()
            ns:Print(string.format(
                "v%s | State: Lv%d (%d/%d XP, Rested %.0f%%) %s %s %s | Map %s (%.1f, %.1f) | Mount %.0f%%",
                ns:GetAddonVersion(),
                snap.level or 0,
                snap.xp or 0,
                snap.xpMax or 0,
                (snap.restedRatio or 0) * 100,
                tostring(snap.faction),
                tostring(snap.race),
                tostring(snap.class),
                tostring(snap.mapId),
                snap.x or 0,
                snap.y or 0,
                ((snap.mountSpeed or 1.0) - 1.0) * 100
            ))
        end
    elseif cmd == "bug" then
        local dump = self:BuildDebugDump()
        if ns.UI and ns.UI.BugReportFrame and ns.UI.BugReportFrame.ShowDump then
            ns.UI.BugReportFrame:ShowDump(dump)
        else
            ns:Print(dump)
        end
    else
        ns:Print("Commands: /fxp <show|hide|goals|replan|unskip [all]|reset|debug|bug>")
    end
end

local function CountTableEntries(tbl)
    if type(tbl) ~= "table" then return 0 end
    local n = 0
    for _ in pairs(tbl) do
        n = n + 1
    end
    return n
end

local function SortedTruthyKeys(tbl)
    if type(tbl) ~= "table" then return {} end
    local out = {}
    for k, v in pairs(tbl) do
        if v then
            table.insert(out, tostring(k))
        end
    end
    table.sort(out)
    return out
end

function Init:BuildDebugDump()
    local lines = {}
    local version = ns:GetAddonVersion()

    local clientStr = "Interface " .. tostring(ns.Interface or "unknown")
    if type(GetBuildInfo) == "function" then
        local ok, buildVer, buildNum, _, tocVer = pcall(GetBuildInfo)
        if ok and buildVer then
            clientStr = string.format(
                "%s (build %s, interface %s)",
                tostring(buildVer),
                tostring(buildNum or "?"),
                tostring(tocVer or ns.Interface or "?")
            )
        end
    end

    table.insert(lines, "FreeXP Version: " .. tostring(version))
    table.insert(lines, "WoW Client: " .. clientStr)

    -- Player state snapshot
    local snap = nil
    if ns.PlayerState and ns.PlayerState.Snapshot then
        local ok, s = pcall(ns.PlayerState.Snapshot, ns.PlayerState)
        if ok and type(s) == "table" then
            snap = s
        end
    end
    if snap then
        table.insert(lines, string.format(
            "Player: Lv%d (%d/%d XP, Rested %.0f%%) %s %s %s",
            snap.level or 0,
            snap.xp or 0,
            snap.xpMax or 0,
            (snap.restedRatio or 0) * 100,
            tostring(snap.faction),
            tostring(snap.race),
            tostring(snap.class)
        ))
        table.insert(lines, string.format(
            "Location: Map %s (%.1f, %.1f) | Bind: %s | Mount: %.0f%%",
            tostring(snap.mapId),
            snap.x or 0,
            snap.y or 0,
            tostring(snap.bindLocation or "unknown"),
            ((snap.mountSpeed or 1.0) - 1.0) * 100
        ))
        table.insert(lines, string.format(
            "Progress: ActiveQuests=%d | CompletedQuests=%d | KnownFPs=%d",
            CountTableEntries(snap.activeQuests),
            CountTableEntries(snap.completedQuests),
            CountTableEntries(snap.discoveredFPs)
        ))
    else
        table.insert(lines, "Player: unavailable")
    end

    -- Character settings: pinned goals, constraints, skipped quests
    local cdb = ns.charDB or _G.FreeXPCharDB or {}
    local pinned = SortedTruthyKeys(cdb.pinnedGoals)
    table.insert(lines, "Pinned Goals: " .. (#pinned > 0 and table.concat(pinned, ", ") or "none"))

    local c = cdb.constraints or {}
    local avoided = SortedTruthyKeys(c.avoidZones)
    table.insert(lines, string.format(
        "Constraints: soloOnly=%s hardcoreSafe=%s includeDungeons=%s straightToDungeon=%s restedGrindThreshold=%.2f avoidZones=[%s]",
        tostring(c.soloOnly == true),
        tostring(c.hardcoreSafe == true),
        tostring(c.includeDungeons ~= false),
        tostring(c.straightToDungeon == true),
        tonumber(c.restedGrindThreshold) or 0.5,
        table.concat(avoided, ", ")
    ))

    local skipped = SortedTruthyKeys(cdb.skippedQuests)
    table.insert(lines, "Skipped Quests: " .. (#skipped > 0 and table.concat(skipped, ", ") or "none"))

    -- Active route & current step
    local tracker = ns.StepTracker or (ns.Engine and ns.Engine.StepTracker)
    local route = tracker and tracker.activeRoute
    local steps = route and route.steps
    if steps and #steps > 0 then
        local idx = tracker.currentStepIndex or 1
        local step = steps[idx]
        table.insert(lines, string.format("Active Route: Step %d/%d", idx, #steps))
        if step then
            table.insert(lines, string.format(
                "Current Step: [%s] %s (questId=%s, mapId=%s, coords=%.1f,%.1f, hub=%s)",
                tostring(step.type or "?"),
                tostring(step.title or step.label or step.text or ""),
                tostring(step.questId or "none"),
                tostring(step.mapId or step.zoneMapId or "?"),
                tonumber(step.x) or 0,
                tonumber(step.y) or 0,
                tostring(step.hubId or step.zone or "none")
            ))
        end
    else
        table.insert(lines, "Active Route: none")
    end

    if ns.QuestieBridge and type(ns.QuestieBridge.GetStatus) == "function" then
        local qs = ns.QuestieBridge:GetStatus()
        table.insert(lines, string.format(
            "QuestieDB: connected=%s, indexedQuests=%d, cachedQuests=%d",
            tostring(qs.hasLibQuestieDB == true),
            tonumber(qs.indexedQuests) or 0,
            tonumber(qs.cachedQuests) or 0
        ))
    end

    return table.concat(lines, "\n")
end

function Init:RegisterSlashCommands()
    if type(_G.SlashCmdList) ~= "table" then return end
    _G.SLASH_FREEXP1 = "/fxp"
    _G.SLASH_FREEXP2 = "/freexp"
    _G.SlashCmdList["FREEXP"] = function(msg)
        Init:HandleSlashCommand(msg)
    end
end

-- ============================================================================
-- Bootstrap Event Frame (WoW 12.x / Forever 1.60.1)
-- ============================================================================

if type(CreateFrame) == "function" then
    local frame = CreateFrame("Frame", "FreeXPInitFrame")
    Init.frame = frame

    frame:RegisterEvent("ADDON_LOADED")
    frame:RegisterEvent("PLAYER_LOGIN")
    frame:RegisterEvent("PLAYER_ENTERING_WORLD")

    frame:SetScript("OnEvent", function(_, event, arg1, ...)
        if event == "ADDON_LOADED" and arg1 == addonName then
            Init:InitializeDB()
            Init:RegisterSlashCommands()
            ns:Fire("ADDON_INITIALIZED", ns.db, ns.charDB)
        elseif event == "PLAYER_LOGIN" then
            Init:EnsureDB()
            if ns.QuestieBridge and not ns.QuestieBridge:IsReady() then
                ns.QuestieBridge:Initialize()
            end
            ns:Fire("PLAYER_READY")
        elseif event == "PLAYER_ENTERING_WORLD" then
            Init:EnsureDB()
            ns:Fire("PLAYER_WORLD_READY", arg1, ...)
        end
    end)
else
    -- Headless / test environment bootstrap
    Init:InitializeDB()
end
