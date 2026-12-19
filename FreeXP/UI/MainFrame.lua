local _, ns = ...

ns.UI = ns.UI or {}

local Theme = ns.UI.Theme
local MainFrame = {}
ns.UI.MainFrame = MainFrame

local DEFAULT_WIDTH = 310
local DEFAULT_HEIGHT = 415
local COLLAPSED_HEIGHT = 36
local MIN_WIDTH = 270
local MIN_HEIGHT = 300
local MAX_WIDTH = 480
local MAX_HEIGHT = 680
local MAX_SUBSTEPS = 6
local MAX_UPCOMING = 6

local function GetSessionTime()
    if GetTime then
        return GetTime()
    end
    return os.time()
end

local function SafeSnapshot()
    if ns.PlayerState and ns.PlayerState.Snapshot then
        local ok, snap = pcall(ns.PlayerState.Snapshot, ns.PlayerState)
        if ok and type(snap) == "table" then
            return snap
        end
    end
    local level = (UnitLevel and UnitLevel("player")) or 1
    local xp = (UnitXP and UnitXP("player")) or 0
    local xpMax = (UnitXPMax and UnitXPMax("player")) or 400
    local rested = (GetXPExhaustion and GetXPExhaustion()) or 0
    return {
        level = level,
        xp = xp,
        xpMax = math.max(1, xpMax),
        restedXP = rested,
        restedRatio = (xpMax > 0) and (rested / xpMax) or 0,
        buffs = { wellFed = false, sleepingBagStacks = 0, campTent = false },
        inCombat = (InCombatLockdown and InCombatLockdown()) or false,
    }
end

function MainFrame:TrackSessionXP()
    local snap = SafeSnapshot()
    local now = GetSessionTime()
    if not self.sessionStart then
        self.sessionStart = now
        self.sessionXPGained = 0
        self.lastLevel = snap.level
        self.lastXP = snap.xp
        self.lastXPMax = snap.xpMax
        return
    end

    local delta = 0
    if snap.level > (self.lastLevel or snap.level) then
        delta = math.max(0, (self.lastXPMax or 0) - (self.lastXP or 0)) + (snap.xp or 0)
    elseif snap.level == self.lastLevel then
        delta = math.max(0, (snap.xp or 0) - (self.lastXP or 0))
    end

    self.sessionXPGained = (self.sessionXPGained or 0) + delta
    self.lastLevel = snap.level
    self.lastXP = snap.xp
    self.lastXPMax = snap.xpMax
end

function MainFrame:GetXPPerHour()
    local now = GetSessionTime()
    local elapsed = now - (self.sessionStart or now)
    if elapsed >= 15 and (self.sessionXPGained or 0) > 0 then
        return math.floor((self.sessionXPGained / elapsed) * 3600)
    end
    if self.currentStep and self.currentStep.estXP and self.currentStep.estTimeSec and self.currentStep.estTimeSec > 0 then
        return math.floor((self.currentStep.estXP / self.currentStep.estTimeSec) * 3600)
    end
    return 0
end

local function CreateSecureButton(parent, name, label, width, height)
    local btn = CreateFrame("Button", name, parent, "SecureActionButtonTemplate, BackdropTemplate")
    btn:SetSize(width or 90, height or 22)
    Theme:ApplyBackdrop(btn, Theme.Colors.btnNormal, Theme.Colors.border)

    if btn.RegisterForClicks then
        btn:RegisterForClicks("AnyUp", "AnyDown")
    end

    local fs = btn:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    fs:SetPoint("LEFT", btn, "LEFT", 5, 0)
    fs:SetPoint("RIGHT", btn, "RIGHT", -5, 0)
    fs:SetJustifyH("CENTER")
    fs:SetWordWrap(false)
    fs:SetText(label or "")
    btn.label = fs

    btn:SetScript("OnEnter", function(selfBtn)
        if selfBtn.active then
            Theme:ApplyBackdrop(selfBtn, Theme.Colors.btnHover, Theme.Colors.borderGold)
        end
        if selfBtn.tooltipText and GameTooltip then
            GameTooltip:SetOwner(selfBtn, "ANCHOR_TOP")
            GameTooltip:SetText(selfBtn.tooltipTitle or label or "", 0.94, 0.73, 0.25)
            GameTooltip:AddLine(selfBtn.tooltipText, 0.90, 0.92, 0.95, true)
            GameTooltip:Show()
        end
    end)

    btn:SetScript("OnLeave", function(selfBtn)
        if selfBtn.active then
            Theme:ApplyBackdrop(selfBtn, Theme.Colors.btnNormal, Theme.Colors.border)
        else
            Theme:ApplyBackdrop(selfBtn, Theme.Colors.btnDisabled, Theme.Colors.border)
        end
        if GameTooltip then
            GameTooltip:Hide()
        end
    end)

    return btn
end

