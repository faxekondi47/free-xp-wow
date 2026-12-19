local _, ns = ...

ns.UI = ns.UI or {}

local Theme = ns.UI.Theme
local GoalsFrame = {}
ns.UI.GoalsFrame = GoalsFrame

local AVOID_ZONE_OPTIONS = {
    { key = "STV",       label = "Stranglethorn Vale (PvP)" },
    { key = "HILLSBRAD", label = "Hillsbrad Foothills (PvP)" },
    { key = "REDRIDGE",  label = "Redridge Mountains" },
    { key = "ASHENVALE", label = "Ashenvale" },
    { key = "TANARIS",   label = "Tanaris" },
    { key = "UNGORO",    label = "Un'Goro Crater" },
}

local LEVEL_BRACKETS = {
    { label = "Early Dungeons (10-25)",     min = 1,  max = 25 },
    { label = "Mid-Game Dungeons (26-39)",  min = 26, max = 39 },
    { label = "Late-Mid Dungeons (40-51)",  min = 40, max = 51 },
    { label = "Endgame Dungeons (52-60)",   min = 52, max = 60 },
}

-- Fallback catalog used only if ns.Data.DungeonGoals is not yet populated
local FALLBACK_GOALS = {
    WC        = { key = "WC",        name = "Wailing Caverns",     category = "dungeon", minLevel = 17, maxLevel = 24, targetLevel = 19, faction = "B", zone = "The Barrens",       questIds = {}, description = "Corrupted Emerald Dream caverns in The Barrens led by the Druids of the Fang." },
    DM        = { key = "DM",        name = "The Deadmines",       category = "dungeon", minLevel = 17, maxLevel = 24, targetLevel = 19, faction = "A", zone = "Westfall",          questIds = {}, description = "Defias Brotherhood stronghold beneath Moonbrook, culminating in Edwin VanCleef." },
    THANE     = { key = "THANE",     name = "Hall of Thanes",      category = "dungeon", minLevel = 13, maxLevel = 18, targetLevel = 15, faction = "A", zone = "Dun Morogh",        questIds = {}, description = "WoW: Forever dungeon (13-18)." },
    LORDAERON = { key = "LORDAERON", name = "Ruins of Lordaeron",  category = "dungeon", minLevel = 15, maxLevel = 20, targetLevel = 17, faction = "H", zone = "Tirisfal Glades",   questIds = {}, description = "WoW: Forever dungeon (15-20)." },
    EXCAV     = { key = "EXCAV",     name = "Excavation Site",     category = "dungeon", minLevel = 24, maxLevel = 29, targetLevel = 26, faction = "B", zone = "Wetlands",          questIds = {}, description = "WoW: Forever dungeon (24-29)." },
    DALARAN   = { key = "DALARAN",   name = "City of Dalaran",     category = "dungeon", minLevel = 28, maxLevel = 33, targetLevel = 30, faction = "B", zone = "Alterac Mountains", questIds = {}, description = "WoW: Forever dungeon (28-33)." },
    SM        = { key = "SM",        name = "Scarlet Monastery",   category = "dungeon", minLevel = 30, maxLevel = 45, targetLevel = 36, faction = "B", zone = "Tirisfal Glades",   questIds = {}, description = "Classic 4-wing XP powerhouse." },
    DROWNED   = { key = "DROWNED",   name = "The Drowned City",    category = "dungeon", minLevel = 35, maxLevel = 50, targetLevel = 42, faction = "B", zone = "Shen'dralas",       questIds = {}, description = "WoW: Forever dungeon in Shen'dralas (35-50)." },
    KROL      = { key = "KROL",      name = "Krol'dok Stronghold", category = "dungeon", minLevel = 40, maxLevel = 47, targetLevel = 43, faction = "B", zone = "The Riverglades",   questIds = {}, description = "WoW: Forever dungeon in The Riverglades (40-47)." },
    ZF        = { key = "ZF",        name = "Zul'Farrak",          category = "dungeon", minLevel = 42, maxLevel = 52, targetLevel = 45, faction = "B", zone = "Tanaris",           questIds = {}, description = "High-value 2.375x dungeon quest cluster with cross-zone prep." },
    MARA      = { key = "MARA",      name = "Maraudon",            category = "dungeon", minLevel = 45, maxLevel = 55, targetLevel = 48, faction = "B", zone = "Desolace",          questIds = {}, description = "Classic dungeon with rich quest chain." },
    ALCAZ     = { key = "ALCAZ",     name = "Alcaz Island Prison", category = "dungeon", minLevel = 48, maxLevel = 53, targetLevel = 50, faction = "B", zone = "Dustwallow Marsh",  questIds = {}, description = "WoW: Forever dungeon (48-53)." },
    BRD       = { key = "BRD",       name = "Blackrock Depths",    category = "dungeon", minLevel = 52, maxLevel = 60, targetLevel = 55, faction = "B", zone = "Burning Steppes",   questIds = {}, description = "Massive endgame leveling & attunement hub." },
    BLACKMAW  = { key = "BLACKMAW",  name = "Blackmaw Hold",       category = "dungeon", minLevel = 55, maxLevel = 60, targetLevel = 57, faction = "B", zone = "Mount Hyjal",       questIds = {}, description = "WoW: Forever dungeon (55-60)." },
    SHAPERS   = { key = "SHAPERS",   name = "Shaper's Terrace",    category = "dungeon", minLevel = 58, maxLevel = 60, targetLevel = 60, faction = "B", zone = "Mount Hyjal",       questIds = {}, description = "WoW: Forever endgame dungeon (58-60)." },
    SLEEPING_BAG = {
        key = "SLEEPING_BAG",
        name = "Cozy Sleeping Bag (+3% XP)",
        category = "milestone",
        minLevel = 14,
        maxLevel = 60,
        targetLevel = 18,
        faction = "B",
        zone = "Hillsbrad Foothills",
        questIds = {},
        description = "Portable rested XP buff (+1% per stack up to +3% XP).",
    },
}

