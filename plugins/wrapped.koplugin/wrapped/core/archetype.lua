--[[--
Reading-personality engine. Pure Lua.

Each archetype scores a strength in [0, 1]; the strongest wins, ties go to the
earlier entry in PRIORITY, and the runner-up is reported when it scores above
C.runner_up_min. Too little data gives a friendly "getting started" result.
All tuning numbers live in C so they are easy to adjust and test.
--]]

local format = require("wrapped/core/format")

local floor, ceil, min, max = math.floor, math.ceil, math.min, math.max

local archetype = {}

archetype.C = {
    min_seconds = 5 * 3600,  -- need at least 5 hours ...
    min_days = 10,           -- ... on at least 10 days
    night = { from = 22, to = 2, target = 0.5 },   -- [from, to) in local hours, may wrap midnight
    early = { from = 4, to = 8, target = 0.4 },
    lunch = { from = 11, to = 14, target = 0.4 },
    marathon_minutes = 60,
    snack_minutes = 15,
    snack_min_sessions = 50,
    clockwork_target = 0.8,
    weekend_target = 0.6,
    binge_top_fraction = 0.10,
    binge_target = 0.5,
    runner_up_min = 0.6,
}

archetype.PRIORITY = { "night_owl", "early_bird", "lunch_break", "marathon",
                       "snack", "clockwork", "weekend_warrior", "binge" }

archetype.NAMES = {
    night_owl = "Night Owl", early_bird = "Early Bird", lunch_break = "Lunch Break Reader",
    marathon = "Marathon Reader", snack = "Snack Reader", clockwork = "Clockwork Reader",
    weekend_warrior = "Weekend Warrior", binge = "Binge Reader",
    getting_started = "Just Getting Started",
}

local function clamp(x) return max(0, min(1, x)) end

--- Share of hourly time in local hours [from, to), wrapping past midnight.
function archetype.hour_share(hourly, from, to, total)
    if total <= 0 then return 0 end
    local s, h = 0, from
    while h ~= to do
        s = s + hourly[h + 1]
        h = (h + 1) % 24
    end
    return s / total
end

--- Share of time spent on the busiest `fraction` of reading days, and how many days that is.
function archetype.top_days_share(day_seconds, fraction)
    local n = #day_seconds
    if n == 0 then return 0, 0 end
    local sorted, total = {}, 0
    for i, v in ipairs(day_seconds) do sorted[i] = v; total = total + v end
    table.sort(sorted, function(a, b) return a > b end)
    local k = max(1, ceil(n * fraction - 1e-9))
    local top = 0
    for i = 1, k do top = top + sorted[i] end
    return total > 0 and top / total or 0, k
end

function archetype.median(values)
    local n = #values
    if n == 0 then return 0 end
    local s = {}
    for i, v in ipairs(values) do s[i] = v end
    table.sort(s)
    if n % 2 == 1 then return s[(n + 1) / 2] end
    return (s[n / 2] + s[n / 2 + 1]) / 2
end

--- All strengths plus the facts their sentences need.
--- input: { total_seconds, days_read, days_in_window, hourly[24], weekday[7] (1 = Sunday),
---          peak_hour, session_seconds[], longest_session, day_seconds[] }
function archetype.strengths(input)
    local C, total = archetype.C, input.total_seconds
    local facts = {
        night = archetype.hour_share(input.hourly, C.night.from, C.night.to, total),
        early = archetype.hour_share(input.hourly, C.early.from, C.early.to, total),
        lunch = archetype.hour_share(input.hourly, C.lunch.from, C.lunch.to, total),
        median_minutes = archetype.median(input.session_seconds) / 60,
        sessions = #input.session_seconds,
        weekend = total > 0 and (input.weekday[1] + input.weekday[7]) / total or 0,
    }
    facts.binge, facts.binge_days = archetype.top_days_share(input.day_seconds, C.binge_top_fraction)

    local s = {
        night_owl = clamp(facts.night / C.night.target),
        early_bird = clamp(facts.early / C.early.target),
        lunch_break = clamp(facts.lunch / C.lunch.target),
        marathon = clamp(facts.median_minutes / C.marathon_minutes),
        snack = 0,
        clockwork = input.days_in_window > 0
            and clamp(input.days_read / input.days_in_window / C.clockwork_target) or 0,
        weekend_warrior = clamp(facts.weekend / C.weekend_target),
        binge = clamp(facts.binge / C.binge_target),
    }
    if facts.sessions >= C.snack_min_sessions and facts.median_minutes > 0 then
        s.snack = clamp(C.snack_minutes / facts.median_minutes)
    end
    return s, facts
end

local function hours_phrase(range)
    return format.hour_label(range.from) .. " and " .. format.hour_label(range.to)
end

--- One human sentence per archetype.
function archetype.sentence(key, input, facts)
    local C = archetype.C
    local peak = input.peak_hour and format.hour_label(input.peak_hour) or "-"
    if key == "night_owl" or key == "early_bird" or key == "lunch_break" then
        local range = ({ night_owl = C.night, early_bird = C.early, lunch_break = C.lunch })[key]
        local share = ({ night_owl = facts.night, early_bird = facts.early, lunch_break = facts.lunch })[key]
        return format.percent(share) .. " of your reading happened between " .. hours_phrase(range) ..
            ". Your peak hour was " .. peak .. "."
    elseif key == "marathon" then
        return "Your typical session lasted " .. floor(facts.median_minutes + 0.5) ..
            " minutes, and your longest ran " .. format.hm(input.longest_session) .. "."
    elseif key == "snack" then
        return "You read in " .. facts.sessions .. " short sessions, typically " ..
            floor(facts.median_minutes + 0.5) .. " minutes each."
    elseif key == "clockwork" then
        return "You read on " .. input.days_read .. " of " .. input.days_in_window ..
            " days. Your peak hour was " .. peak .. "."
    elseif key == "weekend_warrior" then
        return format.percent(facts.weekend) .. " of your reading happened on Saturdays and Sundays."
    elseif key == "binge" then
        return format.percent(facts.binge) .. " of your reading happened on your busiest " ..
            format.plural(facts.binge_days, "day") .. "."
    end
    return ""
end

--- The archetype result stored in wrapped.json:
--- { key, name, strength, detail, runner_up, runner_up_strength, strengths }.
function archetype.evaluate(input)
    local C = archetype.C
    if input.total_seconds < C.min_seconds or input.days_read < C.min_days then
        return {
            key = "getting_started", name = archetype.NAMES.getting_started, strength = 0,
            detail = "Read for 5 hours across 10 days and your reading personality appears here.",
        }
    end
    local s, facts = archetype.strengths(input)
    local first, second
    for _, key in ipairs(archetype.PRIORITY) do       -- strict > keeps the earlier key on ties
        if not first or s[key] > s[first] then
            first, second = key, first
        elseif not second or s[key] > s[second] then
            second = key
        end
    end
    local result = {
        key = first, name = archetype.NAMES[first], strength = s[first],
        detail = archetype.sentence(first, input, facts), strengths = s,
    }
    if second and s[second] > C.runner_up_min then
        result.runner_up = archetype.NAMES[second]
        result.runner_up_strength = s[second]
    end
    return result
end

return archetype
