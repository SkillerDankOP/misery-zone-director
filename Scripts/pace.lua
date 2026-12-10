local Pace = {}

Pace.FREQUENCY = { rare = 40, normal = 20, often = 10 }
Pace.DIFFICULTY = {
    easy = { guards = 1, pack = 2, lead = 300, health = 0.7 },
    normal = { guards = 2, pack = 3, lead = 180, health = 0.5 },
    hard = { guards = 3, pack = 4, lead = 120, health = 0.35 },
}
Pace.SETTLE, Pace.EMISSION_QUIET, Pace.NEEDS_FLOOR, Pace.RETRY = 120, 300, 0.2, 120

local function share(value, most)
    if type(value) ~= "number" or type(most) ~= "number" or most <= 0 then return nil end
    return value / most
end

function Pace.options(values)
    local level = Pace.DIFFICULTY[values.difficulty] or Pace.DIFFICULTY.normal
    return { guards = level.guards, pack = level.pack, lead = level.lead, health = level.health, difficulty = values.difficulty }
end

function Pace.gate(input)
    local minutes = Pace.FREQUENCY[input.frequency]
    if not minutes then return false, "off" end
    if input.client then return false, "guest" end
    if input.running then return false, "running" end
    if input.now - input.loadedAt < Pace.SETTLE then return false, "settling" end
    if input.now < input.nextAt then return false, "quiet" end
    if input.zone == "hub" then return false, "safe hub" end
    local health = share(input.vitals.health, input.vitals.maxHealth)
    if not health or health < input.options.health then return false, "hurt" end
    local hunger, thirst = share(input.vitals.hunger, input.vitals.maxHunger), share(input.vitals.thirst, input.vitals.maxThirst)
    if (hunger and hunger < Pace.NEEDS_FLOOR) or (thirst and thirst < Pace.NEEDS_FLOOR) then return false, "starving" end
    return true
end

function Pace.nextAt(now, frequency, outcome, roll)
    if outcome == "retry" then return now + Pace.RETRY end
    local minutes = Pace.FREQUENCY[frequency] or Pace.FREQUENCY.normal
    local scale = outcome == "load" and 0.5 or 1
    return now + minutes * 60 * scale * (0.75 + 0.5 * (roll or 0.5))
end

function Pace.candidates(input, events)
    local list, total = {}, 0
    for _, event in ipairs(events) do
        local weight = event.zones and event.zones[input.zone] or 0
        local spawns = not event.anywhere
        local blocked = spawns and ((input.zone == "base") or (input.countdown and input.countdown < Pace.EMISSION_QUIET) or (input.pathOnly and not input.heading))
        if weight > 0 and input.enabled[event.id] ~= false and not blocked then
            list[#list + 1] = { event = event, weight = weight }
            total = total + weight
        end
    end
    return list, total
end

function Pace.pick(list, total, roll)
    local left = roll * total
    for _, entry in ipairs(list) do
        left = left - entry.weight
        if left <= 0 then return entry.event end
    end
    return list[#list] and list[#list].event
end

return Pace
