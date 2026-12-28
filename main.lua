-- kbf_chest.lua — Blox Fruits chest farm + money counter (v3)
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local HttpService = game:GetService("HttpService")
local UserInputService = game:GetService("UserInputService")
local LocalPlayer = Players.LocalPlayer

local CFG = {
    chest = {
        enabled = false,
        hopOnEmpty = true,
        hopDelay = 8,
        range = 5000,
        teleportDelay = 0.15,
        cooldown = 0.4,
    },
}

local State = {
    running = false,
    lastHop = 0,
    connections = {},
    ui = {},
    moneyStart = 0,
    moneyCurrent = 0,
    moneySession = 0,
    totalBeli = 0,
    chestsOpened = 0,
    lastChestTime = 0,
    lastChestAt = 0,
    moneyPerMin = 0,
    history = {},
    openedChests = {},
    _lastPrune = 0,
}

-- ═══════════════════════════════════════════════════════════
-- HELPERS
-- ═══════════════════════════════════════════════════════════
local function notify(title, text)
    pcall(function()
        game:GetService("StarterGui"):SetCore("SendNotification", { Title = title, Text = text, Duration = 3 })
    end)
end

local function getChar() return LocalPlayer.Character end
local function getHRP()
    local c = getChar()
    return c and c:FindFirstChild("HumanoidRootPart")
end
local function isAlive()
    local c = getChar()
    local h = c and c:FindFirstChild("Humanoid")
    return h and h.Health > 0
end
local function dist(a, b) return (a.Position - b.Position).Magnitude end
local function teleportTo(cf)
    local hrp = getHRP()
    if hrp then hrp.CFrame = cf end
end

