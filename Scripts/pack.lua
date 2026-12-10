local Spawn = require("spawn")

local CM = Spawn.CM
local ANIMAL = "/Game/Blueprints/AI/BP_StrayDog.BP_StrayDog_C"
local NEAR, FAR, SPREAD, STRIKE, ORDER_SECONDS = 45, 70, 3 * CM, 18 * CM, 3
local ABANDON, LIFETIME, CALM = 200 * CM, 8 * 60, 3 * 60

local Pack = { id = "pack", name = "Animal pack", zones = { wild = 2, zone = 1 } }

function Pack.start(ctx, options)
    local den = ctx.spot(NEAR, FAR)
    if not den then return nil, "no reachable spot around the player" end
    local meters = math.floor(Spawn.flat(den, ctx.here) / CM + 0.5)
    ctx.notify(ctx.T("Howling close by. A pack is on your trail."))
    ctx.journal(ctx.T("A pack of strays hunted me."))
    Hub.log(string.format("pack of %d at %.0f %.0f %.0f (%d m)", options.pack, den.X, den.Y, den.Z, meters))
    return { den = den, pending = options.pack, animals = {}, orderedAt = 0, turn = 0, striking = {}, alive = 0 }
end

local function spawnOne(run, ctx)
    run.pending = run.pending - 1
    local spot = Spawn.reachablePoint(ctx.pawn, run.den, 0, SPREAD) or run.den
    local yaw = math.deg(math.atan(ctx.here.Y - spot.Y, ctx.here.X - spot.X))
    local animal = Spawn.ai(ctx.pawn, ANIMAL, spot, yaw)
    if animal then run.animals[#run.animals + 1] = animal end
end

function Pack.step(run, ctx)
    run.work = "hunt"
    if run.pending > 0 then
        run.work = "spawn"
        spawnOne(run, ctx)
        if run.pending == 0 and #run.animals == 0 then return "no animals" end
    end
    if #run.animals > 0 and ctx.now - run.orderedAt >= ORDER_SECONDS / #run.animals then
        run.orderedAt, run.turn = ctx.now, run.turn % #run.animals + 1
    end
    local alive, nearest, target = 0, nil, nil
    for index, animal in ipairs(run.animals) do
        if not Spawn.dead(animal) then
            alive = alive + 1
            local at = Spawn.location(animal)
            local away = at and Spawn.flat(at, ctx.here)
            if away and (not nearest or away < nearest) then nearest = away end
            local turn = index == run.turn and run.orderedAt == ctx.now
            if away and away <= STRIKE then
                if not run.striking[index] or turn then
                    run.striking[index] = true
                    Spawn.attack(animal, ctx.pawn)
                end
            elseif away then
                if away > STRIKE * 2 then run.striking[index] = nil end
                if turn then
                    target = target or Spawn.project(ctx.pawn, ctx.here)
                    Spawn.searchAt(animal, target)
                end
            end
        end
    end
    run.alive, run.nearest = alive, nearest
    if run.pending > 0 then return nil end
    if alive == 0 then
        ctx.notify(ctx.T("The pack is down"))
        return "cleared"
    end
    if nearest and nearest > ABANDON then return "lost" end
    if ctx.now - run.startedAt > LIFETIME then return "expired" end
    if ctx.now - run.startedAt > CALM and nearest and nearest > STRIKE * 4 then return "gave up" end
end

function Pack.stop(run, ctx, reason, everything)
    for _, animal in ipairs(run.animals) do
        local at = not Spawn.dead(animal) and Spawn.location(animal)
        if everything or (at and ctx.here and Spawn.flat(at, ctx.here) > STRIKE * 4) then Spawn.destroy(animal) end
    end
    Hub.log("pack ended: " .. reason)
end

function Pack.debug(run, ctx)
    local states = {}
    for _, animal in ipairs(run.animals) do
        local entry, at = Spawn.state(animal) or { gone = true }, not Spawn.dead(animal) and Spawn.location(animal) or nil
        if at then entry.meters = math.floor(Spawn.flat(at, ctx.here) / CM + 0.5) end
        states[#states + 1] = entry
    end
    return { den = run.den, pending = run.pending, alive = run.alive, nearest = run.nearest and math.floor(run.nearest / CM + 0.5), animals = states }
end

return Pack