function MainFrame:Init()
    if self.frame then
        return self.frame
    end

    FreeXPDB = FreeXPDB or {}
    self:TrackSessionXP()

    local f = CreateFrame("Frame", "FreeXPMainFrame", UIParent, "BackdropTemplate")
    f:SetSize(FreeXPDB.width or DEFAULT_WIDTH, FreeXPDB.height or DEFAULT_HEIGHT)
    f:SetPoint("RIGHT", UIParent, "RIGHT", -36, 40)
    f:SetMovable(true)
    f:SetResizable(true)
    f:EnableMouse(true)
    f:SetClampedToScreen(true)
    f:RegisterForDrag("LeftButton")
    if f.SetResizeBounds then
        f:SetResizeBounds(MIN_WIDTH, MIN_HEIGHT, MAX_WIDTH, MAX_HEIGHT)
    end
    Theme:ApplyBackdrop(f, Theme.Colors.panelBg, Theme.Colors.border)

    f:SetScript("OnDragStart", function(selfFrame)
        if not (FreeXPDB and FreeXPDB.locked) then
            selfFrame:StartMoving()
        end
    end)
    f:SetScript("OnDragStop", function(selfFrame)
        selfFrame:StopMovingOrSizing()
        MainFrame:SaveLayout()
    end)

    -- =========================================================================
    -- 1. Header Bar
    -- =========================================================================
    local header = CreateFrame("Frame", nil, f, "BackdropTemplate")
    header:SetHeight(34)
    header:SetPoint("TOPLEFT", f, "TOPLEFT", 1, -1)
    header:SetPoint("TOPRIGHT", f, "TOPRIGHT", -1, -1)
    Theme:ApplyBackdrop(header, Theme.Colors.headerBg, Theme.Colors.border)
    f.header = header

    -- Top gold accent line
    local goldLine = header:CreateTexture(nil, "ARTWORK")
    goldLine:SetHeight(2)
    goldLine:SetPoint("TOPLEFT", header, "TOPLEFT", 0, 0)
    goldLine:SetPoint("TOPRIGHT", header, "TOPRIGHT", 0, 0)
    goldLine:SetColorTexture(Theme.Colors.gold[1], Theme.Colors.gold[2], Theme.Colors.gold[3], 0.95)

    local titleText = header:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    titleText:SetPoint("TOPLEFT", header, "TOPLEFT", 8, -4)
    titleText:SetText(Theme:ColorText(Theme.Hex.gold, "FreeXP"))
    f.titleText = titleText

    local statsText = header:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    statsText:SetPoint("TOPLEFT", titleText, "BOTTOMLEFT", 0, -1)
    statsText:SetText("Lv 1  |  -- XP/hr")
    statsText:SetTextColor(Theme.Colors.textMuted[1], Theme.Colors.textMuted[2], Theme.Colors.textMuted[3], 1)
    f.statsText = statsText

    -- Header quick buttons (right-to-left)
    local collapseBtn = Theme:CreateButton(header, nil, "-", 20, 20, function()
        MainFrame:SetCollapsed(not MainFrame.collapsed)
    end)
    collapseBtn:SetPoint("RIGHT", header, "RIGHT", -5, 0)
    collapseBtn.tooltipTitle = "Collapse / Expand"
    collapseBtn.tooltipText = "Toggle compact header-only mode."
    f.collapseBtn = collapseBtn

    local lockBtn = Theme:CreateButton(header, nil, "U", 20, 20, function()
        MainFrame:SetLocked(not (FreeXPDB and FreeXPDB.locked))
    end)
    lockBtn:SetPoint("RIGHT", collapseBtn, "LEFT", -3, 0)
    lockBtn.tooltipTitle = "Lock / Unlock"
    lockBtn.tooltipText = "Lock or unlock window dragging and resizing."
    f.lockBtn = lockBtn

    local skipBtn = Theme:CreateButton(header, nil, "Skip", 34, 20, function(_, button)
        if button == "RightButton" then
            if IsShiftKeyDown and IsShiftKeyDown() then
                if ns.StepTracker and ns.StepTracker.ClearSkippedQuests then
                    ns.StepTracker:ClearSkippedQuests()
                end
            else
                if ns.StepTracker and ns.StepTracker.UnskipLastStep then
                    ns.StepTracker:UnskipLastStep()
                end
            end
        else
            if ns.StepTracker and ns.StepTracker.SkipCurrentStep then
                ns.StepTracker:SkipCurrentStep()
            end
        end
    end)
    if skipBtn.RegisterForClicks then
        skipBtn:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    end
    skipBtn:SetPoint("RIGHT", lockBtn, "LEFT", -3, 0)
    skipBtn.tooltipTitle = "Skip / Unskip Step"
    skipBtn.tooltipText = "Left-click: Skip current step and replan.\nRight-click: Undo last skip.\nShift+Right-click: Unskip all skipped steps."
    f.skipBtn = skipBtn

    local replanBtn = Theme:CreateButton(header, nil, "Plan", 34, 20, function()
        if ns.StepTracker and ns.StepTracker.ForceReplan then
            ns.StepTracker:ForceReplan()
        end
    end)
    replanBtn:SetPoint("RIGHT", skipBtn, "LEFT", -3, 0)
    replanBtn.tooltipTitle = "Force Replan"
    replanBtn.tooltipText = "Recompute the optimal route from your current state."
    f.replanBtn = replanBtn

    local goalsBtn = Theme:CreateButton(header, nil, "Goals", 42, 20, function()
        if ns.UI.GoalsFrame and ns.UI.GoalsFrame.Toggle then
            ns.UI.GoalsFrame:Toggle()
        end
    end)
    goalsBtn:SetPoint("RIGHT", replanBtn, "LEFT", -3, 0)
    goalsBtn.tooltipTitle = "Goals & Constraints"
    goalsBtn.tooltipText = "Pin dungeon prep chains (e.g. Zul'Farrak) and set routing constraints."
    f.goalsBtn = goalsBtn

    -- =========================================================================
    -- Body Container (hidden when collapsed)
    -- =========================================================================
    local body = CreateFrame("Frame", nil, f)
    body:SetPoint("TOPLEFT", header, "BOTTOMLEFT", 6, -6)
    body:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -6, 6)
    f.body = body

    -- =========================================================================
    -- 2. Active Goal Strip
    -- =========================================================================
    local goalStrip = CreateFrame("Button", nil, body, "BackdropTemplate")
    goalStrip:SetHeight(24)
    goalStrip:SetPoint("TOPLEFT", body, "TOPLEFT", 0, 0)
    goalStrip:SetPoint("TOPRIGHT", body, "TOPRIGHT", 0, 0)
    Theme:ApplyBackdrop(goalStrip, Theme.Colors.cardAltBg, Theme.Colors.border)
    goalStrip:SetScript("OnClick", function()
        if ns.UI.GoalsFrame and ns.UI.GoalsFrame.Toggle then
            ns.UI.GoalsFrame:Toggle()
        end
    end)

    local goalStripText = goalStrip:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    goalStripText:SetPoint("LEFT", goalStrip, "LEFT", 8, 0)
    goalStripText:SetPoint("RIGHT", goalStrip, "RIGHT", -8, 0)
    goalStripText:SetJustifyH("LEFT")
    goalStripText:SetWordWrap(false)
    goalStripText:SetText(Theme:ColorText(Theme.Hex.muted, "No pinned goals  —  Click Goals to pin Dungeon Prep"))
    goalStrip.text = goalStripText
    f.goalStrip = goalStrip

    -- =========================================================================
    -- 3. Current Step Card
    -- =========================================================================
    local stepCard = CreateFrame("Frame", nil, body, "BackdropTemplate")
    stepCard:SetHeight(168)
    stepCard:SetPoint("TOPLEFT", goalStrip, "BOTTOMLEFT", 0, -6)
    stepCard:SetPoint("TOPRIGHT", goalStrip, "BOTTOMRIGHT", 0, -6)
    Theme:ApplyBackdrop(stepCard, Theme.Colors.cardBg, Theme.Colors.borderLight)
    f.stepCard = stepCard

    -- Step-type badge
    local badgeFrame = CreateFrame("Frame", nil, stepCard, "BackdropTemplate")
    badgeFrame:SetSize(64, 18)
    badgeFrame:SetPoint("TOPLEFT", stepCard, "TOPLEFT", 8, -8)
    Theme:ApplyBackdrop(badgeFrame, Theme.StepTypes.objective.bg, Theme.StepTypes.objective.color)

    local badgeText = badgeFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    badgeText:SetPoint("CENTER", badgeFrame, "CENTER", 0, 0)
    badgeText:SetText("READY")
    badgeFrame.text = badgeText
    stepCard.badgeFrame = badgeFrame

    -- "Why?" hover badge
    local whyBtn = CreateFrame("Button", nil, stepCard, "BackdropTemplate")
    whyBtn:SetSize(44, 18)
    whyBtn:SetPoint("TOPRIGHT", stepCard, "TOPRIGHT", -8, -8)
    Theme:ApplyBackdrop(whyBtn, Theme.Colors.btnNormal, Theme.Colors.borderGold)

    local whyFs = whyBtn:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    whyFs:SetPoint("CENTER", whyBtn, "CENTER", 0, 0)
    whyFs:SetText(Theme:ColorText(Theme.Hex.gold, "Why?"))
    stepCard.whyBtn = whyBtn

    whyBtn:SetScript("OnEnter", function(selfBtn)
        MainFrame:ShowWhyTooltip(selfBtn)
    end)
    whyBtn:SetScript("OnLeave", function()
        if GameTooltip then
            GameTooltip:Hide()
        end
    end)

    -- Step counter
    local stepCountFs = stepCard:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    stepCountFs:SetPoint("RIGHT", whyBtn, "LEFT", -6, 0)
    stepCountFs:SetText("0/0")
    stepCard.stepCountFs = stepCountFs

    -- Bold step title
    local stepTitle = stepCard:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    stepTitle:SetPoint("TOPLEFT", badgeFrame, "BOTTOMLEFT", 0, -6)
    stepTitle:SetPoint("RIGHT", stepCard, "RIGHT", -8, 0)
    stepTitle:SetJustifyH("LEFT")
    stepTitle:SetTextColor(Theme.Colors.textPrimary[1], Theme.Colors.textPrimary[2], Theme.Colors.textPrimary[3], 1)
    stepTitle:SetText("Calculating optimal Forever route...")
    stepCard.stepTitle = stepTitle

    -- Subtitle / XP estimate
    local stepSubtitle = stepCard:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    stepSubtitle:SetPoint("TOPLEFT", stepTitle, "BOTTOMLEFT", 0, -3)
    stepSubtitle:SetPoint("RIGHT", stepCard, "RIGHT", -8, 0)
    stepSubtitle:SetJustifyH("LEFT")
    stepSubtitle:SetWordWrap(false)
    stepSubtitle:SetTextColor(Theme.Colors.textMuted[1], Theme.Colors.textMuted[2], Theme.Colors.textMuted[3], 1)
    stepSubtitle:SetText("")
    stepCard.stepSubtitle = stepSubtitle

    -- Auto-checking sub-step rows
    stepCard.substepRows = {}
    for i = 1, MAX_SUBSTEPS do
        local subFs = stepCard:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        subFs:SetPoint("TOPLEFT", stepSubtitle, "BOTTOMLEFT", 4, -6 - ((i - 1) * 15))
        subFs:SetPoint("RIGHT", stepCard, "RIGHT", -8, 0)
        subFs:SetJustifyH("LEFT")
        subFs:SetWordWrap(false)
        subFs:SetText("")
        subFs:Hide()
        stepCard.substepRows[i] = subFs
    end

    -- =========================================================================
    -- 4. Clickable Secure Action Row (Combat-Lockdown Safe)
    -- =========================================================================
    local actionRow = CreateFrame("Frame", nil, body)
    actionRow:SetHeight(24)
    actionRow:SetPoint("TOPLEFT", stepCard, "BOTTOMLEFT", 0, -6)
    actionRow:SetPoint("TOPRIGHT", stepCard, "BOTTOMRIGHT", 0, -6)
    f.actionRow = actionRow

    local targetBtn = CreateSecureButton(actionRow, "FreeXPTargetNPCButton", "Target NPC", 94, 22)
    targetBtn:SetPoint("LEFT", actionRow, "LEFT", 0, 0)
    targetBtn.tooltipTitle = "Target NPC"
    targetBtn.tooltipText = "Targets the NPC for the current step (/targetexact)."
    f.targetBtn = targetBtn

    local itemBtn = CreateSecureButton(actionRow, "FreeXPUseItemButton", "Use Item", 94, 22)
    itemBtn:SetPoint("CENTER", actionRow, "CENTER", 0, 0)
    itemBtn.tooltipTitle = "Use Quest Item"
    itemBtn.tooltipText = "Uses the quest item required for the current step."
    f.itemBtn = itemBtn

    local hearthBtn = CreateSecureButton(actionRow, "FreeXPHearthButton", "Hearthstone", 94, 22)
    hearthBtn:SetPoint("RIGHT", actionRow, "RIGHT", 0, 0)
    hearthBtn.tooltipTitle = "Hearthstone"
    hearthBtn.tooltipText = "Use Hearthstone to return to your bound inn."
    f.hearthBtn = hearthBtn

    -- =========================================================================
    -- 5. Bottom XP + Rested Progress Bar
    -- =========================================================================
    local xpContainer = CreateFrame("Frame", nil, body, "BackdropTemplate")
    xpContainer:SetHeight(20)
    xpContainer:SetPoint("BOTTOMLEFT", body, "BOTTOMLEFT", 0, 0)
    xpContainer:SetPoint("BOTTOMRIGHT", body, "BOTTOMRIGHT", 0, 0)
    Theme:ApplyBackdrop(xpContainer, Theme.Colors.barBg, Theme.Colors.border)
    f.xpContainer = xpContainer

    local restedBar = CreateFrame("StatusBar", nil, xpContainer)
    restedBar:SetPoint("TOPLEFT", xpContainer, "TOPLEFT", 1, -1)
    restedBar:SetPoint("BOTTOMRIGHT", xpContainer, "BOTTOMRIGHT", -1, 1)
    restedBar:SetStatusBarTexture("Interface\\Buttons\\WHITE8x8")
    restedBar:SetStatusBarColor(Theme.Colors.restedOverlay[1], Theme.Colors.restedOverlay[2], Theme.Colors.restedOverlay[3], Theme.Colors.restedOverlay[4])
    restedBar:SetMinMaxValues(0, 1)
    restedBar:SetValue(0)
    f.restedBar = restedBar

    local xpBar = CreateFrame("StatusBar", nil, xpContainer)
    xpBar:SetPoint("TOPLEFT", xpContainer, "TOPLEFT", 1, -1)
    xpBar:SetPoint("BOTTOMRIGHT", xpContainer, "BOTTOMRIGHT", -1, 1)
    xpBar:SetStatusBarTexture("Interface\\Buttons\\WHITE8x8")
    xpBar:SetStatusBarColor(Theme.Colors.xpBar[1], Theme.Colors.xpBar[2], Theme.Colors.xpBar[3], 1)
    xpBar:SetMinMaxValues(0, 1)
    xpBar:SetValue(0)
    f.xpBar = xpBar

    local xpText = xpBar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    xpText:SetPoint("CENTER", xpBar, "CENTER", 0, 0)
    xpText:SetText("XP: 0 / 400 (0%)")
    f.xpText = xpText

    -- =========================================================================
    -- 6. Upcoming Steps Preview (Scrollable)
    -- =========================================================================
    local upcomingHeader = body:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    upcomingHeader:SetPoint("TOPLEFT", actionRow, "BOTTOMLEFT", 2, -8)
    upcomingHeader:SetText(Theme:ColorText(Theme.Hex.muted, "UPCOMING STEPS"))
    f.upcomingHeader = upcomingHeader

    local upcomingBox = CreateFrame("Frame", nil, body, "BackdropTemplate")
    upcomingBox:SetPoint("TOPLEFT", upcomingHeader, "BOTTOMLEFT", -2, -3)
    upcomingBox:SetPoint("BOTTOMRIGHT", xpContainer, "TOPRIGHT", 0, 6)
    Theme:ApplyBackdrop(upcomingBox, Theme.Colors.insetBg, Theme.Colors.border)
    f.upcomingBox = upcomingBox

    local scrollFrame = CreateFrame("ScrollFrame", "FreeXPUpcomingScroll", upcomingBox)
    scrollFrame:SetPoint("TOPLEFT", upcomingBox, "TOPLEFT", 4, -4)
    scrollFrame:SetPoint("BOTTOMRIGHT", upcomingBox, "BOTTOMRIGHT", -4, 4)
    scrollFrame:EnableMouseWheel(true)

    local scrollChild = CreateFrame("Frame", nil, scrollFrame)
    scrollChild:SetWidth(DEFAULT_WIDTH - 24)
    scrollChild:SetHeight(MAX_UPCOMING * 22)
    scrollFrame:SetScrollChild(scrollChild)

    scrollFrame:SetScript("OnMouseWheel", function(selfScroll, delta)
        local cur = selfScroll:GetVerticalScroll() or 0
        local maxScroll = math.max(0, (scrollChild:GetHeight() or 0) - (selfScroll:GetHeight() or 0))
        selfScroll:SetVerticalScroll(math.max(0, math.min(maxScroll, cur - (delta * 20))))
    end)

    f.upcomingRows = {}
    for i = 1, MAX_UPCOMING do
        local row = CreateFrame("Frame", nil, scrollChild)
        row:SetHeight(20)
        row:SetPoint("TOPLEFT", scrollChild, "TOPLEFT", 0, -((i - 1) * 21))
        row:SetPoint("TOPRIGHT", scrollChild, "TOPRIGHT", 0, -((i - 1) * 21))

        local tagFs = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        tagFs:SetPoint("LEFT", row, "LEFT", 2, 0)
        tagFs:SetWidth(24)
        tagFs:SetJustifyH("CENTER")
        row.tagFs = tagFs

        local textFs = row:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        textFs:SetPoint("LEFT", tagFs, "RIGHT", 4, 0)
        textFs:SetPoint("RIGHT", row, "RIGHT", -48, 0)
        textFs:SetJustifyH("LEFT")
        textFs:SetWordWrap(false)
        row.textFs = textFs

        local xpFs = row:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
        xpFs:SetPoint("RIGHT", row, "RIGHT", -2, 0)
        xpFs:SetJustifyH("RIGHT")
        row.xpFs = xpFs

        row:Hide()
        f.upcomingRows[i] = row
    end

    -- Resize grip (bottom-right)
    local resizeGrip = CreateFrame("Button", nil, f)
    resizeGrip:SetSize(14, 14)
    resizeGrip:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -1, 1)
    local gripTex = resizeGrip:CreateTexture(nil, "OVERLAY")
    gripTex:SetAllPoints(resizeGrip)
    gripTex:SetColorTexture(Theme.Colors.borderLight[1], Theme.Colors.borderLight[2], Theme.Colors.borderLight[3], 0.7)
    resizeGrip:SetScript("OnMouseDown", function()
        if not (FreeXPDB and FreeXPDB.locked) and not MainFrame.collapsed then
            f:StartSizing("BOTTOMRIGHT")
        end
    end)
    resizeGrip:SetScript("OnMouseUp", function()
        f:StopMovingOrSizing()
        MainFrame:SaveLayout()
    end)
    f.resizeGrip = resizeGrip

    self.frame = f
    self:RestoreLayout()
    self:SetLocked(FreeXPDB.locked and true or false)
    self:UpdateSecureActions(nil)
    self:Refresh()
    return f