local function EnsureCharDB()
    FreeXPCharDB = FreeXPCharDB or {}
    FreeXPCharDB.pinnedGoals = FreeXPCharDB.pinnedGoals or {}
    FreeXPCharDB.skippedQuests = FreeXPCharDB.skippedQuests or {}
    FreeXPCharDB.constraints = FreeXPCharDB.constraints or {
        soloOnly = false,
        hardcoreSafe = false,
        avoidZones = {},
        restedGrindThreshold = 0.5,
        includeDungeons = true,
        straightToDungeon = false,
    }
    FreeXPCharDB.constraints.avoidZones = FreeXPCharDB.constraints.avoidZones or {}
    if FreeXPCharDB.constraints.restedGrindThreshold == nil then
        FreeXPCharDB.constraints.restedGrindThreshold = 0.5
    end
    if FreeXPCharDB.constraints.includeDungeons == nil then
        FreeXPCharDB.constraints.includeDungeons = true
    end
    if FreeXPCharDB.constraints.straightToDungeon == nil then
        FreeXPCharDB.constraints.straightToDungeon = false
    end
    FreeXPDB = FreeXPDB or {}
    return FreeXPCharDB
end

local function TriggerReplan()
    if ns.StepTracker and ns.StepTracker.ForceReplan then
        ns.StepTracker:ForceReplan()
    end
end

local function GetPlayerFaction()
    if ns.PlayerState and ns.PlayerState.Snapshot then
        local ok, snap = pcall(ns.PlayerState.Snapshot, ns.PlayerState)
        if ok and snap and snap.faction then
            return snap.faction
        end
    end
    if UnitFactionGroup then
        local f = UnitFactionGroup("player")
        if f == "Alliance" then
            return "A"
        elseif f == "Horde" then
            return "H"
        end
    end
    return "B"
end

local function GetGoalsCatalog()
    if ns.Data and ns.Data.DungeonGoals and next(ns.Data.DungeonGoals) ~= nil then
        return ns.Data.DungeonGoals
    end
    return FALLBACK_GOALS
end

