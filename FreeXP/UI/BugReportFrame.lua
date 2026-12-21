local _, ns = ...

ns.UI = ns.UI or {}

local Theme = ns.UI.Theme
local BugReportFrame = {}
ns.UI.BugReportFrame = BugReportFrame

local FRAME_WIDTH = 460
local FRAME_HEIGHT = 340

function BugReportFrame:EnsureCreated()
    if self.frame then
        return self.frame
    end

    local f = CreateFrame("Frame", "FreeXPBugReportFrame", UIParent, "BackdropTemplate")
    f:SetSize(FRAME_WIDTH, FRAME_HEIGHT)
    f:SetPoint("CENTER", UIParent, "CENTER", 0, 40)
    f:SetFrameStrata("DIALOG")
    f:SetClampedToScreen(true)
    f:SetMovable(true)
    f:EnableMouse(true)
    f:RegisterForDrag("LeftButton")
    f:SetScript("OnDragStart", function(selfFrame)
        selfFrame:StartMoving()
    end)
    f:SetScript("OnDragStop", function(selfFrame)
        selfFrame:StopMovingOrSizing()
    end)
    Theme:ApplyBackdrop(f, Theme.Colors.panelBg, Theme.Colors.borderGold)
    f:Hide()

    -- Header bar
    local header = CreateFrame("Frame", nil, f, "BackdropTemplate")
    header:SetHeight(28)
    header:SetPoint("TOPLEFT", f, "TOPLEFT", 1, -1)
    header:SetPoint("TOPRIGHT", f, "TOPRIGHT", -1, -1)
    Theme:ApplyBackdrop(header, Theme.Colors.headerBg, Theme.Colors.border)

    local title = header:CreateFontString(nil, "OVERLAY", "GameFontNormal")
    title:SetPoint("LEFT", header, "LEFT", 10, 0)
    title:SetText("FreeXP — Bug Report Snapshot")
    title:SetTextColor(Theme.Colors.gold[1], Theme.Colors.gold[2], Theme.Colors.gold[3], 1)

    local closeBtn = Theme:CreateButton(header, nil, "X", 22, 20, function()
        f:Hide()
    end)
    closeBtn:SetPoint("RIGHT", header, "RIGHT", -5, 0)

    -- Hint text
    local hint = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    hint:SetPoint("TOPLEFT", header, "BOTTOMLEFT", 10, -8)
    hint:SetPoint("TOPRIGHT", header, "BOTTOMRIGHT", -10, -8)
    hint:SetJustifyH("LEFT")
    hint:SetText("Press Ctrl+C to copy, then paste into a GitHub Bug Report:")
    hint:SetTextColor(Theme.Colors.textMuted[1], Theme.Colors.textMuted[2], Theme.Colors.textMuted[3], 1)

    -- Inset container for scrollable EditBox
    local boxBg = CreateFrame("Frame", nil, f, "BackdropTemplate")
    boxBg:SetPoint("TOPLEFT", hint, "BOTTOMLEFT", 0, -6)
    boxBg:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -10, 40)
    Theme:ApplyBackdrop(boxBg, Theme.Colors.insetBg, Theme.Colors.border)

    local scroll = CreateFrame("ScrollFrame", "FreeXPBugReportScroll", boxBg)
    scroll:SetPoint("TOPLEFT", boxBg, "TOPLEFT", 6, -6)
    scroll:SetPoint("BOTTOMRIGHT", boxBg, "BOTTOMRIGHT", -6, 6)
    scroll:EnableMouseWheel(true)
    scroll:SetScript("OnMouseWheel", function(selfScroll, delta)
        local cur = selfScroll:GetVerticalScroll() or 0
        local maxScroll = selfScroll:GetVerticalScrollRange() or 0
        local nextVal = cur - (delta * 24)
        if nextVal < 0 then nextVal = 0 end
        if nextVal > maxScroll then nextVal = maxScroll end
        selfScroll:SetVerticalScroll(nextVal)
    end)

    local editBox = CreateFrame("EditBox", "FreeXPBugReportEditBox", scroll)
    editBox:SetMultiLine(true)
    editBox:SetAutoFocus(false)
    editBox:SetFont(Theme.Font, 11, "")
    editBox:SetTextColor(Theme.Colors.textPrimary[1], Theme.Colors.textPrimary[2], Theme.Colors.textPrimary[3], 1)
    editBox:SetWidth(FRAME_WIDTH - 36)
    editBox:SetScript("OnEscapePressed", function()
        f:Hide()
    end)
    editBox:SetScript("OnTextChanged", function(selfBox, userInput)
        if userInput and BugReportFrame.lastDumpText then
            selfBox:SetText(BugReportFrame.lastDumpText)
            selfBox:HighlightText()
        end
    end)

    scroll:SetScrollChild(editBox)

    -- Footer buttons
    local selectBtn = Theme:CreateButton(f, nil, "Select All", 84, 24, function()
        editBox:SetFocus()
        editBox:HighlightText()
    end)
    selectBtn:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 10, 10)

    local refreshBtn = Theme:CreateButton(f, nil, "Refresh", 76, 24, function()
        BugReportFrame:ShowDump()
    end)
    refreshBtn:SetPoint("LEFT", selectBtn, "RIGHT", 6, 0)

    local doneBtn = Theme:CreateButton(f, nil, "Close", 72, 24, function()
        f:Hide()
    end)
    doneBtn:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -10, 10)

    if type(_G.UISpecialFrames) == "table" then
        table.insert(_G.UISpecialFrames, "FreeXPBugReportFrame")
    end

    self.frame = f
    self.scroll = scroll
    self.editBox = editBox
    return f
end

function BugReportFrame:ShowDump(customText)
    local text = customText
    if not text and ns.Init and ns.Init.BuildDebugDump then
        text = ns.Init:BuildDebugDump()
    end
    text = tostring(text or "")

    local f = self:EnsureCreated()
    self.lastDumpText = text
    self.editBox:SetText(text)
    self.scroll:SetVerticalScroll(0)
    f:Show()
    self.editBox:SetFocus()
    self.editBox:HighlightText()
    return text
end

function BugReportFrame:Hide()
    if self.frame then
        self.frame:Hide()
    end
end