end

function MainFrame:SaveLayout()
    if not self.frame or not FreeXPDB then
        return
    end
    local point, _, relPoint, xOfs, yOfs = self.frame:GetPoint()
    if point then
        FreeXPDB.windowPos = {
            point = point,
            relPoint = relPoint or point,
            x = xOfs or -36,
            y = yOfs or 40,
        }
    end
    if not self.collapsed then
        FreeXPDB.width = self.frame:GetWidth()
        FreeXPDB.height = self.frame:GetHeight()
    end
end

function MainFrame:RestoreLayout()
    if not self.frame or not FreeXPDB then
        return
    end
    if FreeXPDB.scale and self.frame.SetScale then
        self.frame:SetScale(FreeXPDB.scale)
    end
    local p = FreeXPDB.windowPos or FreeXPDB.mainPos
    if p then
        self.frame:ClearAllPoints()
        self.frame:SetPoint(p.point or "RIGHT", UIParent, p.relPoint or "RIGHT", p.x or -36, p.y or 40)
    else
        self.frame:ClearAllPoints()
        self.frame:SetPoint("RIGHT", UIParent, "RIGHT", -36, 40)
    end
end

function MainFrame:SetLocked(locked)
    FreeXPDB = FreeXPDB or {}
    FreeXPDB.locked = locked and true or false
    if self.frame and self.frame.lockBtn and self.frame.lockBtn.label then
        self.frame.lockBtn.label:SetText(FreeXPDB.locked and "L" or "U")
    end