local function GetGoalSummaries()
    if ns.StepTracker and ns.StepTracker.GetGoalSummaries then
        local ok, res = pcall(ns.StepTracker.GetGoalSummaries, ns.StepTracker)
        if ok and type(res) == "table" then
            return res
        end
    end
    if ns.GoalResolver and ns.GoalResolver.Resolve and ns.PlayerState and ns.PlayerState.Snapshot then
        local db = EnsureCharDB()
        local okSnap, snap = pcall(ns.PlayerState.Snapshot, ns.PlayerState)
        if okSnap and snap then
            local okRes, resolved = pcall(ns.GoalResolver.Resolve, ns.GoalResolver, db.pinnedGoals, snap)
            if okRes and resolved and resolved.goalProgress then
                return resolved.goalProgress
            end
        end
    end
    return {}
end

local function CreateCheckboxRow(parent, yOffset, width, label, checked, onToggle, rightText, tooltipTitle, tooltipBody)
    local row = CreateFrame("Button", nil, parent, "BackdropTemplate")
    row:SetSize(width, 24)
    row:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, yOffset)
    Theme:ApplyBackdrop(row, Theme.Colors.cardAltBg, Theme.Colors.border)

    local box = CreateFrame("Frame", nil, row, "BackdropTemplate")
    box:SetSize(14, 14)
    box:SetPoint("LEFT", row, "LEFT", 7, 0)
    Theme:ApplyBackdrop(box, checked and Theme.Colors.gold or Theme.Colors.insetBg, Theme.Colors.borderLight)

    local checkMark = box:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    checkMark:SetPoint("CENTER", box, "CENTER", 0, 0)
    checkMark:SetText(checked and "x" or "")
    checkMark:SetTextColor(0.05, 0.06, 0.08, 1)
    row.checkMark = checkMark
    row.box = box
    row.checked = checked and true or false

    local textFs = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    textFs:SetPoint("LEFT", box, "RIGHT", 7, 0)
    textFs:SetPoint("RIGHT", row, "RIGHT", rightText and -98 or -8, 0)
    textFs:SetJustifyH("LEFT")
    textFs:SetWordWrap(false)
    textFs:SetText(label or "")
    textFs:SetTextColor(Theme.Colors.textPrimary[1], Theme.Colors.textPrimary[2], Theme.Colors.textPrimary[3], 1)
    row.textFs = textFs

    if rightText then
        local statusFs = row:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
        statusFs:SetPoint("RIGHT", row, "RIGHT", -7, 0)
        statusFs:SetJustifyH("RIGHT")
        statusFs:SetText(rightText)
        row.statusFs = statusFs
    end

    row:SetScript("OnClick", function(selfRow)
        selfRow.checked = not selfRow.checked
        Theme:ApplyBackdrop(selfRow.box, selfRow.checked and Theme.Colors.gold or Theme.Colors.insetBg, Theme.Colors.borderLight)
        selfRow.checkMark:SetText(selfRow.checked and "x" or "")
        if onToggle then
            onToggle(selfRow.checked)
        end
    end)

    row:SetScript("OnEnter", function(selfRow)
        Theme:ApplyBackdrop(selfRow, Theme.Colors.btnHover, Theme.Colors.borderGold)
        if tooltipBody and GameTooltip then
            GameTooltip:SetOwner(selfRow, "ANCHOR_RIGHT")
            GameTooltip:SetText(tooltipTitle or label or "", 0.94, 0.73, 0.25)
            GameTooltip:AddLine(tooltipBody, 0.90, 0.92, 0.95, true)
            GameTooltip:Show()
        end
    end)

    row:SetScript("OnLeave", function(selfRow)
        Theme:ApplyBackdrop(selfRow, Theme.Colors.cardAltBg, Theme.Colors.border)
        if GameTooltip then
            GameTooltip:Hide()
        end
    end)

    return row
end

