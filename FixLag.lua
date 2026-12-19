if getgenv().fixLagShutdown then
    pcall(getgenv().fixLagShutdown)
end
local shuttingDown = false
local runtime = { optimizeCPU = false, scanBudget = 0.002 }
local activeSessions = setmetatable({}, { __mode = "k" })
local function weakKeys()
    return setmetatable({}, { __mode = "k" })
end

local lighting = game:GetService("Lighting")
local workspace = game:GetService("Workspace")
local terrain = workspace.Terrain
local players = game:GetService("Players")
local httpService = game:GetService("HttpService")

local rootFolderName = "Techified's Scripts"
local scriptFolderName = rootFolderName .. "/FixLag"
local settingsFileName = scriptFolderName .. "/FixLag.cfg.json"
local legacySettingsFileName = "FixLag_TSB_settings.json"
local settingsSaveDelay = 0.5

local basePartByClass = {}
local originalValues = weakKeys()
local claimsByOwner = {}
local smokeVerdicts = setmetatable({}, { __mode = "k" })

local vm = {}
local featureDefinitions = {
    { id = "optimizeCPU", label = "Optimize CPU", description = "Batches new objects and limits scan work per frame", default = false },
    { id = "cleanMemory", label = "Clean Up Memory", description = "Periodically cleans unused script caches and connections", default = false },
    { id = "vfx", label = "Optimize VFX", description = "Hides particles, trails and lights" },
    { id = "hideSkills", label = "Hide Others' Skills", description = "Hides effects of other players" },
    { id = "terrain", label = "Destroy Terrain & Water", description = "Clears terrain and water" },
    { id = "debris", label = "Destroy Debris", description = "Hides thrown debris" },
    { id = "decor", label = "Destroy Decorations", description = "Hides trees and map props" },
    { id = "sky", label = "Gray Sky", description = "Replaces the sky with a plain one" },
    { id = "atmosphere", label = "Custom Atmosphere", description = "Flat light, no fog, no shadows" },
    { id = "fpsUncap", label = "FPS UnCap", description = "No FPS cap, lowest quality level" },
    { id = "noTextures", label = "No Textures", description = "Plain materials, no decals" },
    { id = "garouColor", label = "Set Garou Color", description = "Recolors your trails and particles" },
}

local settingsData = { features = {}, values = {} }
local settingsSavePending = false

local function loadSettings()
    local ok, decoded = pcall(function()
        if not isfolder(rootFolderName) then makefolder(rootFolderName) end
        if not isfolder(scriptFolderName) then makefolder(scriptFolderName) end
        local sourceFileName = settingsFileName
        if not isfile(sourceFileName) then
            if isfile(legacySettingsFileName) then
                sourceFileName = legacySettingsFileName
            end
        end
        if not isfile(sourceFileName) then return nil end
        local decodedSettings = httpService:JSONDecode(readfile(sourceFileName))
        if type(decodedSettings) ~= "table" then return nil end
        if sourceFileName ~= settingsFileName then
            writefile(settingsFileName, httpService:JSONEncode(decodedSettings))
        end
        if isfile(legacySettingsFileName) then delfile(legacySettingsFileName) end
        return decodedSettings
    end)
    if ok and type(decoded) == "table" then
        settingsData = decoded
    end
    if type(settingsData.features) ~= "table" then
        settingsData.features = {}
    end
    if type(settingsData.values) ~= "table" then
        settingsData.values = {}
    end
end

local function writeSettings()
    pcall(function()
        if not isfolder(rootFolderName) then makefolder(rootFolderName) end
        if not isfolder(scriptFolderName) then makefolder(scriptFolderName) end
        writefile(settingsFileName, httpService:JSONEncode(settingsData))
    end)
end

local function scheduleSettingsSave()
    if shuttingDown or settingsSavePending then
        return
    end

    settingsSavePending = true
    task.delay(settingsSaveDelay, function()
        settingsSavePending = false
        if not shuttingDown then writeSettings() end
    end)
end

local garouDefaultColor = Color3.fromRGB(56, 189, 248)
local garouState = { color = garouDefaultColor }

local function colorToList(color)
    return {
        math.floor(color.R * 255 + 0.5),
        math.floor(color.G * 255 + 0.5),
        math.floor(color.B * 255 + 0.5),
    }
end

local function listToColor(list)
    return Color3.fromRGB(list[1], list[2], list[3])
end

loadSettings()
garouState.color = listToColor(settingsData.garouColor or colorToList(garouDefaultColor))
if type(settingsData.garouTransparency) == "number" then
    garouState.transparency = math.clamp(settingsData.garouTransparency, 0, 1)
end

local function getProperty(instance, property)
    return instance[property]
end

local function setProperty(instance, property, value)
    instance[property] = value
end

local function valuesMatch(current, target)
    local kind = typeof(current)
    if kind ~= typeof(target) then
        return false
    end

    if kind == "number" then
        return math.abs(current - target) <= math.max(1e-4, math.abs(target) * 1e-6)
    end

    if kind == "NumberRange" then
        return valuesMatch(current.Min, target.Min) and valuesMatch(current.Max, target.Max)
    end

    if kind == "NumberSequence" or kind == "ColorSequence" then
        local currentPoints = current.Keypoints
        local targetPoints = target.Keypoints
        if #currentPoints ~= #targetPoints then
            return false
        end
        for index = 1, #currentPoints do
            local a = currentPoints[index]
            local b = targetPoints[index]
            if not valuesMatch(a.Time, b.Time) or not valuesMatch(a.Value, b.Value) then
                return false
            end
            if kind == "NumberSequence" and not valuesMatch(a.Envelope, b.Envelope) then
                return false
            end
        end
        return true
    end

    return current == target
end

local function createThrottle()
    local deadline = os.clock() + runtime.scanBudget
    return function()
        if os.clock() >= deadline then
            task.wait()
            deadline = os.clock() + runtime.scanBudget
        end
    end
end

local function isPart(instance, className)
    className = className or instance.ClassName
    if className == "Terrain" then
        return false
    end

    local result = basePartByClass[className]
    if result == nil then
        result = instance:IsA("BasePart")
        basePartByClass[className] = result
    end
    return result
end

local function mergeProperties(existing, added)
    if existing == nil or existing == added then
        return added
    end

    local merged = {}
    for property, value in pairs(existing) do
        merged[property] = value
    end
    for property, value in pairs(added) do
        merged[property] = value
    end
    return merged
end

local function findRemainingClaim(instance, property)
    local winner, target
    for owner, claims in pairs(claimsByOwner) do
        local properties = claims[instance]
        if properties and properties[property] ~= nil then
            if not winner or owner.priority > winner.priority
                or (owner.priority == winner.priority and owner.order > winner.order) then
                winner, target = owner, properties[property]
            end
        end
    end
    return target
end