end

function MainFrame:SetCollapsed(collapsed)
    self.collapsed = collapsed and true or false
    if not self.frame then
        return
    end
    if self.collapsed then
        self.expandedHeight = self.frame:GetHeight() or DEFAULT_HEIGHT
        self.frame.body:Hide()
        self.frame.resizeGrip:Hide()
        self.frame:SetHeight(COLLAPSED_HEIGHT)
        if self.frame.collapseBtn and self.frame.collapseBtn.label then
            self.frame.collapseBtn.label:SetText("+")
        end
    else
        self.frame:SetHeight(self.expandedHeight or (FreeXPDB and FreeXPDB.height) or DEFAULT_HEIGHT)
        self.frame.body:Show()
        self.frame.resizeGrip:Show()
        if self.frame.collapseBtn and self.frame.collapseBtn.label then
            self.frame.collapseBtn.label:SetText("-")
        end
    end
end

function MainFrame:ShowWhyTooltip(owner)
    if not GameTooltip then
        return
    end
    local step = self.currentStep
    local snap = SafeSnapshot()
    GameTooltip:SetOwner(owner, "ANCHOR_LEFT")
    GameTooltip:SetText("Why This Step?", 0.94, 0.73, 0.25)

    if step then
        GameTooltip:AddLine(step.reason or "Highest XP/hr & goal priority from your current location.", 0.92, 0.94, 0.96, true)
        GameTooltip:AddLine(" ")
        local xpStr = step.estXP and Theme:FormatNumber(step.estXP) or "0"
        local timeStr = step.estTimeSec and Theme:FormatTime(step.estTimeSec) or "--"
        GameTooltip:AddDoubleLine("Estimated XP:", xpStr .. " XP", 0.65, 0.70, 0.78, 0.28, 0.84, 0.46)
        GameTooltip:AddDoubleLine("Estimated Time:", timeStr, 0.65, 0.70, 0.78, 0.92, 0.94, 0.96)
    else
        GameTooltip:AddLine("No active step yet. Click Plan to build a route.", 0.80, 0.84, 0.90, true)
    end

    -- Forever XP buff indicators
    GameTooltip:AddLine(" ")
    GameTooltip:AddLine("WoW: Forever XP Modifiers:", 0.94, 0.73, 0.25)
    local restedPct = math.floor(((snap.restedRatio or 0) * 100) + 0.5)
    local restedColor = restedPct > 0 and { 0.22, 0.78, 0.94 } or { 0.50, 0.54, 0.60 }
    GameTooltip:AddDoubleLine("Rested XP:", restedPct > 0 and (restedPct .. "% (2x kills)") or "None", 0.70, 0.74, 0.80, restedColor[1], restedColor[2], restedColor[3])

    local buffs = snap.buffs or {}
    local wfActive = buffs.wellFed and true or false
    GameTooltip:AddDoubleLine("Well Fed (+5% XP):", wfActive and "Active" or "Inactive", 0.70, 0.74, 0.80, wfActive and 0.28 or 0.50, wfActive and 0.84 or 0.54, wfActive and 0.46 or 0.60)

    local sbStacks = tonumber(buffs.sleepingBagStacks) or 0
    GameTooltip:AddDoubleLine(
        "Cozy Sleeping Bag:",
        sbStacks > 0 and string.format("+%d%% (%d/3 stacks)", sbStacks, sbStacks) or "Inactive",
        0.70, 0.74, 0.80,
        sbStacks > 0 and 0.28 or 0.50,
        sbStacks > 0 and 0.84 or 0.54,
        sbStacks > 0 and 0.46 or 0.60
    )

    if buffs.campTent then
        GameTooltip:AddDoubleLine("Camp Tent:", "Active (Field Rested)", 0.70, 0.74, 0.80, 0.22, 0.78, 0.94)
    end

    GameTooltip:Show()
