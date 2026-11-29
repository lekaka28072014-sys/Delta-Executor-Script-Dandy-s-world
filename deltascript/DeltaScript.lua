--[[ Delta Helper | компактный автомат состояний ]]
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local player = Players.LocalPlayer
local GUI_NAME = "DeltaHelper"
local SPEED, STEP = 32, 18
local HEAL_AT, THREAT_DIST = 0.60, 25

local flags = { master = false, shelter = false, tasks = false, loot = false, visual = false }
local alive = true
local conns = {}

-- контейнер, который Delta не сбрасывает вместе с PlayerGui
local function safeParent()
	if gethui then
		local ok, hui = pcall(gethui)
		if ok and typeof(hui) == "Instance" then return hui end
	end
	local ok, core = pcall(function() return game:GetService("CoreGui") end)
	if ok and core then return core end
	return player:WaitForChild("PlayerGui")
end

local parent = safeParent()
for _, root in ipairs({ parent, player:FindFirstChild("PlayerGui"), pcall(function() return game:GetService("CoreGui") end) and game:GetService("CoreGui") }) do
	if typeof(root) == "Instance" then
		local old = root:FindFirstChild(GUI_NAME)
		if old then old:Destroy() end
	end
end

local function char() return player.Character end
local function hum()
	local c = char()
	return c and c:FindFirstChildOfClass("Humanoid")
end
local function hrp()
	local c = char()
	return c and c:FindFirstChild("HumanoidRootPart")
end

local function tagOf(inst)
	local n = string.lower(inst.Name)
	local function has(w) return string.find(n, w, 1, true) ~= nil end
	if has("enemy") or has("twisted") then return "enemy" end
	if has("shelf") or has("locker") then return "cover" end
	if has("generator") or has("machine") then return "task" end
	if has("capsule") then return "item" end
	if has("bandage") or has("healthkit") then return "heal" end
	if has("exit") or has("elevator") then return "exit" end
	return nil
end

local function finished(inst)
	local ok, done = pcall(function()
		if inst:GetAttribute("Completed") == true or inst:GetAttribute("Done") == true then return true end
		local v = inst:FindFirstChild("Completed") or inst:FindFirstChild("Done")
		return v and v:IsA("BoolValue") and v.Value or false
	end)
	return ok and done or false
end

local function pivotPos(inst)
	if inst:IsA("Model") then
		local ok, cf = pcall(function() return inst:GetPivot() end)
		if ok and cf then return cf.Position end
	end
	if inst:IsA("BasePart") then return inst.Position end
	local p = inst:FindFirstChildWhichIsA("BasePart", true)
	return p and p.Position
end