local function tween(obj, props, dur, style)
    local info = TweenInfo.new(dur or 0.25, style or Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
    local t = TweenService:Create(obj, info, props)
    t:Play()
    return t
end

-- ═══════════════════════════════════════════════════════════
-- MONEY READING — multi-path scanner
-- ═══════════════════════════════════════════════════════════
local function getMoney()
    -- 1. attributes
    local ok, v = pcall(function() return LocalPlayer:GetAttribute("Beli") end)
    if ok and type(v) == "number" and v > 0 then return v end
    ok, v = pcall(function() return LocalPlayer:GetAttribute("Money") end)
    if ok and type(v) == "number" and v > 0 then return v end

    -- 2. leaderstats
    local ls = LocalPlayer:FindFirstChild("leaderstats")
    if ls then
        for _, name in ipairs({ "Beli", "Money", "Cash" }) do
            local child = ls:FindFirstChild(name)
            if child and child:IsA("ValueBase") then return child.Value end
        end
    end

    -- 3. Player.Data folder
    local data = LocalPlayer:FindFirstChild("Data")
    if data then
        for _, name in ipairs({ "Beli", "Money", "BeliValue" }) do
            local child = data:FindFirstChild(name)
            if child and child:IsA("ValueBase") then return child.Value end
        end
    end

    -- 4. deep scan Player descendants
    for _, d in ipairs(LocalPlayer:GetDescendants()) do
        if d:IsA("ValueBase") and (d.Name == "Beli" or d.Name == "Money") then
            return d.Value
        end
    end

    -- 5. ReplicatedStorage fallback
    for _, d in ipairs(game:GetService("ReplicatedStorage"):GetDescendants()) do
        if d:IsA("ValueBase") and d.Name == "Beli" then
            return d.Value
        end
    end

    return 0
end

local function updateMoney()
    local m = getMoney()
    if m == 0 and State.moneyStart == 0 then return end
    if State.moneyStart == 0 then
        State.moneyStart = m
        State.moneyCurrent = m
        State.totalBeli = m
        return
    end
    if m ~= State.moneyCurrent then
        local delta = m - State.moneyCurrent
        if delta > 0 then
            State.moneySession += delta
            table.insert(State.history, { t = tick(), amt = delta })
        end
        State.moneyCurrent = m
    end
    State.totalBeli = m

    local cutoff = tick() - 60
    while #State.history > 0 and State.history[1].t < cutoff do
        table.remove(State.history, 1)
    end
    local sum = 0
    for _, h in ipairs(State.history) do sum += h.amt end
    State.moneyPerMin = sum
end

-- ═══════════════════════════════════════════════════════════
-- CHEST DETECTION — skips already-opened chests
-- ═══════════════════════════════════════════════════════════
local function findChest()
    local hrp = getHRP()
    if not hrp then return nil end
    local best, bestDist = nil, CFG.chest.range
    for _, obj in ipairs(workspace:GetDescendants()) do
        if obj:IsA("Model")
           and (obj.Name:lower():find("chest") or obj.Name == "Chest")
           and not State.openedChests[obj] then
            local base = obj:FindFirstChild("Base")
                or obj:FindFirstChild("HumanoidRootPart")
                or obj.PrimaryPart
            if base then
                local d = dist(hrp, base)
                if d < bestDist then best, bestDist = obj, d end
            end
        end
    end
    return best
end

local function serverHop()
    if tick() - State.lastHop < CFG.chest.hopDelay then return end
    State.lastHop = tick()
    pcall(function()
        local TS = game:GetService("TeleportService")
        local placeId = game.PlaceId
        local ok, pages = pcall(function()
            return HttpService:JSONDecode(game:HttpGet(
                "https://games.roblox.com/v1/games/" .. placeId .. "/servers/Public?limit=100"
            ))
        end)
        local servers = {}
        if ok and pages and pages.data then
            for _, s in ipairs(pages.data) do
                if s.playing < s.maxPlayers and s.id ~= game.JobId then
                    table.insert(servers, s.id)
                end
            end
        end
        if #servers > 0 then
            TS:TeleportToPlaceInstance(placeId, servers[math.random(1, #servers)], LocalPlayer)
        end
    end)
end

local function chestLoop()
    if not CFG.chest.enabled or not isAlive() then return end

    -- cooldown so we don't re-fire on same chest
    if tick() - State.lastChestAt < CFG.chest.cooldown then return end

    local chest = findChest()
    if chest then
        local base = chest:FindFirstChild("Base")
            or chest:FindFirstChild("HumanoidRootPart")
            or chest.PrimaryPart
        if base then
            teleportTo(base.CFrame + Vector3.new(0, 3, 0))
            task.wait(CFG.chest.teleportDelay)

            local fired = false
            for _, p in ipairs(chest:GetDescendants()) do
                if p:IsA("ProximityPrompt") then
                    local ok = pcall(function() p:Fire() end)
                    if ok then fired = true end
                end
            end

            -- mark opened ONLY if a prompt actually fired
            if fired then
                State.openedChests[chest] = true
                State.chestsOpened += 1
                State.lastChestTime = tick()
            end
            State.lastChestAt = tick()
        end
    elseif CFG.chest.hopOnEmpty then
        serverHop()
    end
end

local function startLoops()
    if State.running then return end
    State.running = true

    State.moneyStart = getMoney()
    State.moneyCurrent = State.moneyStart
    State.totalBeli = State.moneyStart

    State.connections[#State.connections + 1] = RunService.Heartbeat:Connect(function()
        pcall(chestLoop)
        pcall(updateMoney)

        -- prune destroyed chests from opened set
        if tick() - State._lastPrune > 5 then
            State._lastPrune = tick()
            for obj in pairs(State.openedChests) do
                if not obj.Parent then
                    State.openedChests[obj] = nil
                end
            end
        end
    end)
end

-- ═══════════════════════════════════════════════════════════
-- UI
-- ═══════════════════════════════════════════════════════════
local COLORS = {
    bg = Color3.fromRGB(14, 14, 22),
    panel = Color3.fromRGB(22, 22, 34),
    accent = Color3.fromRGB(0, 200, 255),
    accentDim = Color3.fromRGB(0, 120, 160),
    green = Color3.fromRGB(0, 220, 130),
    gold = Color3.fromRGB(255, 200, 60),
    red = Color3.fromRGB(220, 60, 60),
    text = Color3.fromRGB(240, 240, 250),
    textDim = Color3.fromRGB(140, 140, 160),
    track = Color3.fromRGB(40, 40, 58),
    toggleOn = Color3.fromRGB(0, 200, 255),
    toggleOff = Color3.fromRGB(60, 60, 80),
}

local function fmt(n)
    local s = tostring(math.floor(n))
    local out = s:reverse():gsub("(%d%d%d)", "%1,"):reverse()
    if out:sub(1, 1) == "," then out = out:sub(2) end
    return out
end

local function buildUI()
    local gui = Instance.new("ScreenGui")
    gui.Name = "CokeBoys Chest Farm"
    gui.ResetOnSpawn = false
    gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
    gui.Parent = LocalPlayer:WaitForChild("PlayerGui")

    local panel = Instance.new("Frame")
    panel.Name = "Panel"
    panel.Size = UDim2.new(0, 300, 0, 310)
    panel.Position = UDim2.new(0, 40, 0, 60)
    panel.BackgroundColor3 = COLORS.panel
    panel.BorderSizePixel = 0
    panel.Visible = true
    panel.ClipsDescendants = true
    panel.Parent = gui

    local corner = Instance.new("UICorner")
    corner.CornerRadius = UDim.new(0, 14)
    corner.Parent = panel

    local stroke = Instance.new("UIStroke")
    stroke.Color = COLORS.accent
    stroke.Thickness = 1.5
    stroke.Transparency = 0.4
    stroke.Parent = panel

    task.spawn(function()
        while panel.Parent do
            tween(stroke, { Transparency = 0.1 }, 1.2, Enum.EasingStyle.Sine)
            task.wait(1.2)
            tween(stroke, { Transparency = 0.5 }, 1.2, Enum.EasingStyle.Sine)
            task.wait(1.2)
        end
    end)

    -- Header
    local header = Instance.new("Frame")
    header.Size = UDim2.new(1, 0, 0, 44)
    header.BackgroundColor3 = COLORS.bg
    header.BorderSizePixel = 0
    header.Parent = panel
    local hc = Instance.new("UICorner")
    hc.CornerRadius = UDim.new(0, 14)
    hc.Parent = header
    local hm = Instance.new("Frame")
    hm.Size = UDim2.new(1, 0, 0, 14)
    hm.Position = UDim2.new(0, 0, 1, -14)
    hm.BackgroundColor3 = COLORS.bg
    hm.BorderSizePixel = 0
    hm.Parent = header

    local title = Instance.new("TextLabel")
    title.Size = UDim2.new(1, -60, 1, 0)
    title.Position = UDim2.new(0, 14, 0, 0)
    title.BackgroundTransparency = 1
    title.Text = "kbf chest"
    title.TextColor3 = COLORS.accent
    title.Font = Enum.Font.GothamBlack
    title.TextSize = 18
    title.TextXAlignment = Enum.TextXAlignment.Left
    title.Parent = header

    local subtitle = Instance.new("TextLabel")
    subtitle.Size = UDim2.new(1, -60, 0, 14)
    subtitle.Position = UDim2.new(0, 14, 0, 26)
    subtitle.BackgroundTransparency = 1
    subtitle.Text = "beli farm · live counter"
    subtitle.TextColor3 = COLORS.textDim
    subtitle.Font = Enum.Font.Gotham
    subtitle.TextSize = 10
    subtitle.TextXAlignment = Enum.TextXAlignment.Left
    subtitle.Parent = header

    local closeBtn = Instance.new("TextButton")
    closeBtn.Size = UDim2.new(0, 28, 0, 28)
    closeBtn.Position = UDim2.new(1, -38, 0, 8)
    closeBtn.BackgroundColor3 = COLORS.track
    closeBtn.Text = "×"
    closeBtn.TextColor3 = COLORS.text
    closeBtn.Font = Enum.Font.GothamBold
    closeBtn.TextSize = 18
    closeBtn.AutoButtonColor = false
    closeBtn.Parent = header
    local cc = Instance.new("UICorner")
    cc.CornerRadius = UDim.new(0, 8)
    cc.Parent = closeBtn

    closeBtn.MouseEnter:Connect(function() tween(closeBtn, { BackgroundColor3 = COLORS.red }, 0.15) end)
    closeBtn.MouseLeave:Connect(function() tween(closeBtn, { BackgroundColor3 = COLORS.track }, 0.15) end)
    closeBtn.MouseButton1Click:Connect(function()
        tween(panel, { Size = UDim2.new(0, 300, 0, 0) }, 0.2)
        task.delay(0.2, function() panel.Visible = false end)
    end)

    -- Money counter box
    local moneyBox = Instance.new("Frame")
    moneyBox.Size = UDim2.new(1, -24, 0, 86)
    moneyBox.Position = UDim2.new(0, 12, 0, 54)
    moneyBox.BackgroundColor3 = COLORS.bg
    moneyBox.BorderSizePixel = 0
    moneyBox.Parent = panel
    local mbc = Instance.new("UICorner")
    mbc.CornerRadius = UDim.new(0, 10)
    mbc.Parent = moneyBox

    local moneyLabel = Instance.new("TextLabel")
    moneyLabel.Size = UDim2.new(1, -20, 0, 16)
    moneyLabel.Position = UDim2.new(0, 10, 0, 8)
    moneyLabel.BackgroundTransparency = 1
    moneyLabel.Text = "SESSION BELI"
    moneyLabel.TextColor3 = COLORS.textDim
    moneyLabel.Font = Enum.Font.Gotham
    moneyLabel.TextSize = 10
    moneyLabel.TextXAlignment = Enum.TextXAlignment.Left
    moneyLabel.Parent = moneyBox

    local moneyValue = Instance.new("TextLabel")
    moneyValue.Size = UDim2.new(1, -20, 0, 34)
    moneyValue.Position = UDim2.new(0, 10, 0, 22)
    moneyValue.BackgroundTransparency = 1
    moneyValue.Text = "0"
    moneyValue.TextColor3 = COLORS.gold
    moneyValue.Font = Enum.Font.GothamBlack
    moneyValue.TextSize = 28
    moneyValue.TextXAlignment = Enum.TextXAlignment.Left
    moneyValue.Parent = moneyBox

    local rateLabel = Instance.new("TextLabel")
    rateLabel.Size = UDim2.new(1, -20, 0, 18)
    rateLabel.Position = UDim2.new(0, 10, 0, 60)
    rateLabel.BackgroundTransparency = 1
    rateLabel.Text = "+0 / min"
    rateLabel.TextColor3 = COLORS.green
    rateLabel.Font = Enum.Font.Gotham
    rateLabel.TextSize = 12
    rateLabel.TextXAlignment = Enum.TextXAlignment.Left
    rateLabel.Parent = moneyBox

    -- Stats row
    local statsRow = Instance.new("Frame")
    statsRow.Size = UDim2.new(1, -24, 0, 46)
    statsRow.Position = UDim2.new(0, 12, 0, 148)
    statsRow.BackgroundTransparency = 1
    statsRow.Parent = panel

    local function makeStat(x, label, valueColor)
        local f = Instance.new("Frame")
        f.Size = UDim2.new(0.5, -6, 1, 0)
        f.Position = UDim2.new(x, 0, 0, 0)
        f.BackgroundColor3 = COLORS.bg
        f.BorderSizePixel = 0
        f.Parent = statsRow
        local fc = Instance.new("UICorner")
        fc.CornerRadius = UDim.new(0, 8)
        fc.Parent = f

        local l = Instance.new("TextLabel")
        l.Size = UDim2.new(1, -16, 0, 14)
        l.Position = UDim2.new(0, 8, 0, 4)
        l.BackgroundTransparency = 1
        l.Text = label
        l.TextColor3 = COLORS.textDim
        l.Font = Enum.Font.Gotham
        l.TextSize = 9
        l.TextXAlignment = Enum.TextXAlignment.Left
        l.Parent = f

        local v = Instance.new("TextLabel")
        v.Size = UDim2.new(1, -16, 0, 20)
        v.Position = UDim2.new(0, 8, 0, 20)
        v.BackgroundTransparency = 1
        v.Text = "0"
        v.TextColor3 = valueColor
        v.Font = Enum.Font.GothamBold
        v.TextSize = 14
        v.TextXAlignment = Enum.TextXAlignment.Left
        v.Parent = f

        return v
    end

    local chestsVal = makeStat(0, "CHESTS", COLORS.text)
    local totalVal  = makeStat(0.5, "TOTAL BELI", COLORS.gold)

    -- Toggle row
    local row = Instance.new("Frame")
    row.Size = UDim2.new(1, -24, 0, 48)
    row.Position = UDim2.new(0, 12, 0, 204)
    row.BackgroundTransparency = 1
    row.Parent = panel
    local rc = Instance.new("UICorner")
    rc.CornerRadius = UDim.new(0, 10)
    rc.Parent = row

    local hoverBg = Instance.new("Frame")
    hoverBg.Size = UDim2.new(1, 0, 1, 0)
    hoverBg.BackgroundColor3 = COLORS.accent
    hoverBg.BackgroundTransparency = 1
    hoverBg.BorderSizePixel = 0
    hoverBg.ZIndex = 0
    hoverBg.Parent = row
    local hbgc = Instance.new("UICorner")
    hbgc.CornerRadius = UDim.new(0, 10)
    hbgc.Parent = hoverBg

    local iconLabel = Instance.new("TextLabel")
    iconLabel.Size = UDim2.new(0, 30, 0, 30)
    iconLabel.Position = UDim2.new(0, 10, 0.5, -15)
    iconLabel.BackgroundColor3 = COLORS.track
    iconLabel.Text = "◈"
    iconLabel.TextColor3 = COLORS.accent
    iconLabel.Font = Enum.Font.GothamBold
    iconLabel.TextSize = 16
    iconLabel.ZIndex = 2
    iconLabel.Parent = row
    local ic = Instance.new("UICorner")
    ic.CornerRadius = UDim.new(0, 8)
    ic.Parent = iconLabel

    local textLabel = Instance.new("TextLabel")
    textLabel.Size = UDim2.new(1, -120, 1, 0)
    textLabel.Position = UDim2.new(0, 50, 0, 0)
    textLabel.BackgroundTransparency = 1
    textLabel.Text = "Chest Farm"
    textLabel.TextColor3 = COLORS.text
    textLabel.Font = Enum.Font.GothamBold
    textLabel.TextSize = 13
    textLabel.TextXAlignment = Enum.TextXAlignment.Left
    textLabel.ZIndex = 2
    textLabel.Parent = row

    local track = Instance.new("Frame")
    track.Size = UDim2.new(0, 46, 0, 24)
    track.Position = UDim2.new(1, -56, 0.5, -12)
    track.BackgroundColor3 = COLORS.toggleOff
    track.BorderSizePixel = 0
    track.ZIndex = 2
    track.Parent = row
    local tc = Instance.new("UICorner")
    tc.CornerRadius = UDim.new(1, 0)
    tc.Parent = track

    local knob = Instance.new("Frame")
    knob.Size = UDim2.new(0, 18, 0, 18)
    knob.Position = UDim2.new(0, 3, 0.5, -9)
    knob.BackgroundColor3 = COLORS.text
    knob.BorderSizePixel = 0
    knob.ZIndex = 3
    knob.Parent = track
    local kc = Instance.new("UICorner")
    kc.CornerRadius = UDim.new(1, 0)
    kc.Parent = knob

    local dot = Instance.new("Frame")
    dot.Size = UDim2.new(0, 6, 0, 6)
    dot.Position = UDim2.new(0, 44, 0.5, -3)
    dot.BackgroundColor3 = COLORS.textDim
    dot.BorderSizePixel = 0
    dot.ZIndex = 2
    dot.Parent = row
    local dc = Instance.new("UICorner")
    dc.CornerRadius = UDim.new(1, 0)
    dc.Parent = dot

    local btn = Instance.new("TextButton")
    btn.Size = UDim2.new(1, 0, 1, 0)
    btn.BackgroundTransparency = 1
    btn.Text = ""
    btn.ZIndex = 5
    btn.Parent = row

    local function setState(on)
        CFG.chest.enabled = on
        if on then
            tween(track, { BackgroundColor3 = COLORS.toggleOn }, 0.2)
            tween(knob, { Position = UDim2.new(1, -21, 0.5, -9) }, 0.2, Enum.EasingStyle.Back)
            tween(dot, { BackgroundColor3 = COLORS.green }, 0.2)
            tween(textLabel, { TextColor3 = COLORS.accent }, 0.2)
        else
            tween(track, { BackgroundColor3 = COLORS.toggleOff }, 0.2)
            tween(knob, { Position = UDim2.new(0, 3, 0.5, -9) }, 0.2, Enum.EasingStyle.Back)
            tween(dot, { BackgroundColor3 = COLORS.textDim }, 0.2)
            tween(textLabel, { TextColor3 = COLORS.text }, 0.2)
        end
    end

    btn.MouseButton1Click:Connect(function() setState(not CFG.chest.enabled) end)
    btn.MouseEnter:Connect(function()
        tween(hoverBg, { BackgroundTransparency = 0.92 }, 0.15)
        tween(iconLabel, { BackgroundColor3 = COLORS.accentDim }, 0.15)
    end)
    btn.MouseLeave:Connect(function()
        tween(hoverBg, { BackgroundTransparency = 1 }, 0.15)
        tween(iconLabel, { BackgroundColor3 = COLORS.track }, 0.15)
    end)

    -- Status bar
    local statusBar = Instance.new("Frame")
    statusBar.Size = UDim2.new(1, -24, 0, 32)
    statusBar.Position = UDim2.new(0, 12, 0, 264)
    statusBar.BackgroundColor3 = COLORS.bg
    statusBar.BorderSizePixel = 0
    statusBar.Parent = panel
    local sbc = Instance.new("UICorner")
    sbc.CornerRadius = UDim.new(0, 8)
    sbc.Parent = statusBar

    local statusDot = Instance.new("Frame")
    statusDot.Size = UDim2.new(0, 8, 0, 8)
    statusDot.Position = UDim2.new(0, 12, 0.5, -4)
    statusDot.BackgroundColor3 = COLORS.green
    statusDot.BorderSizePixel = 0
    statusDot.Parent = statusBar
    local sdc = Instance.new("UICorner")
    sdc.CornerRadius = UDim.new(1, 0)
    sdc.Parent = statusDot

    local statusText = Instance.new("TextLabel")
    statusText.Size = UDim2.new(1, -40, 1, 0)
    statusText.Position = UDim2.new(0, 28, 0, 0)
    statusText.BackgroundTransparency = 1
    statusText.Text = "ready · RSHIFT toggle"
    statusText.TextColor3 = COLORS.textDim
    statusText.Font = Enum.Font.Gotham
    statusText.TextSize = 11
    statusText.TextXAlignment = Enum.TextXAlignment.Left
    statusText.Parent = statusBar

    -- Drag
    local dragging, dragInput, dragStart, startPos
    header.InputBegan:Connect(function(input)
        if input.UserInputType == Enum.UserInputType.MouseButton1 then
            dragging = true
            dragStart = input.Position
            startPos = panel.Position
            input.Changed:Connect(function()
                if input.UserInputState == Enum.UserInputState.End then dragging = false end
            end)
        end
    end)
    UserInputService.InputChanged:Connect(function(input)
        if dragging and input.UserInputType == Enum.UserInputType.MouseMovement then
            local delta = input.Position - dragStart
            panel.Position = UDim2.new(
                startPos.X.Scale, startPos.X.Offset + delta.X,
                startPos.Y.Scale, startPos.Y.Offset + delta.Y
            )
        end
    end)

    local function openPanel()
        panel.Visible = true
        panel.Size = UDim2.new(0, 300, 0, 0)
        tween(panel, { Size = UDim2.new(0, 300, 0, 310) }, 0.28, Enum.EasingStyle.Back)
    end
    local function closePanel()
        tween(panel, { Size = UDim2.new(0, 300, 0, 0) }, 0.2, Enum.EasingStyle.Quad)
        task.delay(0.2, function() panel.Visible = false end)
    end

    State.ui = {
        gui = gui, panel = panel, open = openPanel, close = closePanel,
        moneyValue = moneyValue, rateLabel = rateLabel,
        chestsVal = chestsVal, totalVal = totalVal,
        statusText = statusText, statusDot = statusDot,
        setToggle = setState,
    }

    UserInputService.InputBegan:Connect(function(input, processed)
        if input.KeyCode == Enum.KeyCode.RightShift then
            if panel.Visible then closePanel() else openPanel() end
        elseif input.KeyCode == Enum.KeyCode.Escape and panel.Visible then
            closePanel()
        end
    end)

    pcall(function()
        local CAS = game:GetService("ContextActionService")
        CAS:BindAction("kbf_chest_toggle", function(_, state)
            if state == Enum.UserInputState.Begin then
                if panel.Visible then closePanel() else openPanel() end
            end
            return Enum.ContextActionResult.Sink
        end, false, Enum.KeyCode.RightShift)
    end)

    -- UI updater loop
    task.spawn(function()
        local lastMoneyShown = 0
        while panel.Parent do
            local ui = State.ui
            if ui.moneyValue then
                local m = State.moneySession
                if m ~= lastMoneyShown then
                    lastMoneyShown = m
                    ui.moneyValue.Text = fmt(m)
                    tween(ui.moneyValue, { TextColor3 = Color3.fromRGB(255, 255, 200) }, 0.1)
                    task.delay(0.15, function()
                        tween(ui.moneyValue, { TextColor3 = COLORS.gold }, 0.25)
                    end)
                end
                ui.rateLabel.Text = "+" .. fmt(State.moneyPerMin) .. " / min"
                ui.chestsVal.Text = fmt(State.chestsOpened)
                ui.totalVal.Text = fmt(State.totalBeli)
                if CFG.chest.enabled then
                    ui.statusText.Text = "farming · " .. fmt(State.chestsOpened) .. " chests"
                    ui.statusDot.BackgroundColor3 = COLORS.green
                else
                    ui.statusText.Text = "idle · toggle chest farm"
                    ui.statusDot.BackgroundColor3 = COLORS.textDim
                end
            end
            task.wait(0.2)
        end
    end)
end

-- ═══════════════════════════════════════════════════════════
-- BOOT
-- ═══════════════════════════════════════════════════════════
if not game:IsLoaded() then game.Loaded:Wait() end
task.wait(1)

local ok, err = pcall(buildUI)
if not ok then
    warn("[kbf] UI build failed:", err)
else
    startLoops()
    if State.ui and State.ui.panel then
        State.ui.panel.Visible = true
        State.ui.panel.Size = UDim2.new(0, 300, 0, 310)
    end
    notify("kbf chest", "loaded — counter armed")
end

LocalPlayer.CharacterAdded:Connect(function()
    task.wait(1)
    notify("kbf chest", "respawned — counter continuing")
end)