local function splitPath(path)
    local segments = {}
    for segment in string.gmatch(path, "[^%.]+") do
        segments[#segments + 1] = segment
    end
    return segments
end

local overrideStore = {}

function overrideStore.claim(owner, instance, properties)
    local claims = claimsByOwner[owner]
    if not claims then
        claims = weakKeys()
        claimsByOwner[owner] = claims
    end
    claims[instance] = mergeProperties(claims[instance], properties)
    for property in pairs(properties) do
        local value = findRemainingClaim(instance, property)
        local readable, current = pcall(getProperty, instance, property)
        if readable and not valuesMatch(current, value) then
            local saved = originalValues[instance]
            if not saved then
                saved = {}
                originalValues[instance] = saved
            end
            if saved[property] == nil then saved[property] = current end
            pcall(setProperty, instance, property, value)
        end
    end
end

function overrideStore.releaseProperty(owner, instance, property)
    local claims = claimsByOwner[owner]
    local properties = claims and claims[instance]
    if properties and properties[property] ~= nil then
        local remaining = {}
        for name, value in pairs(properties) do
            if name ~= property then
                remaining[name] = value
            end
        end
        claims[instance] = next(remaining) and remaining or nil
    end

    local target = findRemainingClaim(instance, property)
    local saved = originalValues[instance]
    if target == nil and saved and saved[property] ~= nil then
        target = saved[property]
        saved[property] = nil
    end
    if target ~= nil then
        pcall(setProperty, instance, property, target)
    end
    if saved and not next(saved) then originalValues[instance] = nil end
end

function overrideStore.release(owner)
    local claims = claimsByOwner[owner]
    claimsByOwner[owner] = nil
    if not claims then
        return
    end

    local throttle = createThrottle()
    for instance, properties in pairs(claims) do
        local saved = originalValues[instance]
        for property in pairs(properties) do
            local target = findRemainingClaim(instance, property)
            if target == nil and saved and saved[property] ~= nil then
                target = saved[property]
                saved[property] = nil
            end
            if target ~= nil then
                pcall(setProperty, instance, property, target)
            end
        end
        if saved and not next(saved) then originalValues[instance] = nil end
        throttle()
    end
end

local workspaceScanner = {
    entries = {},
    queue = {},
    connection = nil,
    running = false,
}

local function dispatchNow(instance)
    local className = instance.ClassName
    for _, entry in ipairs(workspaceScanner.entries) do
        if entry.session.active then
            pcall(entry.handler, instance, className)
        end
    end
end

local pendingAdded = weakKeys()
local pendingWorker = false
local function dispatchAdded(instance)
    if not runtime.optimizeCPU then
        dispatchNow(instance)
        return
    end
    pendingAdded[instance] = true
    if pendingWorker then return end
    pendingWorker = true
    task.defer(function()
        local throttle = createThrottle()
        while not shuttingDown do
            local item = next(pendingAdded)
            if not item then break end
            pendingAdded[item] = nil
            if item:IsDescendantOf(workspace) then dispatchNow(item) end
            throttle()
        end
        table.clear(pendingAdded)
        pendingWorker = false
    end)
end

local function scanBatch(batch)
    local throttle = createThrottle()
    local stack = { workspace }

    while #stack > 0 do
        local node = table.remove(stack)
        for _, child in ipairs(node:GetChildren()) do
            local className = child.ClassName
            local anyActive = false
            for _, entry in ipairs(batch) do
                if entry.session.active then
                    anyActive = true
                    pcall(entry.handler, child, className)
                end
            end

            if not anyActive then
                return
            end
            stack[#stack + 1] = child
            throttle()
        end
    end
end

local function runQueuedScans()
    while #workspaceScanner.queue > 0 do
        local batch = workspaceScanner.queue
        workspaceScanner.queue = {}

        local ok, err = pcall(scanBatch, batch)
        if not ok then
            warn("[FixLag] workspace scan failed: " .. tostring(err))
        end
    end
    workspaceScanner.running = false
end

function workspaceScanner.remove(entry)
    local entries = workspaceScanner.entries
    for index = 1, #entries do
        if entries[index] == entry then
            table.remove(entries, index)
            break
        end
    end

    if #entries == 0 and workspaceScanner.connection then
        workspaceScanner.connection:Disconnect()
        workspaceScanner.connection = nil
    end
end

function workspaceScanner.add(session, handler)
    local entry = { session = session, handler = handler }
    workspaceScanner.entries[#workspaceScanner.entries + 1] = entry
    workspaceScanner.queue[#workspaceScanner.queue + 1] = entry

    if not workspaceScanner.connection then
        workspaceScanner.connection = workspace.DescendantAdded:Connect(dispatchAdded)
    end

    session:onClose(function()
        workspaceScanner.remove(entry)
    end)

    if not workspaceScanner.running then
        workspaceScanner.running = true
        task.defer(runQueuedScans)
    end
end

local sessionSequence = 0
local sessionClass = {}
sessionClass.__index = sessionClass

function sessionClass.new()
    sessionSequence = sessionSequence + 1
    local session = setmetatable({
        order = sessionSequence,
        priority = 0,
        active = true,
        connections = {},
        closeCallbacks = {},
        lockedTargets = {},
        lockConnections = {},
        lockCount = 0,
    }, sessionClass)
    activeSessions[session] = true
    return session
end

function sessionClass:connect(signal, handler)
    if self.active then
        self.connections[#self.connections + 1] = signal:Connect(handler)
    end
end

function sessionClass:onClose(callback)
    if self.active then
        self.closeCallbacks[#self.closeCallbacks + 1] = callback
    else
        pcall(callback)
    end
end

function sessionClass:override(instance, properties)
    if self.active then
        overrideStore.claim(self, instance, properties)
    end
end

function sessionClass:watchWorkspace(handler)
    if self.active then
        workspaceScanner.add(self, handler)
    end
end

local function isWatching(session, instance, property)
    local connections = session.lockConnections[instance]
    return connections ~= nil and connections[property] ~= nil
end

local function watchProperty(session, instance, property, targets)
    local ok, signal = pcall(instance.GetPropertyChangedSignal, instance, property)
    if not ok then
        return
    end

    local reapplyPending = false
    local connection = signal:Connect(function()
        if not session.active then return end
        local target = findRemainingClaim(instance, property)
        if target == nil or reapplyPending or valuesMatch(instance[property], target) then
            return
        end

        reapplyPending = true
        task.defer(function()
            reapplyPending = false
            local current = findRemainingClaim(instance, property)
            if session.active and current ~= nil then
                pcall(setProperty, instance, property, current)
            end
        end)
    end)

    local connections = session.lockConnections[instance]
    if not connections then
        connections = {}
        session.lockConnections[instance] = connections
    end
    connections[property] = connection
end

function sessionClass:disconnectLock(instance)
    local connections = self.lockConnections[instance]
    if not connections then
        return
    end

    self.lockConnections[instance] = nil
    for _, connection in pairs(connections) do
        connection:Disconnect()
    end
end

function sessionClass:pruneLocks()
    for instance in pairs(self.lockedTargets) do
        if instance.Parent == nil then
            self.lockedTargets[instance] = nil
            self:disconnectLock(instance)
        end
    end
end

function sessionClass:lock(instance, properties)
    if not self.active then
        return
    end

    overrideStore.claim(self, instance, properties)

    local targets = self.lockedTargets[instance]
    if not targets then
        self.lockCount = self.lockCount + 1
        if self.lockCount >= 2000 then
            self.lockCount = 0
            self:pruneLocks()
        end
        targets = {}
        self.lockedTargets[instance] = targets
    end

    for property, value in pairs(properties) do
        targets[property] = value
        if not isWatching(self, instance, property) then
            watchProperty(self, instance, property, targets)
        end
    end
end

function sessionClass:unlockProperty(instance, property)
    local targets = self.lockedTargets[instance]
    if not targets or targets[property] == nil then
        return
    end

    targets[property] = nil
    local connections = self.lockConnections[instance]
    local connection = connections and connections[property]
    if connection then
        connection:Disconnect()
        connections[property] = nil
    end
    overrideStore.releaseProperty(self, instance, property)
end

function sessionClass:close()
    if not self.active then
        return
    end
    self.active = false

    for _, connection in ipairs(self.connections) do
        connection:Disconnect()
    end
    for instance in pairs(self.lockConnections) do
        self:disconnectLock(instance)
    end
    for _, callback in ipairs(self.closeCallbacks) do
        pcall(callback)
    end

    overrideStore.release(self)
    table.clear(self.connections)
    table.clear(self.closeCallbacks)
    table.clear(self.lockedTargets)
    table.clear(self.lockConnections)
    activeSessions[self] = nil
end

local featureClass = {}
featureClass.__index = featureClass

function featureClass.new(definition)
    return setmetatable({
        id = definition.id,
        label = definition.label,
        description = definition.description,
        default = definition.default ~= false,
        start = definition.start,
        enabled = false,
    }, featureClass)
end

function featureClass:enable()
    if self.enabled then
        return
    end
    self.enabled = true

    local session = sessionClass.new()
    self.session = session
    session.priority = self.id == "garouColor" and 10 or 0

    task.spawn(function()
        if not session.active then return end
        local ok, err = pcall(self.start, session)
        if not ok then
            if self.session == session then
                self.enabled = false
                session:close()
            end
            warn("[FixLag] feature '" .. tostring(self.label) .. "' failed: " .. tostring(err))
        end
    end)
end

function featureClass:disable()
    if not self.enabled then
        return
    end
    self.enabled = false
    local session = self.session
    self.session = nil
    if session then session:close() end
end

function featureClass:setEnabled(enabled)
    self.desired = enabled
    if self.switching then
        return
    end

    self.switching = true
    repeat
        local wanted = self.desired
        local ok, err = pcall(function()
            if wanted then
                self:enable()
            else
                self:disable()
            end
        end)
        if not ok then
            warn("[FixLag] toggle '" .. tostring(self.label) .. "' failed: " .. tostring(err))
        end
    until self.desired == wanted
    self.switching = false
end

local function forEachDescendant(session, root, handler)
    local throttle = createThrottle()
    local stack = { root }

    while #stack > 0 do
        local node = table.remove(stack)
        for _, child in ipairs(node:GetChildren()) do
            if not session.active then
                return
            end
            handler(child)
            stack[#stack + 1] = child
            throttle()
        end
    end
end

local vfxOverrides = {
    ParticleEmitter = {
        Enabled = false,
        Rate = 0,
        Lifetime = NumberRange.new(0, 0),
        Size = NumberSequence.new(0),
        Transparency = NumberSequence.new(1),
    },
    Smoke = { Enabled = false, Opacity = 0 },
    Trail = { Enabled = false, Transparency = NumberSequence.new(1) },
    Beam = { Enabled = false, Transparency = NumberSequence.new(1), Width0 = 0, Width1 = 0 },
    Explosion = { Visible = false },
    ForceField = { Visible = false },
    Fire = { Enabled = false },
    Sparkles = { Enabled = false },
    PointLight = { Enabled = false },
    SpotLight = { Enabled = false },
    SurfaceLight = { Enabled = false },
    BloomEffect = { Enabled = false },
    BlurEffect = { Enabled = false },
    ColorCorrectionEffect = { Enabled = false },
    DepthOfFieldEffect = { Enabled = false },
    SunRaysEffect = { Enabled = false },
}

local function suppressEffect(session, instance, className, shouldLock, overrides)
    local classOverrides = (overrides or vfxOverrides)[className]
    if not classOverrides then
        return false
    end

    if shouldLock then
        session:lock(instance, classOverrides)
    else
        session:override(instance, classOverrides)
    end

    if className == "ParticleEmitter" then
        pcall(instance.Clear, instance)
    end
    return true
end

local function suppressUnder(session, root, overrides, shouldLock)
    local function suppress(instance)
        suppressEffect(session, instance, instance.ClassName, shouldLock, overrides)
    end

    session:connect(root.DescendantAdded, suppress)
    forEachDescendant(session, root, suppress)
end

local decorationClasses = {
    Decal = { Transparency = 1 },
    Texture = { Transparency = 1 },
    SpecialMesh = { Scale = Vector3.new(0, 0, 0) },
    SurfaceGui = { Enabled = false },
    BillboardGui = { Enabled = false },
}

local ghostProperties = {
    CastShadow = false,
    CanCollide = false,
    Transparency = 1,
    LocalTransparencyModifier = 1,
}

local function ghostInstance(session, instance)
    local className = instance.ClassName
    if suppressEffect(session, instance, className, false) then
        return
    end

    if isPart(instance, className) then
        session:override(instance, ghostProperties)
        return
    end

    local decoration = decorationClasses[className]
    if decoration then
        session:override(instance, decoration)
    end
end

local function watchPath(session, segments, onFound)
    local function descend(parent, index)
        local name = segments[index]
        local isLast = index == #segments

        local function consider(child)
            if not session.active then return end
            if name ~= "*" and child.Name ~= name then
                return
            end

            if isLast then
                task.defer(function()
                    if session.active and child.Parent == parent then onFound(child) end
                end)
            else
                descend(child, index + 1)
            end
        end

        session:connect(parent.ChildAdded, consider)
        for _, child in ipairs(parent:GetChildren()) do
            consider(child)
        end
    end

    descend(workspace, 1)
end

local function runRule(session, rule)
    local segments = splitPath(rule.path)
    if #segments == 0 then
        return
    end

    local handledTargets = weakKeys()

    local function applyTo(instance)
        if session.active then
            pcall(ghostInstance, session, instance)
        end
    end

    local function applyToSubtree(root)
        applyTo(root)
        forEachDescendant(session, root, applyTo)
    end

    local function onTarget(target)
        if not session.active then return end
        if handledTargets[target] then
            return
        end
        if rule.except and rule.except[target.Name] then
            return
        end
        handledTargets[target] = true

        session:connect(target.DescendantAdded, applyTo)
        if rule.children then
            for _, child in ipairs(target:GetChildren()) do
                applyToSubtree(child)
            end
        else
            applyToSubtree(target)
        end
    end

    watchPath(session, segments, onTarget)
end

local function createRuleStarter(rules)
    return function(session)
        for _, rule in ipairs(rules) do
            pcall(runRule, session, rule)
        end
    end
end

local function getQualityLevel()
    return settings().Rendering.QualityLevel
end

local function setQualityLevel(level)
    settings().Rendering.QualityLevel = level
end

local smokeKeywords = { "smoke", "dust", "cloud", "puff", "steam" }
local smokeAncestorDepth = 3
local smokeMaxSaturation = 0.15
local smokeMaxLightEmission = 0.2
local smokeClasses = { ParticleEmitter = true, Trail = true, Beam = true }
local garouEffectClasses = { Trail = true, ParticleEmitter = true }

local function getLocalCharacter()
    local localPlayer = players.LocalPlayer
    return localPlayer and localPlayer.Character
end

local function nameHasSmoke(instance)
    local name = string.lower(instance.Name)
    for _, keyword in ipairs(smokeKeywords) do
        if string.find(name, keyword, 1, true) then
            return true
        end
    end
    return false
end

local function colorSequenceIsGray(sequence)
    for _, keypoint in ipairs(sequence.Keypoints) do
        local _, saturation = keypoint.Value:ToHSV()
        if saturation > smokeMaxSaturation then
            return false
        end
    end
    return true
end

local function emitterLooksLikeSmoke(emitter)
    local ok, lightEmission, color = pcall(function()
        return emitter.LightEmission, emitter.Color
    end)
    if not ok then
        return false
    end
    return lightEmission <= smokeMaxLightEmission and colorSequenceIsGray(color)
end

local function computeSmokeVerdict(instance, className)
    local localCharacter = getLocalCharacter()

    local node = instance
    for _ = 0, smokeAncestorDepth do
        if node == nil or node == workspace or node == localCharacter then
            break
        end
        if nameHasSmoke(node) then
            return true
        end
        node = node.Parent
    end

    if className == "ParticleEmitter" and localCharacter ~= nil and instance:IsDescendantOf(localCharacter) then
        return emitterLooksLikeSmoke(instance)
    end
    return false
end

local function isSmokeEffect(instance, className)
    className = className or instance.ClassName
    if className == "Smoke" then
        return true
    end
    if not smokeClasses[className] then
        return false
    end

    local verdict = smokeVerdicts[instance]
    if verdict == nil then
        verdict = computeSmokeVerdict(instance, className)
        smokeVerdicts[instance] = verdict
    end
    return verdict
end

local function isGarouEffect(instance, className)
    if not garouEffectClasses[className] then
        return false
    end

    local character = getLocalCharacter()
    return character ~= nil and instance:IsDescendantOf(character)
end

vm.vfx = function(session)
    local function suppress(instance, className)
        className = className or instance.ClassName
        if not vfxOverrides[className] then
            return
        end

        local isSmoke = isSmokeEffect(instance, className)
        if not isSmoke and isGarouEffect(instance, className) then
            return
        end
        suppressEffect(session, instance, className, isSmoke)
    end

    local localCharacter = getLocalCharacter()
    if localCharacter then
        for _, descendant in ipairs(localCharacter:GetDescendants()) do
            suppress(descendant)
        end
    end

    session:watchWorkspace(suppress)
    suppressUnder(session, lighting, vfxOverrides, true)
end

local terrainSnapshotMaxCells = 64 * 1024 * 1024

local function hideTerrainDecoration(session)
    local previousDecoration = gethiddenproperty(terrain, "Decoration")

    local applied = pcall(sethiddenproperty, terrain, "Decoration", false)
    if applied and previousDecoration ~= nil then
        session:onClose(function()
            pcall(sethiddenproperty, terrain, "Decoration", previousDecoration)
        end)
    end
end

local function hideTerrainVoxels(session)
    if not session.active then
        return
    end

    local extentsOk, extents = pcall(function()
        return terrain.MaxExtents
    end)
    if not extentsOk or typeof(extents) ~= "Region3int16" then
        return
    end

    local low = extents.Min
    local high = extents.Max
    local cells = (high.X - low.X) * (high.Y - low.Y) * (high.Z - low.Z)
    if cells <= 0 or cells > terrainSnapshotMaxCells then
        return
    end

    local copied, snapshot = pcall(terrain.CopyRegion, terrain, extents)
    if not copied or snapshot == nil then
        return
    end

    if not pcall(terrain.Clear, terrain) then
        return
    end

    session:onClose(function()
        pcall(terrain.PasteRegion, terrain, snapshot, low, true)
    end)
end

vm.terrain = function(session)
    session:override(terrain, {
        WaterWaveSize = 0,
        WaterWaveSpeed = 0,
        WaterReflectance = 0,
        WaterTransparency = 1,
    })
    hideTerrainDecoration(session)
    task.defer(hideTerrainVoxels, session)
end

vm.debris = createRuleStarter({
    { path = "Thrown", children = true },
})

vm.decor = createRuleStarter({
    { path = "Map.Trees" },
    { path = "Map.Halloween.*", except = { Circus = true, TSBHalloween16 = true } },
})

local skyOverrides = {
    Clouds = { Enabled = false },
    Sky = {
        SkyboxBk = "rbxassetid://92959017845968",
        SkyboxFt = "rbxassetid://129304841254693",
        SkyboxLf = "rbxassetid://129249062260004",
        SkyboxRt = "rbxassetid://117319232583147",
        SkyboxUp = "rbxassetid://121193772599100",
        SkyboxDn = "rbxassetid://115022734343595",
        SunAngularSize = 0,
        SunTextureId = "",
        MoonAngularSize = 0,
        MoonTextureId = "",
    },
}

vm.sky = function(session)
    suppressUnder(session, lighting, skyOverrides, true)
    suppressUnder(session, terrain, skyOverrides, false)

    if not lighting:FindFirstChildOfClass("Sky") then
        local sky = Instance.new("Sky")
        sky.Name = "customSky"
        sky.Parent = lighting
        session:onClose(function()
            sky:Destroy()
        end)
    end
end

vm.atmosphere = function(session)
    session:lock(lighting, {
        ClockTime = 12,
        GlobalShadows = false,
        Brightness = 0.8,
        OutdoorAmbient = Color3.fromRGB(120, 120, 120),
        Ambient = Color3.fromRGB(120, 120, 120),
        ExposureCompensation = -0.2,
        EnvironmentDiffuseScale = 0,
        EnvironmentSpecularScale = 0,
        FogStart = 9e9,
        FogEnd = 9e9,
        ColorShift_Top = Color3.new(0, 0, 0),
        ColorShift_Bottom = Color3.new(0, 0, 0),
    })
    suppressUnder(session, lighting, { Atmosphere = { Density = 0, Haze = 0, Glare = 0 } }, true)
end

vm.fpsUncap = function(session)
    local previousCap = getfpscap()
    setfpscap(9999)
    session:onClose(function()
        setfpscap(previousCap)
    end)

    local hasQualityLevel, previousLevel = pcall(getQualityLevel)
    if hasQualityLevel then
        pcall(setQualityLevel, Enum.QualityLevel.Level01)
        session:onClose(function()
            pcall(setQualityLevel, previousLevel)
        end)
    end
end

local textureOverrides = {
    Decal = { Transparency = 1 },
    Texture = { Transparency = 1 },
    SurfaceAppearance = { ColorMap = "", NormalMap = "", MetalnessMap = "", RoughnessMap = "" },
    MeshPart = { TextureID = "" },
    SpecialMesh = { TextureId = "" },
}

local plainMaterial = Enum.Material.SmoothPlastic
local skyNameDepth = 3
local skyMinSize = 2048

local function isSkyObject(instance)
    local node = instance
    for _ = 0, skyNameDepth do
        if node == nil or node == workspace then
            break
        end
        if string.find(string.lower(node.Name), "sky", 1, true) then
            return true
        end
        node = node.Parent
    end

    local part = instance
    if not isPart(part) then
        part = instance.Parent
    end
    if part ~= nil and isPart(part) then
        local size = part.Size
        return math.max(size.X, size.Y, size.Z) >= skyMinSize
    end
    return false
end

vm.noTextures = function(session)
    local function strip(instance, className)
        if not session.active then return end
        className = className or instance.ClassName
        local overrides = textureOverrides[className]
        local part = isPart(instance, className)
        if (not overrides and not part) or isSkyObject(instance) then return end
        if overrides then session:override(instance, overrides) end
        if part then session:override(instance, { Material = plainMaterial }) end
    end
    session:watchWorkspace(strip)
end

vm.garouColor = function(session)
    local localPlayer = players.LocalPlayer

    if not localPlayer then return end

    local function colorEffect(instance)
        if not session.active then return end
        local className = instance.ClassName
        if not garouEffectClasses[className] or isSmokeEffect(instance, className) then
            return
        end

        local properties = { Color = ColorSequence.new(garouState.color) }
        if garouState.transparency ~= nil then
            properties.Transparency = NumberSequence.new(garouState.transparency)
        else
            session:unlockProperty(instance, "Transparency")
        end
        session:lock(instance, properties)
    end

    local function hookCharacter(character)
        if not session.active then return end
        session:connect(character.DescendantAdded, colorEffect)
        forEachDescendant(session, character, colorEffect)
    end

    local refreshing = false
    local rerun = false

    local function refresh()
        if refreshing then
            rerun = true
            return
        end

        refreshing = true
        task.spawn(function()
            repeat
                rerun = false
                local character = localPlayer.Character
                if character then
                    forEachDescendant(session, character, colorEffect)
                end
            until not rerun or not session.active
            refreshing = false
        end)
    end

    garouState.refresh = refresh
    session:onClose(function()
        if garouState.refresh == refresh then
            garouState.refresh = nil
        end
    end)

    if localPlayer.Character then
        task.spawn(hookCharacter, localPlayer.Character)
    end
    session:connect(localPlayer.CharacterAdded, hookCharacter)
end

local standardPartNames = {
    Head = true,
    Torso = true,
    HumanoidRootPart = true,
    ["Left Arm"] = true,
    ["Right Arm"] = true,
    ["Left Leg"] = true,
    ["Right Leg"] = true,
    UpperTorso = true,
    LowerTorso = true,
    LeftUpperArm = true,
    LeftLowerArm = true,
    LeftHand = true,
    RightUpperArm = true,
    RightLowerArm = true,
    RightHand = true,
    LeftUpperLeg = true,
    LeftLowerLeg = true,
    LeftFoot = true,
    RightUpperLeg = true,
    RightLowerLeg = true,
    RightFoot = true,
}

local effectPartProperties = {
    CastShadow = false,
    Transparency = 1,
    LocalTransparencyModifier = 1,
}

local skillOverrides = { Highlight = { Enabled = false } }
for className, properties in pairs(vfxOverrides) do
    skillOverrides[className] = properties
end

local function isEffectPart(part, character)
    if part.Parent == character and standardPartNames[part.Name] then
        return false
    end
    if part:FindFirstAncestorWhichIsA("Accoutrement") or part:FindFirstAncestorWhichIsA("BackpackItem") then
        return false
    end
    return true
end

local function hideSkillInstance(session, instance, character)
    local className = instance.ClassName
    if suppressEffect(session, instance, className, false, skillOverrides) then
        return
    end

    if isPart(instance, className) then
        if isEffectPart(instance, character) then
            session:override(instance, effectPartProperties)
        end
        return
    end

    local decoration = decorationClasses[className]
    local parent = instance.Parent
    if decoration and parent and isPart(parent) and isEffectPart(parent, character) then
        session:override(instance, decoration)
    end
end

vm.hideSkills = function(session)
    local localPlayer = players.LocalPlayer

    local function hookCharacter(character)
        local function hide(instance)
            pcall(hideSkillInstance, session, instance, character)
        end

        session:connect(character.DescendantAdded, hide)
        forEachDescendant(session, character, hide)
    end

    local function hookPlayer(player)
        if player == localPlayer then
            return
        end

        session:connect(player.CharacterAdded, hookCharacter)
        if player.Character then
            task.spawn(hookCharacter, player.Character)
        end
    end

    session:connect(players.PlayerAdded, hookPlayer)
    for _, player in ipairs(players:GetPlayers()) do
        hookPlayer(player)
    end
end

local cleanupRunning = false
local function cleanUpMemory()
    if cleanupRunning then return false end
    cleanupRunning = true
    local ok, err = pcall(function()
        local throttle = createThrottle()
        table.clear(basePartByClass)
        table.clear(smokeVerdicts)
        for session in pairs(activeSessions) do
            session:pruneLocks()
            local connections = session.connections
            for index = #connections, 1, -1 do
                if not connections[index].Connected then table.remove(connections, index) end
                throttle()
            end
            throttle()
        end
        for instance, saved in pairs(originalValues) do
            if not next(saved) then originalValues[instance] = nil end
            throttle()
        end
        for _, claims in pairs(claimsByOwner) do
            for instance, properties in pairs(claims) do
                if not next(properties) then claims[instance] = nil end
                throttle()
            end
        end
    end)
    cleanupRunning = false
    if not ok then warn("[FixLag] cleanup failed: " .. tostring(err)) end
    return ok
end

vm.optimizeCPU = function(session)
    runtime.optimizeCPU = true
    runtime.scanBudget = 0.001
    session:onClose(function()
        runtime.optimizeCPU = false
        runtime.scanBudget = 0.002
    end)
end

vm.cleanMemory = function(session)
    local function tickCleanup()
        if not session.active or shuttingDown then return end
        cleanUpMemory()
        if session.active then task.delay(30, tickCleanup) end
    end
    task.defer(tickCleanup)
end

local function loadGui()
    local ok, err = pcall(function()
        
        local players = game:GetService("Players")
        local userInputService = game:GetService("UserInputService")
        local tweenService = game:GetService("TweenService")
        local runService = game:GetService("RunService")
        local coreGui = game:GetService("CoreGui")
        
        local localPlayer = players.LocalPlayer
        while not localPlayer do
        	task.wait()
        	localPlayer = players.LocalPlayer
        end
        
        local core = getgenv().fixLagCore
        if not core then
        	warn("[FixLag] core is not loaded - run the core script first")
        	return
        end
        
        if core.destroyGui then
        	pcall(core.destroyGui)
        end
        
        local theme = {
        	Font = Enum.Font.GothamMedium,
        	FontBold = Enum.Font.GothamBold,
        	WindowTransparency = 0.04,
        	SidebarTransparency = 0.08,
        	RowTransparency = 0.96,
        	StrokeTransparency = 0.84,
        	GlassTop     = Color3.fromRGB(30, 30, 30),
        	GlassBottom  = Color3.fromRGB(30, 30, 30),
        	SidebarColor = Color3.fromRGB(23, 23, 23),
        	RowColor     = Color3.fromRGB(255, 255, 255),
        	StrokeColor  = Color3.fromRGB(255, 255, 255),
        	Text         = Color3.fromRGB(232, 232, 232),
        	TextMuted    = Color3.fromRGB(150, 150, 150),
        	Accent       = Color3.fromRGB(168, 168, 168),
        	OnAccent     = Color3.fromRGB(24, 24, 24),
        	Danger       = Color3.fromRGB(240, 110, 110),
        	OnDanger     = Color3.fromRGB(58, 14, 20),
        	Warn         = Color3.fromRGB(255, 205, 70),
        	SwitchOff    = Color3.fromRGB(65, 65, 65),
        	Corner = 5,
        	RowCorner = 3,
        	ToggleKey = Enum.KeyCode.RightShift,
        	SwipeEdgeWidth = 32,
        	SwipeDistance = 64,
        	StatsInterval = 0.5,
        	WindowMaxWidth = 480,
        	WindowMaxHeight = 340,
        	StickWidth = 4,
        	Author = "Techinified",
        }
        
        local confirmText = "Are you sure you want to delete the script?"
        local confirmHint = "Press again to confirm."
        local confirmTimeout = 2
        local toastShown = UDim2.new(0.5, 0, 1, -24)
        local toastHidden = UDim2.new(0.5, 0, 1, 90)
        
        local speedRange = {Min = 1, Max = 200, Default = 16}
        local jumpRange = {Min = 1, Max = 200, Default = 50}
        
        local paletteWidth = 232
        local paletteHeight = 354
        local paletteSwatches = {
        	Color3.fromRGB(255, 70, 70),
        	Color3.fromRGB(255, 150, 40),
        	Color3.fromRGB(255, 220, 60),
        	Color3.fromRGB(64, 196, 120),
        	Color3.fromRGB(56, 189, 248),
        	Color3.fromRGB(90, 110, 255),
        	Color3.fromRGB(170, 90, 255),
        	Color3.fromRGB(255, 255, 255),
        }
        
        local introTween = TweenInfo.new(0.14, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
        local windowShowTween = TweenInfo.new(0.18, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
        local windowHideTween = TweenInfo.new(0.14, Enum.EasingStyle.Quad, Enum.EasingDirection.In)
        local paletteShowTween = TweenInfo.new(0.18, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
        local paletteHideTween = TweenInfo.new(0.14, Enum.EasingStyle.Quad, Enum.EasingDirection.In)
        local seedScale = 0.97
        
        local glassUi = {}
        local page = {}
        page.__index = page
        
        local function create(className, properties, children)
        	local instance = Instance.new(className)
        	local parent = properties.Parent
        	for name, value in pairs(properties) do
        		if name ~= "Parent" then
        			instance[name] = value
        		end
        	end
        	for _, child in ipairs(children or {}) do
        		child.Parent = instance
        	end
        	if parent then
        		instance.Parent = parent
        	end
        	return instance
        end
        
        local function corner(scale, offset)
        	return create("UICorner", {CornerRadius = UDim.new(scale, offset)})
        end
        
        local function stroke(transparency)
        	return create("UIStroke", {
        		Color = theme.StrokeColor,
        		Transparency = transparency or theme.StrokeTransparency,
        		Thickness = 1,
        		ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
        	})
        end
        
        local function glassGradient()
        	return create("UIGradient", {Color = ColorSequence.new(theme.GlassTop, theme.GlassBottom), Rotation = 60})
        end
        
        local function label(properties)
        	local merged = {
        		BackgroundTransparency = 1,
        		Font = theme.Font,
        		TextSize = 14,
        		TextColor3 = theme.Text,
        		TextXAlignment = Enum.TextXAlignment.Left,
        	}
        	for name, value in pairs(properties) do
        		merged[name] = value
        	end
        	return create("TextLabel", merged)
        end
        
        local function animate(instance, goal, animated)
        	if animated then
        		tweenService:Create(instance, TweenInfo.new(0.15, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), goal):Play()
        	else
        		for name, value in pairs(goal) do
        			instance[name] = value
        		end
        	end
        end
        
        local function snapshotStrokes(root)
        	local list = {}
        	for _, descendant in ipairs(root:GetDescendants()) do
        		if descendant:IsA("UIStroke") then
        			table.insert(list, {Stroke = descendant, Transparency = descendant.Transparency})
        		end
        	end
        	return list
        end
        
        local function fadeStrokes(list, progress)
        	local fade = math.clamp((progress - 0.55) / 0.45, 0, 1)
        	for _, entry in ipairs(list) do
        		entry.Stroke.Transparency = 1 - (1 - entry.Transparency) * fade
        	end
        end
        
        local function createAnimator(apply)
        	local value = Instance.new("NumberValue")
        	local connection = value.Changed:Connect(apply)
        	local tween
        	local animator = {}
        
        	function animator.Get()
        		return value.Value
        	end
        
        	function animator.Set(progress)
        		if tween then
        			tween:Cancel()
        			tween = nil
        		end
        		value.Value = progress
        		apply(progress)
        	end
        
        	function animator.To(goal, info, onDone)
        		if tween then
        			tween:Cancel()
        		end
        		local current = tweenService:Create(value, info, {Value = goal})
        		tween = current
        		current.Completed:Connect(function(state)
        			if tween == current then
        				tween = nil
        			end
        			if state == Enum.PlaybackState.Completed and onDone then
        				onDone()
        			end
        		end)
        		current:Play()
        	end
        
        	function animator.Destroy()
        		if tween then
        			tween:Cancel()
        		end
        		connection:Disconnect()
        		value:Destroy()
        	end
        
        	return animator
        end
        
        local function toHex(color)
        	return string.format(
        		"#%02X%02X%02X",
        		math.floor(color.R * 255 + 0.5),
        		math.floor(color.G * 255 + 0.5),
        		math.floor(color.B * 255 + 0.5)
        	)
        end
        
        local function isPress(input)
        	return input.UserInputType == Enum.UserInputType.MouseButton1
        		or input.UserInputType == Enum.UserInputType.Touch
        end
        
        local function isSamePointer(input, active)
        	return input == active
        		or (active.UserInputType == Enum.UserInputType.MouseButton1
        			and input.UserInputType == Enum.UserInputType.MouseButton1)
        end
        
        local function snapToStep(raw, min, max, step, decimals)
        	local clamped = math.clamp(raw, min, max)
        	local snapped = min + math.floor((clamped - min) / step + 0.5) * step
        	local rounded = tonumber(string.format("%." .. decimals .. "f", snapped))
        	return math.clamp(rounded, min, max)
        end
        
        local function mountGui(gui)
            gui.Parent = gethui()
        end
        
        local function makeDraggable(handle, target, track)
        	local active, startPointer, startPosition
        	local travelled = 0
        
        	track(handle.InputBegan:Connect(function(input)
        		if not isPress(input) then
        			return
        		end
        		active = input
        		startPointer = input.Position
        		startPosition = target.Position
        		travelled = 0
        	end))
        
        	track(userInputService.InputChanged:Connect(function(input)
        		if not active then
        			return
        		end
        		if input ~= active and input.UserInputType ~= Enum.UserInputType.MouseMovement then
        			return
        		end
        		local delta = input.Position - startPointer
        		travelled = math.max(travelled, delta.Magnitude)
        		target.Position = UDim2.new(
        			startPosition.X.Scale, startPosition.X.Offset + delta.X,
        			startPosition.Y.Scale, startPosition.Y.Offset + delta.Y
        		)
        	end))
        
        	track(userInputService.InputEnded:Connect(function(input)
        		if active and isSamePointer(input, active) then
        			active = nil
        		end
        	end))
        
        	return function()
        		return travelled > 6
        	end
        end
        
        local function createMoreButton(row, onActivated, track)
        	local dots = {}
        	local active = false
        	local hovered = false
        
        	local button = create("TextButton", {
        		Size = UDim2.fromOffset(28, 32),
        		Position = UDim2.new(1, -82, 0.5, -16),
        		BackgroundTransparency = 1,
        		AutoButtonColor = false,
        		Text = "",
        		Parent = row,
        	})
        	for index = 1, 3 do
        		dots[index] = create("Frame", {
        			Size = UDim2.fromOffset(4, 4),
        			Position = UDim2.new(0.5, -2, 0.5, -2 + (index - 2) * 7),
        			BackgroundColor3 = theme.TextMuted,
        			BorderSizePixel = 0,
        			Parent = button,
        		}, {corner(0, 3)})
        	end
        
        	local function paint()
        		local color = theme.TextMuted
        		if active then
        			color = theme.Accent
        		elseif hovered then
        			color = theme.Text
        		end
        		for _, dot in ipairs(dots) do
        			animate(dot, {BackgroundColor3 = color}, true)
        		end
        	end
        
        	track(button.MouseEnter:Connect(function()
        		hovered = true
        		paint()
        	end))
        	track(button.MouseLeave:Connect(function()
        		hovered = false
        		paint()
        	end))
        	track(button.Activated:Connect(function()
        		task.spawn(onActivated, button)
        	end))
        
        	return {
        		Button = button,
        		SetActive = function(state)
        			active = state
        			paint()
        		end,
        	}
        end
        
        local function buildToggle(row, options, track)
        	local callback = options.Callback or function() end
        	local state = options.Default == true
        	local hasMore = options.OnMore ~= nil
        
        	local textWidth = hasMore and -98 or -64
        	local description = options.Description
        
        	label({
        		Size = UDim2.new(1, textWidth, 0, description and 22 or 40),
        		Position = UDim2.fromOffset(12, description and 6 or 0),
        		Text = options.Name,
        		TextTruncate = Enum.TextTruncate.AtEnd,
        		Parent = row,
        	})
        	if description then
        		label({
        			Size = UDim2.new(1, textWidth, 0, 14),
        			Position = UDim2.fromOffset(12, 28),
        			Text = description,
        			TextSize = 11,
        			TextColor3 = theme.TextMuted,
        			TextTruncate = Enum.TextTruncate.AtEnd,
        			Parent = row,
        		})
        	end
        	local switch = create("Frame", {
        		Size = UDim2.fromOffset(38, 20),
        		Position = UDim2.new(1, -50, 0.5, -10),
        		BackgroundColor3 = theme.SwitchOff,
        		BorderSizePixel = 0,
        		Parent = row,
        	}, {corner(0, 3)})
        	local knob = create("Frame", {
        		Size = UDim2.fromOffset(14, 14),
        		Position = UDim2.fromOffset(3, 3),
        		BackgroundColor3 = Color3.new(1, 1, 1),
        		BorderSizePixel = 0,
        		Parent = switch,
        	}, {corner(0, 3)})
        	local hit = create("TextButton", {Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, Text = "", Parent = row})
        
        	local function render(animated)
        		animate(switch, {BackgroundColor3 = state and theme.Accent or theme.SwitchOff}, animated)
        		animate(knob, {Position = state and UDim2.fromOffset(21, 3) or UDim2.fromOffset(3, 3)}, animated)
        	end
        	render(false)
        
        	local control = {}
        	function control:Get()
        		return state
        	end
        	function control:Set(value)
        		state = value == true
        		render(true)
        		task.spawn(callback, state)
        	end
        	track(hit.Activated:Connect(function()
        		control:Set(not state)
        	end))
        
        	if hasMore then
        		control.More = createMoreButton(row, options.OnMore, track)
        	end
        	return control
        end
        
        local function newRow(page, height)
        	page.Order = page.Order + 1
        	return create("Frame", {
        		Size = UDim2.new(1, 0, 0, height),
        		BackgroundColor3 = theme.RowColor,
        		BackgroundTransparency = theme.RowTransparency,
        		BorderSizePixel = 0,
        		LayoutOrder = page.Order,
        		Parent = page.Scroll,
        	}, {corner(0, theme.RowCorner)})
        end
        
        function page:AddToggle(options)
        	local row = newRow(self, options.Description and 48 or 40)
        	return buildToggle(row, options, self.Track)
        end
        
        function page:AddSection(title)
        	self.Order = self.Order + 1
        	local section = label({
        		Size = UDim2.new(1, 0, 0, 22),
        		Text = string.upper(title),
        		Font = theme.FontBold,
        		TextSize = 11,
        		TextColor3 = theme.Accent,
        		LayoutOrder = self.Order,
        		Parent = self.Scroll,
        	})
        	create("UIPadding", {PaddingLeft = UDim.new(0, 4), Parent = section})
        end
        
        function page:AddLabel(options)
        	local row = newRow(self, 32)
        	row.AutomaticSize = Enum.AutomaticSize.Y
        	create("UIPadding", {PaddingTop = UDim.new(0, 8), PaddingBottom = UDim.new(0, 8), Parent = row})
        	local text = label({
        		Size = UDim2.new(1, -24, 0, 16),
        		Position = UDim2.fromOffset(12, 0),
        		AutomaticSize = Enum.AutomaticSize.Y,
        		Text = options.Text,
        		TextSize = 12,
        		TextColor3 = theme.TextMuted,
        		TextWrapped = true,
        		Parent = row,
        	})
        
        	local control = {Label = text}
        	function control:SetText(value)
        		text.Text = value
        	end
        	return control
        end
        
        function page:AddProfile(options)
        	local row = newRow(self, 72)
        	create("ImageLabel", {
        		Size = UDim2.fromOffset(52, 52),
        		Position = UDim2.fromOffset(10, 10),
        		BackgroundColor3 = theme.SidebarColor,
        		BackgroundTransparency = 0.3,
        		BorderSizePixel = 0,
        		Image = string.format("rbxthumb://type=AvatarHeadShot&id=%d&w=150&h=150", options.UserId),
        		Parent = row,
        	}, {
        		corner(0, 3),
        		create("UIStroke", {Color = theme.Accent, Thickness = 2, ApplyStrokeMode = Enum.ApplyStrokeMode.Border}),
        	})
        	label({
        		Size = UDim2.new(1, -84, 0, 22),
        		Position = UDim2.fromOffset(72, 14),
        		Text = options.DisplayName,
        		Font = theme.FontBold,
        		TextSize = 16,
        		TextTruncate = Enum.TextTruncate.AtEnd,
        		Parent = row,
        	})
        	label({
        		Size = UDim2.new(1, -84, 0, 16),
        		Position = UDim2.fromOffset(72, 38),
        		Text = "@" .. options.Username,
        		TextSize = 12,
        		TextColor3 = theme.TextMuted,
        		TextTruncate = Enum.TextTruncate.AtEnd,
        		Parent = row,
        	})
        end
        
        function page:AddSlider(options)
        	local min, max = options.Min, options.Max
        	local step = options.Step or 1
        	local decimals = options.Decimals or 0
        	local callback = options.Callback or function() end
        	local scroll = self.Scroll
        	local track = self.Track
        	local value = snapToStep(options.Default or min, min, max, step, decimals)
        	local active = true
        	local dragging
        
        	local row = newRow(self, 56)
        	label({
        		Size = UDim2.new(1, -96, 0, 20),
        		Position = UDim2.fromOffset(12, 6),
        		Text = options.Name,
        		TextSize = 13,
        		TextTruncate = Enum.TextTruncate.AtEnd,
        		Parent = row,
        	})
        	local valueLabel = label({
        		Size = UDim2.fromOffset(72, 20),
        		Position = UDim2.new(1, -84, 0, 6),
        		Font = theme.FontBold,
        		TextSize = 13,
        		TextXAlignment = Enum.TextXAlignment.Right,
        		Parent = row,
        	})
        	local hit = create("Frame", {
        		Size = UDim2.new(1, -24, 0, 22),
        		Position = UDim2.fromOffset(12, 28),
        		BackgroundTransparency = 1,
        		Active = true,
        		Parent = row,
        	})
        	local fill = create("Frame", {
        		Size = UDim2.fromScale(0, 1),
        		BorderSizePixel = 0,
        	}, {corner(0, 3)})
        	create("Frame", {
        		Size = UDim2.new(1, 0, 0, 6),
        		Position = UDim2.fromOffset(0, 8),
        		BackgroundColor3 = theme.SwitchOff,
        		BorderSizePixel = 0,
        		Parent = hit,
        	}, {corner(0, 3), fill})
        	local knob = create("Frame", {
        		Size = UDim2.fromOffset(14, 14),
        		AnchorPoint = Vector2.new(0.5, 0.5),
        		Position = UDim2.fromScale(0, 0.5),
        		BackgroundColor3 = Color3.new(1, 1, 1),
        		BorderSizePixel = 0,
        		ZIndex = 2,
        		Parent = hit,
        	}, {corner(0, 3)})
        
        	local function render()
        		local ratio = (value - min) / (max - min)
        		local color = active and theme.Accent or theme.TextMuted
        		fill.Size = UDim2.fromScale(ratio, 1)
        		fill.BackgroundColor3 = color
        		knob.Position = UDim2.fromScale(ratio, 0.5)
        		valueLabel.TextColor3 = color
        		valueLabel.Text = string.format("%." .. decimals .. "f", value)
        	end
        	render()
        
        	local function apply(raw)
        		local snapped = snapToStep(raw, min, max, step, decimals)
        		if snapped == value then
        			return
        		end
        		value = snapped
        		render()
        		pcall(callback, value)
        	end
        
        	local function applyPointer(positionX)
        		local ratio = math.clamp((positionX - hit.AbsolutePosition.X) / math.max(hit.AbsoluteSize.X, 1), 0, 1)
        		apply(min + (max - min) * ratio)
        	end
        
        	track(hit.InputBegan:Connect(function(input)
        		if not isPress(input) then
        			return
        		end
        		dragging = input
        		scroll.ScrollingEnabled = false
        		applyPointer(input.Position.X)
        	end))
        	track(userInputService.InputChanged:Connect(function(input)
        		if dragging and (input == dragging or input.UserInputType == Enum.UserInputType.MouseMovement) then
        			applyPointer(input.Position.X)
        		end
        	end))
        	track(userInputService.InputEnded:Connect(function(input)
        		if dragging and isSamePointer(input, dragging) then
        			dragging = nil
        			scroll.ScrollingEnabled = true
        		end
        	end))
        
        	local control = {}
        	function control:Get()
        		return value
        	end
        	function control:Set(raw)
        		apply(raw)
        	end
        	function control:SetActive(state)
        		active = state == true
        		render()
        	end
        	return control
        end
        
        function page:AddButton(options)
        	local callback = options.Callback or function() end
        	local danger = options.Danger == true
        	self.Order = self.Order + 1
        	local button = create("TextButton", {
        		Size = UDim2.new(1, 0, 0, 38),
        		BackgroundColor3 = danger and theme.Danger or theme.Accent,
        		BorderSizePixel = 0,
        		AutoButtonColor = false,
        		Font = theme.Font,
        		Text = options.Name,
        		TextSize = 14,
        		TextColor3 = danger and theme.OnDanger or theme.OnAccent,
        		LayoutOrder = self.Order,
        		Parent = self.Scroll,
        	}, {corner(0, theme.RowCorner)})
        
        	local function release()
        		animate(button, {BackgroundTransparency = 0}, true)
        	end
        	self.Track(button.MouseButton1Down:Connect(function()
        		animate(button, {BackgroundTransparency = 0.25}, true)
        	end))
        	self.Track(button.MouseButton1Up:Connect(release))
        	self.Track(button.MouseLeave:Connect(release))
        	self.Track(button.Activated:Connect(function()
        		task.spawn(callback)
        	end))
        
        	local control = {Button = button}
        	function control:SetText(text)
        		button.Text = text
        	end
        	return control
        end
        
        function page:AddTextArea(options)
        	local row = newRow(self, options.Height or 150)
        	row.BackgroundColor3 = theme.SidebarColor
        	row.BackgroundTransparency = theme.SidebarTransparency
        
        	local box = create("TextBox", {
        		Size = UDim2.new(1, -20, 1, -16),
        		Position = UDim2.fromOffset(10, 8),
        		BackgroundTransparency = 1,
        		ClearTextOnFocus = false,
        		MultiLine = true,
        		TextWrapped = true,
        		ClipsDescendants = true,
        		Font = Enum.Font.RobotoMono,
        		Text = options.Text or "",
        		PlaceholderText = options.Placeholder or "",
        		PlaceholderColor3 = theme.TextMuted,
        		TextColor3 = theme.Text,
        		TextSize = 12,
        		TextXAlignment = Enum.TextXAlignment.Left,
        		TextYAlignment = Enum.TextYAlignment.Top,
        		Parent = row,
        	})
        
        	return {Box = box, Row = row}
        end
        
        function page:AddButtonRow(buttons)
        	self.Order = self.Order + 1
        	local count = #buttons
        	local gap = 6
        	local row = create("Frame", {
        		Size = UDim2.new(1, 0, 0, 38),
        		BackgroundTransparency = 1,
        		LayoutOrder = self.Order,
        		Parent = self.Scroll,
        	}, {
        		create("UIListLayout", {
        			FillDirection = Enum.FillDirection.Horizontal,
        			Padding = UDim.new(0, gap),
        			SortOrder = Enum.SortOrder.LayoutOrder,
        		}),
        	})
        
        	local controls = {}
        	for index, options in ipairs(buttons) do
        		local callback = options.Callback or function() end
        		local background, textColor = theme.Accent, theme.OnAccent
        		if options.Style == "danger" then
        			background, textColor = theme.Danger, theme.OnDanger
        		elseif options.Style == "neutral" then
        			background, textColor = theme.SwitchOff, theme.Text
        		end
        
        		local button = create("TextButton", {
        			Size = UDim2.new(1 / count, -gap * (count - 1) / count, 1, 0),
        			BackgroundColor3 = background,
        			BorderSizePixel = 0,
        			AutoButtonColor = false,
        			Font = theme.Font,
        			Text = options.Name,
        			TextSize = 14,
        			TextColor3 = textColor,
        			LayoutOrder = index,
        			Parent = row,
        		}, {corner(0, theme.RowCorner)})
        
        		local function release()
        			animate(button, {BackgroundTransparency = 0}, true)
        		end
        		self.Track(button.MouseButton1Down:Connect(function()
        			animate(button, {BackgroundTransparency = 0.25}, true)
        		end))
        		self.Track(button.MouseButton1Up:Connect(release))
        		self.Track(button.MouseLeave:Connect(release))
        		self.Track(button.Activated:Connect(function()
        			task.spawn(callback)
        		end))
        
        		local control = {Button = button}
        		function control:SetText(text)
        			button.Text = text
        		end
        		controls[index] = control
        	end
        
        	return controls
        end
        
        function glassUi.new(options)
        	options = options or {}
        	local title = options.Title or "GlassUI"
        	local subtitle = options.Subtitle
        	local onClose = options.OnClose
        
        	local connections = {}
        	local function track(connection)
        		table.insert(connections, connection)
        		return connection
        	end
        
        	local gui = create("ScreenGui", {
        		Name = "fixlag_panel",
        		ResetOnSpawn = false,
        		IgnoreGuiInset = true,
        		DisplayOrder = 999,
        		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
        	})
        	mountGui(gui)
        
        	local windowScale = create("UIScale", {Scale = 1})
        	local window = create("Frame", {
        		Name = "Window",
        		Active = true,
        		AnchorPoint = Vector2.new(0.5, 0.5),
        		Position = UDim2.fromScale(0.5, 0.5),
        		Size = UDim2.fromScale(0.9, 0.85),
        		BackgroundColor3 = Color3.new(1, 1, 1),
        		BackgroundTransparency = theme.WindowTransparency,
        		BorderSizePixel = 0,
        		Visible = false,
        		Parent = gui,
        	}, {
        		corner(0, theme.Corner),
        		stroke(),
        		create("UISizeConstraint", {MinSize = Vector2.new(260, 180), MaxSize = Vector2.new(theme.WindowMaxWidth, theme.WindowMaxHeight)}),
        		glassGradient(),
        		windowScale,
        	})
        
        	local sidebar = create("Frame", {
        		Name = "Sidebar",
        		Position = UDim2.fromOffset(8, 8),
        		Size = UDim2.new(0, 48, 1, -16),
        		BackgroundColor3 = theme.SidebarColor,
        		BackgroundTransparency = theme.SidebarTransparency,
        		BorderSizePixel = 0,
        		Parent = window,
        	}, {corner(0, 4), stroke(0.85)})
        
        	local tabList = create("Frame", {Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, Parent = sidebar}, {
        		create("UIListLayout", {
        			Padding = UDim.new(0, 6),
        			SortOrder = Enum.SortOrder.LayoutOrder,
        			HorizontalAlignment = Enum.HorizontalAlignment.Center,
        		}),
        		create("UIPadding", {PaddingTop = UDim.new(0, 6)}),
        	})
        
        	local content = create("Frame", {
        		Name = "Content",
        		Position = UDim2.fromOffset(64, 0),
        		Size = UDim2.new(1, -72, 1, 0),
        		BackgroundTransparency = 1,
        		Parent = window,
        	})
        	local titleBar = create("Frame", {Size = UDim2.new(1, 0, 0, 40), BackgroundTransparency = 1, Parent = content})
        	local titleLabel = label({
        		Size = UDim2.new(1, -84, 0, subtitle and 22 or 40),
        		Position = UDim2.fromOffset(4, subtitle and 2 or 0),
        		Text = title,
        		TextSize = 15,
        		RichText = true,
        		TextTruncate = Enum.TextTruncate.AtEnd,
        		Parent = titleBar,
        	})
        	if subtitle then
        		label({
        			Size = UDim2.new(1, -84, 0, 14),
        			Position = UDim2.fromOffset(4, 24),
        			Text = subtitle,
        			TextSize = 11,
        			TextColor3 = theme.TextMuted,
        			TextTruncate = Enum.TextTruncate.AtEnd,
        			Parent = titleBar,
        		})
        	end
        	local minimizeButton = create("TextButton", {
        		Size = UDim2.fromOffset(36, 36),
        		Position = UDim2.new(1, -72, 0, 2),
        		BackgroundTransparency = 1,
        		AutoButtonColor = false,
        		Text = "",
        		Parent = titleBar,
        	}, {
        		create("Frame", {
        			Size = UDim2.fromOffset(12, 2),
        			AnchorPoint = Vector2.new(0.5, 0.5),
        			Position = UDim2.fromScale(0.5, 0.5),
        			BackgroundColor3 = theme.TextMuted,
        			BorderSizePixel = 0,
        		}, {corner(0, 3)}),
        	})
        	local closeButton = create("TextButton", {
        		Size = UDim2.fromOffset(32, 32),
        		Position = UDim2.new(1, -34, 0, 4),
        		BackgroundColor3 = theme.Danger,
        		BackgroundTransparency = 1,
        		AutoButtonColor = false,
        		Font = theme.Font,
        		Text = "\u{D7}",
        		TextSize = 22,
        		TextColor3 = theme.TextMuted,
        		Parent = titleBar,
        	}, {corner(0, theme.RowCorner)})
        	create("Frame", {
        		Position = UDim2.fromOffset(0, 40),
        		Size = UDim2.new(1, 0, 0, 1),
        		BackgroundColor3 = Color3.new(1, 1, 1),
        		BackgroundTransparency = 0.85,
        		BorderSizePixel = 0,
        		Parent = content,
        	})
        	local pages = create("Frame", {
        		Position = UDim2.fromOffset(0, 48),
        		Size = UDim2.new(1, 0, 1, -56),
        		BackgroundTransparency = 1,
        		Parent = content,
        	})
        
        	local edgeHint = create("Frame", {
        		Name = "EdgeHint",
        		AnchorPoint = Vector2.new(0, 0.5),
        		Position = UDim2.new(0, 2, 0.5, 0),
        		Size = UDim2.fromOffset(theme.StickWidth, 48),
        		BackgroundColor3 = theme.Accent,
        		BackgroundTransparency = 1,
        		BorderSizePixel = 0,
        		Parent = gui,
        	}, {corner(0, 3)})
        
        	local restPosition = window.Position
        	local shown = false
        	local stickPosition = UDim2.new(0, 2 + theme.StickWidth / 2, 0.5, 0)
        	local windowStrokes = snapshotStrokes(window)
        	local animator = createAnimator(function(progress)
        		windowScale.Scale = seedScale + (1 - seedScale) * progress
        		window.Position = stickPosition:Lerp(restPosition, progress)
        		fadeStrokes(windowStrokes, progress)
        	end)
        
        	local self = {Gui = gui, Window = window, CloseButton = closeButton, Track = track}
        	local tabs = {}
        	local visibilityCallbacks = {}
        
        	local function selectTab(tab)
        		for _, other in ipairs(tabs) do
        			local selected = other == tab
        			other.Scroll.Visible = selected
        			animate(other.Button, {BackgroundTransparency = selected and 0.78 or 1}, true)
        			animate(other.Glyph, {[other.ColorProperty] = selected and theme.Accent or theme.TextMuted}, true)
        		end
        		titleLabel.Text = string.format('%s <font color="%s">/ %s</font>', title, toHex(theme.TextMuted), tab.Name)
        	end
        
        	function self:OnVisibility(callback)
        		table.insert(visibilityCallbacks, callback)
        	end
        
        	function self:SetVisible(visible)
        		if visible == shown then
        			return
        		end
        		shown = visible
        
        		if visible then
        			if not window.Visible then
        				animator.Set(0)
        				window.Visible = true
        			end
        			animator.To(1, windowShowTween)
        			animate(edgeHint, {BackgroundTransparency = 1}, false)
        		else
        			if animator.Get() >= 1 then
        				restPosition = window.Position
        			end
        			animator.To(0, windowHideTween, function()
        				window.Visible = false
        				animate(edgeHint, {BackgroundTransparency = 0.45}, true)
        			end)
        		end
        
        		for _, callback in ipairs(visibilityCallbacks) do
        			task.spawn(callback, visible)
        		end
        	end
        
        	function self:AddTab(tabOptions)
        		local name = tabOptions.Name
        		local icon = tabOptions.Icon or string.sub(name, 1, 1)
        
        		local button = create("TextButton", {
        			Size = UDim2.fromOffset(36, 36),
        			BackgroundColor3 = theme.Accent,
        			BackgroundTransparency = 1,
        			BorderSizePixel = 0,
        			AutoButtonColor = false,
        			Text = "",
        			LayoutOrder = #tabs + 1,
        			Parent = tabList,
        		}, {corner(0, theme.RowCorner)})
        
        		local glyph, colorProperty
        		if string.sub(icon, 1, 13) == "rbxassetid://" then
        			colorProperty = "ImageColor3"
        			glyph = create("ImageLabel", {
        				Size = UDim2.fromOffset(20, 20),
        				AnchorPoint = Vector2.new(0.5, 0.5),
        				Position = UDim2.fromScale(0.5, 0.5),
        				BackgroundTransparency = 1,
        				Image = icon,
        				ImageColor3 = theme.TextMuted,
        				Parent = button,
        			})
        		else
        			colorProperty = "TextColor3"
        			glyph = label({
        				Size = UDim2.fromScale(1, 1),
        				Text = icon,
        				TextSize = 16,
        				TextXAlignment = Enum.TextXAlignment.Center,
        				TextColor3 = theme.TextMuted,
        				Parent = button,
        			})
        		end
        
        		local scroll = create("ScrollingFrame", {
        			Size = UDim2.fromScale(1, 1),
        			BackgroundTransparency = 1,
        			BorderSizePixel = 0,
        			ScrollBarThickness = 3,
        			ScrollBarImageColor3 = theme.Accent,
        			AutomaticCanvasSize = Enum.AutomaticSize.Y,
        			CanvasSize = UDim2.new(),
        			Visible = false,
        			Parent = pages,
        		}, {
        			create("UIListLayout", {Padding = UDim.new(0, 6), SortOrder = Enum.SortOrder.LayoutOrder}),
        			create("UIPadding", {PaddingRight = UDim.new(0, 6)}),
        		})
        
        		local tab = {Name = name, Button = button, Glyph = glyph, ColorProperty = colorProperty, Scroll = scroll}
        		table.insert(tabs, tab)
        		track(button.Activated:Connect(function()
        			selectTab(tab)
        		end))
        		if #tabs == 1 then
        			selectTab(tab)
        		end
        		return setmetatable({Scroll = scroll, Order = 0, Track = track}, page)
        	end
        
        	function self:Destroy()
        		for _, connection in ipairs(connections) do
        			connection:Disconnect()
        		end
        		table.clear(connections)
        		animator.Destroy()
        		gui:Destroy()
        	end
        
        	track(minimizeButton.Activated:Connect(function()
        		self:SetVisible(false)
        	end))
        	track(closeButton.Activated:Connect(function()
        		if onClose then
        			onClose()
        		else
        			self:SetVisible(false)
        		end
        	end))
        	makeDraggable(titleBar, window, track)
        
        	local swipeInput, swipeOrigin
        	track(userInputService.InputBegan:Connect(function(input)
        		if shown then
        			return
        		end
        		if input.UserInputType ~= Enum.UserInputType.Touch and input.UserInputType ~= Enum.UserInputType.MouseButton1 then
        			return
        		end
        		if input.Position.X <= theme.SwipeEdgeWidth then
        			swipeInput = input
        			swipeOrigin = input.Position
        		end
        	end))
        	track(userInputService.InputChanged:Connect(function(input)
        		if not swipeInput or shown then
        			return
        		end
        		local isMouseDrag = swipeInput.UserInputType == Enum.UserInputType.MouseButton1
        			and input.UserInputType == Enum.UserInputType.MouseMovement
        		if input ~= swipeInput and not isMouseDrag then
        			return
        		end
        		local delta = input.Position - swipeOrigin
        		if delta.X >= theme.SwipeDistance and math.abs(delta.Y) <= delta.X * 0.75 then
        			swipeInput = nil
        			self:SetVisible(true)
        		elseif math.abs(delta.Y) > 40 and math.abs(delta.Y) > delta.X then
        			swipeInput = nil
        		end
        	end))
        	track(userInputService.InputEnded:Connect(function(input)
        		if swipeInput and isSamePointer(input, swipeInput) then
        			swipeInput = nil
        		end
        	end))
        	track(userInputService.InputBegan:Connect(function(input, processed)
        		if not processed and input.KeyCode == theme.ToggleKey then
        			self:SetVisible(not shown)
        		end
        	end))
        
        	self:SetVisible(true)
        	return self
        end
        
        local textureClasses = {Trail = true, ParticleEmitter = true}
        
        local function startNoTexture(session)
        	local function strip(instance)
        		if textureClasses[instance.ClassName] then
        			session:lock(instance, {Texture = ""})
        		end
        	end
        
        	local function hookCharacter(character)
        		session:connect(character.DescendantAdded, strip)
        		local processed = 0
        		for _, descendant in ipairs(character:GetDescendants()) do
        			if not session.active then
        				return
        			end
        			strip(descendant)
        			processed = processed + 1
        			if processed % 64 == 0 then
        				task.wait()
        			end
        		end
        	end
        
        	session:connect(localPlayer.CharacterAdded, hookCharacter)
        	local character = localPlayer.Character
        	if character then
        		hookCharacter(character)
        	end
        end
        
        local function createFpsPingDisplay(session)
        	local function sessionTrack(connection)
        		session:onClose(function()
        			connection:Disconnect()
        		end)
        		return connection
        	end
        
        	local screenGui = create("ScreenGui", {
        		Name = "fixlag_fps_ping",
        		ResetOnSpawn = false,
        		IgnoreGuiInset = true,
        		DisplayOrder = 998,
        		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
        	})
        	mountGui(screenGui)
        	session:onClose(function()
        		screenGui:Destroy()
        	end)
        
        	local scale = create("UIScale", {Scale = 0.8})
        	local widget = create("Frame", {
        		Name = "Widget",
        		Size = UDim2.fromOffset(136, 36),
        		Position = UDim2.new(0.8, 0, 0, 50),
        		BackgroundColor3 = Color3.new(1, 1, 1),
        		BackgroundTransparency = theme.WindowTransparency,
        		BorderSizePixel = 0,
        		Active = true,
        		Parent = screenGui,
        	}, {corner(0, 4), stroke(), glassGradient(), scale})
        
        	local function createCell(x, title, initial)
        		local dot = create("Frame", {
        			Size = UDim2.fromOffset(5, 5),
        			Position = UDim2.fromOffset(x, 8),
        			BackgroundColor3 = theme.Accent,
        			BorderSizePixel = 0,
        			Parent = widget,
        		}, {corner(0, 3)})
        		label({
        			Size = UDim2.fromOffset(40, 12),
        			Position = UDim2.fromOffset(x + 9, 4),
        			Text = title,
        			Font = theme.FontBold,
        			TextSize = 10,
        			TextColor3 = theme.TextMuted,
        			Parent = widget,
        		})
        		local value = label({
        			Size = UDim2.fromOffset(58, 16),
        			Position = UDim2.fromOffset(x, 16),
        			Text = initial,
        			Font = Enum.Font.Code,
        			TextSize = 13,
        			TextColor3 = theme.Accent,
        			Parent = widget,
        		})
        		return dot, value
        	end
        
        	local fpsDot, fpsLabel = createCell(10, "FPS", "0")
        	create("Frame", {
        		Size = UDim2.fromOffset(1, 20),
        		Position = UDim2.fromOffset(66, 8),
        		BackgroundColor3 = Color3.new(1, 1, 1),
        		BackgroundTransparency = 0.8,
        		BorderSizePixel = 0,
        		Parent = widget,
        	})
        	local pingDot, pingLabel = createCell(74, "PING", "0 ms")
        
        	tweenService:Create(scale, introTween, {Scale = 1}):Play()
        
        	makeDraggable(widget, widget, sessionTrack)
        
        	local currentFpsColor
        	local currentPingColor
        	local frames = 0
        	local elapsed = 0
        
        	local function applyColor(textLabel, dot, color)
        		animate(textLabel, {TextColor3 = color}, true)
        		animate(dot, {BackgroundColor3 = color}, true)
        	end
        
        	session:connect(runService.RenderStepped, function(dt)
        		frames = frames + 1
        		elapsed = elapsed + dt
        		if elapsed < theme.StatsInterval then
        			return
        		end
        
        		local fps = frames / elapsed
        		local ping = localPlayer:GetNetworkPing() * 1000
        		frames = 0
        		elapsed = 0
        
        		fpsLabel.Text = string.format("%d", math.floor(fps + 0.5))
        		pingLabel.Text = string.format("%d ms", math.floor(ping + 0.5))
        
        		local fpsColor = theme.Accent
        		if fps <= 25 then
        			fpsColor = theme.Danger
        		elseif fps <= 40 then
        			fpsColor = theme.Warn
        		end
        
        		local pingColor = theme.Accent
        		if ping > 250 then
        			pingColor = theme.Danger
        		elseif ping > 150 then
        			pingColor = theme.Warn
        		end
        
        		if fpsColor ~= currentFpsColor then
        			currentFpsColor = fpsColor
        			applyColor(fpsLabel, fpsDot, fpsColor)
        		end
        		if pingColor ~= currentPingColor then
        			currentPingColor = pingColor
        			applyColor(pingLabel, pingDot, pingColor)
        		end
        	end)
        end
        
        local function createPalette(gui, track, initialColor, onChange, noTextureFeature, defaultColor, initialTransparency, onTransparencyChange)
        	local inner = paletteWidth - 24
        	local hue, saturation, value = initialColor:ToHSV()
        	local activeInput, activeTarget
        
        	local popupScale = create("UIScale", {Scale = 1})
        	local popup = create("Frame", {
        		Name = "GarouPalette",
        		Size = UDim2.fromOffset(paletteWidth, paletteHeight),
        		AnchorPoint = Vector2.new(0.5, 0.5),
        		Position = UDim2.fromOffset(0, 0),
        		BackgroundColor3 = Color3.new(1, 1, 1),
        		BackgroundTransparency = theme.WindowTransparency,
        		BorderSizePixel = 0,
        		Active = true,
        		Visible = false,
        		ZIndex = 5,
        		Parent = gui,
        	}, {corner(0, theme.Corner), stroke(), glassGradient(), popupScale})
        
        	local header = create("Frame", {Size = UDim2.new(1, 0, 0, 34), BackgroundTransparency = 1, Active = true, Parent = popup})
        	label({
        		Size = UDim2.new(1, -48, 1, 0),
        		Position = UDim2.fromOffset(12, 0),
        		Text = "Garou color",
        		TextSize = 14,
        		Parent = header,
        	})
        	local closeButton = create("TextButton", {
        		Size = UDim2.fromOffset(30, 28),
        		Position = UDim2.new(1, -36, 0, 3),
        		BackgroundTransparency = 1,
        		Font = theme.Font,
        		Text = "\u{D7}",
        		TextSize = 20,
        		TextColor3 = theme.TextMuted,
        		Parent = header,
        	})
        	create("Frame", {
        		Position = UDim2.fromOffset(12, 34),
        		Size = UDim2.new(1, -24, 0, 1),
        		BackgroundColor3 = Color3.new(1, 1, 1),
        		BackgroundTransparency = 0.85,
        		BorderSizePixel = 0,
        		Parent = popup,
        	})
        
        	local squareCursor = create("Frame", {
        		Size = UDim2.fromOffset(12, 12),
        		AnchorPoint = Vector2.new(0.5, 0.5),
        		Position = UDim2.fromScale(saturation, 1 - value),
        		BackgroundTransparency = 1,
        		BorderSizePixel = 0,
        		ZIndex = 3,
        	}, {
        		corner(0, 3),
        		create("UIStroke", {Color = Color3.new(1, 1, 1), Thickness = 2}),
        	})
        
        	local square = create("Frame", {
        		Size = UDim2.fromOffset(inner, 108),
        		Position = UDim2.fromOffset(12, 44),
        		BackgroundColor3 = Color3.fromHSV(hue, 1, 1),
        		BorderSizePixel = 0,
        		Active = true,
        		Parent = popup,
        	}, {
        		corner(0, theme.RowCorner),
        		create("Frame", {
        			Size = UDim2.fromScale(1, 1),
        			BackgroundColor3 = Color3.new(1, 1, 1),
        			BorderSizePixel = 0,
        		}, {
        			corner(0, theme.RowCorner),
        			create("UIGradient", {Transparency = NumberSequence.new(0, 1)}),
        		}),
        		create("Frame", {
        			Size = UDim2.fromScale(1, 1),
        			BackgroundColor3 = Color3.new(0, 0, 0),
        			BorderSizePixel = 0,
        		}, {
        			corner(0, theme.RowCorner),
        			create("UIGradient", {Rotation = 90, Transparency = NumberSequence.new(1, 0)}),
        		}),
        		squareCursor,
        	})
        
        	local hueKeypoints = {}
        	for step = 0, 6 do
        		hueKeypoints[#hueKeypoints + 1] = ColorSequenceKeypoint.new(step / 6, Color3.fromHSV(step / 6, 1, 1))
        	end
        
        	local hueCursor = create("Frame", {
        		Size = UDim2.fromOffset(6, 20),
        		AnchorPoint = Vector2.new(0.5, 0.5),
        		Position = UDim2.new(hue, 0, 0.5, 0),
        		BackgroundColor3 = Color3.new(1, 1, 1),
        		BorderSizePixel = 0,
        		ZIndex = 3,
        	}, {
        		corner(0, 3),
        		create("UIStroke", {Color = theme.GlassBottom, Thickness = 1.5}),
        	})
        
        	local hueBar = create("Frame", {
        		Size = UDim2.fromOffset(inner, 14),
        		Position = UDim2.fromOffset(12, 162),
        		BackgroundColor3 = Color3.new(1, 1, 1),
        		BorderSizePixel = 0,
        		Active = true,
        		Parent = popup,
        	}, {
        		corner(0, 3),
        		create("UIGradient", {Color = ColorSequence.new(hueKeypoints)}),
        		hueCursor,
        	})
        
        	local swatch = create("Frame", {
        		Size = UDim2.fromOffset(28, 28),
        		Position = UDim2.fromOffset(12, 186),
        		BackgroundColor3 = initialColor,
        		BorderSizePixel = 0,
        		Parent = popup,
        	}, {corner(0, theme.RowCorner)})
        
        	local hexStroke = stroke(0.85)
        	local hexBox = create("TextBox", {
        		Size = UDim2.fromOffset(inner - 36, 28),
        		Position = UDim2.fromOffset(48, 186),
        		BackgroundColor3 = theme.RowColor,
        		BackgroundTransparency = theme.RowTransparency,
        		BorderSizePixel = 0,
        		Text = toHex(initialColor),
        		TextColor3 = theme.Text,
        		PlaceholderColor3 = theme.TextMuted,
        		TextSize = 13,
        		Font = theme.Font,
        		ClearTextOnFocus = false,
        		Parent = popup,
        	}, {corner(0, theme.RowCorner), hexStroke})
        
        	local transparency = initialTransparency or 0
        
        	label({
        		Size = UDim2.fromOffset(inner - 56, 16),
        		Position = UDim2.fromOffset(12, 252),
        		Text = "Transparency",
        		TextSize = 12,
        		TextColor3 = theme.TextMuted,
        		Parent = popup,
        	})
        	local transValue = label({
        		Size = UDim2.fromOffset(52, 16),
        		Position = UDim2.fromOffset(12 + inner - 52, 252),
        		Text = string.format("%.2f", transparency),
        		TextSize = 12,
        		TextXAlignment = Enum.TextXAlignment.Right,
        		Parent = popup,
        	})
        	local transFill = create("Frame", {
        		Size = UDim2.fromScale(transparency, 1),
        		BackgroundColor3 = theme.Accent,
        		BorderSizePixel = 0,
        	}, {corner(0, 3)})
        	local transCursor = create("Frame", {
        		Size = UDim2.fromOffset(6, 20),
        		AnchorPoint = Vector2.new(0.5, 0.5),
        		Position = UDim2.new(transparency, 0, 0.5, 0),
        		BackgroundColor3 = Color3.new(1, 1, 1),
        		BorderSizePixel = 0,
        		ZIndex = 3,
        	}, {
        		corner(0, 3),
        		create("UIStroke", {Color = theme.GlassBottom, Thickness = 1.5}),
        	})
        	local transBar = create("Frame", {
        		Size = UDim2.fromOffset(inner, 12),
        		Position = UDim2.fromOffset(12, 272),
        		BackgroundColor3 = theme.RowColor,
        		BackgroundTransparency = theme.RowTransparency,
        		BorderSizePixel = 0,
        		Active = true,
        		Parent = popup,
        	}, {corner(0, 3), transFill, transCursor})
        
        	local function refreshTransparency()
        		transFill.Size = UDim2.fromScale(transparency, 1)
        		transCursor.Position = UDim2.new(transparency, 0, 0.5, 0)
        		transValue.Text = string.format("%.2f", transparency)
        	end
        
        	local function currentColor()
        		return Color3.fromHSV(hue, saturation, value)
        	end
        
        	local function refreshVisuals()
        		local color = currentColor()
        		square.BackgroundColor3 = Color3.fromHSV(hue, 1, 1)
        		squareCursor.Position = UDim2.fromScale(saturation, 1 - value)
        		hueCursor.Position = UDim2.new(hue, 0, 0.5, 0)
        		swatch.BackgroundColor3 = color
        		if not hexBox:IsFocused() then
        			hexBox.Text = toHex(color)
        		end
        	end
        
        	local function commit()
        		refreshVisuals()
        		onChange(currentColor())
        	end
        
        	local function updateFromPointer(position)
        		if activeTarget == "square" then
        			saturation = math.clamp((position.X - square.AbsolutePosition.X) / square.AbsoluteSize.X, 0, 1)
        			value = 1 - math.clamp((position.Y - square.AbsolutePosition.Y) / square.AbsoluteSize.Y, 0, 1)
        		elseif activeTarget == "hue" then
        			hue = math.clamp((position.X - hueBar.AbsolutePosition.X) / hueBar.AbsoluteSize.X, 0, 1)
        		elseif activeTarget == "transparency" then
        			local raw = (position.X - transBar.AbsolutePosition.X) / transBar.AbsoluteSize.X
        			transparency = snapToStep(raw, 0, 1, 0.01, 2)
        			refreshTransparency()
        			if onTransparencyChange then
        				onTransparencyChange(transparency)
        			end
        			return
        		else
        			return
        		end
        		commit()
        	end
        
        	local function beginDrag(target)
        		return function(input)
        			if isPress(input) then
        				activeInput = input
        				activeTarget = target
        				updateFromPointer(input.Position)
        			end
        		end
        	end
        
        	track(square.InputBegan:Connect(beginDrag("square")))
        	track(hueBar.InputBegan:Connect(beginDrag("hue")))
        	track(transBar.InputBegan:Connect(beginDrag("transparency")))
        	track(userInputService.InputChanged:Connect(function(input)
        		if activeTarget and (input == activeInput or input.UserInputType == Enum.UserInputType.MouseMovement) then
        			updateFromPointer(input.Position)
        		end
        	end))
        	track(userInputService.InputEnded:Connect(function(input)
        		if activeInput and isSamePointer(input, activeInput) then
        			activeInput = nil
        			activeTarget = nil
        		end
        	end))
        
        	track(hexBox.Focused:Connect(function()
        		animate(hexStroke, {Color = theme.Accent, Transparency = 0.3}, true)
        	end))
        	track(hexBox.FocusLost:Connect(function()
        		animate(hexStroke, {Color = theme.StrokeColor, Transparency = 0.85}, true)
        		local digits = string.match(hexBox.Text, "^#?(%x%x%x%x%x%x)$")
        		if digits then
        			local color = Color3.fromRGB(
        				tonumber(string.sub(digits, 1, 2), 16),
        				tonumber(string.sub(digits, 3, 4), 16),
        				tonumber(string.sub(digits, 5, 6), 16)
        			)
        			hue, saturation, value = color:ToHSV()
        			commit()
        		else
        			hexBox.Text = toHex(currentColor())
        		end
        	end))
        
        	local swatchStep = (inner - 20) / (#paletteSwatches - 1)
        	for index, color in ipairs(paletteSwatches) do
        		local button = create("TextButton", {
        			Size = UDim2.fromOffset(20, 20),
        			Position = UDim2.fromOffset(12 + math.floor((index - 1) * swatchStep), 224),
        			BackgroundColor3 = color,
        			BorderSizePixel = 0,
        			AutoButtonColor = false,
        			Text = "",
        			Parent = popup,
        		}, {corner(0, 3), stroke(0.7)})
        		track(button.Activated:Connect(function()
        			hue, saturation, value = color:ToHSV()
        			commit()
        		end))
        	end
        
        	create("Frame", {
        		Position = UDim2.fromOffset(12, 294),
        		Size = UDim2.new(1, -24, 0, 1),
        		BackgroundColor3 = Color3.new(1, 1, 1),
        		BackgroundTransparency = 0.85,
        		BorderSizePixel = 0,
        		Parent = popup,
        	})
        
        	local textureRow = create("Frame", {
        		Position = UDim2.fromOffset(12, 302),
        		Size = UDim2.new(1, -24, 0, 40),
        		BackgroundColor3 = theme.RowColor,
        		BackgroundTransparency = theme.RowTransparency,
        		BorderSizePixel = 0,
        		Parent = popup,
        	}, {corner(0, theme.RowCorner)})
        	local textureControl = buildToggle(textureRow, {
        		Name = "No Effect Texture",
        		Default = noTextureFeature.enabled,
        		Callback = function(enabled)
        			core.setFeatureEnabled(noTextureFeature, enabled)
        		end,
        	}, track)
        
        	makeDraggable(header, popup, track)
        
        	local palette = {Frame = popup}
        
        	function palette.ResetColor()
        		local target = defaultColor or Color3.fromRGB(56, 189, 248)
        		hue, saturation, value = target:ToHSV()
        		refreshVisuals()
        		onChange(target)
        	end
        
        	function palette.ResetTransparency()
        		transparency = 0
        		refreshTransparency()
        		if onTransparencyChange then
        			onTransparencyChange(nil)
        		end
        	end
        
        	function palette.ResetTexture()
        		if textureControl:Get() then
        			textureControl:Set(false)
        		end
        	end
        
        	local paletteStrokes = snapshotStrokes(popup)
        	local paletteShown = false
        	local paletteOrigin
        	local paletteTarget = UDim2.fromOffset(0, 0)
        
        	local function originCenter()
        		if paletteOrigin and paletteOrigin.Parent then
        			local center = paletteOrigin.AbsolutePosition + paletteOrigin.AbsoluteSize / 2
        			return UDim2.fromOffset(center.X, center.Y)
        		end
        		return paletteTarget
        	end
        
        	local animator = createAnimator(function(progress)
        		popupScale.Scale = seedScale + (1 - seedScale) * progress
        		popup.Position = originCenter():Lerp(paletteTarget, progress)
        		fadeStrokes(paletteStrokes, progress)
        	end)
        
        	function palette.SetVisible(visible, anchor, origin)
        		if visible == paletteShown then
        			return
        		end
        		paletteShown = visible
        		if origin then
        			paletteOrigin = origin
        		end
        
        		if visible then
        			if anchor then
        				local screen = gui.AbsoluteSize
        				local x = anchor.AbsolutePosition.X + anchor.AbsoluteSize.X + 8
        				if x + paletteWidth > screen.X then
        					x = anchor.AbsolutePosition.X - paletteWidth - 8
        				end
        				x = math.clamp(x, 0, math.max(0, screen.X - paletteWidth))
        				local y = math.clamp(anchor.AbsolutePosition.Y, 0, math.max(0, screen.Y - paletteHeight))
        				paletteTarget = UDim2.fromOffset(x + paletteWidth / 2, y + paletteHeight / 2)
        			end
        			if not popup.Visible then
        				animator.Set(0)
        				popup.Visible = true
        			end
        			animator.To(1, paletteShowTween)
        		else
        			if animator.Get() >= 1 then
        				paletteTarget = popup.Position
        			end
        			animator.To(0, paletteHideTween, function()
        				popup.Visible = false
        			end)
        		end
        
        		if palette.OnVisibility then
        			palette.OnVisibility(visible)
        		end
        	end
        
        	function palette.Toggle(anchor, origin)
        		palette.SetVisible(not paletteShown, anchor, origin)
        	end
        
        	function palette.Destroy()
        		animator.Destroy()
        	end
        
        	track(closeButton.Activated:Connect(function()
        		palette.SetVisible(false)
        	end))
        
        	return palette
        end
        
        local ownedFeatures = {}
        local destroyed = false
        local confirming = false
        local confirmToken = 0
        local requestUnload
        
        local mainLayout = {
        	{Title = "Effects", Ids = {"vfx", "hideSkills", "debris"}},
        	{Title = "World", Ids = {"terrain", "decor", "sky", "atmosphere", "noTextures"}},
        	{Title = "Performance", Ids = {"optimizeCPU", "cleanMemory", "fpsUncap", "fpsPing"}},
        	{Title = "Character", Ids = {"garouColor"}},
        }
        
        local window = glassUi.new({
        	Title = "FixLag",
        	Subtitle = "made by " .. theme.Author,
        	OnClose = function()
        		requestUnload()
        	end,
        })
        
        local function startOwnedFeature(feature)
        	ownedFeatures[#ownedFeatures + 1] = feature
        	if core.getSavedEnabled(feature.id, feature.default) then
        		feature:enable()
        	end
        	return feature
        end
        
        local function registerFeature(definition)
        	local feature = startOwnedFeature(core.featureClass.new(definition))
        	table.insert(core.features, feature)
        	return feature
        end
        
        registerFeature({
        	id = "fpsPing",
        	label = "FPS & Ping Display",
        	description = "Shows FPS and ping on screen",
        	start = createFpsPingDisplay,
        })
        
        local noTexture = startOwnedFeature(core.featureClass.new({
        	id = "noTexture",
        	label = "No Effect Texture",
        	default = false,
        	start = startNoTexture,
        }))
        
        local garouDefaultColor = core.getGarouDefaultColor and core.getGarouDefaultColor() or Color3.fromRGB(56, 189, 248)
        local palette = createPalette(
        	window.Gui,
        	window.Track,
        	core.getGarouColor(),
        	core.setGarouColor,
        	noTexture,
        	garouDefaultColor,
        	core.getGarouTransparency and core.getGarouTransparency() or nil,
        	core.setGarouTransparency
        )
        window:OnVisibility(function(visible)
        	if not visible then
        		palette.SetVisible(false)
        	end
        end)
        
        local main = window:AddTab({Name = "Main"})
        local toggleControls = {}
        
        local function addFeatureToggle(feature)
        	local isGarou = feature.id == "garouColor"
        	local control = main:AddToggle({
        		Name = feature.label,
        		Description = feature.description,
        		Default = feature.enabled,
        		Callback = function(enabled)
        			core.setFeatureEnabled(feature, enabled)
        			if isGarou and not enabled then
        				palette.ResetColor()
        				palette.ResetTransparency()
        				palette.ResetTexture()
        			end
        		end,
        		OnMore = isGarou and function(button)
        			palette.Toggle(window.Window, button)
        		end or nil,
        	})
        	if isGarou then
        		palette.OnVisibility = control.More.SetActive
        	end
        	toggleControls[#toggleControls + 1] = {Feature = feature, Control = control}
        end
        
        local featuresById = {}
        for _, feature in ipairs(core.features) do
        	featuresById[feature.id] = feature
        end
        
        local placedIds = {}
        for _, group in ipairs(mainLayout) do
        	main:AddSection(group.Title)
        	for _, id in ipairs(group.Ids) do
        		local feature = featuresById[id]
        		if feature then
        			placedIds[id] = true
        			addFeatureToggle(feature)
        		end
        	end
        end
        
        for _, feature in ipairs(core.features) do
        	if not placedIds[feature.id] then
        		addFeatureToggle(feature)
        	end
        end
        
        local function readSavedValue(key, default)
        	if core.getSavedValue then
        		return core.getSavedValue(key, default)
        	end
        	return default
        end
        
        local function writeSavedValue(key, value)
        	if core.setSavedValue then
        		core.setSavedValue(key, value)
        	end
        end
        
        local movement = {
        	speed = math.clamp(readSavedValue("speedValue", speedRange.Default), speedRange.Min, speedRange.Max),
        	jump = math.clamp(readSavedValue("jumpValue", jumpRange.Default), jumpRange.Min, jumpRange.Max),
        }
        
        local function speedProperties()
        	return {WalkSpeed = movement.speed}
        end
        
        local function jumpProperties()
        	return {UseJumpPower = true, JumpPower = movement.jump}
        end
        
        local function lockLocalHumanoid(session, properties)
        	local character = localPlayer.Character
        	local humanoid = character and character:FindFirstChildOfClass("Humanoid")
        	if humanoid then
        		session:lock(humanoid, properties)
        	end
        end
        
        local function createHumanoidStarter(getProperties)
        	return function(session)
        		session:connect(localPlayer.CharacterAdded, function(character)
        			character:WaitForChild("Humanoid", 10)
        			lockLocalHumanoid(session, getProperties())
        		end)
        		lockLocalHumanoid(session, getProperties())
        	end
        end
        
        local function refreshMovement(feature, getProperties)
        	if feature.enabled then
        		lockLocalHumanoid(feature.session, getProperties())
        	end
        end
        
        local speedFeature = startOwnedFeature(core.featureClass.new({
        	id = "setSpeed",
        	label = "Set Speed",
        	description = "Locks your WalkSpeed to the slider value",
        	default = false,
        	start = createHumanoidStarter(speedProperties),
        }))
        
        local jumpFeature = startOwnedFeature(core.featureClass.new({
        	id = "setJumpPower",
        	label = "Set Jump Power",
        	description = "Locks your JumpPower to the slider value",
        	default = false,
        	start = createHumanoidStarter(jumpProperties),
        }))
        
        local clientPage = window:AddTab({Name = "Client"})
        clientPage:AddProfile({
        	UserId = localPlayer.UserId,
        	DisplayName = localPlayer.DisplayName,
        	Username = localPlayer.Name,
        })
        clientPage:AddSection("Movement")
        
        local speedSlider
        local speedToggle = clientPage:AddToggle({
        	Name = speedFeature.label,
        	Description = speedFeature.description,
        	Default = speedFeature.enabled,
        	Callback = function(enabled)
        		core.setFeatureEnabled(speedFeature, enabled)
        		speedSlider:SetActive(enabled)
        	end,
        })
        speedSlider = clientPage:AddSlider({
        	Name = "Speed",
        	Min = speedRange.Min,
        	Max = speedRange.Max,
        	Default = movement.speed,
        	Callback = function(value)
        		movement.speed = value
        		writeSavedValue("speedValue", value)
        		refreshMovement(speedFeature, speedProperties)
        	end,
        })
        speedSlider:SetActive(speedFeature.enabled)
        toggleControls[#toggleControls + 1] = {Feature = speedFeature, Control = speedToggle}
        
        local jumpSlider
        local jumpToggle = clientPage:AddToggle({
        	Name = jumpFeature.label,
        	Description = jumpFeature.description,
        	Default = jumpFeature.enabled,
        	Callback = function(enabled)
        		core.setFeatureEnabled(jumpFeature, enabled)
        		jumpSlider:SetActive(enabled)
        	end,
        })
        jumpSlider = clientPage:AddSlider({
        	Name = "Jump Power",
        	Min = jumpRange.Min,
        	Max = jumpRange.Max,
        	Default = movement.jump,
        	Callback = function(value)
        		movement.jump = value
        		writeSavedValue("jumpValue", value)
        		refreshMovement(jumpFeature, jumpProperties)
        	end,
        })
        jumpSlider:SetActive(jumpFeature.enabled)
        toggleControls[#toggleControls + 1] = {Feature = jumpFeature, Control = jumpToggle}
        
        local function resetToDefaults()
        	for _, entry in ipairs(toggleControls) do
        		if entry.Control:Get() ~= entry.Feature.default then
        			entry.Control:Set(entry.Feature.default)
        		end
        	end
        	speedSlider:Set(speedRange.Default)
        	jumpSlider:Set(jumpRange.Default)
        	palette.ResetColor()
        	palette.ResetTransparency()
        	palette.ResetTexture()
        end
        
        local fastFlags = core.fastFlags
        local flagsPage = window:AddTab({Name = "Fast Flags", Icon = "FF"})
        flagsPage:AddSection("Fast Flags injector")
        if fastFlags then
        	local flagsInput = flagsPage:AddTextArea({
        		Text = fastFlags.getText(),
        		Placeholder = "Paste FastFlags JSON here...",
        		Height = 150,
        	})
        	local flagsStatus = flagsPage:AddLabel({Text = "Paste your FastFlags, press Execute, then Rejoin"})
        	local flagButtons
        	local rejoinArmed = false
        	local rejoinToken = 0
        
        	window.Track(flagsInput.Box:GetPropertyChangedSignal("Text"):Connect(function()
        		fastFlags.setText(flagsInput.Box.Text)
        	end))
        	window:OnVisibility(function(visible)
        		if not visible then
        			flagsInput.Box:ReleaseFocus()
        		end
        	end)
        
        	flagButtons = flagsPage:AddButtonRow({
        		{Name = "Clear", Style = "neutral", Callback = function()
        			fastFlags.clear()
        			flagsInput.Box.Text = ""
        			flagButtons[2]:SetText("Execute")
        			flagsStatus:SetText("Cleared. Flags already applied are not reverted")
        		end},
        		{Name = "Execute", Callback = function()
        			if fastFlags.isRunning() then
        				flagsStatus:SetText("Already applying flags...")
        				return
        			end
        			flagButtons[2]:SetText("Applying...")
        			fastFlags.execute(flagsInput.Box.Text, function(text)
        				flagsStatus:SetText(text)
        			end)
        			flagButtons[2]:SetText(fastFlags.isRunning() and "Applying..." or "Execute")
        		end},
        		{Name = "Rejoin", Style = "neutral", Callback = function()
        			if fastFlags.isRunning() then
        				flagsStatus:SetText("Wait until the flags finish applying")
        				return
        			end
        
        			rejoinToken = rejoinToken + 1
        			if not rejoinArmed then
        				rejoinArmed = true
        				flagButtons[3]:SetText("Tap again")
        				local token = rejoinToken
        				task.delay(confirmTimeout, function()
        					if token == rejoinToken and rejoinArmed then
        						rejoinArmed = false
        						flagButtons[3]:SetText("Rejoin")
        					end
        				end)
        				return
        			end
        
        			rejoinArmed = false
        			flagButtons[3]:SetText("Rejoining...")
        			flagsStatus:SetText("Rejoining the server...")
        
        			local teleportService = game:GetService("TeleportService")
        			local failedConnection
        			failedConnection = teleportService.TeleportInitFailed:Connect(function()
        				failedConnection:Disconnect()
        				pcall(function()
        					teleportService:Teleport(game.PlaceId, localPlayer)
        				end)
        			end)
        
        			local ok = pcall(function()
        				teleportService:TeleportToPlaceInstance(game.PlaceId, game.JobId, localPlayer)
        			end)
        			if not ok then
        				failedConnection:Disconnect()
        				pcall(function()
        					teleportService:Teleport(game.PlaceId, localPlayer)
        				end)
        			end
        		end},
        	})
        else
        	flagsPage:AddLabel({Text = "Update the FixLag core script to use Fast Flags"})
        end
        
        local settingsPage = window:AddTab({Name = "Settings"})
        settingsPage:AddLabel({Text = "FixLag  \u{B7}  by " .. theme.Author})
        settingsPage:AddLabel({Text = "Settings are saved automatically"})
        settingsPage:AddLabel({Text = "Open: swipe right from the left screen edge"})
        settingsPage:AddButton({Name = "Hide menu", Callback = function()
        	window:SetVisible(false)
        end})
        settingsPage:AddButton({Name = "Reset to defaults", Callback = resetToDefaults})
        local unloadControl = settingsPage:AddButton({Name = "Unload", Danger = true, Callback = function()
        	requestUnload()
        end})
        
        local toast = create("Frame", {
        	Name = "ConfirmToast",
        	AnchorPoint = Vector2.new(0.5, 1),
        	Position = toastHidden,
        	Size = UDim2.fromOffset(0, 48),
        	AutomaticSize = Enum.AutomaticSize.X,
        	BackgroundColor3 = theme.GlassBottom,
        	BackgroundTransparency = 0.12,
        	BorderSizePixel = 0,
        	ZIndex = 10,
        	Parent = window.Gui,
        }, {
        	corner(0, 4),
        	create("UIStroke", {Color = theme.Danger, Thickness = 1, ApplyStrokeMode = Enum.ApplyStrokeMode.Border}),
        	create("UIPadding", {
        		PaddingLeft = UDim.new(0, 14),
        		PaddingRight = UDim.new(0, 14),
        		PaddingTop = UDim.new(0, 8),
        	}),
        	create("UIListLayout", {Padding = UDim.new(0, 2), SortOrder = Enum.SortOrder.LayoutOrder}),
        	label({
        		Size = UDim2.fromOffset(0, 16),
        		AutomaticSize = Enum.AutomaticSize.X,
        		Text = confirmText,
        		TextSize = 13,
        		LayoutOrder = 1,
        	}),
        	label({
        		Size = UDim2.fromOffset(0, 14),
        		AutomaticSize = Enum.AutomaticSize.X,
        		Text = confirmHint,
        		TextSize = 11,
        		TextColor3 = theme.TextMuted,
        		LayoutOrder = 2,
        	}),
        })
        
        local function setArmed(state)
        	if destroyed then
        		return
        	end
        	confirming = state
        	animate(window.CloseButton, {
        		BackgroundTransparency = state and 0 or 1,
        		TextColor3 = state and theme.OnDanger or theme.TextMuted,
        	}, true)
        	animate(toast, {Position = state and toastShown or toastHidden}, true)
        	unloadControl:SetText(state and "Press again to confirm" or "Unload")
        end
        
        requestUnload = function()
        	confirmToken = confirmToken + 1
        	if confirming then
        		task.spawn(function()
        			pcall(core.shutdown)
        		end)
        		return
        	end
        
        	setArmed(true)
        	local token = confirmToken
        	task.delay(confirmTimeout, function()
        		if token == confirmToken and confirming then
        			setArmed(false)
        		end
        	end)
        end
        
        core.destroyGui = function()
        	core.destroyGui = nil
        	destroyed = true
        	palette.Destroy()
        	window:Destroy()
        	for _, feature in ipairs(ownedFeatures) do
        		feature:disable()
        		for index = #core.features, 1, -1 do
        			if core.features[index] == feature then
        				table.remove(core.features, index)
        			end
        		end
        	end
        end
    end)
    if not ok then
        warn("[FixLag] GUI failed to load: " .. tostring(err))
    end
end

local features = {}
for _, definition in ipairs(featureDefinitions) do
    definition.start = vm[definition.id]
    features[#features + 1] = featureClass.new(definition)
end

local api = {
    features = features,
    featureClass = featureClass,
    sessionClass = sessionClass,
    cleanUpMemory = cleanUpMemory,
}

function api.getSavedEnabled(id, default)
    local saved = settingsData.features[id]
    if type(saved) == "boolean" then
        return saved
    end
    return default
end

function api.getSavedValue(key, default)
    local saved = settingsData.values[key]
    if type(saved) == "number" then
        return saved
    end
    return default
end

function api.setSavedValue(key, value)
    settingsData.values[key] = value
    scheduleSettingsSave()
end

function api.setFeatureEnabled(feature, enabled)
    settingsData.features[feature.id] = enabled
    scheduleSettingsSave()
    feature:setEnabled(enabled)
end

function api.getGarouColor()
    return garouState.color
end

function api.getGarouDefaultColor()
    return garouDefaultColor
end

function api.setGarouColor(color)
    garouState.color = color
    settingsData.garouColor = colorToList(color)
    scheduleSettingsSave()

    local refresh = garouState.refresh
    if refresh then
        refresh()
    end
end

function api.getGarouTransparency()
    return garouState.transparency
end

function api.setGarouTransparency(amount)
    if amount ~= nil then
        amount = math.clamp(amount, 0, 1)
    end
    garouState.transparency = amount
    settingsData.garouTransparency = amount
    scheduleSettingsSave()

    local refresh = garouState.refresh
    if refresh then
        refresh()
    end
end

local function createFastFlags()
    local runService = game:GetService("RunService")
    local state = { running = false, runId = 0 }

    local prefixOrder = { "DFInt", "DFFlag", "FFlag", "FInt", "DFString", "FString" }
    local priorityKeywords = {
        "telemetry", "analytics", "crash", "taskscheduler", "targetfps", "frm", "fps", "ping",
        "network", "raknet", "physics", "unlock240", "variablemaxfps",
    }
    local skippedKeyParts = { "MacPlayer", "WindowsPlayer" }

    local function getSetters()
        return { setfflag }
    end

    local function getGetters()
        return { getfflag }
    end

    local function stripPrefix(name)
        for _, prefix in ipairs(prefixOrder) do
            if string.sub(name, 1, #prefix) == prefix then
                return string.sub(name, #prefix + 1)
            end
        end
        return name
    end

    local function normalizeValue(value)
        local lowered = string.lower(value)
        if lowered == "true" then
            return "True"
        end
        if lowered == "false" then
            return "False"
        end
        return value
    end

    local function parseFlags(text)
        local entries, positions = {}, {}
        if type(text) ~= "string" then
            return entries
        end

        text = text:gsub("\u{201C}", '"'):gsub("\u{201D}", '"')

        local position = 1
        while true do
            local _, keyEnd, key = string.find(text, '"([^"]+)"%s*:%s*', position)
            if not keyEnd then
                break
            end

            local value, valueEnd
            local _, quotedEnd, quoted = string.find(text, '^"([^"]*)"', keyEnd + 1)
            if quotedEnd then
                value, valueEnd = quoted, quotedEnd
            else
                local _, bareEnd, bare = string.find(text, "^([%w%.%+%-]+)", keyEnd + 1)
                if bareEnd then
                    value, valueEnd = bare, bareEnd
                end
            end
            position = (valueEnd or keyEnd) + 1

            if value ~= nil and value ~= "" and string.lower(value) ~= "null" then
                local skipped = false
                for _, part in ipairs(skippedKeyParts) do
                    if string.find(key, part, 1, true) then
                        skipped = true
                    end
                end

                local stem = stripPrefix(key)
                if not skipped and stem ~= "" then
                    local entry = { stem = stem, name = key, value = normalizeValue(value) }
                    local existing = positions[stem]
                    if existing then
                        entries[existing] = entry
                    else
                        entries[#entries + 1] = entry
                        positions[stem] = #entries
                    end
                end
            end
        end

        return entries
    end

    local function priorityOf(stem)
        local lowered = string.lower(stem)
        for index, keyword in ipairs(priorityKeywords) do
            if string.find(lowered, keyword, 1, true) then
                return index
            end
        end
        return 50
    end

    local function sortEntries(entries)
        for _, entry in ipairs(entries) do
            entry.priority = priorityOf(entry.stem)
        end
        table.sort(entries, function(a, b)
            if a.priority ~= b.priority then
                return a.priority < b.priority
            end
            return a.stem < b.stem
        end)
    end

    local function candidateNames(entry)
        local names, seen = {}, {}
        local function add(name)
            if not seen[name] then
                seen[name] = true
                names[#names + 1] = name
            end
        end

        local stem = entry.stem
        add(entry.name)
        add(stem)
        if not string.match(stem, "^FFlag") and not string.match(stem, "^DF") and not string.match(stem, "^FI") then
            add("FFlag" .. stem)
            add("DFFlag" .. stem)
            add("DFInt" .. stem)
            add("FInt" .. stem)
        end
        return names
    end

    local function attempt(callback)
        return (pcall(callback))
    end

    local function applyRuntimeFallback(entry)
        local stem = entry.stem
        local lowered = string.lower(entry.value)
        local enabled = lowered == "true" or lowered == "1" or lowered == "on"
        local number = tonumber(entry.value)

        if stem == "DebugFRMQualityLevelOverride" and number then
            return attempt(function()
                local level
                for _, item in ipairs(Enum.QualityLevel:GetEnumItems()) do
                    if item.Value == math.floor(number) then level = item; break end
                end
                if not level then error("Invalid quality level") end
                local rendering = settings().Rendering
                rendering.EditQualityLevel = level
                rendering.QualityLevel = level
            end)
        end

        if stem == "DebugForceDisableShadows" then
            return attempt(function()
                lighting.GlobalShadows = not enabled
            end)
        end

        if stem == "RenderShadowIntensity" and number then
            return attempt(function()
                lighting.ShadowSoftness = number
            end)
        end

        if stem == "RenderGrassHeightScaler" and number then
            return attempt(function()
                terrain.GrassLength = number
            end)
        end

        return false
    end

    local function writeFlag(setters, name, value)
        for _, setter in ipairs(setters) do
            local ok, result = pcall(setter, name, value)
            if ok and result ~= false then
                return true
            end
        end
        return false
    end

    local function writeVariants(setters, entry, variantWait)
        local names = candidateNames(entry)
        local accepted = false
        for index, name in ipairs(names) do
            if writeFlag(setters, name, entry.value) then
                accepted = true
            end
            if variantWait > 0 and index < #names then
                task.wait(variantWait)
            end
        end
        return accepted
    end

    local function readFlag(getter, entry)
        for _, name in ipairs(candidateNames(entry)) do
            local ok, value = pcall(getter, name)
            if ok and value ~= nil and value ~= "" then
                return value
            end
        end
        return nil
    end

    local function valuesEqual(a, b)
        local left, right = string.lower(tostring(a)), string.lower(tostring(b))
        if left == right then
            return true
        end
        local leftNumber, rightNumber = tonumber(left), tonumber(right)
        return leftNumber ~= nil and rightNumber ~= nil and leftNumber == rightNumber
    end

    local function verifySample(getter, entries, limit)
        local result = { checked = 0, verified = 0, failed = {} }
        if not getter or #entries == 0 or limit < 1 then
            return result
        end

        local step = math.max(1, math.floor(#entries / limit))
        for index = 1, #entries, step do
            if result.checked >= limit then
                break
            end
            local entry = entries[index]
            local current = readFlag(getter, entry)
            if current ~= nil then
                result.checked = result.checked + 1
                if valuesEqual(entry.value, current) then
                    result.verified = result.verified + 1
                else
                    result.failed[#result.failed + 1] = entry
                end
            end
        end
        return result
    end

    local function getPacing(count)
        local pacing = {
            dripWait = 0.008,
            variantWait = 0.004,
            batchEvery = 0,
            batchPause = 0,
            batchFrames = 0,
            verifyLimit = 28,
            retryLimit = 12,
        }

        if count >= 500 then
            pacing.dripWait = 0.018
            pacing.variantWait = 0.003
            pacing.batchEvery = 24
            pacing.batchPause = 0.14
            pacing.batchFrames = 2
            pacing.verifyLimit = 16
            pacing.retryLimit = 10
        elseif count >= 300 then
            pacing.dripWait = 0.014
            pacing.batchEvery = 32
            pacing.batchPause = 0.11
            pacing.batchFrames = 1
            pacing.verifyLimit = 20
        elseif count >= 150 then
            pacing.dripWait = 0.012
            pacing.batchEvery = 50
            pacing.batchPause = 0.08
        elseif count >= 80 then
            pacing.dripWait = 0.01
        end

        return pacing
    end

    local function waitFrames(frames)
        for _ = 1, frames do
            runService.Heartbeat:Wait()
        end
    end

    local function getText()
        local saved = settingsData.fastFlagsText
        return type(saved) == "string" and saved or ""
    end

    local function setText(text)
        settingsData.fastFlagsText = text ~= "" and text or nil
        scheduleSettingsSave()
    end

    local function cancel()
        state.runId = state.runId + 1
        state.running = false
    end

    local function execute(text, report)
        report = report or function() end

        if state.running then
            report("Already applying flags...")
            return false
        end

        local entries = parseFlags(text)
        if #entries == 0 then
            report('No flags found. Paste JSON like {"FFlagName": "True"}')
            return false
        end
        sortEntries(entries)

        state.runId = state.runId + 1
        state.running = true
        local runId = state.runId

        local function isCurrent()
            return state.runId == runId
        end

        local ok, summary = pcall(function()
            local setters = getSetters()
            local getters = getGetters()
            local pacing = getPacing(#entries)
            local total = #entries
            local acceptedCount = 0

            for index, entry in ipairs(entries) do
                if not isCurrent() then
                    return nil
                end

                local accepted = #setters > 0 and writeVariants(setters, entry, pacing.variantWait)
                local handled = applyRuntimeFallback(entry)
                if accepted or handled then
                    acceptedCount = acceptedCount + 1
                end

                if index == 1 or index % 5 == 0 or index == total then
                    report(string.format("Applying %d/%d...", index, total))
                end

                task.wait(pacing.dripWait)
                if pacing.batchEvery > 0 and index % pacing.batchEvery == 0 then
                    task.wait(pacing.batchPause)
                    if pacing.batchFrames > 0 then
                        waitFrames(pacing.batchFrames)
                    end
                end
            end

            if not isCurrent() then
                return nil
            end

            local parts = { string.format("Applied %d/%d flags", acceptedCount, total) }
            if #setters == 0 then
                parts[#parts + 1] = "no setfflag in this executor"
            end

            local getter = getters[1]
            if getter then
                report("Verifying...")
                local verification = verifySample(getter, entries, pacing.verifyLimit)

                if #verification.failed > 0 and #setters > 0 then
                    local retryCount = math.min(#verification.failed, pacing.retryLimit)
                    local retried = {}
                    for index = 1, retryCount do
                        if not isCurrent() then
                            return nil
                        end
                        local entry = verification.failed[index]
                        writeVariants(setters, entry, pacing.variantWait)
                        retried[#retried + 1] = entry
                        task.wait(math.max(pacing.dripWait, 0.012))
                    end
                    waitFrames(1)

                    local second = verifySample(getter, retried, retryCount)
                    verification.verified = verification.verified + second.verified
                end

                if verification.checked > 0 then
                    parts[#parts + 1] = string.format("verified %d/%d samples", verification.verified, verification.checked)
                end
            else
                parts[#parts + 1] = "cannot verify (no getfflag)"
            end

            return table.concat(parts, " \u{B7} ")
        end)

        if isCurrent() then
            state.running = false
        end

        if not ok then
            report("Failed: " .. tostring(summary))
            return false
        end
        if summary == nil then
            return false
        end

        report(summary)
        return true
    end

    return {
        getText = getText,
        setText = setText,
        execute = execute,
        cancel = cancel,
        clear = function()
            cancel()
            setText("")
        end,
        isRunning = function()
            return state.running
        end,
    }
end

api.fastFlags = createFastFlags()

local function shutdown()
    if shuttingDown then return end
    shuttingDown = true
    if api.fastFlags then
        api.fastFlags.cancel()
    end
    if api.destroyGui then
        pcall(api.destroyGui)
    end
    for _, feature in ipairs(features) do
        feature:disable()
    end
    table.clear(pendingAdded)
    table.clear(workspaceScanner.queue)
    writeSettings()
    getgenv().fixLagCore = nil
    getgenv().fixLagShutdown = nil
end

api.shutdown = shutdown
getgenv().fixLagCore = api
getgenv().fixLagShutdown = shutdown

for _, feature in ipairs(features) do
    if api.getSavedEnabled(feature.id, feature.default) then
        feature:enable()
    end
end
loadGui()