-- кэш поиска, чтобы скан карты не шёл каждый кадр
local cacheT, cache = 0, {}
local function rebuildCache()
	if os.clock() - cacheT < 0.4 then return end
	local nextList = {}
	pcall(function()
		for _, d in ipairs(workspace:GetDescendants()) do
			if d:IsA("Model") or d:IsA("BasePart") then
				local kind = tagOf(d)
				if kind and not finished(d) then
					local pos = pivotPos(d)
					if pos then nextList[#nextList + 1] = { inst = d, kind = kind, pos = pos } end
				end
			end
		end
	end)
	cache, cacheT = nextList, os.clock()
end

local function nearest(kinds, maxDist)
	rebuildCache()
	local root = hrp()
	if not root then return nil end
	local best, bestD = nil, maxDist or math.huge
	local origin = root.Position
	for _, e in ipairs(cache) do
		if kinds[e.kind] and e.inst.Parent then
			local pos = pivotPos(e.inst) or e.pos
			local d = (pos - origin).Magnitude
			if d < bestD then best, bestD = e, d end
		end
	end
	return best, bestD
end

local function setOf(...)
	local t = {}
	for _, k in ipairs({ ... }) do t[k] = true end
	return t
end

-- короткий шаг твином: приоритеты успевают перехватить движение
local function stepTo(worldPos)
	local root = hrp()
	if not root or not worldPos then return true end
	local delta = worldPos - root.Position
	local dist = delta.Magnitude
	if dist < 3.5 then return true end
	local dest = root.Position + delta.Unit * math.min(STEP, dist)
	local dur = math.clamp((dest - root.Position).Magnitude / SPEED, 0.08, 0.7)
	local arrived = false
	local ok = pcall(function()
		root.Anchored = true
		local tw = TweenService:Create(root, TweenInfo.new(dur, Enum.EasingStyle.Linear), { CFrame = CFrame.new(dest) })
		tw:Play()
		tw.Completed:Wait()
		arrived = true
	end)
	pcall(function() root.Anchored = false end)
	return ok and arrived and (root.Position - worldPos).Magnitude < 3.5
end

local function firePrompt(inst)
	pcall(function()
		local prompt = inst:IsA("ProximityPrompt") and inst or inst:FindFirstChildWhichIsA("ProximityPrompt", true)
		if not prompt then return end
		if fireproximityprompt then
			fireproximityprompt(prompt, 1)
		else
			prompt:InputHoldBegin()
			task.wait(prompt.HoldDuration + 0.05)
			prompt:InputHoldEnd()
		end
	end)
end

local function fireTestRemote()
	pcall(function()
		for _, r in ipairs(ReplicatedStorage:GetDescendants()) do
			if r:IsA("RemoteEvent") then
				local n = string.lower(r.Name)
				if string.find(n, "machine", 1, true) or string.find(n, "generator", 1, true) or string.find(n, "task", 1, true) then
					r:FireServer("test")
					return
				end
			end
		end
	end)
end

local function medTool()
	local bags = { char(), player:FindFirstChildOfClass("Backpack") }
	for _, bag in ipairs(bags) do
		if bag then
			for _, t in ipairs(bag:GetChildren()) do
				if t:IsA("Tool") and (tagOf(t) == "heal") then return t end
			end
		end
	end
end

local function useMedkit()
	local tool, human = medTool(), hum()
	if not tool or not human then return false end
	pcall(function()
		human:EquipTool(tool)
		task.wait(0.15)
		tool:Activate()
	end)
	return true
end

local function healthLow()
	local human = hum()
	return human and human.MaxHealth > 0 and (human.Health / human.MaxHealth) < HEAL_AT
end

-- ноклип, пока включено укрытие
conns[#conns + 1] = RunService.Stepped:Connect(function()
	if not flags.shelter then return end
	local c = char()
	if not c then return end
	for _, p in ipairs(c:GetDescendants()) do
		if p:IsA("BasePart") then p.CanCollide = false end
	end
end)

local baseSpeed = 16
conns[#conns + 1] = RunService.Heartbeat:Connect(function()
	local human = hum()
	if not human then return end
	if flags.visual then
		human.WalkSpeed = 28
	elseif human.WalkSpeed == 28 then
		human.WalkSpeed = baseSpeed
	end
end)

conns[#conns + 1] = UserInputService.JumpRequest:Connect(function()
	if not flags.visual then return end
	local human = hum()
	if human then human:ChangeState(Enum.HumanoidStateType.Jumping) end
end)

local function clearMarks()
	pcall(function()
		for _, d in ipairs(workspace:GetDescendants()) do
			if d.Name == "DH_HL" then d:Destroy() end
		end
	end)
end

task.spawn(function()
	while alive do
		if flags.visual then
			rebuildCache()
			for _, e in ipairs(cache) do
				pcall(function()
					local host = e.inst:IsA("Model") and e.inst or e.inst.Parent
					if not host or host:FindFirstChild("DH_HL") then return end
					if e.kind ~= "enemy" and e.kind ~= "task" and e.kind ~= "item" and e.kind ~= "heal" then return end
					local hl = Instance.new("Highlight")
					hl.Name = "DH_HL"
					hl.Adornee = e.inst:IsA("Model") and e.inst or host
					hl.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
					hl.FillTransparency = 0.65
					if e.kind == "enemy" then
						hl.FillColor = Color3.fromRGB(255, 70, 70)
						hl.OutlineColor = Color3.fromRGB(255, 40, 40)
					else
						hl.FillColor = Color3.fromRGB(70, 220, 120)
						hl.OutlineColor = Color3.fromRGB(40, 180, 90)
					end
					hl.Parent = host
				end)
			end
		else
			clearMarks()
		end
		task.wait(0.6)
	end
end)

-- GUI
local gui = Instance.new("ScreenGui")
gui.Name = GUI_NAME
gui.ResetOnSpawn = false
gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
gui.Parent = parent

local frame = Instance.new("Frame")
frame.Name = "Main"
frame.Size = UDim2.fromOffset(232, 268)
frame.Position = UDim2.new(0, 24, 0.25, 0)
frame.BackgroundColor3 = Color3.fromRGB(16, 16, 20)
frame.BorderSizePixel = 0
frame.Active = true
frame.Parent = gui

local corner = Instance.new("UICorner")
corner.CornerRadius = UDim.new(0, 10)
corner.Parent = frame

local stroke = Instance.new("UIStroke")
stroke.Color = Color3.fromRGB(72, 76, 92)
stroke.Thickness = 1
stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
stroke.Parent = frame

local header = Instance.new("Frame")
header.Size = UDim2.new(1, 0, 0, 32)
header.BackgroundColor3 = Color3.fromRGB(26, 27, 34)
header.BorderSizePixel = 0
header.Parent = frame
Instance.new("UICorner", header).CornerRadius = UDim.new(0, 10)

local headerFix = Instance.new("Frame") -- закрывает нижние скругления шапки
headerFix.Size = UDim2.new(1, 0, 0, 10)
headerFix.Position = UDim2.new(0, 0, 1, -10)
headerFix.BackgroundColor3 = header.BackgroundColor3
headerFix.BorderSizePixel = 0
headerFix.Parent = header

local title = Instance.new("TextLabel")
title.BackgroundTransparency = 1
title.Position = UDim2.fromOffset(10, 0)
title.Size = UDim2.new(1, -64, 1, 0)
title.Font = Enum.Font.GothamMedium
title.TextSize = 13
title.TextXAlignment = Enum.TextXAlignment.Left
title.TextColor3 = Color3.fromRGB(236, 236, 242)
title.Text = "Помощник"
title.Parent = header

local function iconBtn(text, x)
	local b = Instance.new("TextButton")
	b.Size = UDim2.fromOffset(22, 22)
	b.Position = UDim2.new(1, x, 0.5, -11)
	b.BackgroundColor3 = Color3.fromRGB(40, 42, 52)
	b.Text = text
	b.Font = Enum.Font.GothamBold
	b.TextSize = 12
	b.TextColor3 = Color3.fromRGB(220, 220, 228)
	b.AutoButtonColor = true
	b.Parent = header
	Instance.new("UICorner", b).CornerRadius = UDim.new(0, 6)
	return b
end

local minBtn = iconBtn("–", -52)
local closeBtn = iconBtn("×", -26)

local status = Instance.new("TextLabel")
status.BackgroundColor3 = Color3.fromRGB(22, 23, 30)
status.Position = UDim2.fromOffset(8, 38)
status.Size = UDim2.new(1, -16, 0, 24)
status.Font = Enum.Font.Gotham
status.TextSize = 12
status.TextColor3 = Color3.fromRGB(176, 196, 255)
status.Text = "Ожидание"
status.Parent = frame
Instance.new("UICorner", status).CornerRadius = UDim.new(0, 6)

local body = Instance.new("Frame")
body.Name = "Body"
body.BackgroundTransparency = 1
body.Position = UDim2.fromOffset(8, 70)
body.Size = UDim2.new(1, -16, 1, -78)
body.Parent = frame

local layout = Instance.new("UIListLayout")
layout.Padding = UDim.new(0, 6)
layout.SortOrder = Enum.SortOrder.LayoutOrder
layout.Parent = body

local function setStatus(text)
	status.Text = text
end

local rows = {}
local function toggleRow(order, caption, key)
	local row = Instance.new("TextButton")
	row.LayoutOrder = order
	row.Size = UDim2.new(1, 0, 0, 32)
	row.BackgroundColor3 = Color3.fromRGB(30, 31, 38)
	row.Text = ""
	row.AutoButtonColor = false
	row.Parent = body
	Instance.new("UICorner", row).CornerRadius = UDim.new(0, 7)

	local name = Instance.new("TextLabel")
	name.BackgroundTransparency = 1
	name.Position = UDim2.fromOffset(8, 0)
	name.Size = UDim2.new(1, -62, 1, 0)
	name.Font = Enum.Font.Gotham
	name.TextSize = 12
	name.TextXAlignment = Enum.TextXAlignment.Left
	name.TextColor3 = Color3.fromRGB(230, 230, 236)
	name.Text = caption
	name.Parent = row

	local pill = Instance.new("TextLabel")
	pill.Size = UDim2.fromOffset(42, 18)
	pill.Position = UDim2.new(1, -48, 0.5, -9)
	pill.Font = Enum.Font.GothamBold
	pill.TextSize = 10
	pill.Text = "ВЫКЛ"
	pill.TextColor3 = Color3.fromRGB(240, 240, 245)
	pill.BackgroundColor3 = Color3.fromRGB(58, 60, 70)
	pill.Parent = row
	Instance.new("UICorner", pill).CornerRadius = UDim.new(0, 5)

	local function paint()
		local on = flags[key]
		pill.Text = on and "ВКЛ" or "ВЫКЛ"
		pill.BackgroundColor3 = on and Color3.fromRGB(46, 150, 96) or Color3.fromRGB(58, 60, 70)
	end
	row.MouseButton1Click:Connect(function()
		flags[key] = not flags[key]
		paint()
		if key == "shelter" and not flags.shelter then
			local c = char()
			if c then
				for _, p in ipairs(c:GetDescendants()) do
					if p:IsA("BasePart") and p.Name ~= "HumanoidRootPart" then p.CanCollide = true end
				end
			end
		end
		if key == "visual" and not flags.visual then clearMarks() end
	end)
	rows[key] = paint
	paint()
end

toggleRow(1, "Главный авто-режим", "master")
toggleRow(2, "Укрытие + ноклип", "shelter")
toggleRow(3, "Авто-задачи / машины", "tasks")
toggleRow(4, "Авто-сбор и лечение", "loot")
toggleRow(5, "Визуал и удобства", "visual")

local collapsed = false
minBtn.MouseButton1Click:Connect(function()
	collapsed = not collapsed
	body.Visible = not collapsed
	status.Visible = not collapsed
	frame.Size = collapsed and UDim2.fromOffset(232, 32) or UDim2.fromOffset(232, 268)
	minBtn.Text = collapsed and "+" or "–"
end)

-- перетаскивание: мышь и Touch
do
	local drag, start, origin = false, nil, nil
	header.InputBegan:Connect(function(input)
		local t = input.UserInputType
		if t == Enum.UserInputType.MouseButton1 or t == Enum.UserInputType.Touch then
			drag, start, origin = true, input.Position, frame.Position
		end
	end)
	header.InputEnded:Connect(function(input)
		local t = input.UserInputType
		if t == Enum.UserInputType.MouseButton1 or t == Enum.UserInputType.Touch then drag = false end
	end)
	conns[#conns + 1] = UserInputService.InputChanged:Connect(function(input)
		if not drag then return end
		local t = input.UserInputType
		if t ~= Enum.UserInputType.MouseMovement and t ~= Enum.UserInputType.Touch then return end
		local d = input.Position - start
		frame.Position = UDim2.new(origin.X.Scale, origin.X.Offset + d.X, origin.Y.Scale, origin.Y.Offset + d.Y)
	end)
end

local function stop()
	if not alive then return end
	alive = false
	flags.master, flags.shelter, flags.visual = false, false, false
	clearMarks()
	for _, c in ipairs(conns) do pcall(function() c:Disconnect() end) end
	pcall(function()
		local root = hrp()
		if root then root.Anchored = false end
		local human = hum()
		if human then human.WalkSpeed = baseSpeed end
	end)
	gui:Destroy()
end
closeBtn.MouseButton1Click:Connect(stop)

-- главный цикл: один проход, жёсткий приоритет
task.spawn(function()
	while alive do
		local acted = false
		if flags.master then
			if flags.shelter then
				local threat = nearest(setOf("enemy"), THREAT_DIST)
				if threat then
					setStatus("Прячусь")
					local cover = nearest(setOf("cover"), 180)
					if cover then stepTo(cover.pos + Vector3.new(0, 1.5, 0)) end
					acted = true
				end
			end
			if not acted and flags.loot and healthLow() then
				setStatus("Сбор")
				if not useMedkit() then
					local kit = nearest(setOf("heal"), 500)
					if kit then
						if stepTo(kit.pos + Vector3.new(0, 2, 0)) then firePrompt(kit.inst) end
					end
				end
				acted = true
			end
			if not acted and flags.loot then
				local item = nearest(setOf("item", "heal"), 500)
				if item then
					setStatus("Сбор")
					if stepTo(item.pos + Vector3.new(0, 2, 0)) then firePrompt(item.inst) end
					acted = true
				end
			end
			if not acted and flags.tasks then
				local job = nearest(setOf("task"), 600)
				if job then
					setStatus("Задача")
					if stepTo(job.pos + Vector3.new(0, 2, 0)) then
						firePrompt(job.inst)
						fireTestRemote()
					end
					acted = true
				end
			end
			if not acted then
				local door = nearest(setOf("exit"), 900)
				if door then
					setStatus("Ожидание")
					stepTo(door.pos + Vector3.new(0, 2, 0))
				else
					setStatus("Ожидание")
				end
			end
		else
			setStatus("Ожидание")
		end
		task.wait(flags.master and 0.12 or 0.35)
	end
end)
