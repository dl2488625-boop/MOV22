local ReplicatedStorage = game:GetService("ReplicatedStorage")
local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")
local CoreGui = game:GetService("CoreGui")

local LocalPlayer = Players.LocalPlayer
if not LocalPlayer then
	pcall(function()
		Players:GetPropertyChangedSignal("LocalPlayer"):Wait()
	end)
	LocalPlayer = Players.LocalPlayer
end

local PlayerGui = LocalPlayer and (LocalPlayer:FindFirstChildOfClass("PlayerGui") or LocalPlayer:WaitForChild("PlayerGui", 15))

local function waitForChild(parent, childName, timeout)
	local child = parent and parent:FindFirstChild(childName)
	if child then
		return child
	end

	if parent then
		return parent:WaitForChild(childName, timeout or 10)
	end

	return nil
end

local function findDescendantByName(root, childName)
	if not root then
		return nil
	end

	local direct = root:FindFirstChild(childName)
	if direct then
		return direct
	end

	for _, child in ipairs(root:GetDescendants()) do
		if child.Name == childName then
			return child
		end
	end

	return nil
end

local function safeRequire(module)
	if not module or not module:IsA("ModuleScript") then
		return nil
	end

	local ok, result = pcall(require, module)
	if ok then
		return result
	end

	warn("[SendFruitMailboxOnly] require failed:", module:GetFullName(), tostring(result))
	return nil
end

local function requireModuleByPath(path, fallbackName, timeout)
	local current = ReplicatedStorage
	for _, childName in ipairs(path) do
		current = waitForChild(current, childName, timeout or 8)
		if not current then
			break
		end
	end

	local result = safeRequire(current)
	if result then
		return result
	end

	return safeRequire(findDescendantByName(ReplicatedStorage, fallbackName))
end

local Networking = requireModuleByPath({ "SharedModules", "Networking" }, "Networking", 10)
local FruitValueCalc = requireModuleByPath({ "SharedModules", "FruitValueCalc" }, "FruitValueCalc", 8)
local FruitProxyUtil = requireModuleByPath({ "SharedModules", "FruitProxyUtil" }, "FruitProxyUtil", 5)
local PlayerStateClient = requireModuleByPath({ "ClientModules", "PlayerStateClient" }, "PlayerStateClient", 5)

local DEFAULT_TARGET = ""
local DEFAULT_NOTE = "Fruit"
local SCRIPT_VERSION = "mobile-2026-06-22-04"
local MOBILE_UI_SCALE = 0.7
local MAILBOX_MAX_ITEMS = 20
local MAILBOX_FALLBACK_ITEMS = 20
local MAILBOX_BATCH_DELAY = 7.6
local MAILBOX_MAX_RETRIES = 5
local CLOSEST_SELECT_MAX_STATES = 4096
local MAILBOX_PAYLOAD_MODES = {
	"display",
	"basic",
	"string-display",
	"string-basic"
}
local QUEUE_SOURCE_PATH
pcall(function()
	local env = type(getgenv) == "function" and getgenv() or _G
	QUEUE_SOURCE_PATH = env and env.SendFruitMailboxOnlySourcePath
end)

if _G.SendFruitMailboxOnly then
	_G.SendFruitMailboxOnly.Cancelled = true
	for _, connection in ipairs(_G.SendFruitMailboxOnly.Connections or {}) do
		pcall(function()
			connection:Disconnect()
		end)
	end
	if _G.SendFruitMailboxOnly.Gui then
		pcall(function()
			_G.SendFruitMailboxOnly.Gui:Destroy()
		end)
	end
end

local function destroyOldGuis()
	local containers = {
		PlayerGui,
		CoreGui
	}

	for _, container in ipairs(containers) do
		pcall(function()
			for _, child in ipairs(container:GetChildren()) do
				if child:IsA("ScreenGui") and child.Name == "SendFruitMailboxOnly" then
					child:Destroy()
				end
			end
		end)
	end
end

destroyOldGuis()

local State = {
	Connections = {},
	Selected = {},
	Rows = {},
	Fruits = {},
	Gui = nil,
	Selling = false,
	Sending = false,
	Cancelled = false,
	ServerMaxGiftItems = MAILBOX_MAX_ITEMS,
	LastStatus = nil,
	LastSendError = nil,
	PayloadMode = nil,
	Version = SCRIPT_VERSION
}

_G.SendFruitMailboxOnly = State
print("[SendFruitMailboxOnly] loaded", SCRIPT_VERSION)

pcall(function()
	local queueTeleport = queue_on_teleport or (type(syn) == "table" and syn.queue_on_teleport)
	if queueTeleport and isfile and readfile and isfile(QUEUE_SOURCE_PATH) then
		queueTeleport(readfile(QUEUE_SOURCE_PATH))
	end
end)

local UI = {}
local setStatus
local refreshList
local deferRefresh

local THEME = {
	Black = Color3.fromRGB(3, 7, 17),
	Panel = Color3.fromRGB(7, 14, 30),
	PanelAlt = Color3.fromRGB(10, 22, 45),
	Field = Color3.fromRGB(8, 18, 36),
	FieldStroke = Color3.fromRGB(32, 148, 255),
	Row = Color3.fromRGB(8, 18, 38),
	RowSelected = Color3.fromRGB(6, 54, 96),
	RowStroke = Color3.fromRGB(19, 82, 145),
	Text = Color3.fromRGB(238, 248, 255),
	Muted = Color3.fromRGB(141, 179, 210),
	Glow = Color3.fromRGB(92, 214, 255),
	GlowSoft = Color3.fromRGB(20, 113, 194),
	GlowStrong = Color3.fromRGB(0, 170, 255),
	Button = Color3.fromRGB(9, 74, 136),
	ButtonDark = Color3.fromRGB(20, 34, 54),
	Danger = Color3.fromRGB(15, 39, 82),
	Error = Color3.fromRGB(138, 220, 255),
	Warning = Color3.fromRGB(114, 213, 255),
	Active = Color3.fromRGB(132, 225, 255),
	Success = Color3.fromRGB(74, 231, 255),
	Status = Color3.fromRGB(190, 232, 255)
}

local function ensureNetworking()
	if Networking then
		return Networking
	end

	Networking = requireModuleByPath({ "SharedModules", "Networking" }, "Networking", 10)

	return Networking
end

local function ensureFruitValueCalc()
	if FruitValueCalc then
		return FruitValueCalc
	end

	FruitValueCalc = requireModuleByPath({ "SharedModules", "FruitValueCalc" }, "FruitValueCalc", 8)

	return FruitValueCalc
end

local function ensureFruitProxyUtil()
	if FruitProxyUtil then
		return FruitProxyUtil
	end

	FruitProxyUtil = requireModuleByPath({ "SharedModules", "FruitProxyUtil" }, "FruitProxyUtil", 5)

	return FruitProxyUtil
end

local function ensurePlayerStateClient()
	if PlayerStateClient then
		return PlayerStateClient
	end

	PlayerStateClient = requireModuleByPath({ "ClientModules", "PlayerStateClient" }, "PlayerStateClient", 5)

	return PlayerStateClient
end

local function isRemoteLike(instance)
	return instance
		and (instance:IsA("RemoteEvent")
			or instance:IsA("RemoteFunction")
			or instance.ClassName == "UnreliableRemoteEvent")
end

local function findRemoteByNames(names)
	local wanted = {}
	for _, name in ipairs(names) do
		wanted[string.lower(name)] = true
	end

	for _, instance in ipairs(ReplicatedStorage:GetDescendants()) do
		if isRemoteLike(instance) and wanted[string.lower(instance.Name)] then
			return instance
		end
	end

	return nil
end

