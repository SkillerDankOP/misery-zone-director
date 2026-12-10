local Spawn = require("spawn")
local Guards = require("guards")

local UI = Hub.ui
local valid, try = UI.valid, UI.try

local VICTIM = "/Game/Blueprints/AI/BP_NormalBandit.BP_NormalBandit_C"
local MARKER, MARKER_COLOR = "director.distress", { R = 1, G = 0.35, B = 0.25 }
local CM = Spawn.CM
local NEAR, FAR, ENGAGE, ABANDON, LIFETIME, BODY_KEEP = 50, 90, 35 * CM, 250 * CM, 20 * 60, 3600

local Distress = { id = "distress", name = "Distress signal", zones = { zone = 1, wild = 1 } }

local function inventoryOf(actor)
    local inventory = valid(actor) and try(function() return actor.BP_MasterInventory end)
    return valid(inventory) and inventory or nil
end

function Distress.start(ctx, options)
    local spot = ctx.spot(NEAR, FAR)
    if not spot then return nil, "no reachable spot around the player" end
    local yaw = math.deg(math.atan(ctx.here.Y - spot.Y, ctx.here.X - spot.X))
    local victim, problem = Spawn.ai(ctx.pawn, VICTIM, spot, yaw)
    if not victim then return nil, problem end
    if not Spawn.kill(victim, BODY_KEEP) then
        Spawn.destroy(victim)
        return nil, "the victim did not die"
    end
    local meters = math.floor(Spawn.flat(spot, ctx.here) / CM + 0.5)
    ctx.notify(ctx.T("Distress signal picked up, %d m away", meters))
    ctx.mark(MARKER, spot, ctx.T("Distress signal"), MARKER_COLOR)
    ctx.journal(ctx.T("Picked up a distress signal."))
    Hub.log(string.format("distress at %.0f %.0f %.0f (%d m), %d guards", spot.X, spot.Y, spot.Z, meters, options.guards))
    return { body = victim, spot = spot, squad = Guards.new(spot, options.guards, yaw, ENGAGE), looted = false }
end

function Distress.step(run, ctx)
    run.work = "watch"
    if not valid(run.body) then return "body gone" end
    local inventory = inventoryOf(run.body)
    if not run.looted and inventory and try(function() return inventory.HasRandomItemsSpawned end) == true then
        run.looted, run.work = true, "loot"
        ctx.unmark(MARKER)
        ctx.notify(ctx.T("You found the source of the signal"))
        Hub.log("distress body searched")
    end
    if Guards.spawnOne(run.squad, ctx) then run.work = "spawn" end
    local _, engaged, lost = Guards.step(run.squad, ctx)
    if engaged then
        run.work = "engage"
        ctx.notify(ctx.T("It was a trap!"))
        Hub.log("distress guards engaged the player")
    end
    if lost then
        ctx.notify(ctx.T("The bandits lost your trail"))
        return "lost"
    end
    if run.looted and Guards.cleared(run.squad) then return "cleared" end
    if Spawn.flat(run.spot, ctx.here) > ABANDON then return "abandoned" end
    if ctx.now - run.startedAt > LIFETIME then return "expired" end
end

function Distress.stop(run, ctx, reason, everything)
    ctx.unmark(MARKER)
    local far = not ctx.here or Spawn.flat(run.spot, ctx.here) > ENGAGE * 2
    if everything or far then Guards.destroy(run.squad) end
    if everything or (far and not run.looted) then Spawn.destroy(run.body) end
    Hub.log("distress ended: " .. reason)
end

function Distress.debug(run, ctx)
    local inventory = inventoryOf(run.body)
    local detail = Guards.debug(run.squad, ctx)
    detail.spot, detail.looted = run.spot, run.looted
    detail.meters = math.floor(Spawn.flat(run.spot, ctx.here) / CM + 0.5)
    detail.bodyValid = valid(run.body)
    detail.bodyItems = inventory and try(function() return inventory.ItemCount end) or nil
    return detail
end

return Distress