function GoalsFrame:Init()
    if self.frame then
        return self.frame
    end

    EnsureCharDB()

    local f = CreateFrame("Frame", "FreeXPGoalsFrame", UIParent, "BackdropTemplate")
    f:SetSize(348, 490)
    f:SetPoint("CENTER", UIParent, "CENTER", 220, 0)
    f:SetMovable(true)
    f:EnableMouse(true)
    f:SetClampedToScreen(true)
    f:RegisterForDrag("LeftButton")
    Theme:ApplyBackdrop(f, Theme.Colors.panelBg, Theme.Colors.borderGold)

    f:SetScript("OnDragStart", function(selfFrame)
        selfFrame:StartMoving()
    end)
    f:SetScript("OnDragStop", function(selfFrame)
        selfFrame:StopMovingOrSizing()
    end)

    -- Header bar
    local header = CreateFrame("Frame", nil, f, "BackdropTemplate")
    header:SetHeight(32)
    header:SetPoint("TOPLEFT", f, "TOPLEFT", 1, -1)
    header:SetPoint("TOPRIGHT", f, "TOPRIGHT", -1, -1)
    Theme:ApplyBackdrop(header, Theme.Colors.headerBg, Theme.Colors.border)

    local title = header:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    title:SetPoint("LEFT", header, "LEFT", 10, 0)
    title:SetText(Theme:ColorText(Theme.Hex.gold, "FreeXP") .. "  Goals & Constraints")
    f.title = title

    local closeBtn = Theme:CreateButton(header, nil, "X", 22, 20, function()
        GoalsFrame:Hide()
    end)
    closeBtn:SetPoint("RIGHT", header, "RIGHT", -6, 0)

    local replanBtn = Theme:CreateButton(header, nil, "Replan", 52, 20, function()
        TriggerReplan()
        GoalsFrame:Refresh()
    end)
    replanBtn:SetPoint("RIGHT", closeBtn, "LEFT", -4, 0)

    -- Scroll container
    local scrollFrame = CreateFrame("ScrollFrame", "FreeXPGoalsScrollFrame", f)
    scrollFrame:SetPoint("TOPLEFT", header, "BOTTOMLEFT", 8, -8)
    scrollFrame:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -10, 10)
    scrollFrame:EnableMouseWheel(true)

    local scrollChild = CreateFrame("Frame", nil, scrollFrame)
    scrollChild:SetWidth(324)
    scrollChild:SetHeight(600)
    scrollFrame:SetScrollChild(scrollChild)

    scrollFrame:SetScript("OnMouseWheel", function(selfScroll, delta)
        local cur = selfScroll:GetVerticalScroll() or 0
        local maxScroll = math.max(0, (scrollChild:GetHeight() or 0) - (selfScroll:GetHeight() or 0))
        local nextVal = math.max(0, math.min(maxScroll, cur - (delta * 28)))
        selfScroll:SetVerticalScroll(nextVal)
    end)

    f.scrollFrame = scrollFrame
    f.scrollChild = scrollChild
    f.dynamicWidgets = {}

    f:Hide()
    self.frame = f
    self:Refresh()
    return f
end

function GoalsFrame:ClearDynamicWidgets()
    if not self.frame or not self.frame.dynamicWidgets then
        return
    end
    for _, widget in ipairs(self.frame.dynamicWidgets) do
        if widget.Hide then
            widget:Hide()
        end
        if widget.SetParent then
            widget:SetParent(nil)
        end
    end
    self.frame.dynamicWidgets = {}
end

function GoalsFrame:TrackWidget(w)
    table.insert(self.frame.dynamicWidgets, w)
    return w
end

function GoalsFrame:AddSectionHeader(parent, y, text)
    local fs = parent:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    fs:SetPoint("TOPLEFT", parent, "TOPLEFT", 2, y)
    fs:SetText(Theme:ColorText(Theme.Hex.gold, text))
    self:TrackWidget(fs)
    return y - 18
end

