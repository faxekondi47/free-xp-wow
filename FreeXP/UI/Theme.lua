local _, ns = ...

ns.UI = ns.UI or {}

local Theme = {}
ns.UI.Theme = Theme

Theme.Font = STANDARD_TEXT_FONT or "Fonts\\FRIZQT__.TTF"

Theme.Colors = {
    -- Core surfaces (#14161B alpha 0.92 charcoal base)
    panelBg      = { 0.078, 0.086, 0.106, 0.92 },
    headerBg     = { 0.059, 0.067, 0.086, 0.96 },
    cardBg       = { 0.110, 0.122, 0.149, 0.95 },
    cardAltBg    = { 0.094, 0.106, 0.133, 0.92 },
    insetBg      = { 0.063, 0.071, 0.090, 0.90 },

    -- Borders (1px subtle slate)
    border       = { 0.180, 0.204, 0.255, 0.95 },
    borderLight  = { 0.260, 0.295, 0.365, 0.95 },
    borderGold   = { 0.850, 0.650, 0.220, 0.90 },

    -- Buttons
    btnNormal    = { 0.145, 0.165, 0.208, 0.95 },
    btnHover     = { 0.205, 0.235, 0.298, 0.98 },
    btnPressed   = { 0.110, 0.125, 0.160, 0.98 },
    btnDisabled  = { 0.100, 0.110, 0.135, 0.70 },

    -- Accents & text
    gold         = { 0.941, 0.725, 0.255, 1.00 },
    amber        = { 0.961, 0.620, 0.043, 1.00 },
    textPrimary  = { 0.925, 0.937, 0.957, 1.00 },
    textMuted    = { 0.604, 0.643, 0.698, 1.00 },
    textDim      = { 0.424, 0.459, 0.522, 1.00 },
    success      = { 0.133, 0.827, 0.467, 1.00 },
    successBg    = { 0.067, 0.260, 0.160, 0.85 },
    warning      = { 0.961, 0.620, 0.043, 1.00 },
    danger       = { 0.937, 0.267, 0.267, 1.00 },

    -- XP & Rested bars
    xpBar        = { 0.490, 0.286, 0.878, 1.00 },
    xpBarRested  = { 0.169, 0.537, 0.961, 1.00 },
    restedOverlay= { 0.169, 0.690, 0.980, 0.45 },
    barBg        = { 0.055, 0.063, 0.082, 0.95 },
}

Theme.Hex = {
    gold    = "F0B941",
    amber   = "F59E0B",
    primary = "ECEFF4",
    muted   = "9AA4B2",
    dim     = "6C7585",
    success = "22D377",
    warning = "F59E0B",
    danger  = "EF4444",
    cyan    = "38C7F0",
    violet  = "AD7AF5",
    emerald = "1AD99E",
}

Theme.StepTypes = {
    pickup = {
        label = "PICKUP",
        badge = "!",
        color = { 0.949, 0.761, 0.220, 1.0 },
        bg    = { 0.240, 0.195, 0.065, 0.90 },
        hex   = "F2C238",
    },
    objective = {
        label = "OBJECTIVE",
        badge = "*",
        color = { 0.220, 0.780, 0.941, 1.0 },
        bg    = { 0.060, 0.200, 0.250, 0.90 },
        hex   = "38C7F0",
    },
    turnin = {
        label = "TURN IN",
        badge = "?",
        color = { 0.278, 0.839, 0.459, 1.0 },
        bg    = { 0.070, 0.220, 0.120, 0.90 },
        hex   = "47D675",
    },
    travel = {
        label = "TRAVEL",
        badge = ">>",
        color = { 0.678, 0.478, 0.961, 1.0 },
        bg    = { 0.170, 0.110, 0.260, 0.90 },
        hex   = "AD7AF5",
    },
    grind = {
        label = "GRIND",
        badge = "XP",
        color = { 0.961, 0.541, 0.200, 1.0 },
        bg    = { 0.260, 0.140, 0.055, 0.90 },
        hex   = "F58A33",
    },
    dungeon_ready = {
        label = "DUNGEON",
        badge = "DG",
        color = { 0.102, 0.851, 0.620, 1.0 },
        bg    = { 0.045, 0.240, 0.175, 0.92 },
        hex   = "1AD99E",
    },
}

Theme.PanelBackdrop = {
    bgFile   = "Interface\\Buttons\\WHITE8x8",
    edgeFile = "Interface\\Buttons\\WHITE8x8",
    tile     = false,
    tileSize = 0,
    edgeSize = 1,
    insets   = { left = 1, right = 1, top = 1, bottom = 1 },
}

function Theme:GetStepStyle(stepType)
    return self.StepTypes[stepType] or self.StepTypes.objective
end

function Theme:ApplyBackdrop(frame, bgColor, borderColor, backdropDef)
    if not frame or not frame.SetBackdrop then
        return
    end
    frame:SetBackdrop(backdropDef or self.PanelBackdrop)
    local bg = bgColor or self.Colors.panelBg
    local bd = borderColor or self.Colors.border
    frame:SetBackdropColor(bg[1], bg[2], bg[3], bg[4] or 1)
    frame:SetBackdropBorderColor(bd[1], bd[2], bd[3], bd[4] or 1)
end

function Theme:CreateButton(parent, name, label, width, height, onClick)
    local btn = CreateFrame("Button", name, parent, "BackdropTemplate")
    btn:SetSize(width or 60, height or 22)
    self:ApplyBackdrop(btn, self.Colors.btnNormal, self.Colors.border)

    local fs = btn:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    fs:SetPoint("CENTER", btn, "CENTER", 0, 0)
    fs:SetText(label or "")
    fs:SetTextColor(self.Colors.textPrimary[1], self.Colors.textPrimary[2], self.Colors.textPrimary[3], 1)
    btn.label = fs

    btn:SetScript("OnEnter", function(selfBtn)
        if selfBtn:IsEnabled() then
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
        if selfBtn:IsEnabled() then
            Theme:ApplyBackdrop(selfBtn, Theme.Colors.btnNormal, Theme.Colors.border)
        else
            Theme:ApplyBackdrop(selfBtn, Theme.Colors.btnDisabled, Theme.Colors.border)
        end
        if GameTooltip then
            GameTooltip:Hide()
        end
    end)

    if onClick then
        btn:SetScript("OnClick", onClick)
    end

    return btn
end

function Theme:ColorText(hex, text)
    return "|cFF" .. (hex or self.Hex.primary) .. tostring(text or "") .. "|r"
end

function Theme:FormatNumber(value)
    local n = tonumber(value) or 0
    if n >= 1000000 then
        return string.format("%.2fM", n / 1000000)
    elseif n >= 10000 then
        return string.format("%.1fk", n / 1000)
    end
    local formatted = tostring(math.floor(n + 0.5))
    while true do
        local k
        formatted, k = string.gsub(formatted, "^(-?%d+)(%d%d%d)", "%1,%2")
        if k == 0 then
            break
        end
    end
    return formatted
end

function Theme:FormatTime(seconds)
    local s = math.max(0, math.floor((tonumber(seconds) or 0) + 0.5))
    if s < 60 then
        return string.format("%ds", s)
    end
    local m = math.floor(s / 60)
    local rem = s % 60
    if m < 60 then
        if rem == 0 then
            return string.format("%dm", m)
        end
        return string.format("%dm %ds", m, rem)
    end
    local h = math.floor(m / 60)
    local remM = m % 60
    return string.format("%dh %dm", h, remM)
end