end

function MainFrame:UpdateSecureActions(step)
    if not self.frame then
        return
    end

    if InCombatLockdown and InCombatLockdown() then
        self.hasPendingSecureUpdate = true
        self.pendingSecureStep = step
        return
    end

    self.hasPendingSecureUpdate = false
    self.pendingSecureStep = nil

    -- 1. Target NPC button
    local targetBtn = self.frame.targetBtn
    if step and step.npcName and step.npcName ~= "" then
        targetBtn:SetAttribute("type", "macro")
        targetBtn:SetAttribute("macrotext", "/targetexact " .. step.npcName)
        targetBtn.label:SetText("Target: " .. step.npcName)
        targetBtn.active = true
        targetBtn.tooltipText = "/targetexact " .. step.npcName
        Theme:ApplyBackdrop(targetBtn, Theme.Colors.btnNormal, Theme.Colors.borderGold)
    else
        targetBtn:SetAttribute("type", nil)
        targetBtn:SetAttribute("macrotext", nil)
        targetBtn.label:SetText(Theme:ColorText(Theme.Hex.dim, "No NPC"))
        targetBtn.active = false
        targetBtn.tooltipText = "No targetable NPC on this step."
        Theme:ApplyBackdrop(targetBtn, Theme.Colors.btnDisabled, Theme.Colors.border)
    end

    -- 2. Use Quest Item button
    local itemBtn = self.frame.itemBtn
    if step and step.itemUse then
        local itemAttr = type(step.itemUse) == "number" and ("item:" .. tostring(step.itemUse)) or tostring(step.itemUse)
        itemBtn:SetAttribute("type", "item")
        itemBtn:SetAttribute("item", itemAttr)
        itemBtn.label:SetText("Use Item")
        itemBtn.active = true
        itemBtn.tooltipText = "Use quest item (" .. itemAttr .. ")."
        Theme:ApplyBackdrop(itemBtn, Theme.Colors.btnNormal, Theme.Colors.borderGold)
    else
        itemBtn:SetAttribute("type", nil)
        itemBtn:SetAttribute("item", nil)
        itemBtn.label:SetText(Theme:ColorText(Theme.Hex.dim, "No Item"))
        itemBtn.active = false
        itemBtn.tooltipText = "No usable quest item on this step."
        Theme:ApplyBackdrop(itemBtn, Theme.Colors.btnDisabled, Theme.Colors.border)
    end

    -- 3. Hearthstone button
    local hearthBtn = self.frame.hearthBtn
    hearthBtn:SetAttribute("type", "item")
    hearthBtn:SetAttribute("item", "item:6948")
    hearthBtn.label:SetText("Hearthstone")
    hearthBtn.active = true
    Theme:ApplyBackdrop(hearthBtn, Theme.Colors.btnNormal, Theme.Colors.border)
