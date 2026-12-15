--[[--
Human-readable strings for durations, hours, dates and counts. Pure Lua.
All screen and story-card text goes through here so wording stays consistent.
--]]

local dates = require("wrapped/core/dates")

local floor = math.floor

local format = {}

local MONTHS = { "January", "February", "March", "April", "May", "June", "July",
                 "August", "September", "October", "November", "December" }

--- Whole hours, rounded to nearest: the big number on the Hours screen.
function format.whole_hours(seconds)
    return floor(seconds / 3600 + 0.5)
end

--- "18h 24m", "14h 05m", "42m". Minutes are rounded down, as KOReader does.
function format.hm(seconds)
    local minutes = floor(seconds / 60)
    local h, m = floor(minutes / 60), minutes % 60
    if h == 0 then return m .. "m" end
    return string.format("%dh %02dm", h, m)
end

--- Splits whole hours into days and hours: 142 -> 5, 22.
function format.days_hours(hours)
    return floor(hours / 24), hours % 24
end

--- Hour of day (0-23) -> "12 AM", "11 AM", "12 PM", "11 PM".
function format.hour_label(h)
    local suffix = h < 12 and "AM" or "PM"
    local twelve = h % 12
    if twelve == 0 then twelve = 12 end
    return twelve .. " " .. suffix
end

function format.month_name(m) return MONTHS[m] end
function format.month_short(m) return MONTHS[m]:sub(1, 3) end
function format.month_letter(m) return MONTHS[m]:sub(1, 1) end

--- "2026-03-02" -> "March 2"
function format.date_long(s)
    local _, m, d = dates.parse(s)
    return MONTHS[m] .. " " .. d
end

--- "2026-03-02" -> "Mar 2"
function format.date_short(s)
    local _, m, d = dates.parse(s)
    return MONTHS[m]:sub(1, 3) .. " " .. d
end

--- 1 -> "1 book", 3 -> "3 books"
function format.plural(n, singular, plural_form)
    return n .. " " .. (n == 1 and singular or (plural_form or singular .. "s"))
end

--- 0.6249 -> "62%"
function format.percent(share)
    return floor(share * 100 + 0.5) .. "%"
end

return format