local function fireRemote(remote, ...)
	if not remote then
		return false, nil, "remote missing"
	end

	if typeof(remote) == "Instance" then
		if remote:IsA("RemoteFunction") then
			return pcall(function(...)
				return remote:InvokeServer(...)
			end, ...)
		end

		if remote:IsA("RemoteEvent") or remote.ClassName == "UnreliableRemoteEvent" then
			local ok, err = pcall(function(...)
				remote:FireServer(...)
			end, ...)
			return ok, ok, ok and "fired" or err
		end
	end

	if type(remote) == "table" and type(remote.Fire) == "function" then
		return pcall(function(...)
			return remote:Fire(...)
		end, ...)
	end

	if type(remote) == "table" and type(remote.InvokeServer) == "function" then
		return pcall(function(...)
			return remote:InvokeServer(...)
		end, ...)
	end

	if type(remote) == "table" and type(remote.FireServer) == "function" then
		return pcall(function(...)
			return remote:FireServer(...)
		end, ...)
	end

	return false, nil, "unsupported remote: " .. tostring(typeof(remote) == "Instance" and remote.ClassName or type(remote))
end

local function isCurrent()
	return _G.SendFruitMailboxOnly == State and not State.Cancelled
end

local function destroyState()
	State.Cancelled = true
	for _, connection in ipairs(State.Connections) do
		pcall(function()
			connection:Disconnect()
		end)
	end
	table.clear(State.Connections)
	if State.Gui then
		pcall(function()
			State.Gui:Destroy()
		end)
	end
end

local function connect(signal, callback)
	local connection = signal:Connect(function(...)
		if not isCurrent() then
			return
		end

		local ok, err = pcall(callback, ...)
		if not ok then
			warn("[SendFruitMailboxOnly] callback error:", tostring(err))
			if setStatus then
				setStatus("Error: " .. tostring(err), THEME.Error)
			end
		end
	end)
	table.insert(State.Connections, connection)
	return connection
end

local function create(className, props, parent)
	local object = Instance.new(className)
	for key, value in pairs(props or {}) do
		object[key] = value
	end
	object.Parent = parent
	return object
end

local function trim(value)
	return tostring(value or ""):gsub("^%s+", ""):gsub("%s+$", "")
end

local function formatNumber(value)
	value = tonumber(value) or 0
	if value >= 1e9 then
		return string.format("%.2fB", value / 1e9)
	end
	if value >= 1e6 then
		return string.format("%.2fM", value / 1e6)
	end
	if value >= 1e3 then
		return string.format("%.2fK", value / 1e3)
	end
	return tostring(math.floor(value + 0.5))
end

local function parseValueInput(value)
	value = string.upper(trim(value)):gsub(",", ""):gsub("%s+", "")
	if value == "" then
		return nil
	end

	local numberText, suffix = value:match("^(%d+%.?%d*)([KMB]?)$")
	local number = tonumber(numberText)
	if not number then
		return nil
	end

	if suffix == "K" then
		number *= 1e3
	elseif suffix == "M" then
		number *= 1e6
	elseif suffix == "B" then
		number *= 1e9
	end

	return number
end

local function formatWeight(value)
	local number = tonumber(value)
	if not number then
		return "-"
	end

	local text = string.format("%.2f", number):gsub("0+$", ""):gsub("%.$", "")
	return text .. "kg"
end

local function getParentGui()
	local ok = pcall(function()
		return PlayerGui.Name
	end)

	if ok and PlayerGui then
		return PlayerGui
	end

	return CoreGui
end

local function getDataField(data, names)
	if type(data) ~= "table" then
		return nil
	end

	for _, name in ipairs(names) do
		local value = data[name]
		if value ~= nil then
			return value
		end
	end

	return nil
end

local function parseFruitName(item)
	local fruitName = item:GetAttribute("FruitName")
		or item:GetAttribute("Fruit")
		or item:GetAttribute("Name")
	if type(fruitName) == "string" and fruitName ~= "" then
		return fruitName
	end

	local parsed = tostring(item.Name):match("^(.-)%s*%[")
	if parsed and parsed ~= "" then
		return trim(parsed)
	end

	return item.Name
end

local function parseFruitDataName(data, fallbackName)
	local fruitName = getDataField(data, { "FruitName", "Fruit", "Name", "DisplayName", "ItemName" })
	if type(fruitName) == "string" and fruitName ~= "" then
		local parsed = fruitName:match("^(.-)%s*%[")
		return trim(parsed and parsed ~= "" and parsed or fruitName)
	end

	return trim(fallbackName or "Fruit")
end

local function isHarvestedFruitItem(item)
	if not item then
		return false
	end

	if item:GetAttribute("SeedTool") ~= nil or item:GetAttribute("SeedName") ~= nil then
		return false
	end

	return item:GetAttribute("HarvestedFruit") == true
		or item:GetAttribute("FruitProxy") == true
		or item:GetAttribute("FruitName") ~= nil
		or item:GetAttribute("Fruit") ~= nil
		or tostring(item.Name):find("kg%]") ~= nil
end

local function getFruitId(item)
	return item:GetAttribute("Id")
		or item:GetAttribute("FruitId")
		or item:GetAttribute("ItemKey")
		or item:GetAttribute("UUID")
		or item:GetAttribute("Guid")
end

local function getFruitValue(item, fruitName, data)
	local calc = ensureFruitValueCalc()
	local presetValue = getDataField(data, { "Value", "SellValue", "SellPrice", "Price", "Worth" })
	if not calc then
		return tonumber(presetValue) or 0
	end

	local value = tonumber(presetValue) or 0
	pcall(function()
		local size = (item and item:GetAttribute("SizeMultiplier"))
			or getDataField(data, { "SizeMultiplier", "Size", "WeightMultiplier" })
			or 1
		local mutation = (item and item:GetAttribute("Mutation"))
			or getDataField(data, { "Mutation", "Variant" })
		local decayAlpha = (item and item:GetAttribute("DecayAlpha"))
			or getDataField(data, { "DecayAlpha" })
		value = calc(fruitName, size, mutation, LocalPlayer, decayAlpha) or 0
	end)

	return value
end

local function itemKey(item)
	local fruitId = getFruitId(item)
	if fruitId then
		return tostring(fruitId)
	end

	local ok, debugId = pcall(function()
		return item:GetDebugId(0)
	end)

	return ok and debugId or item:GetFullName()
end

local function getContainers()
	local containers = {}
	local backpack = LocalPlayer and LocalPlayer:FindFirstChild("Backpack")

	if backpack then
		table.insert(containers, backpack)
	end

	if LocalPlayer and LocalPlayer.Character then
		table.insert(containers, LocalPlayer.Character)
	end

	return containers
end

local function addFruitRecord(fruits, seen, record)
	local key = tostring(record.Key or record.FruitId or record.ItemKey or record.Name or "")
	if key == "" or seen[key] then
		return
	end

	seen[key] = true
	record.Key = key
	table.insert(fruits, record)
end

local function getLocalReplicaData()
	local playerStateClient = ensurePlayerStateClient()
	if not playerStateClient then
		return nil
	end

	local replica
	pcall(function()
		if playerStateClient.GetLocalReplica then
			replica = playerStateClient:GetLocalReplica()
		end
	end)

	if not replica then
		pcall(function()
			if playerStateClient.WaitForLocalReplica then
				replica = playerStateClient:WaitForLocalReplica(1)
			end
		end)
	end

	return replica and replica.Data
end

local function scanReplicaFruits(fruits, seen)
	local data = getLocalReplicaData()
	local inventory = type(data) == "table" and data.Inventory
	local harvested = type(inventory) == "table" and inventory.HarvestedFruits
	if type(harvested) ~= "table" then
		return
	end

	for key, fruitData in pairs(harvested) do
		if type(fruitData) == "table" then
			local fruitId = getDataField(fruitData, { "Id", "FruitId", "ItemKey", "UUID", "Guid" }) or key
			local name = parseFruitDataName(fruitData, tostring(key))
			local weight = getDataField(fruitData, { "Weight", "Size", "Kg" })
			local mutation = getDataField(fruitData, { "Mutation", "Variant" })
			addFruitRecord(fruits, seen, {
				Key = tostring(fruitId),
				Instance = nil,
				Data = fruitData,
				FruitId = fruitId,
				ItemKey = fruitId,
				Name = name,
				Weight = weight,
				WeightText = formatWeight(weight),
				Mutation = mutation,
				Value = getFruitValue(nil, name, fruitData),
				IsFavorite = getDataField(fruitData, { "IsFavorite", "Favorite", "Favorited" }) == true,
				Container = "Inventory"
			})
		end
	end