end

function MainFrame:UpdateGoalStrip()
    if not self.frame or not self.frame.goalStrip then
        return
    end

    local summaries
    if ns.StepTracker and ns.StepTracker.GetGoalSummaries then
        local ok, res = pcall(ns.StepTracker.GetGoalSummaries, ns.StepTracker)
        if ok and type(res) == "table" then
            summaries = res
        end
    end

    local parts = {}
    local anyReady = false

    if summaries then
        for key, info in pairs(summaries) do
            local label = info.name or key
            if info.isReady then
                anyReady = true
                table.insert(parts, Theme:ColorText(Theme.Hex.success, label .. ": READY TO RUN!"))
            else
                table.insert(parts, string.format("%s Prep: %d/%d ready", label, info.readyCount or 0, info.totalCount or 0))
            end
        end
    end

    if #parts == 0 then
        Theme:ApplyBackdrop(self.frame.goalStrip, Theme.Colors.cardAltBg, Theme.Colors.border)
        self.frame.goalStrip.text:SetText(Theme:ColorText(Theme.Hex.muted, "No pinned goals  —  Click Goals to pin Dungeon Prep"))
    elseif anyReady then
        Theme:ApplyBackdrop(self.frame.goalStrip, Theme.Colors.successBg, Theme.Colors.success)
        self.frame.goalStrip.text:SetText(table.concat(parts, "  |  "))
    else
        Theme:ApplyBackdrop(self.frame.goalStrip, Theme.Colors.cardAltBg, Theme.Colors.borderGold)
        self.frame.goalStrip.text:SetText(Theme:ColorText(Theme.Hex.gold, table.concat(parts, "  |  ")))
    end
