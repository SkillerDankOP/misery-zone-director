local Spawn = require("spawn")
local Guards = require("guards")

local UI = Hub.ui
local valid, try = UI.valid, UI.try

local CM = Spawn.CM
local GENERATED, HUB_LEVEL = "/WorldGeneration/", "L_SafeHub"
local CLASSES = {
    { name = "BP_SafeWrold_C", weight = 3 }, { name = "BP_Safe_C", weight = 3 },
    { name = "BP_CabinetWorld_C", weight = 1 }, { name = "BP_CuboardWorld_C", weight = 1 }, { name = "BP_WordrobeWorld_C", weight = 1 },
}
local MARKER, MARKER_COLOR = "director.stash", { R = 1, G = 0.8, B = 0.3 }
local NEAR, FAR, ENGAGE, LEAVE, LIFETIME = 40 * CM, 450 * CM, 35 * CM, 120 * CM, 25 * 60

local Stash = { id = "stash", name = "Guarded stash", zones = { zone = 2, wild = 1 } }

local function inventoryOf(actor)
    local inventory = valid(actor) and try(function() return actor.BP_MasterInventory end)
    return valid(inventory) and inventory or nil
end

local function opened(actor)
    local inventory = inventoryOf(actor)
    return inventory ~= nil and try(function() return inventory.HasRandomItemsSpawned end) == true
end

local function candidates(run, ctx, class)
    for _, actor in ipairs(FindAllOf(class.name) or {}) do
        local name = valid(actor) and try(function() return actor:GetFullName() end) or ""
        local level = name:match("%.(L_[%w_]+):")
        if name:find(GENERATED, 1, true) and level ~= HUB_LEVEL and not opened(actor) then
            local spot = Spawn.location(actor)
            local away = spot and Spawn.flat(spot, ctx.here)
            if away and away >= NEAR and away <= FAR and ctx.ahead(spot) then
                run.found[#run.found + 1] = { actor = actor, spot = { X = spot.X, Y = spot.Y, Z = spot.Z }, weight = class.weight, level = level, name = name }
            end
        end
    end
end

local function pick(found)
    local total = 0
    for _, entry in ipairs(found) do total = total + entry.weight end
    local roll = math.random() * total
    for _, entry in ipairs(found) do
        roll = roll - entry.weight
        if roll <= 0 then return entry end
    end
    return found[#found]
end

function Stash.start(_, options)
    return { scan = 1, found = {}, guards = options.guards, work = "search" }
end

local function announce(run, ctx, chosen)
    run.box, run.spot, run.level, run.name = chosen.actor, chosen.spot, chosen.level, chosen.name
    local yaw = math.deg(math.atan(ctx.here.Y - chosen.spot.Y, ctx.here.X - chosen.spot.X))
    run.squad = Guards.new(chosen.spot, run.guards, yaw, ENGAGE)
    local meters = math.floor(Spawn.flat(chosen.spot, ctx.here) / CM + 0.5)
    ctx.mark(MARKER, chosen.spot, ctx.T("Stash"), MARKER_COLOR)
    ctx.notify(ctx.T("Word of an untouched stash, %d m away. Someone guards it.", meters))
    ctx.journal(ctx.T("Heard about a guarded stash."))
    Hub.log(string.format("stash %s at %.0f %.0f %.0f (%d m), %d guards", chosen.name:match("[^.]+$") or "?", chosen.spot.X, chosen.spot.Y, chosen.spot.Z, meters, run.guards))
end

function Stash.step(run, ctx)
    if not run.box then
        run.work = "search"
        local class = CLASSES[run.scan]
        if class then
            candidates(run, ctx, class)
            run.scan = run.scan + 1
            return nil
        end
        if #run.found == 0 then return "no stash" end
        announce(run, ctx, pick(run.found))
        run.found = nil
        return nil
    end
    run.work = "watch"
    if not valid(run.box) or try(function() return run.box:GetFullName() end) ~= run.name then return "stash gone" end
    if not run.opened and opened(run.box) then
        run.opened = true
        ctx.unmark(MARKER)
        ctx.notify(ctx.T("You opened the stash"))
        Hub.log("stash opened")
    end
    if Guards.spawnOne(run.squad, ctx) then run.work = "spawn" end
    local _, engaged, lost = Guards.step(run.squad, ctx)
    if engaged then
        run.work = "engage"
        ctx.notify(ctx.T("The stash guards spotted you!"))
        Hub.log("stash guards engaged the player")
    end
    if lost then
        ctx.notify(ctx.T("The bandits lost your trail"))
        return "lost"
    end
    local away = Spawn.flat(run.spot, ctx.here)
    if run.opened and Guards.cleared(run.squad) then return "cleared" end
    if run.opened and away > LEAVE then return "looted" end
    if away > FAR + LEAVE then return "abandoned" end
    if ctx.now - run.startedAt > LIFETIME then return "expired" end
end

function Stash.stop(run, ctx, reason, everything)
    ctx.unmark(MARKER)
    if run.squad then
        local far = not ctx.here or Spawn.flat(run.spot, ctx.here) > ENGAGE * 2
        if everything or far then Guards.destroy(run.squad) end
    end
    Hub.log("stash ended: " .. reason)
end

function Stash.debug(run, ctx)
    if not run.box then return { searching = true, scan = run.scan, found = run.found and #run.found or 0 } end
    local detail = Guards.debug(run.squad, ctx)
    detail.spot, detail.level, detail.opened = run.spot, run.level, run.opened == true
    detail.container = run.name and run.name:match("[^.:]+$") or nil
    detail.meters = math.floor(Spawn.flat(run.spot, ctx.here) / CM + 0.5)
    return detail
end

return Stash
