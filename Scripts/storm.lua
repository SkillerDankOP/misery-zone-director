local Spawn = require("spawn")

local UI = Hub.ui
local try = UI.try

local CM = Spawn.CM
local MARKER, MARKER_COLOR = "director.shelter", { R = 0.45, G = 0.8, B = 1 }
local EARLIEST, LATEST, REMIND, LIFETIME, WALK_SPEED, MARGIN = 240, 30 * 60, 60, 12 * 60, 3, 60

local Storm = { id = "storm", name = "Storm front", zones = { zone = 1, wild = 1, base = 1 }, anywhere = true }

local function countdown(ctx)
    return ctx.manager and tonumber(try(function() return ctx.manager.TimeUntilEmmision end))
end

local function emissions(ctx)
    return ctx.manager and tonumber(try(function() return ctx.manager.EmissionsCount end))
end

local function shelter(ctx)
    local door = ctx.manager and try(function() return ctx.manager.StartDoorLocation end)
    local x, y, z = door and try(function() return door.X end), door and try(function() return door.Y end), door and try(function() return door.Z end)
    if type(x) ~= "number" or type(y) ~= "number" or type(z) ~= "number" or (x == 0 and y == 0) then return nil end
    return { X = x, Y = y, Z = z }
end

local function clock(seconds)
    seconds = math.max(0, math.floor(seconds + 0.5))
    return string.format("%d:%02d", math.floor(seconds / 60), seconds % 60)
end

local function lead(ctx, options)
    local home = shelter(ctx)
    local walk = home and Spawn.flat(home, ctx.here) / CM / WALK_SPEED + MARGIN or 0
    return math.max(options.lead, walk), home
end

function Storm.canStart(ctx, options)
    local left = countdown(ctx)
    if not left then return false, "no emission countdown" end
    if left < lead(ctx, options) + EARLIEST or left > LATEST then return false, "emission not in range" end
    return true
end

function Storm.start(ctx, options)
    local left, count = countdown(ctx), emissions(ctx)
    if not left or not count then return nil, "no emission countdown" end
    local seconds, home = lead(ctx, options)
    seconds = math.floor(seconds + 0.5)
    local ok = pcall(function() ctx.manager.TimeUntilEmmision = seconds end)
    local now = countdown(ctx)
    if not ok or not now or now > seconds + 5 then return nil, "the countdown did not move" end
    local meters = home and math.floor(Spawn.flat(home, ctx.here) / CM + 0.5)
    if home then
        ctx.mark(MARKER, home, ctx.T("Shelter"), MARKER_COLOR)
        ctx.notify(ctx.T("Storm front: the emission comes early, in %s. Bunker %d m.", clock(now), meters))
    else
        ctx.notify(ctx.T("Storm front: the emission comes early, in %s. Find shelter.", clock(now)))
    end
    ctx.journal(ctx.T("A storm front brought the emission early."))
    Hub.log(string.format("storm: countdown %.0f -> %.0f s, shelter %s m", left, now, tostring(meters)))
    return { from = left, to = now, count = count, home = home, reminded = false }
end

function Storm.step(run, ctx)
    run.work = "watch"
    local count, left = emissions(ctx), countdown(ctx)
    run.left = left
    if count and count > run.count then return "arrived" end
    if not left then return nil end
    if left > run.to + 60 then return "passed" end
    if not run.reminded and left <= REMIND then
        run.reminded = true
        local meters = run.home and math.floor(Spawn.flat(run.home, ctx.here) / CM + 0.5)
        ctx.notify(meters and ctx.T("Emission in %s. Bunker %d m.", clock(left), meters) or ctx.T("Emission in %s.", clock(left)))
    end
    if ctx.now - run.startedAt > LIFETIME then return "expired" end
end

function Storm.onDeath(run, ctx)
    local count = emissions(ctx)
    if count and count > run.count then return "arrived" end
end

function Storm.stop(run, ctx, reason)
    ctx.unmark(MARKER)
    Hub.log("storm ended: " .. reason)
end

function Storm.debug(run)
    return { from = run.from, to = run.to, left = run.left, count = run.count, shelter = run.home, reminded = run.reminded }
end

return Storm