end

function MainFrame:UpdateCurrentStep(step, index, total)
    if not self.frame then
        self:Init()
    end

    self.currentStep = step
    self.stepIndex = index or self.stepIndex or 1
    self.stepTotal = total or self.stepTotal or 0

    local card = self.frame.stepCard
    if not step then
        Theme:ApplyBackdrop(card.badgeFrame, Theme.StepTypes.objective.bg, Theme.StepTypes.objective.color)
        card.badgeFrame.text:SetText("IDLE")
        card.stepCountFs:SetText("0/0")
        card.stepTitle:SetText("All planned steps complete!")
        card.stepSubtitle:SetText("Click Plan to recalculate or Goals to pin a dungeon.")
        for i = 1, MAX_SUBSTEPS do
            card.substepRows[i]:Hide()
        end
        self:UpdateSecureActions(nil)
        return
    end

    local style = Theme:GetStepStyle(step.type)
    Theme:ApplyBackdrop(card.badgeFrame, style.bg, style.color)
    card.badgeFrame.text:SetText(Theme:ColorText(style.hex, style.label))
    card.stepCountFs:SetText(string.format("%d/%d", self.stepIndex or 1, math.max(self.stepTotal or 1, self.stepIndex or 1)))
    card.stepTitle:SetText(step.title or "Unnamed Step")

    local subParts = {}
    if step.subtitle and step.subtitle ~= "" then
        table.insert(subParts, step.subtitle)
    end
    if step.estXP and step.estXP > 0 then
        table.insert(subParts, "+" .. Theme:FormatNumber(step.estXP) .. " XP")
    end
    if step.estTimeSec and step.estTimeSec > 0 then
        table.insert(subParts, "~" .. Theme:FormatTime(step.estTimeSec))
    end
    card.stepSubtitle:SetText(table.concat(subParts, "  •  "))

    local substeps = step.substeps or {}
    for i = 1, MAX_SUBSTEPS do
        local rowFs = card.substepRows[i]
        local sub = substeps[i]
        if sub then
            if sub.done then
                rowFs:SetText(Theme:ColorText(Theme.Hex.success, "[x] ") .. Theme:ColorText(Theme.Hex.dim, sub.text or ""))
            else
                rowFs:SetText(Theme:ColorText(Theme.Hex.muted, "[ ] ") .. (sub.text or ""))
            end
            rowFs:Show()
        else
            rowFs:Hide()
        end
    end

    self:UpdateSecureActions(step)
end

function MainFrame:UpdateUpcomingList()
    if not self.frame then
        return
    end

    local upcoming = {}
    if ns.StepTracker and ns.StepTracker.GetUpcomingSteps then
        local ok, list = pcall(ns.StepTracker.GetUpcomingSteps, ns.StepTracker, MAX_UPCOMING)
        if ok and type(list) == "table" then
            upcoming = list
        end
    end

    for i = 1, MAX_UPCOMING do
        local row = self.frame.upcomingRows[i]
        local step = upcoming[i]
        if step then
            local style = Theme:GetStepStyle(step.type)
            row.tagFs:SetText(Theme:ColorText(style.hex, style.badge))
            row.textFs:SetText(step.title or "")
            if step.estXP and step.estXP > 0 then
                row.xpFs:SetText(Theme:ColorText(Theme.Hex.success, "+" .. Theme:FormatNumber(step.estXP)))
            else
                row.xpFs:SetText("")
            end
            row:Show()
        else
            row:Hide()
        end
    end