function GoalsFrame:Refresh()
    if not self.frame then
        return
    end
    self:ClearDynamicWidgets()

    local db = EnsureCharDB()
    local parent = self.frame.scrollChild
    local width = 320
    local y = -2
    local faction = GetPlayerFaction()
    local catalog = GetGoalsCatalog()
    local summaries = GetGoalSummaries()

    -- Collect dungeons & milestones
    local dungeons = {}
    local milestones = {}
    for key, goal in pairs(catalog) do
        local gFaction = goal.faction or "B"
        if gFaction == "B" or faction == "B" or gFaction == faction then
            local entry = { key = goal.key or key, data = goal }
            if goal.category == "milestone" or goal.category == "class" then
                table.insert(milestones, entry)
            else
                table.insert(dungeons, entry)
            end
        end
    end

    table.sort(dungeons, function(a, b)
        local al = a.data.targetLevel or a.data.minLevel or 1
        local bl = b.data.targetLevel or b.data.minLevel or 1
        if al ~= bl then
            return al < bl
        end
        return (a.data.name or a.key) < (b.data.name or b.key)
    end)

    table.sort(milestones, function(a, b)
        return (a.data.name or a.key) < (b.data.name or b.key)
    end)

    -- 1. Dungeon Prep Pins grouped by level bracket
    y = self:AddSectionHeader(parent, y, "DUNGEON PREP PINS (2.375x Quest XP)")

    for _, bracket in ipairs(LEVEL_BRACKETS) do
        local group = {}
        for _, item in ipairs(dungeons) do
            local lvl = item.data.targetLevel or item.data.minLevel or 1
            if lvl >= bracket.min and lvl <= bracket.max then
                table.insert(group, item)
            end
        end

        if #group > 0 then
            local subFs = parent:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
            subFs:SetPoint("TOPLEFT", parent, "TOPLEFT", 4, y)
            subFs:SetText(bracket.label)
            subFs:SetTextColor(Theme.Colors.textMuted[1], Theme.Colors.textMuted[2], Theme.Colors.textMuted[3], 1)
            self:TrackWidget(subFs)
            y = y - 16

            for _, item in ipairs(group) do
                local key = item.key
                local g = item.data
                local isPinned = db.pinnedGoals[key] and true or false
                local summary = summaries[key]
                local rightLabel = ""
                if summary then
                    if summary.isReady then
                        rightLabel = Theme:ColorText(Theme.Hex.success, "READY!")
                    else
                        local missingCount = summary.missingPrereqs and #summary.missingPrereqs or 0
                        rightLabel = Theme:ColorText(
                            Theme.Hex.cyan,
                            string.format("%d/%d (%d pre)", summary.readyCount or 0, summary.totalCount or 0, missingCount)
                        )
                    end
                else
                    local qCount = g.questIds and #g.questIds or 0
                    rightLabel = Theme:ColorText(Theme.Hex.dim, string.format("%d-%d (%dq)", g.minLevel or 1, g.maxLevel or 60, qCount))
                end

                local label = string.format("%s (%d-%d)", g.name or key, g.minLevel or 1, g.maxLevel or 60)
                local tipBody = (g.description or "Pin to pull in all prerequisite chains before running this dungeon.")
                    .. "\nZone: " .. (g.zone or "Unknown")
                if summary and summary.missingPrereqs and #summary.missingPrereqs > 0 then
                    tipBody = tipBody .. string.format("\nMissing pre-quests: %d", #summary.missingPrereqs)
                end

                local row = CreateCheckboxRow(parent, y, width, label, isPinned, function(val)
                    local charDb = EnsureCharDB()
                    charDb.pinnedGoals[key] = val and true or nil
                    TriggerReplan()
                    GoalsFrame:Refresh()
                end, rightLabel, g.name or key, tipBody)
                self:TrackWidget(row)
                y = y - 27
            end
            y = y - 4
        end
    end

    -- 2. Milestones
    if #milestones > 0 then
        y = y - 4
        y = self:AddSectionHeader(parent, y, "MILESTONES & XP ITEMS")
        for _, item in ipairs(milestones) do
            local key = item.key
            local g = item.data
            local isPinned = db.pinnedGoals[key] and true or false
            local summary = summaries[key]
            local rightLabel = summary and summary.isReady and Theme:ColorText(Theme.Hex.success, "READY!")
                or Theme:ColorText(Theme.Hex.amber, "Lv " .. tostring(g.minLevel or 1) .. "+")

            local row = CreateCheckboxRow(parent, y, width, g.name or key, isPinned, function(val)
                local charDb = EnsureCharDB()
                charDb.pinnedGoals[key] = val and true or nil
                TriggerReplan()
                GoalsFrame:Refresh()
            end, rightLabel, g.name or key, g.description or "Milestone goal.")
            self:TrackWidget(row)
            y = y - 27
        end
    end

    -- 3. Constraints
    y = y - 8
    y = self:AddSectionHeader(parent, y, "ROUTING CONSTRAINTS")

    local constraintDefs = {
        {
            field = "soloOnly",
            label = "Solo Only (skip group / elite quests)",
            tip = "Excludes elite and group quests from the dynamic route.",
        },
        {
            field = "hardcoreSafe",
            label = "Hardcore-Safe Mode",
            tip = "Avoids high-risk caves, escort traps, and dangerous PvP hubs.",
        },
        {
            field = "includeDungeons",
            label = "Include Dungeon Recommendations",
            tip = "Factors in Forever's 2.375x dungeon quest XP when planning.",
        },
        {
            field = "straightToDungeon",
            label = "Straight to dungeon",
            tip = "When a dungeon goal is pinned, skip unrelated open-world quests and only route its immediate pickups and pre-quests until you are ready to run.",
        },
    }

    for _, def in ipairs(constraintDefs) do
        local row = CreateCheckboxRow(parent, y, width, def.label, db.constraints[def.field], function(val)
            local charDb = EnsureCharDB()
            charDb.constraints[def.field] = val and true or false
            TriggerReplan()
        end, nil, def.label, def.tip)
        self:TrackWidget(row)
        y = y - 27
    end

    -- Rested Grind Threshold slider
    y = y - 6
    local sliderCard = CreateFrame("Frame", nil, parent, "BackdropTemplate")
    sliderCard:SetSize(width, 48)
    sliderCard:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, y)
    Theme:ApplyBackdrop(sliderCard, Theme.Colors.cardAltBg, Theme.Colors.border)
    self:TrackWidget(sliderCard)

    local threshPct = math.floor(((db.constraints.restedGrindThreshold or 0.5) * 100) + 0.5)
    local sliderLabel = sliderCard:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    sliderLabel:SetPoint("TOPLEFT", sliderCard, "TOPLEFT", 8, -6)
    sliderLabel:SetText(string.format("Rested Grind Threshold: %s", Theme:ColorText(Theme.Hex.cyan, threshPct .. "%")))

    local slider = CreateFrame("Slider", nil, sliderCard, "BackdropTemplate")
    slider:SetSize(width - 20, 14)
    slider:SetPoint("BOTTOMLEFT", sliderCard, "BOTTOMLEFT", 10, 8)
    slider:SetOrientation("HORIZONTAL")
    slider:SetMinMaxValues(0, 100)
    slider:SetValueStep(5)
    if slider.SetObeyStepOnDrag then
        slider:SetObeyStepOnDrag(true)
    end
    Theme:ApplyBackdrop(slider, Theme.Colors.insetBg, Theme.Colors.borderLight)

    local thumb = slider:CreateTexture(nil, "ARTWORK")
    thumb:SetSize(12, 16)
    thumb:SetColorTexture(Theme.Colors.gold[1], Theme.Colors.gold[2], Theme.Colors.gold[3], 1)
    if slider.SetThumbTexture then
        slider:SetThumbTexture(thumb)
    end

    slider:SetValue(threshPct)
    slider:SetScript("OnValueChanged", function(_, value)
        local rounded = math.floor((value / 5) + 0.5) * 5
        sliderLabel:SetText(string.format("Rested Grind Threshold: %s", Theme:ColorText(Theme.Hex.cyan, rounded .. "%")))
        local charDb = EnsureCharDB()
        local newRatio = rounded / 100
        if charDb.constraints.restedGrindThreshold ~= newRatio then
            charDb.constraints.restedGrindThreshold = newRatio
            TriggerReplan()
        end
    end)
    y = y - 54

    -- Skipped Steps management card
    local skipCount = 0
    if ns.StepTracker and ns.StepTracker.GetSkippedCount then
        skipCount = ns.StepTracker:GetSkippedCount()
    else
        for _, v in pairs(db.skippedQuests or {}) do
            if v then skipCount = skipCount + 1 end
        end
    end

    local skipCard = CreateFrame("Frame", nil, parent, "BackdropTemplate")
    skipCard:SetSize(width, 34)
    skipCard:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, y)
    Theme:ApplyBackdrop(skipCard, Theme.Colors.cardAltBg, Theme.Colors.border)
    self:TrackWidget(skipCard)

    local skipInfo = skipCard:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    skipInfo:SetPoint("LEFT", skipCard, "LEFT", 8, 0)
    skipInfo:SetText(string.format("Skipped Quests: %s", Theme:ColorText(skipCount > 0 and Theme.Hex.amber or Theme.Hex.muted, tostring(skipCount))))

    local clearSkipBtn = Theme:CreateButton(skipCard, nil, "Unskip All", 70, 22, function()
        if ns.StepTracker and ns.StepTracker.ClearSkippedQuests then
            ns.StepTracker:ClearSkippedQuests()
        else
            local charDb = EnsureCharDB()
            charDb.skippedQuests = {}
            TriggerReplan()
        end
        GoalsFrame:Refresh()
    end)
    clearSkipBtn:SetPoint("RIGHT", skipCard, "RIGHT", -6, 0)
    clearSkipBtn.tooltipTitle = "Unskip All"
    clearSkipBtn.tooltipText = "Restore all skipped quests/steps and replan."
    if skipCount == 0 and clearSkipBtn.Disable then
        clearSkipBtn:Disable()
    end

    local undoSkipBtn = Theme:CreateButton(skipCard, nil, "Undo Last", 66, 22, function()
        if ns.StepTracker and ns.StepTracker.UnskipLastStep then
            ns.StepTracker:UnskipLastStep()
        end
        GoalsFrame:Refresh()
    end)
    undoSkipBtn:SetPoint("RIGHT", clearSkipBtn, "LEFT", -4, 0)
    undoSkipBtn.tooltipTitle = "Undo Last Skip"
    undoSkipBtn.tooltipText = "Restore the most recently skipped step and replan."
    if skipCount == 0 and undoSkipBtn.Disable then
        undoSkipBtn:Disable()
    end
    y = y - 40

    -- 4. Avoid Zones
    y = y - 4
    y = self:AddSectionHeader(parent, y, "AVOID ZONES")

    for _, zoneOpt in ipairs(AVOID_ZONE_OPTIONS) do
        local avoided = db.constraints.avoidZones[zoneOpt.key] and true or false
        local row = CreateCheckboxRow(parent, y, width, zoneOpt.label, avoided, function(val)
            local charDb = EnsureCharDB()
            charDb.constraints.avoidZones[zoneOpt.key] = val and true or nil
            TriggerReplan()
        end, avoided and Theme:ColorText(Theme.Hex.danger, "AVOID") or "", zoneOpt.label, "Prevent RoutePlanner from routing into this zone.")
        self:TrackWidget(row)
        y = y - 27
    end

    -- 5. Addon Helpers (Arrow & TomTom)
    y = y - 8
    y = self:AddSectionHeader(parent, y, "NAVIGATION & AUTOMATION")

    local showArrowVal = not (FreeXPDB and FreeXPDB.showArrow == false)
    local arrowRow = CreateCheckboxRow(parent, y, width, "Show Built-in Waypoint Arrow", showArrowVal, function(val)
        FreeXPDB = FreeXPDB or {}
        FreeXPDB.showArrow = val and true or false
        if ns.UI.ArrowFrame and ns.UI.ArrowFrame.SetVisible then
            ns.UI.ArrowFrame:SetVisible(val)
        end
    end)
    self:TrackWidget(arrowRow)
    y = y - 27

    local tomtomVal = (FreeXPDB and FreeXPDB.useTomTom) and true or false
    local tomtomRow = CreateCheckboxRow(parent, y, width, "Sync Waypoints to TomTom (if loaded)", tomtomVal, function(val)
        FreeXPDB = FreeXPDB or {}
        FreeXPDB.useTomTom = val and true or false
        if ns.UI.ArrowFrame and ns.StepTracker and ns.StepTracker.GetCurrentStep then
            ns.UI.ArrowFrame:SetTarget(ns.StepTracker:GetCurrentStep())
        end
    end)
    self:TrackWidget(tomtomRow)
    y = y - 34

    parent:SetHeight(math.max(420, math.abs(y) + 16))
end

function GoalsFrame:Show()
    if not self.frame then
        self:Init()
    end
    self:Refresh()
    self.frame:Show()
end

function GoalsFrame:Hide()
    if self.frame then
        self.frame:Hide()
    end
end

function GoalsFrame:Toggle()
    if not self.frame then
        self:Init()
    end
    if self.frame:IsShown() then
        self:Hide()
    else
        self:Show()
    end
end

if ns.RegisterCallback then
    ns:RegisterCallback("ROUTE_UPDATED", function()
        if GoalsFrame.frame and GoalsFrame.frame:IsShown() then
            GoalsFrame:Refresh()
        end
    end)
end
