local Spawn = {}

local UI = Hub.ui
local valid, try = UI.valid, UI.try

local NAV = "/Script/NavigationSystem.Default__NavigationSystemV1"
local AI_HELPER = "/Script/AIModule.Default__AIBlueprintHelperLibrary"
local KISMET = "/Script/Engine.Default__KismetSystemLibrary"
local LIFT, POINT_TRIES = 100, 12
local SAME_FLOOR = { X = 60, Y = 60, Z = 150 }
local BEHAVIOUR = { still = 1, roam = 3, melee = 7, range = 8, search = 9 }
Spawn.BEHAVIOUR = BEHAVIOUR
Spawn.CM = 100

local statics, classes = {}, {}
local spawned, dead = {}, {}

local function static(path)
    if not valid(statics[path]) then statics[path] = StaticFindObject(path) end
    return valid(statics[path]) and statics[path] or nil
end

function Spawn.class(path)
    -- WHY: GC unloads these classes, and IsValid is then true for whatever reuses the memory, so the name must match.
    -- LoadAsset goes first (8 ms when cold): a StaticFindObject miss scans every object (16 ms).
    local kept = classes[path]
    if valid(kept) and (try(function() return kept:GetFullName() end) or ""):sub(-#path) == path then return kept end
    local ok, loaded = false, nil
    if type(LoadAsset) == "function" then ok, loaded = pcall(LoadAsset, path) end
    local class = ok and valid(loaded) and loaded or StaticFindObject(path)
    classes[path] = valid(class) and class or nil
    return classes[path]
end

function Spawn.isServer(context)
    local kismet = static(KISMET)
    return kismet ~= nil and try(function() return kismet:IsServer(context) end) == true
end

local function flat(a, b) return math.sqrt((a.X - b.X) ^ 2 + (a.Y - b.Y) ^ 2) end
Spawn.flat = flat

Spawn.cost = { nav = 0, spawn = 0, load = 0, ui = 0, orders = 0 }

local function order(work)
    local started = os.clock()
    local ok = pcall(work)
    Spawn.cost.orders = Spawn.cost.orders + (os.clock() - started) * 1000
    return ok
end

local function reachable(context, origin, minimum, maximum)
    local nav = static(NAV)
    if not nav then return nil end
    local best
    for _ = 1, POINT_TRIES do
        local point = {}
        local ok, found = pcall(function() return nav:K2_GetRandomReachablePointInRadius(context, origin, point, maximum, nil, nil) end)
        if ok and found and type(point.X) == "number" then
            local away = flat(point, origin)
            local candidate = { X = point.X, Y = point.Y, Z = point.Z }
            if away >= minimum then return candidate end
            if not best or away > best.away then best = { away = away, spot = candidate } end
        end
    end
    return best and best.away >= minimum * 0.5 and best.spot or nil
end

function Spawn.reachablePoint(context, origin, minimum, maximum)
    local started = os.clock()
    local spot = reachable(context, origin, minimum, maximum)
    Spawn.cost.nav = Spawn.cost.nav + (os.clock() - started) * 1000
    return spot
end

function Spawn.project(context, point)
    local nav = static(NAV)
    if not nav then return point end
    local projected = {}
    local ok, found = pcall(function() return nav:K2_ProjectPointToNavigation(context, point, projected, nil, nil, { X = 500, Y = 500, Z = 1000 }) end)
    if ok and found and type(projected.X) == "number" then return { X = projected.X, Y = projected.Y, Z = projected.Z } end
    return point
end

function Spawn.postNear(context, spot, minimum, maximum)
    local nav, started, post = static(NAV), os.clock(), nil
    for _ = 1, nav and POINT_TRIES or 0 do
        local angle, away = math.random() * 2 * math.pi, minimum + math.random() * (maximum - minimum)
        local point, projected = { X = spot.X + math.cos(angle) * away, Y = spot.Y + math.sin(angle) * away, Z = spot.Z }, {}
        local ok, found = pcall(function() return nav:K2_ProjectPointToNavigation(context, point, projected, nil, nil, SAME_FLOOR) end)
        if ok and found and type(projected.X) == "number" then
            post = { X = projected.X, Y = projected.Y, Z = projected.Z }
            break
        end
    end
    Spawn.cost.nav = Spawn.cost.nav + (os.clock() - started) * 1000
    return post
end

local function worldOf(actor)
    local world = try(function() return actor:GetWorld() end)
    return valid(world) and try(function() return world:GetAddress() end) or nil
end

local function classOf(actor)
    local class = try(function() return actor:GetClass() end)
    return valid(class) and try(function() return class:GetAddress() end) or nil
end

local function remember(actor)
    spawned[#spawned + 1] = { actor = actor, class = classOf(actor), world = worldOf(actor) }
end

local function same(entry)
    return valid(entry.actor) and classOf(entry.actor) == entry.class and worldOf(entry.actor) == entry.world
end

function Spawn.ai(context, classPath, spot, yaw)
    local loading = os.clock()
    local class = Spawn.class(classPath)
    Spawn.cost.load = Spawn.cost.load + (os.clock() - loading) * 1000
    local helper = static(AI_HELPER)
    if not class or not helper then return nil, "class or AI helper missing" end
    local started = os.clock()
    local pawn = try(function()
        return helper:SpawnAIFromClass(context, class, nil, { X = spot.X, Y = spot.Y, Z = spot.Z + LIFT }, { Pitch = 0, Yaw = yaw or 0, Roll = 0 }, true, nil)
    end)
    Spawn.cost.spawn = Spawn.cost.spawn + (os.clock() - started) * 1000
    if not valid(pawn) then
        Hub.log(string.format("could not spawn %s at %.0f %.0f %.0f", classPath:match("[^.]+$"), spot.X, spot.Y, spot.Z))
        return nil, "SpawnAIFromClass returned nothing"
    end
    remember(pawn)
    return pawn
end

function Spawn.brain(pawn)
    if dead[pawn] then return nil end
    local controller = valid(pawn) and try(function() return pawn:GetController() end)
    local smart = valid(controller) and try(function() return controller["Smart AI Component"] end)
    if valid(smart) then return smart end
    smart = valid(pawn) and try(function() return pawn.BP_AIComponent end)
    return valid(smart) and smart or nil
end

function Spawn.dead(pawn)
    if pawn == nil or dead[pawn] then return true end
    if not valid(pawn) then
        dead[pawn] = true
        return true
    end
    local smart = try(function() return pawn.BP_AIComponent end)
    if not valid(smart) or try(function() return smart.Dead end) == true then
        dead[pawn] = true
        return true
    end
    return false
end

function Spawn.kill(pawn, keepSeconds)
    local smart = valid(pawn) and try(function() return pawn.BP_AIComponent end)
    if not valid(smart) then return false end
    pcall(function() smart["Take Damage"](smart, 1000000) end)
    if keepSeconds then pcall(function() smart["Dead Despawned Time"] = keepSeconds end) end
    return try(function() return smart.Dead end) == true
end

function Spawn.searchAt(pawn, spot)
    local smart = Spawn.brain(pawn)
    if not smart then return false end
    return order(function()
        smart["Search Location"] = { X = spot.X, Y = spot.Y, Z = spot.Z }
        smart["Set BB Location"](smart, { X = spot.X, Y = spot.Y, Z = spot.Z })
        smart["Set BB Current Behaviour"](smart, BEHAVIOUR.search, false)
    end)
end

function Spawn.attack(pawn, target)
    local smart = Spawn.brain(pawn)
    if not smart or not valid(target) then return false end
    return order(function()
        smart["Set BB Attack Target"](smart, target)
        smart["Set BB Current Behaviour"](smart, BEHAVIOUR.melee, false)
    end)
end

function Spawn.state(pawn)
    if Spawn.dead(pawn) then return { dead = true } end
    local smart = Spawn.brain(pawn)
    if not smart then return nil end
    return {
        behaviour = try(function() return smart["AI Current Behaviour"] end),
        combat = try(function() return smart.Combat end) == true,
        dead = false,
    }
end

function Spawn.destroy(actor)
    for index = #spawned, 1, -1 do
        local entry = spawned[index]
        if entry.actor == actor then
            if same(entry) then pcall(function() actor:K2_DestroyActor() end) end
            table.remove(spawned, index)
        end
    end
end

function Spawn.sweep(world)
    local removed = 0
    for _, entry in ipairs(spawned) do
        if entry.world == world and same(entry) then
            pcall(function() entry.actor:K2_DestroyActor() end)
            removed = removed + 1
        end
    end
    spawned, dead = {}, {}
    return removed
end

function Spawn.count() return #spawned end

function Spawn.location(actor)
    if actor == nil or not valid(actor) then return nil end
    return try(function() return actor:K2_GetActorLocation() end)
end

function Spawn.worldOf(actor) return valid(actor) and worldOf(actor) or nil end

return Spawn
