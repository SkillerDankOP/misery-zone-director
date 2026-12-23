local T = require("text")
local Spawn = require("spawn")
local Pace = require("pace")

local UI = Hub.ui
local valid, try = UI.valid, UI.try

local SLOW_MS = 4
local TICK_MS, PACE_SECONDS, HEADING_SECONDS, HEADING_MIN, AHEAD_DEGREES = 1000, 5, 10, 15 * Spawn.CM, 50
local BASE_RADIUS, TRACE_DEPTH, NOTE_COLOR = 50 * Spawn.CM, 600, { R = 1, G = 0.55, B = 0.35, A = 1 }
local GENERATED, HUB_LEVEL, TERRAIN = "/WorldGeneration/", "L_SafeHub", "L_MainTerrain"
local NO_COLOR = { R = 0, G = 0, B = 0, A = 0 }
local RETRY = { ["no stash"] = true, ["no animals"] = true }

local settings = Hub.settings({
    title = "Zone Director",
    description = "Events built from the game's own creatures, loot and emissions: a distress signal, a hunting pack, a storm front and a guarded stash. Host only: on a co-op guest it does nothing.",
    translate = T,
    {
        key = "frequency", label = "Events", type = "choice", default = "normal", group = "Pacing",
        choices = { { value = "off", label = "Off" }, { value = "rare", label = "Rare" }, { value = "normal", label = "Normal" }, { value = "often", label = "Often" } },
        description = "How often events start on their own. They wait while you are hurt, starving or close to an emission.",
    },
    {
        key = "difficulty", label = "Difficulty", type = "choice", default = "normal", group = "Pacing",
        choices = { { value = "easy", label = "Easy" }, { value = "normal", label = "Normal" }, { value = "hard", label = "Hard" } },
        description = "Guards per event, pack size and how early a storm front brings the emission.",
    },
    {
        key = "pathOnly", label = "Events only near my path", type = "toggle", default = false, group = "Pacing",
        description = "Places events ahead of where you are heading and waits while you stand still.",
    },
    { key = "distress", label = "Distress signal", type = "toggle", default = true, group = "Events" },
    { key = "pack", label = "Animal pack", type = "toggle", default = true, group = "Events" },
    { key = "storm", label = "Storm front", type = "toggle", default = true, group = "Events" },
    { key = "stash", label = "Guarded stash", type = "toggle", default = true, group = "Events" },
    {
        key = "debug", label = "Debug trigger", type = "toggle", default = false, group = "Debug",
        description = "Turns on the key and button below, which start an event at once.",
    },
    {
        key = "debugEvent", label = "Event to start", type = "choice", default = "any", group = "Debug",
        choices = {
            { value = "any", label = "Any" }, { value = "distress", label = "Distress signal" }, { value = "pack", label = "Animal pack" },
            { value = "storm", label = "Storm front" }, { value = "stash", label = "Guarded stash" },
        },
    },
    { key = "debugKey", label = "Start an event", type = "keybind", default = "", group = "Debug" },
    { key = "debugStart", label = "Start an event now", type = "button", text = "Start", group = "Debug" },
})

local events, order = {}, {}
local state = {
    run = nil, event = nil, client = false, slot = nil, loadedAt = os.clock(), nextAt = 0, last = nil, started = 0, outcomes = {},
    ticks = 0, tickTotal = 0, tickMax = 0, slowest = {}, spawnMs = nil, problem = nil, gate = nil, zone = nil, zoneAt = -100,
    trail = {}, heading = nil, paceAt = -100, guestTold = false, world = nil, swept = 0,
}