end

local function scanFruits()
	local fruits = {}
	local seen = {}

	for _, container in ipairs(getContainers()) do
		if container then
			for _, item in ipairs(container:GetChildren()) do
				if isHarvestedFruitItem(item) then
					local fruitId = getFruitId(item)
					local key = itemKey(item)
					if not seen[key] then
						local name = parseFruitName(item)
						local weight = item:GetAttribute("Weight") or tostring(item.Name):match("%[(%d+%.?%d*)kg%]")
						addFruitRecord(fruits, seen, {
							Key = key,
							Instance = item,
							Data = nil,
							FruitId = fruitId,
							ItemKey = fruitId or item.Name,
							Name = name,
							Weight = weight,
							WeightText = formatWeight(weight),
							Mutation = item:GetAttribute("Mutation"),
							Value = getFruitValue(item, name),
							IsFavorite = item:GetAttribute("IsFavorite") == true,
							Container = container == (LocalPlayer and LocalPlayer.Character) and "Equipped" or "Backpack"
						})
					end
				end
			end
		end
	end

	scanReplicaFruits(fruits, seen)

	table.sort(fruits, function(a, b)
		if a.Name == b.Name then
			return tostring(a.Weight or "") > tostring(b.Weight or "")
		end
		return a.Name < b.Name
	end)

	State.Fruits = fruits
	return fruits
end

local function getSelectedEntries()
	local entries = {}
	local totalSelected = 0
	local skippedCount = 0

	for _, fruit in ipairs(State.Fruits) do
		if State.Selected[fruit.Key] then
			totalSelected += 1
			if fruit.ItemKey then
				table.insert(entries, {
					Key = fruit.Key,
					ItemKey = fruit.ItemKey,
					FruitId = fruit.FruitId,
					Name = fruit.Name
				})
			else
				skippedCount += 1
			end
		end
	end

	return entries, totalSelected, skippedCount
end

local function makePayloadFromEntry(entry, mode)
	local itemKey = entry and entry.ItemKey
	if itemKey == nil then
		return nil
	end

	local payload = {
		Category = "HarvestedFruits",
		ItemKey = itemKey,
		Count = 1
	}

	if mode == "display" or mode == "string-display" then
		payload.DisplayName = entry.Name
	end

	if mode == "string-basic" or mode == "string-display" then
		payload.ItemKey = tostring(itemKey)
	end

	return payload
end

local function makePayloadModes()
	local modes = {}
	local seen = {}

	if State.PayloadMode then
		table.insert(modes, State.PayloadMode)
		seen[State.PayloadMode] = true
	end

	for _, mode in ipairs(MAILBOX_PAYLOAD_MODES) do
		if not seen[mode] then
			table.insert(modes, mode)
			seen[mode] = true
		end
	end

	return modes
end

local function makeBatchesFromEntries(entries, batchSize, payloadMode)
	local batches = {}
	local currentPayload = {}
	local currentKeys = {}

	for _, entry in ipairs(entries) do
		local payload = makePayloadFromEntry(entry, payloadMode)
		if payload then
			table.insert(currentPayload, payload)
			table.insert(currentKeys, entry.Key)
		end

		if #currentPayload >= batchSize then
			table.insert(batches, {
				Payload = currentPayload,
				Keys = currentKeys
			})
			currentPayload = {}
			currentKeys = {}
		end
	end

	if #currentPayload > 0 then
		table.insert(batches, {
			Payload = currentPayload,
			Keys = currentKeys
		})
	end

	return batches
end

local function getWaitSeconds(message)
	local seconds = tostring(message or ""):match("[Ww]ait%s+(%d+)s")
	return tonumber(seconds)
end

local function shouldFallbackBatchSize(message)
	local text = string.lower(tostring(message or ""))
	return string.find(text, "invalid items", 1, true) ~= nil
		or string.find(text, "up to", 1, true) ~= nil
		or string.find(text, "too many", 1, true) ~= nil
end

local function shouldTryPayloadMode(message)
	local text = string.lower(tostring(message or ""))
	if text == "" or text == "nil" then
		return true
	end

	if string.find(text, "wait", 1, true) ~= nil then
		return false
	end

	if string.find(text, "target", 1, true) ~= nil or string.find(text, "player", 1, true) ~= nil then
		return false
	end

	return true
end

local function hasMutation(fruit)
	local mutation = fruit and fruit.Mutation
	if mutation == nil then
		return false
	end

	local text = string.lower(trim(mutation))
	return text ~= "" and text ~= "normal" and text ~= "none"
end

local function getSellFruitRemote()
	local networking = ensureNetworking()
	return (networking and networking.NPCS and networking.NPCS.SellFruit)
		or findRemoteByNames({ "SellFruit" })
end

local function getMailboxSendBatchRemote()
	local networking = ensureNetworking()
	return (networking and networking.Mailbox and networking.Mailbox.SendBatch)
		or findRemoteByNames({ "SendBatch", "MailboxSendBatch" })
end

local function describeRemote(remote)
	if typeof(remote) == "Instance" then
		return remote.ClassName .. ":" .. remote:GetFullName()
	end

	return type(remote)
end

local function getMailboxLookupRemote()
	local networking = ensureNetworking()
	return (networking and networking.Mailbox and networking.Mailbox.LookupPlayer)
		or findRemoteByNames({ "LookupPlayer", "MailboxLookupPlayer" })
end

local function describeResult(result)
	if type(result) == "table" then
		local ok, encoded = pcall(function()
			return HttpService:JSONEncode(result)
		end)
		if ok then
			return encoded
		end

		return tostring(result.Reason or result.Message or result.Error or result.Success or "table")
	end

	return tostring(result)
end

local function sellFruit(fruit)
	local sellFruitRemote = getSellFruitRemote()
	if not sellFruitRemote then
		return false, "SellFruit remote not found"
	end

	local fruitId = fruit and (fruit.FruitId or (fruit.Instance and getFruitId(fruit.Instance)))
	if not fruitId then
		return false, "missing fruit Id"
	end

	local ok, result = pcall(function()
		local firedOk, firedResult, firedMessage = fireRemote(sellFruitRemote, tostring(fruitId))
		if not firedOk then
			error(firedResult or firedMessage or "SellFruit fire failed")
		end
		return firedResult, firedMessage
	end)

	if not ok then
		return false, tostring(result)
	end

	local estimatedValue = tonumber(fruit.Value) or 0
	if type(result) == "table" and tonumber(result.SellPrice) then
		estimatedValue = tonumber(result.SellPrice)
	end

	print(("[SendFruitMailboxOnly] SellFruit fired | %s | id=%s | result=%s"):format(
		tostring(fruit.Name),
		tostring(fruitId),
		describeResult(result)
	))

	return true, estimatedValue
end