end

function MainFrame:UpdateXPBar()
    if not self.frame then
        return
    end

    self:TrackSessionXP()
    local snap = SafeSnapshot()
    local level = snap.level or 1
    local xp = snap.xp or 0
    local xpMax = math.max(1, snap.xpMax or 400)
    local rested = snap.restedXP or 0
    local pct = math.floor((xp / xpMax) * 100 + 0.5)
    local restedPct = math.floor((rested / xpMax) * 100 + 0.5)

    self.frame.xpBar:SetMinMaxValues(0, xpMax)
    self.frame.xpBar:SetValue(xp)

    self.frame.restedBar:SetMinMaxValues(0, xpMax)
    self.frame.restedBar:SetValue(math.min(xpMax, xp + rested))

    if rested > 0 then
        self.frame.xpBar:SetStatusBarColor(Theme.Colors.xpBarRested[1], Theme.Colors.xpBarRested[2], Theme.Colors.xpBarRested[3], 1)
        self.frame.xpText:SetText(string.format("Lv %d  %s / %s (%d%%)  |  Rested %d%%", level, Theme:FormatNumber(xp), Theme:FormatNumber(xpMax), pct, restedPct))
    else
        self.frame.xpBar:SetStatusBarColor(Theme.Colors.xpBar[1], Theme.Colors.xpBar[2], Theme.Colors.xpBar[3], 1)
        self.frame.xpText:SetText(string.format("Lv %d  %s / %s (%d%%)", level, Theme:FormatNumber(xp), Theme:FormatNumber(xpMax), pct))
    end

    local xphr = self:GetXPPerHour()
    local xphrStr = xphr > 0 and (Theme:FormatNumber(xphr) .. " XP/hr") or "-- XP/hr"
    self.frame.statsText:SetText(string.format("Lv %d  |  %s", level, xphrStr))
end

function MainFrame:Refresh()
    if not self.frame then
        return
    end

    local step = self.currentStep
    local idx = self.stepIndex
    local total = self.stepTotal
    if ns.StepTracker and ns.StepTracker.GetCurrentStep then
        local ok, s, i, t = pcall(ns.StepTracker.GetCurrentStep, ns.StepTracker)
        if ok then
            step = s
            idx = i or idx
            total = t or total
        end
    end

    self:UpdateGoalStrip()
    self:UpdateCurrentStep(step, idx, total)
    self:UpdateUpcomingList()
    self:UpdateXPBar()
end

function MainFrame:Show()
    if not self.frame then
        self:Init()
    end
    self.frame:Show()
    self:Refresh()
end

function MainFrame:Hide()
    if self.frame then
        self.frame:Hide()
    end
end

function MainFrame:Toggle()
    if not self.frame then
        self:Init()
    end
    if self.frame:IsShown() then
        self:Hide()
    else
        self:Show()
    end
end

-- Event listener frame for combat lockdown flush, XP bar updates, and login init
local eventFrame = CreateFrame("Frame")
eventFrame:RegisterEvent("PLAYER_LOGIN")
eventFrame:RegisterEvent("PLAYER_REGEN_ENABLED")
eventFrame:RegisterEvent("PLAYER_XP_UPDATE")
eventFrame:RegisterEvent("PLAYER_LEVEL_UP")
eventFrame:RegisterEvent("UPDATE_EXHAUSTION")
eventFrame:SetScript("OnEvent", function(_, event)
    if event == "PLAYER_LOGIN" then
        MainFrame:Init()
        if ns.UI.ArrowFrame and ns.UI.ArrowFrame.Init then
            ns.UI.ArrowFrame:Init()
        end
        if ns.UI.MapPin and ns.UI.MapPin.Init then
            ns.UI.MapPin:Init()
        end
        if ns.UI.GoalsFrame and ns.UI.GoalsFrame.Init then
            ns.UI.GoalsFrame:Init()
        end
    elseif event == "PLAYER_REGEN_ENABLED" then
        if MainFrame.hasPendingSecureUpdate then
            MainFrame:UpdateSecureActions(MainFrame.pendingSecureStep)
        end
    elseif event == "PLAYER_XP_UPDATE" or event == "PLAYER_LEVEL_UP" or event == "UPDATE_EXHAUSTION" then
        if MainFrame.frame then
            MainFrame:UpdateXPBar()
        end
    end
end)

-- Subscribe to FreeXP pub/sub events
if ns.RegisterCallback then
    ns:RegisterCallback("ROUTE_UPDATED", function()
        if MainFrame.frame then
            MainFrame:Refresh()
        end
    end)
    ns:RegisterCallback("STEP_UPDATED", function(step, index, total)
        if MainFrame.frame then
            MainFrame:UpdateCurrentStep(step, index, total)
            MainFrame:UpdateUpcomingList()
            MainFrame:UpdateGoalStrip()
        end
    end)
    ns:RegisterCallback("DB_RESET", function()
        if MainFrame.frame then
            MainFrame:RestoreLayout()
            MainFrame:SetLocked(false)
            MainFrame:Refresh()
        end
    end)
end