local function register(event)
    assert(type(event) == "table" and type(event.id) == "string", "MiseryDirector.register needs an id")
    assert(type(event.start) == "function" and type(event.step) == "function", "MiseryDirector.register needs start and step")
    if not events[event.id] then order[#order + 1] = event.id end
    events[event.id] = event
end

local function instance(name)
    local cached = state[name]
    if valid(cached) then return cached end
    for _, object in ipairs(FindAllOf(name) or {}) do
        if valid(object) and not (try(function() return object:GetFullName() end) or "Default__"):find("Default__", 1, true) then
            state[name] = object
            return object
        end
    end
end

local function zoneUnder(pawn, here)
    local kismet = StaticFindObject("/Script/Engine.Default__KismetSystemLibrary")
    if not valid(kismet) then return "wild" end
    local hit = {}
    local ok = pcall(function()
        kismet:LineTraceSingle(pawn, here, { X = here.X, Y = here.Y, Z = here.Z - TRACE_DEPTH }, 0, false, { pawn }, 0, hit, true, NO_COLOR, NO_COLOR, 0)
    end)
    if not ok or not hit.bBlockingHit then return "wild" end
    local struck = try(function() return hit.Component:Get() end)
    local owner = valid(struck) and try(function() return struck:GetOwner() end)
    local name = valid(owner) and try(function() return owner:GetFullName() end) or ""
    if not name:find(GENERATED, 1, true) then return "wild" end
    local level = name:match("%.(L_[%w_]+):")
    if level == HUB_LEVEL then return "hub" end
    if not level or level == TERRAIN then return "wild" end
    return "zone"
end

local function doorOf(manager)
    local door = manager and try(function() return manager.StartDoorLocation end)
    local x, y = door and try(function() return door.X end), door and try(function() return door.Y end)
    if type(x) ~= "number" or type(y) ~= "number" or (x == 0 and y == 0) then return nil end
    return { X = x, Y = y }
end

local function zoneKind(pawn, here, manager, now)
    if state.zone and now - state.zoneAt < PACE_SECONDS then return state.zone end
    local zone = type(Hub.zone) == "function" and Hub.zone() or nil
    local kind
    if zone then
        kind = zone.kind
    else
        local door = doorOf(manager)
        kind = (door and Spawn.flat(door, here) <= BASE_RADIUS) and "base" or zoneUnder(pawn, here)
    end
    state.zone, state.zoneAt = kind, now
    return kind
end

local function track(here, now)
    local trail = state.trail
    trail[#trail + 1] = { X = here.X, Y = here.Y, at = now }
    while #trail > 1 and now - trail[1].at > HEADING_SECONDS do table.remove(trail, 1) end
    local first = trail[1]
    local dx, dy = here.X - first.X, here.Y - first.Y
    local moved = math.sqrt(dx * dx + dy * dy)
    state.heading = moved >= HEADING_MIN and { X = dx / moved, Y = dy / moved } or nil
end

local function timed(work)
    local started = os.clock()
    work()
    Spawn.cost.ui = Spawn.cost.ui + (os.clock() - started) * 1000
end

local function notify(text) timed(function() Hub.notify(text, NOTE_COLOR) end) end

local function baseContext()
    local map, chronicle = Hub.shared("MiseryMap"), Hub.shared("MiseryChronicle")
    return {
        T = T, notify = notify, now = os.clock(),
        mark = function(key, spot, label, color) if map and map.addMarker then timed(function() pcall(map.addMarker, key, spot, label, color) end) end end,
        unmark = function(key) if map and map.removeMarker then pcall(map.removeMarker, key) end end,
        journal = function(text) if chronicle and chronicle.note then timed(function() pcall(chronicle.note, text) end) end end,
    }
end

local function context()
    local player = Hub.player()
    local pawn = player and try(function() return player.SGKCharacter end)
    if not valid(pawn) then return nil end
    local here = Spawn.location(pawn)
    if not here then return nil end
    local ctx = baseContext()
    ctx.player, ctx.pawn, ctx.here = player, pawn, here
    ctx.server = not state.client and Spawn.isServer(pawn)
    ctx.manager = instance("BP_GlobalManager_C")
    ctx.heading, ctx.pathOnly = state.heading, settings.pathOnly == true
    function ctx.ahead(spot)
        if not ctx.pathOnly then return true end
        if not ctx.heading then return false end
        local dx, dy = spot.X - here.X, spot.Y - here.Y
        local length = math.sqrt(dx * dx + dy * dy)
        if length <= 0 then return false end
        return (dx * ctx.heading.X + dy * ctx.heading.Y) / length >= math.cos(math.rad(AHEAD_DEGREES))
    end
    function ctx.spot(nearMeters, farMeters)
        local near, far = nearMeters * Spawn.CM, farMeters * Spawn.CM
        if not ctx.pathOnly then return Spawn.reachablePoint(pawn, here, near, far) end
        if not ctx.heading then return nil end
        local middle = (near + far) / 2
        local origin = { X = here.X + ctx.heading.X * middle, Y = here.Y + ctx.heading.Y * middle, Z = here.Z }
        local spot = Spawn.reachablePoint(pawn, origin, 0, (far - near) / 2)
        if spot and Spawn.flat(spot, here) >= near * 0.8 and ctx.ahead(spot) then return spot end
        return nil
    end
    return ctx
end

local function finish(ctx, reason, everything)
    local run, event = state.run, state.event
    state.run, state.event, state.last = nil, nil, reason
    state.outcomes[reason] = (state.outcomes[reason] or 0) + 1
    state.nextAt = Pace.nextAt(os.clock(), settings.frequency, RETRY[reason] and "retry" or reason, math.random())
    if event and event.stop then
        local ok, problem = pcall(event.stop, run, ctx or baseContext(), reason, everything)
        if not ok then Hub.log("stop failed: " .. tostring(problem)) end
    end
    if state.slot and event then Hub.writeData("last-" .. state.slot .. ".txt", string.format("%s %s %s\n", os.date("%Y-%m-%d %H:%M:%S"), event.id, reason)) end
end

local function start(id)
    if state.client then return false, T("only the host runs events") end
    if state.run then return false, T("an event is running") end
    local event = events[id]
    if not event then return false, T("no such event") end
    local ctx = context()
    if not ctx then return false, T("no player") end
    if not ctx.server then return false, T("only the host runs events") end
    local options = Pace.options(settings.values())
    if event.canStart then
        local allowed, why = event.canStart(ctx, options)
        if not allowed then return false, why end
    end
    local started = os.clock()
    local ok, run, problem = pcall(event.start, ctx, options)
    state.spawnMs = (os.clock() - started) * 1000
    if not ok or not run then
        state.problem = tostring(ok and problem or run)
        Hub.log("could not start " .. event.id .. ": " .. state.problem)
        return false, state.problem
    end
    run.startedAt = ctx.now
    state.run, state.event, state.started = run, event, state.started + 1
    Hub.log("started " .. event.id)
    return true
end

local function enabled()
    local list = {}
    for _, id in ipairs(order) do
        local value = settings[id]
        list[id] = value ~= false
    end
    return list
end

local function eventList()
    local list = {}
    for _, id in ipairs(order) do list[#list + 1] = events[id] end
    return list
end

local function paceInput(ctx)
    local vitals = {}
    for _, name in ipairs({ "CurrentHealth", "MaxHealth", "CurrentHunger", "MaxHunger", "CurrentThirst", "MaxThirst" }) do
        vitals[name] = tonumber(try(function() return ctx.player[name] end))
    end
    return {
        frequency = settings.frequency, client = state.client, running = state.run ~= nil, now = ctx.now, loadedAt = state.loadedAt,
        nextAt = state.nextAt, options = Pace.options(settings.values()), pathOnly = ctx.pathOnly, heading = ctx.heading, enabled = enabled(),
        zone = zoneKind(ctx.pawn, ctx.here, ctx.manager, ctx.now),
        countdown = ctx.manager and tonumber(try(function() return ctx.manager.TimeUntilEmmision end)),
        vitals = {
            health = vitals.CurrentHealth, maxHealth = vitals.MaxHealth, hunger = vitals.CurrentHunger,
            maxHunger = vitals.MaxHunger, thirst = vitals.CurrentThirst, maxThirst = vitals.MaxThirst,
        },
    }
end

local function pace(ctx)
    if ctx.now - state.paceAt < PACE_SECONDS then return end
    state.paceAt = ctx.now
    local input = paceInput(ctx)
    local open, why = Pace.gate(input)
    state.gate = open and "open" or why
    if not open or not ctx.server then return end
    local list, total = Pace.candidates(input, eventList())
    local options = input.options
    for _ = 1, #list do
        local event = Pace.pick(list, total, math.random())
        if not event then break end
        local allowed = not event.canStart or event.canStart(ctx, options)
        if allowed and start(event.id) then return end
        for index, entry in ipairs(list) do
            if entry.event == event then
                total = total - entry.weight
                table.remove(list, index)
                break
            end
        end
    end
    state.gate = "nothing fits"
end

local function tick()
    if not state.slot or state.client then return end
    local ctx = context()
    if not ctx then return end
    track(ctx.here, ctx.now)
    if state.run then
        local ok, result = pcall(state.event.step, state.run, ctx)
        if not ok then
            Hub.log("step failed: " .. tostring(result))
            finish(ctx, "error", true)
        elseif result then
            Hub.log(state.event.id .. " finished: " .. tostring(result))
            finish(ctx, result, false)
        end
    else
        pace(ctx)
    end
end

register(require("distress"))
register(require("pack"))
register(require("storm"))
register(require("stash"))

local function trigger()
    if not settings.debug then return end
    local id = settings.debugEvent
    if id == "any" or not events[id] then
        local open = {}
        for _, name in ipairs(order) do
            if settings[name] ~= false then open[#open + 1] = name end
        end
        id = open[math.random(math.max(1, #open))] or order[1]
    end
    local ok, why = start(id)
    if not ok then notify(T("Zone Director: %s", T(tostring(why)))) end
end
settings.onPress("debugStart", trigger)
settings.onPress("debugKey", trigger)

local function currentWorld()
    local player = Hub.player()
    local pawn = player and try(function() return player.SGKCharacter end)
    return Spawn.worldOf(pawn)
end

local function reset(event, isLoad)
    if state.run then finish(nil, "reload", true) end
    state.swept = Spawn.sweep(currentWorld())
    if isLoad then
        state.slot, state.client = event.slot, event.client == true
        if state.client and not state.guestTold then
            state.guestTold = true
            notify(T("Zone Director runs on the host only. Events are off on this guest."))
        end
    end
    state.BP_GlobalManager_C, state.zone, state.trail, state.heading = nil, nil, {}, nil
    state.loadedAt, state.paceAt = os.clock(), -100
    state.nextAt = Pace.nextAt(os.clock(), settings.frequency, "load", math.random())
end
Hub.events.on("load", function(event) reset(event, true) end)
Hub.events.on("respawn", function(event) reset(event, false) end)
Hub.events.on("death", function()
    if not state.run then return end
    local ctx = baseContext()
    ctx.manager = instance("BP_GlobalManager_C")
    local reason = state.event.onDeath and select(2, pcall(state.event.onDeath, state.run, ctx)) or nil
    finish(ctx, type(reason) == "string" and reason or "death", false)
end)

LoopInGameThreadWithDelay(TICK_MS, function()
    for key in pairs(Spawn.cost) do Spawn.cost[key] = 0 end
    local heap, started = collectgarbage("count"), os.clock()
    local ok, problem = pcall(tick)
    local spent = (os.clock() - started) * 1000
    heap = collectgarbage("count") - heap
    state.ticks, state.tickTotal, state.tickMax = state.ticks + 1, state.tickTotal + spent, math.max(state.tickMax, spent)
    local phase = state.run and ((state.event.id or "?") .. ":" .. tostring(state.run.work or "run")) or "idle"
    if spent > (state.slowest[phase] or 0) then state.slowest[phase] = spent end
    if spent >= SLOW_MS then Hub.log(string.format("slow frame %.1fms: %s nav=%.1f spawn=%.1f load=%.1f orders=%.1f ui=%.1f heap=%+.0fKB",
        spent, phase, Spawn.cost.nav, Spawn.cost.spawn, Spawn.cost.load, Spawn.cost.orders, Spawn.cost.ui, heap)) end
    if not ok and state.problem ~= tostring(problem) then
        state.problem = tostring(problem)
        Hub.log("tick failed: " .. state.problem)
    end
end)

Hub.onUnload(function()
    if state.run then finish(context(), "unload", true) end
    Spawn.sweep(currentWorld())
end)

local function debug()
    local ctx = context()
    return {
        slot = state.slot, client = state.client, frequency = settings.frequency, difficulty = settings.difficulty, pathOnly = settings.pathOnly,
        events = order, started = state.started, last = state.last, outcomes = state.outcomes, gate = state.gate, zone = state.zone,
        nextIn = math.floor(state.nextAt - os.clock()), moving = state.heading ~= nil, spawned = Spawn.count(), swept = state.swept,
        problem = state.problem, spawnMs = state.spawnMs, ticks = state.ticks, tickMaxMs = state.tickMax, slowestMs = state.slowest,
        tickAvgMs = state.ticks > 0 and state.tickTotal / state.ticks or 0,
        active = state.run and { id = state.event.id, work = state.run.work, detail = ctx and state.event.debug and state.event.debug(state.run, ctx) } or nil,
    }
end

Hub.share({
    register = register,
    start = start,
    active = function() return state.event and state.event.id or nil end,
    debug = debug,
})