local function sellMatchingFruits(label, predicate)
	if State.Selling then
		setStatus("Already selling fruits...", THEME.Warning)
		return
	end

	if not getSellFruitRemote() then
		setStatus("SellFruit remote not found", THEME.Error)
		return
	end

	State.Selling = true
	local fruits = scanFruits()
	local targets = {}

	for _, fruit in ipairs(fruits) do
		if predicate(fruit) then
			table.insert(targets, fruit)
		end
	end

	if #targets == 0 then
		State.Selling = false
		setStatus("No fruits matched: " .. label, THEME.Warning)
		deferRefresh()
		return
	end

	setStatus(("Selling %d fruit(s): %s..."):format(#targets, label), THEME.Active)

	local fired = 0
	local failed = 0
	local estimatedTotal = 0
	local lastError

	for _, fruit in ipairs(targets) do
		local ok, amountOrReason = sellFruit(fruit)
		if ok then
			fired += 1
			estimatedTotal += tonumber(amountOrReason) or 0
			State.Selected[fruit.Key] = nil
		else
			failed += 1
			lastError = amountOrReason
		end
		task.wait(0.08)
	end

	State.Selling = false
	deferRefresh(0.8)

	local status = ("Fired SellFruit %d/%d | Est: %s"):format(fired, #targets, formatNumber(estimatedTotal))
	if failed > 0 then
		status ..= " | Failed: " .. tostring(failed)
		if lastError then
			status ..= " (" .. tostring(lastError) .. ")"
		end
	end

	setStatus(status, failed > 0 and THEME.Warning or THEME.Success)
end

local function sellNoMutationFruits()
	sellMatchingFruits("no mutation", function(fruit)
		return not hasMutation(fruit)
	end)
end

local function sellBelowValue()
	local threshold = parseValueInput(UI.SellBelowBox and UI.SellBelowBox.Text or "")
	if not threshold or threshold <= 0 then
		setStatus("Enter sell value like 1M, 500K, or 1000000", THEME.Error)
		return
	end

	sellMatchingFruits("below " .. formatNumber(threshold), function(fruit)
		return (tonumber(fruit.Value) or 0) < threshold
	end)
end

local function lookupTarget(targetName)
	local lookupRemote = getMailboxLookupRemote()
	if lookupRemote then
		local ok, userId, resolvedName = fireRemote(lookupRemote, targetName)
		if ok and type(userId) == "number" and userId > 0 then
			return userId, resolvedName or targetName
		end
	end

	local userId
	local ok = pcall(function()
		userId = Players:GetUserIdFromNameAsync(targetName)
	end)

	if ok and userId then
		return userId, targetName
	end

	return nil, targetName
end

setStatus = function(text, color)
	State.LastStatus = text
	if isCurrent() and UI.Status then
		UI.Status.Text = text
		UI.Status.TextColor3 = color or THEME.Status
	end
end

local function clearRows()
	if not (UI.List and UI.List.Parent) then
		return
	end

	for _, child in ipairs(UI.List:GetChildren()) do
		if child:IsA("Frame") then
			child:Destroy()
		end
	end
	table.clear(State.Rows)
end

local function makeButton(parent, text, color)
	local button = create("TextButton", {
		BackgroundColor3 = color or THEME.Button,
		BorderSizePixel = 0,
		Text = text,
		TextColor3 = THEME.Text,
		TextSize = 16,
		Font = Enum.Font.GothamBold,
		AutoButtonColor = true
	}, parent)
	create("UICorner", { CornerRadius = UDim.new(0, 8) }, button)
	create("UIStroke", {
		Color = THEME.GlowSoft,
		Transparency = 0.35,
		Thickness = 1
	}, button)
	return button
end

local function styleInput(input)
	create("UICorner", { CornerRadius = UDim.new(0, 8) }, input)
	create("UIStroke", {
		Color = THEME.FieldStroke,
		Transparency = 0.42,
		Thickness = 1
	}, input)
	return input
end

local function getFruitDisplayParts(fruit)
	local title = tostring(fruit.Name or "Fruit")
	if fruit.Mutation then
		title ..= " [" .. tostring(fruit.Mutation) .. "]"
	end

	local weightText = fruit.Weight and (fruit.WeightText or formatWeight(fruit.Weight)) or "-"
	local valueText = formatNumber(fruit.Value)

	return title, weightText, valueText
end

local function getFruitFilterLabel(fruit)
	return string.lower(table.concat({
		tostring(fruit.Name or ""),
		tostring(fruit.Mutation or ""),
		tostring(fruit.Weight or ""),
		tostring(fruit.WeightText or ""),
		formatNumber(fruit.Value),
		tostring(fruit.ItemKey or "")
	}, " "))
end

local function fruitMatchesFilter(fruit, filter)
	return filter == "" or string.find(getFruitFilterLabel(fruit), filter, 1, true) ~= nil
end

refreshList = function()
	if not isCurrent() or not (UI.List and UI.List.Parent and UI.Search) then
		return
	end

	clearRows()
	local fruits = scanFruits()
	local filter = string.lower(trim(UI.Search.Text))
	local shown = 0
	local totalValue = 0
	local shownValue = 0
	local selectedTotal = 0
	local selectedShown = 0

	for _, fruit in ipairs(fruits) do
		totalValue += tonumber(fruit.Value) or 0
		if State.Selected[fruit.Key] then
			selectedTotal += 1
		end
	end

	for index, fruit in ipairs(fruits) do
		local title, weightText, valueText = getFruitDisplayParts(fruit)

		if fruitMatchesFilter(fruit, filter) then
			shown += 1
			shownValue += tonumber(fruit.Value) or 0
			local selected = State.Selected[fruit.Key] == true
			if selected then
				selectedShown += 1
			end
			local rowColor = selected and THEME.RowSelected or THEME.Row

			local row = create("Frame", {
				Size = UDim2.new(1, -8, 0, 64),
				BackgroundColor3 = rowColor,
				BorderSizePixel = 0,
				LayoutOrder = index
			}, UI.List)
			create("UICorner", { CornerRadius = UDim.new(0, 7) }, row)
			create("UIStroke", {
				Color = selected and THEME.Glow or THEME.RowStroke,
				Transparency = selected and 0.12 or 0.45,
				Thickness = selected and 2 or 1
			}, row)

			create("TextLabel", {
				BackgroundTransparency = 1,
				Position = UDim2.new(0, 8, 0, 4),
				Size = UDim2.new(1, -78, 0, 18),
				Text = title,
				TextColor3 = THEME.Text,
				TextSize = 12,
				Font = Enum.Font.GothamBold,
				TextXAlignment = Enum.TextXAlignment.Left,
				TextTruncate = Enum.TextTruncate.AtEnd
			}, row)

			create("TextLabel", {
				BackgroundTransparency = 1,
				Position = UDim2.new(0, 8, 0, 23),
				Size = UDim2.new(1, -78, 0, 20),
				Text = "Value: " .. valueText,
				TextColor3 = THEME.Glow,
				TextSize = 13,
				Font = Enum.Font.GothamBold,
				TextXAlignment = Enum.TextXAlignment.Left,
				TextTruncate = Enum.TextTruncate.AtEnd
			}, row)

			create("TextLabel", {
				BackgroundTransparency = 1,
				Position = UDim2.new(0, 8, 0, 45),
				Size = UDim2.new(1, -78, 0, 16),
				Text = "Weight: " .. tostring(weightText) .. " | " .. tostring(fruit.Container),
				TextColor3 = THEME.Muted,
				TextSize = 10,
				Font = Enum.Font.Gotham,
				TextXAlignment = Enum.TextXAlignment.Left,
				TextTruncate = Enum.TextTruncate.AtEnd
			}, row)

			local pickText = selected and "ON" or "OFF"
			local pickColor = selected and THEME.GlowStrong or THEME.ButtonDark

			local pick = makeButton(row, pickText, pickColor)
			pick.AnchorPoint = Vector2.new(1, 0.5)
			pick.Position = UDim2.new(1, -7, 0.5, 0)
			pick.Size = UDim2.new(0, 54, 0, 40)
			pick.TextSize = 11
			connect(pick.Activated, function()
				State.Selected[fruit.Key] = not State.Selected[fruit.Key] or nil
				refreshList()
			end)

			State.Rows[fruit.Key] = row
		end
	end

	local status = ("Fruits: %d | Selected: %d | Total: %s | Showing: %d"):format(#fruits, selectedTotal, formatNumber(totalValue), shown)
	if filter ~= "" then
		status ..= (" | Shown: %s | Selected shown: %d"):format(formatNumber(shownValue), selectedShown)
	end
	if UI.TotalValue then
		local totalText = "Total fruit sale value: " .. formatNumber(totalValue)
		if filter ~= "" then
			totalText ..= " | Showing: " .. formatNumber(shownValue)
		end
		UI.TotalValue.Text = totalText
	end
	setStatus(status, THEME.Status)
end

deferRefresh = function(delaySeconds)
	task.delay(delaySeconds or 0, function()
		if isCurrent() then
			refreshList()
		end
	end)
end

local function selectVisible(value)
	if not isCurrent() then
		return
	end

	local filter = string.lower(trim(UI.Search.Text))
	for _, fruit in ipairs(State.Fruits) do
		if fruitMatchesFilter(fruit, filter) then
			State.Selected[fruit.Key] = value and true or nil
		end
	end
	refreshList()
end

local function compareSelectionStates(a, b, target)
	local aDistance = math.abs(target - a.Sum)
	local bDistance = math.abs(target - b.Sum)

	if math.abs(aDistance - bDistance) > 0.5 then
		return aDistance < bDistance
	end

	local aUnder = a.Sum <= target
	local bUnder = b.Sum <= target
	if aUnder ~= bUnder then
		return aUnder
	end

	return a.Sum > b.Sum
end

local function findClosestFruitSelection(candidates, target)
	table.sort(candidates, function(a, b)
		return (tonumber(a.Value) or 0) > (tonumber(b.Value) or 0)
	end)

	local states = {
		{
			Sum = 0
		}
	}

	for _, fruit in ipairs(candidates) do
		local value = tonumber(fruit.Value) or 0
		if value > 0 then
			local nextStates = {}
			for _, state in ipairs(states) do
				table.insert(nextStates, state)
				table.insert(nextStates, {
					Sum = state.Sum + value,
					Parent = state,
					Key = fruit.Key
				})
			end

			table.sort(nextStates, function(a, b)
				return compareSelectionStates(a, b, target)
			end)

			local pruned = {}
			local seenBuckets = {}
			for _, state in ipairs(nextStates) do
				local bucket = math.floor(state.Sum + 0.5)
				if not seenBuckets[bucket] then
					seenBuckets[bucket] = true
					table.insert(pruned, state)
					if #pruned >= CLOSEST_SELECT_MAX_STATES then
						break
					end
				end
			end

			states = pruned
		end
	end

	table.sort(states, function(a, b)
		return compareSelectionStates(a, b, target)
	end)

	for _, state in ipairs(states) do
		if state.Key then
			return state
		end
	end

	return nil
end

local function selectClosestVisibleValue()
	if not isCurrent() then
		return
	end

	local target = parseValueInput(UI.TargetValueBox and UI.TargetValueBox.Text or "")
	if not target or target <= 0 then
		setStatus("Enter target value like 500M, 1B, or 250000000", THEME.Error)
		return
	end

	scanFruits()

	local filter = string.lower(trim(UI.Search.Text))
	local candidates = {}
	local visibleTotal = 0
	for _, fruit in ipairs(State.Fruits) do
		if fruitMatchesFilter(fruit, filter) then
			local value = tonumber(fruit.Value) or 0
			if value > 0 then
				visibleTotal += value
				table.insert(candidates, fruit)
			end
		end
	end

	if #candidates == 0 then
		setStatus("No visible fruits with value to auto select", THEME.Warning)
		return
	end

	local bestState = findClosestFruitSelection(candidates, target)
	if not bestState then
		setStatus("Could not calculate closest selection", THEME.Error)
		return
	end

	local selectedKeys = {}
	local selectedCount = 0
	local current = bestState
	while current and current.Key do
		selectedKeys[current.Key] = true
		selectedCount += 1
		current = current.Parent
	end

	for _, fruit in ipairs(State.Fruits) do
		State.Selected[fruit.Key] = nil
	end

	for key in pairs(selectedKeys) do
		State.Selected[key] = true
	end

	refreshList()

	local selectedValue = tonumber(bestState.Sum) or 0
	local difference = math.abs(target - selectedValue)
	setStatus(("Auto selected %d/%d visible | %s / %s | Diff: %s"):format(
		selectedCount,
		#candidates,
		formatNumber(selectedValue),
		formatNumber(target),
		formatNumber(difference)
	), selectedCount > 0 and THEME.Success or THEME.Warning)

	if target > visibleTotal then
		setStatus(("Selected all close options: %s / %s | Visible total: %s"):format(
			formatNumber(selectedValue),
			formatNumber(target),
			formatNumber(visibleTotal)
		), THEME.Warning)
	end
end

local function sendSelected()
	if State.Sending then
		setStatus("Already sending fruits...", THEME.Warning)
		return
	end

	local target = trim(UI.Target.Text)
	if target == "" then
		setStatus("Target username is empty", THEME.Error)
		return
	end

	local sendBatchRemote = getMailboxSendBatchRemote()
	if not sendBatchRemote then
		setStatus("Mailbox SendBatch not found", THEME.Error)
		return
	end

	scanFruits()
	local entries, totalSelected, skippedCount = getSelectedEntries()
	if #entries == 0 then
		setStatus("No selected fruits - click Select Visible first", THEME.Error)
		return
	end

	State.Sending = true
	UI.Send.Text = "Sending..."
	local targetUserId, resolvedName = lookupTarget(target)
	if not targetUserId then
		State.Sending = false
		UI.Send.Text = "Send Fruits"
		setStatus("Target not found: " .. target, THEME.Error)
		return
	end

	local sentCount = 0
	local failedMessage
	local batchSize = MAILBOX_MAX_ITEMS
	local payloadMode = State.PayloadMode or MAILBOX_PAYLOAD_MODES[1]
	local batches = makeBatchesFromEntries(entries, batchSize, payloadMode)
	local batchIndex = 1
	print(("[SendFruitMailboxOnly] send start | target=%s | remote=%s | selected=%d | payloadMode=%s"):format(
		tostring(resolvedName),
		describeRemote(sendBatchRemote),
		totalSelected,
		tostring(payloadMode)
	))

	while batchIndex <= #batches do
		if not isCurrent() then
			return
		end

		local batch = batches[batchIndex]
		setStatus(("Sending batch %d/%d (%d/%d fruit(s)) to %s..."):format(
			batchIndex,
			#batches,
			sentCount + #batch.Payload,
			totalSelected,
			resolvedName
		), THEME.Active)

		local ok
		local result
		local message
		local retryCount = 0

		repeat
			ok, result, message = fireRemote(sendBatchRemote, targetUserId, batch.Payload, UI.Note.Text)

			print(("[SendFruitMailboxOnly] SendBatch result | target=%s | mode=%s | batch=%d/%d | count=%d | ok=%s | result=%s | message=%s"):format(
				tostring(resolvedName),
				tostring(payloadMode),
				batchIndex,
				#batches,
				#batch.Payload,
				tostring(ok),
				describeResult(result),
				tostring(message)
			))

			local waitSeconds = getWaitSeconds(message)
			if ok and result then
				State.PayloadMode = payloadMode
				break
			elseif ok and waitSeconds and retryCount < MAILBOX_MAX_RETRIES then
				retryCount += 1
				setStatus(("Waiting %ds before retry %d/%d..."):format(waitSeconds, retryCount, MAILBOX_MAX_RETRIES), THEME.Warning)
				task.wait(waitSeconds + 0.3)
			else
				break
			end
		until false

		if ok and result then
			sentCount += #batch.Payload
			for _, key in ipairs(batch.Keys) do
				State.Selected[key] = nil
			end
			batchIndex += 1

			if batchIndex <= #batches then
				task.wait(MAILBOX_BATCH_DELAY)
			end
		elseif ok and batchIndex == 1 and shouldTryPayloadMode(message) then
			local modeWorked = false
			for _, nextMode in ipairs(makePayloadModes()) do
				if nextMode ~= payloadMode then
					payloadMode = nextMode
					batches = makeBatchesFromEntries(entries, batchSize, payloadMode)
					batch = batches[batchIndex]
					setStatus(("Retrying payload mode: %s..."):format(payloadMode), THEME.Warning)
					task.wait(0.45)

					ok, result, message = fireRemote(sendBatchRemote, targetUserId, batch.Payload, UI.Note.Text)
					print(("[SendFruitMailboxOnly] SendBatch retry | target=%s | mode=%s | batch=%d/%d | count=%d | ok=%s | result=%s | message=%s"):format(
						tostring(resolvedName),
						tostring(payloadMode),
						batchIndex,
						#batches,
						#batch.Payload,
						tostring(ok),
						describeResult(result),
						tostring(message)
					))

					if ok and result then
						State.PayloadMode = payloadMode
						sentCount += #batch.Payload
						for _, key in ipairs(batch.Keys) do
							State.Selected[key] = nil
						end
						batchIndex += 1
						modeWorked = true
						if batchIndex <= #batches then
							task.wait(MAILBOX_BATCH_DELAY)
						end
						break
					end
				end
			end

			if not modeWorked then
				failedMessage = tostring(message or "Server rejected every payload mode")
				State.LastSendError = failedMessage
				break
			end
		elseif ok and batchSize > MAILBOX_FALLBACK_ITEMS and shouldFallbackBatchSize(message) then
			batchSize = MAILBOX_FALLBACK_ITEMS
			batches = makeBatchesFromEntries(entries, batchSize, payloadMode)
			batchIndex = 1
			sentCount = 0
			failedMessage = nil
			setStatus(("Server rejected 100 at once; retrying %d per gift..."):format(batchSize), THEME.Warning)
			task.wait(MAILBOX_BATCH_DELAY)
		else
			failedMessage = ok and tostring(message or "Server rejected") or tostring(result)
			State.LastSendError = failedMessage
			break
		end
	end

	State.Sending = false
	UI.Send.Text = "Send Fruits"

	if failedMessage then
		setStatus(("Sent %d/%d then failed: %s"):format(sentCount, totalSelected, failedMessage), THEME.Error)
		deferRefresh(0.5)
	elseif skippedCount > 0 then
		setStatus(("Sent %d/%d fruit(s) to %s | Skipped: %d"):format(sentCount, totalSelected, resolvedName, skippedCount), THEME.Warning)
		deferRefresh(0.5)
	else
		local status = ("Sent all %d fruit(s) to %s"):format(sentCount, resolvedName)
		setStatus(status, THEME.Success)
		deferRefresh(0.5)
	end
end

local function buildUi()
	local gui = create("ScreenGui", {
		Name = "SendFruitMailboxOnly",
		ResetOnSpawn = false,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	}, getParentGui())
	State.Gui = gui

	local main = create("Frame", {
		AnchorPoint = Vector2.new(0, 0),
		Position = UDim2.new(0, 8, 0, 8),
		Size = UDim2.new(1, -16, 1, -16),
		BackgroundColor3 = THEME.Black,
		BorderSizePixel = 0
	}, gui)
	create("UICorner", { CornerRadius = UDim.new(0, 12) }, main)
	create("UIStroke", {
		Color = THEME.Glow,
		Thickness = 2,
		Transparency = 0.08
	}, main)

	local header = create("Frame", {
		Size = UDim2.new(1, 0, 0, 50),
		BackgroundColor3 = THEME.PanelAlt,
		BorderSizePixel = 0
	}, main)
	create("UICorner", { CornerRadius = UDim.new(0, 12) }, header)

	create("TextLabel", {
		BackgroundTransparency = 1,
		Position = UDim2.new(0, 14, 0, 0),
		Size = UDim2.new(1, -74, 1, 0),
		Text = "Fruit Sender Mobile",
		TextColor3 = THEME.Glow,
		TextSize = 20,
		Font = Enum.Font.GothamBold,
		TextXAlignment = Enum.TextXAlignment.Left
	}, header)

	local close = makeButton(header, "X", THEME.Danger)
	close.AnchorPoint = Vector2.new(1, 0.5)
	close.Position = UDim2.new(1, -8, 0.5, 0)
	close.Size = UDim2.new(0, 42, 0, 36)
	close.TextSize = 17
	connect(close.Activated, function()
		destroyState()
	end)

	create("TextLabel", {
		BackgroundTransparency = 1,
		Position = UDim2.new(0, 14, 0, 58),
		Size = UDim2.new(1, -44, 0, 22),
		Text = "Receiver username",
		TextColor3 = THEME.Muted,
		TextSize = 14,
		Font = Enum.Font.GothamMedium,
		TextXAlignment = Enum.TextXAlignment.Left
	}, main)

	UI.Target = create("TextBox", {
		Position = UDim2.new(0, 14, 0, 80),
		Size = UDim2.new(1, -28, 0, 40),
		BackgroundColor3 = THEME.Field,
		BorderSizePixel = 0,
		Text = DEFAULT_TARGET,
		PlaceholderText = "Type receiver username here",
		TextColor3 = THEME.Text,
		PlaceholderColor3 = THEME.Muted,
		TextSize = 17,
		Font = Enum.Font.Gotham,
		ClearTextOnFocus = false
	}, main)
	styleInput(UI.Target)

	create("TextLabel", {
		BackgroundTransparency = 1,
		Position = UDim2.new(0, 14, 0, 126),
		Size = UDim2.new(1, -28, 0, 22),
		Text = "Mailbox note",
		TextColor3 = THEME.Muted,
		TextSize = 14,
		Font = Enum.Font.GothamMedium,
		TextXAlignment = Enum.TextXAlignment.Left
	}, main)

	UI.Note = create("TextBox", {
		Position = UDim2.new(0, 14, 0, 148),
		Size = UDim2.new(1, -28, 0, 40),
		BackgroundColor3 = THEME.Field,
		BorderSizePixel = 0,
		Text = DEFAULT_NOTE,
		PlaceholderText = "Note",
		TextColor3 = THEME.Text,
		PlaceholderColor3 = THEME.Muted,
		TextSize = 17,
		Font = Enum.Font.Gotham,
		ClearTextOnFocus = false
	}, main)
	styleInput(UI.Note)

	create("TextLabel", {
		BackgroundTransparency = 1,
		Position = UDim2.new(0, 14, 0, 194),
		Size = UDim2.new(1, -28, 0, 22),
		Text = "Fruit search",
		TextColor3 = THEME.Muted,
		TextSize = 14,
		Font = Enum.Font.GothamMedium,
		TextXAlignment = Enum.TextXAlignment.Left
	}, main)

	UI.TotalValue = create("TextLabel", {
		BackgroundTransparency = 1,
		Position = UDim2.new(0, 14, 0, 216),
		Size = UDim2.new(1, -28, 0, 22),
		Text = "Total fruit sale value: 0",
		TextColor3 = THEME.Glow,
		TextSize = 15,
		Font = Enum.Font.GothamBold,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextTruncate = Enum.TextTruncate.AtEnd
	}, main)

	UI.Search = create("TextBox", {
		Position = UDim2.new(0, 14, 0, 240),
		Size = UDim2.new(1, -28, 0, 38),
		BackgroundColor3 = THEME.Field,
		BorderSizePixel = 0,
		Text = "",
		PlaceholderText = "Search fruit name/mutation",
		TextColor3 = THEME.Text,
		PlaceholderColor3 = THEME.Muted,
		TextSize = 16,
		Font = Enum.Font.Gotham,
		ClearTextOnFocus = false
	}, main)
	styleInput(UI.Search)

	UI.SellNoMutation = makeButton(main, "Sell No Mutation", THEME.ButtonDark)
	UI.SellNoMutation.Position = UDim2.new(0, 14, 0, 288)
	UI.SellNoMutation.Size = UDim2.new(0.5, -18, 0, 40)
	UI.SellNoMutation.TextSize = 13

	UI.SellBelowBox = create("TextBox", {
		Position = UDim2.new(0.5, 4, 0, 288),
		Size = UDim2.new(0.25, -8, 0, 40),
		BackgroundColor3 = THEME.Field,
		BorderSizePixel = 0,
		Text = "",
		PlaceholderText = "Sell below",
		TextColor3 = THEME.Text,
		PlaceholderColor3 = THEME.Muted,
		TextSize = 14,
		Font = Enum.Font.Gotham,
		ClearTextOnFocus = false
	}, main)
	styleInput(UI.SellBelowBox)

	UI.SellBelow = makeButton(main, "Sell Below", THEME.Button)
	UI.SellBelow.Position = UDim2.new(0.75, 6, 0, 288)
	UI.SellBelow.Size = UDim2.new(0.25, -20, 0, 40)
	UI.SellBelow.TextSize = 13

	UI.TargetValueBox = create("TextBox", {
		Position = UDim2.new(0, 14, 0, 338),
		Size = UDim2.new(0.38, -14, 0, 40),
		BackgroundColor3 = THEME.Field,
		BorderSizePixel = 0,
		Text = "",
		PlaceholderText = "Target value",
		TextColor3 = THEME.Text,
		PlaceholderColor3 = THEME.Muted,
		TextSize = 14,
		Font = Enum.Font.Gotham,
		ClearTextOnFocus = false
	}, main)
	styleInput(UI.TargetValueBox)

	UI.SelectClosest = makeButton(main, "Select Closest", THEME.Button)
	UI.SelectClosest.Position = UDim2.new(0.38, 4, 0, 338)
	UI.SelectClosest.Size = UDim2.new(0.62, -18, 0, 40)
	UI.SelectClosest.TextSize = 13

	local selectAll = makeButton(main, "Select Visible", THEME.GlowSoft)
	selectAll.Position = UDim2.new(0, 14, 0, 388)
	selectAll.Size = UDim2.new(0.5, -18, 0, 40)
	selectAll.TextSize = 14

	local clearAll = makeButton(main, "Clear", THEME.ButtonDark)
	clearAll.Position = UDim2.new(0.5, 4, 0, 388)
	clearAll.Size = UDim2.new(0.5, -18, 0, 40)
	clearAll.TextSize = 14

	UI.List = create("ScrollingFrame", {
		Position = UDim2.new(0, 14, 0, 438),
		Size = UDim2.new(1, -28, 1, -558),
		BackgroundColor3 = THEME.Panel,
		BorderSizePixel = 0,
		ScrollBarThickness = 8,
		ScrollBarImageColor3 = THEME.Glow,
		AutomaticCanvasSize = Enum.AutomaticSize.Y,
		CanvasSize = UDim2.new()
	}, main)
	create("UICorner", { CornerRadius = UDim.new(0, 8) }, UI.List)
	create("UIStroke", {
		Color = THEME.GlowSoft,
		Transparency = 0.35,
		Thickness = 1
	}, UI.List)
	create("UIPadding", {
		PaddingLeft = UDim.new(0, 8),
		PaddingRight = UDim.new(0, 8),
		PaddingTop = UDim.new(0, 8),
		PaddingBottom = UDim.new(0, 8)
	}, UI.List)
	create("UIListLayout", {
		Padding = UDim.new(0, 8),
		SortOrder = Enum.SortOrder.LayoutOrder
	}, UI.List)

	UI.Status = create("TextLabel", {
		AnchorPoint = Vector2.new(0, 1),
		Position = UDim2.new(0, 14, 1, -82),
		Size = UDim2.new(1, -28, 0, 28),
		BackgroundTransparency = 1,
		Text = "Ready - enter receiver username above",
		TextColor3 = THEME.Status,
		TextSize = 13,
		Font = Enum.Font.GothamMedium,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextTruncate = Enum.TextTruncate.AtEnd
	}, main)

	UI.Send = makeButton(main, "Send Fruits", THEME.GlowSoft)
	UI.Send.AnchorPoint = Vector2.new(0, 1)
	UI.Send.Position = UDim2.new(0, 14, 1, -14)
	UI.Send.Size = UDim2.new(1, -28, 0, 50)
	UI.Send.TextSize = 18

	connect(UI.Search:GetPropertyChangedSignal("Text"), refreshList)
	connect(selectAll.Activated, function()
		selectVisible(true)
	end)
	connect(clearAll.Activated, function()
		selectVisible(false)
	end)
	connect(UI.SelectClosest.Activated, selectClosestVisibleValue)
	connect(UI.SellNoMutation.Activated, sellNoMutationFruits)
	connect(UI.SellBelow.Activated, sellBelowValue)
	connect(UI.Send.Activated, sendSelected)

	local dragging = false
	local dragStart
	local startPosition
	local dragInput

	connect(header.InputBegan, function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			dragging = true
			dragStart = input.Position
			startPosition = main.Position
			connect(input.Changed, function()
				if input.UserInputState == Enum.UserInputState.End then
					dragging = false
				end
			end)
		end
	end)

	connect(header.InputChanged, function(input)
		if input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch then
			dragInput = input
		end
	end)

	connect(UserInputService.InputChanged, function(input)
		if dragging and input == dragInput then
			local delta = input.Position - dragStart
			main.Position = UDim2.new(
				startPosition.X.Scale,
				startPosition.X.Offset + delta.X,
				startPosition.Y.Scale,
				startPosition.Y.Offset + delta.Y
			)
		end
	end)
end

buildUi = function()
	local gui = create("ScreenGui", {
		Name = "SendFruitMailboxOnly",
		ResetOnSpawn = false,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	}, getParentGui())
	State.Gui = gui

	local main = create("Frame", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.new(0.5, 0, 0.5, 0),
		Size = UDim2.new(0.68, 0, 0.74, 0),
		BackgroundColor3 = THEME.Black,
		BorderSizePixel = 0
	}, gui)
	create("UIScale", { Scale = MOBILE_UI_SCALE }, main)
	create("UICorner", { CornerRadius = UDim.new(0, 10) }, main)
	create("UIStroke", {
		Color = THEME.Glow,
		Thickness = 2,
		Transparency = 0.08
	}, main)

	local header = create("Frame", {
		Size = UDim2.new(1, 0, 0, 36),
		BackgroundColor3 = THEME.PanelAlt,
		BorderSizePixel = 0
	}, main)
	create("UICorner", { CornerRadius = UDim.new(0, 10) }, header)

	create("TextLabel", {
		BackgroundTransparency = 1,
		Position = UDim2.new(0, 12, 0, 0),
		Size = UDim2.new(1, -66, 1, 0),
		Text = "Fruit Sender Mobile",
		TextColor3 = THEME.Glow,
		TextSize = 15,
		Font = Enum.Font.GothamBold,
		TextXAlignment = Enum.TextXAlignment.Left
	}, header)

	local close = makeButton(header, "X", THEME.Danger)
	close.AnchorPoint = Vector2.new(1, 0.5)
	close.Position = UDim2.new(1, -5, 0.5, 0)
	close.Size = UDim2.new(0, 30, 0, 26)
	close.TextSize = 13
	connect(close.Activated, function()
		destroyState()
	end)

	local controls = create("ScrollingFrame", {
		Position = UDim2.new(0, 6, 0, 42),
		Size = UDim2.new(0.4, -8, 1, -112),
		BackgroundColor3 = THEME.Panel,
		BorderSizePixel = 0,
		ScrollBarThickness = 5,
		ScrollBarImageColor3 = THEME.Glow,
		AutomaticCanvasSize = Enum.AutomaticSize.Y,
		CanvasSize = UDim2.new()
	}, main)
	create("UICorner", { CornerRadius = UDim.new(0, 8) }, controls)
	create("UIStroke", { Color = THEME.GlowSoft, Transparency = 0.35, Thickness = 1 }, controls)
	create("UIPadding", {
		PaddingLeft = UDim.new(0, 8),
		PaddingRight = UDim.new(0, 8),
		PaddingTop = UDim.new(0, 6),
		PaddingBottom = UDim.new(0, 6)
	}, controls)
	create("UIListLayout", {
		Padding = UDim.new(0, 5),
		SortOrder = Enum.SortOrder.LayoutOrder
	}, controls)

	local order = 0
	local function nextOrder(object)
		order += 1
		object.LayoutOrder = order
		return object
	end

	local function mobileLabel(text)
		return nextOrder(create("TextLabel", {
			BackgroundTransparency = 1,
			Size = UDim2.new(1, 0, 0, 14),
			Text = text,
			TextColor3 = THEME.Muted,
			TextSize = 10,
			Font = Enum.Font.GothamMedium,
			TextXAlignment = Enum.TextXAlignment.Left
		}, controls))
	end

	local function mobileTextBox(text, placeholder)
		local box = nextOrder(create("TextBox", {
			Size = UDim2.new(1, 0, 0, 30),
			BackgroundColor3 = THEME.Field,
			BorderSizePixel = 0,
			Text = text or "",
			PlaceholderText = placeholder or "",
			TextColor3 = THEME.Text,
			PlaceholderColor3 = THEME.Muted,
			TextSize = 12,
			Font = Enum.Font.Gotham,
			ClearTextOnFocus = false
		}, controls))
		styleInput(box)
		return box
	end

	local function mobileRow(height)
		return nextOrder(create("Frame", {
			Size = UDim2.new(1, 0, 0, height),
			BackgroundTransparency = 1,
			BorderSizePixel = 0
		}, controls))
	end

	mobileLabel("Receiver")
	UI.Target = mobileTextBox(DEFAULT_TARGET, "Username")
	mobileLabel("Note")
	UI.Note = mobileTextBox(DEFAULT_NOTE, "Note")
	mobileLabel("Search")
	UI.TotalValue = nextOrder(create("TextLabel", {
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 0, 16),
		Text = "Total fruit sale value: 0",
		TextColor3 = THEME.Glow,
		TextSize = 10,
		Font = Enum.Font.GothamBold,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextTruncate = Enum.TextTruncate.AtEnd
	}, controls))
	UI.Search = mobileTextBox("", "Fruit/mutation")

	UI.SellNoMutation = makeButton(controls, "Sell No Mutation", THEME.ButtonDark)
	nextOrder(UI.SellNoMutation)
	UI.SellNoMutation.Size = UDim2.new(1, 0, 0, 30)
	UI.SellNoMutation.TextSize = 10

	local sellRow = mobileRow(30)
	UI.SellBelowBox = create("TextBox", {
		Position = UDim2.new(0, 0, 0, 0),
		Size = UDim2.new(0.44, -4, 1, 0),
		BackgroundColor3 = THEME.Field,
		BorderSizePixel = 0,
		Text = "",
		PlaceholderText = "Sell below",
		TextColor3 = THEME.Text,
		PlaceholderColor3 = THEME.Muted,
		TextSize = 10,
		Font = Enum.Font.Gotham,
		ClearTextOnFocus = false
	}, sellRow)
	styleInput(UI.SellBelowBox)

	UI.SellBelow = makeButton(sellRow, "Sell", THEME.Button)
	UI.SellBelow.Position = UDim2.new(0.44, 4, 0, 0)
	UI.SellBelow.Size = UDim2.new(0.56, -4, 1, 0)
	UI.SellBelow.TextSize = 10

	local closestRow = mobileRow(30)
	UI.TargetValueBox = create("TextBox", {
		Position = UDim2.new(0, 0, 0, 0),
		Size = UDim2.new(0.44, -4, 1, 0),
		BackgroundColor3 = THEME.Field,
		BorderSizePixel = 0,
		Text = "",
		PlaceholderText = "Target",
		TextColor3 = THEME.Text,
		PlaceholderColor3 = THEME.Muted,
		TextSize = 10,
		Font = Enum.Font.Gotham,
		ClearTextOnFocus = false
	}, closestRow)
	styleInput(UI.TargetValueBox)

	UI.SelectClosest = makeButton(closestRow, "Closest", THEME.Button)
	UI.SelectClosest.Position = UDim2.new(0.44, 4, 0, 0)
	UI.SelectClosest.Size = UDim2.new(0.56, -4, 1, 0)
	UI.SelectClosest.TextSize = 10

	local selectRow = mobileRow(32)
	local selectAll = makeButton(selectRow, "Select Visible", THEME.GlowSoft)
	selectAll.Position = UDim2.new(0, 0, 0, 0)
	selectAll.Size = UDim2.new(0.5, -4, 1, 0)
	selectAll.TextSize = 10

	local clearAll = makeButton(selectRow, "Clear", THEME.ButtonDark)
	clearAll.Position = UDim2.new(0.5, 4, 0, 0)
	clearAll.Size = UDim2.new(0.5, -4, 1, 0)
	clearAll.TextSize = 10

	UI.List = create("ScrollingFrame", {
		Position = UDim2.new(0.4, 2, 0, 42),
		Size = UDim2.new(0.6, -8, 1, -112),
		BackgroundColor3 = THEME.Panel,
		BorderSizePixel = 0,
		ScrollBarThickness = 7,
		ScrollBarImageColor3 = THEME.Glow,
		AutomaticCanvasSize = Enum.AutomaticSize.Y,
		CanvasSize = UDim2.new()
	}, main)
	create("UICorner", { CornerRadius = UDim.new(0, 8) }, UI.List)
	create("UIStroke", { Color = THEME.GlowSoft, Transparency = 0.35, Thickness = 1 }, UI.List)
	create("UIPadding", {
		PaddingLeft = UDim.new(0, 6),
		PaddingRight = UDim.new(0, 6),
		PaddingTop = UDim.new(0, 6),
		PaddingBottom = UDim.new(0, 6)
	}, UI.List)
	create("UIListLayout", {
		Padding = UDim.new(0, 6),
		SortOrder = Enum.SortOrder.LayoutOrder
	}, UI.List)

	UI.Status = create("TextLabel", {
		AnchorPoint = Vector2.new(0, 1),
		Position = UDim2.new(0, 6, 1, -46),
		Size = UDim2.new(1, -12, 0, 16),
		BackgroundTransparency = 1,
		Text = "Ready - enter receiver username",
		TextColor3 = THEME.Status,
		TextSize = 10,
		Font = Enum.Font.GothamMedium,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextTruncate = Enum.TextTruncate.AtEnd
	}, main)

	UI.Send = makeButton(main, "Send Fruits", THEME.GlowSoft)
	UI.Send.AnchorPoint = Vector2.new(0, 1)
	UI.Send.Position = UDim2.new(0, 6, 1, -6)
	UI.Send.Size = UDim2.new(1, -12, 0, 34)
	UI.Send.TextSize = 14

	connect(UI.Search:GetPropertyChangedSignal("Text"), refreshList)
	connect(selectAll.Activated, function()
		selectVisible(true)
	end)
	connect(clearAll.Activated, function()
		selectVisible(false)
	end)
	connect(UI.SelectClosest.Activated, selectClosestVisibleValue)
	connect(UI.SellNoMutation.Activated, sellNoMutationFruits)
	connect(UI.SellBelow.Activated, sellBelowValue)
	connect(UI.Send.Activated, sendSelected)
end

buildUi()
refreshList()

task.spawn(function()
	local backpack = LocalPlayer and (LocalPlayer:FindFirstChild("Backpack") or LocalPlayer:WaitForChild("Backpack", 15))
	if not isCurrent() or not backpack then
		return
	end

	connect(backpack.ChildAdded, function()
		deferRefresh()
	end)
	connect(backpack.ChildRemoved, function()
		deferRefresh()
	end)
	deferRefresh()
end)

connect(LocalPlayer.CharacterAdded, function(character)
	connect(character.ChildAdded, function()
		deferRefresh()
	end)
	connect(character.ChildRemoved, function()
		deferRefresh()
	end)
	deferRefresh()
end)

if LocalPlayer.Character then
	connect(LocalPlayer.Character.ChildAdded, function()
		deferRefresh()
	end)
	connect(LocalPlayer.Character.ChildRemoved, function()
		deferRefresh()
	end)
end
