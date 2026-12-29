local Spawn = require("spawn")

local Guards = {}

local CM = Spawn.CM
local GUARD = "/Game/Blueprints/AI/BP_NormalBanditUniform.BP_NormalBanditUniform_C"
local POST_MIN, POST_MAX, LEASH, SIGHT, ORDER_SECONDS = 2 * CM, 7 * CM, 12 * CM, 20 * CM, 5
local HOLD, GAIN, STALL_SECONDS, STALLS, SPAWN_TRIES, CLEAR = 15 * CM, 2 * CM, 8, 3, 3, 20 * CM

function Guards.new(spot, count, yaw, engage)
    return { spot = spot, yaw = yaw or 0, list = {}, pending = count, engaged = false, engage = engage, orderedAt = {}, chase = {}, alive = 0, rerouted = 0, misses = 0 }
end

-- WHY: guards that lose the path wander off (behaviour 10) and would stall a marked event, so a guard
-- that stops closing gets a search order at the player's navmesh point; after STALLS tries it counts as lost.
local function chase(squad, index, guard, at, ctx)
    local away = Spawn.flat(at, ctx.here)
    local track = squad.chase[index]
    if not track then
        track = { best = away, progressAt = ctx.now, stalls = 0, orderedAt = ctx.now }
        squad.chase[index] = track
    end
    if away <= SIGHT and ctx.now - track.orderedAt >= ORDER_SECONDS then
        local state = Spawn.state(guard)
        local fighting = state and (state.behaviour == Spawn.BEHAVIOUR.melee or state.behaviour == Spawn.BEHAVIOUR.range)
        if state and not fighting then
            track.orderedAt = ctx.now
            Spawn.attack(guard, ctx.pawn)
        end
    end
    if away <= HOLD or away < track.best - GAIN then
        track.best, track.progressAt, track.stalls = math.min(away, track.best), ctx.now, 0
        return false
    end
    if ctx.now - track.progressAt < STALL_SECONDS then return track.stalls > STALLS end
    track.progressAt = ctx.now
    if track.stalls >= STALLS then
        track.stalls = STALLS + 1
        return true
    end
    track.stalls, track.orderedAt = track.stalls + 1, ctx.now
    squad.rerouted = squad.rerouted + 1
    Spawn.searchAt(guard, Spawn.project(ctx.pawn, ctx.here))
    Hub.log(string.format("guard %d stalled at %d m, sent toward the player (%d of %d)", index, math.floor(away / CM + 0.5), track.stalls, STALLS))
    return false
end

-- WHY: the game has walkable ground only about 60 m around the player, so guards wait until the player comes near.
-- Placing them without it put every bandit inside the stash.
function Guards.spawnOne(squad, ctx)
    if squad.pending <= 0 or squad.engaged then return false end
    local post = Spawn.postNear(ctx.pawn, squad.spot, POST_MIN, POST_MAX)
    if not post or Spawn.flat(post, ctx.here) < CLEAR then return false end
    local guard = Spawn.ai(ctx.pawn, GUARD, post, squad.yaw)
    if not guard then
        squad.misses = squad.misses + 1
        if squad.misses % SPAWN_TRIES == 0 then squad.pending = squad.pending - 1 end
        return false
    end
    squad.pending = squad.pending - 1
    Spawn.searchAt(guard, squad.spot)
    squad.list[#squad.list + 1] = guard
    return true
end

function Guards.step(squad, ctx)
    local alive, engagedNow, stuck = 0, false, 0
    local near = Spawn.flat(squad.spot, ctx.here) <= squad.engage
    for index, guard in ipairs(squad.list) do
        if not Spawn.dead(guard) then
            alive = alive + 1
            local at = Spawn.location(guard)
            if at and squad.engaged and not engagedNow then
                if chase(squad, index, guard, at, ctx) then stuck = stuck + 1 end
            elseif at and not squad.engaged and (near or Spawn.flat(at, ctx.here) <= SIGHT) then
                squad.engaged, engagedNow = true, true
                for _, other in ipairs(squad.list) do
                    if not Spawn.dead(other) then Spawn.attack(other, ctx.pawn) end
                end
            elseif at and not squad.engaged and Spawn.flat(at, squad.spot) > LEASH and ctx.now - (squad.orderedAt[index] or -100) >= ORDER_SECONDS then
                squad.orderedAt[index] = ctx.now
                Spawn.searchAt(guard, squad.spot)
            end
        end
    end
    squad.alive, squad.stuck = alive, stuck
    return alive, engagedNow, alive > 0 and stuck == alive and squad.pending <= 0
end

function Guards.cleared(squad)
    return squad.alive == 0 and (squad.pending <= 0 or squad.engaged)
end

function Guards.destroy(squad)
    for _, guard in ipairs(squad.list) do Spawn.destroy(guard) end
end

function Guards.debug(squad, ctx)
    local states = {}
    for index, guard in ipairs(squad.list) do
        local entry, at = Spawn.state(guard) or { gone = true }, not Spawn.dead(guard) and Spawn.location(guard) or nil
        if at then entry.meters = math.floor(Spawn.flat(at, ctx.here) / CM + 0.5) end
        entry.stalls = squad.chase[index] and squad.chase[index].stalls or 0
        states[#states + 1] = entry
    end
    return { engaged = squad.engaged, alive = squad.alive, pending = squad.pending, stuck = squad.stuck, rerouted = squad.rerouted, misses = squad.misses, guards = states }
end

return Guards
