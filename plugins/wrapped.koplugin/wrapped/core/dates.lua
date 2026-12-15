--[[--
Calendar math on plain day numbers (days since 1970-01-01), pure Lua.

Why not os.time arithmetic: subtracting timestamps across a daylight-saving
change gives 23 or 25 hour "days", which breaks streaks. Dates here are the
local "YYYY-MM-DD" strings SQLite produces with 'localtime', converted to
integers with Howard Hinnant's days_from_civil algorithm (proleptic Gregorian).
--]]

local floor = math.floor

local dates = {}

--- Day number for a civil date (1970-01-01 is 0).
function dates.days_from_civil(y, m, d)
    if m <= 2 then y = y - 1 end
    local era = floor(y / 400)
    local yoe = y - era * 400                              -- [0, 399]
    local mp = (m + 9) % 12                                -- March = 0
    local doy = floor((153 * mp + 2) / 5) + d - 1          -- [0, 365]
    local doe = yoe * 365 + floor(yoe / 4) - floor(yoe / 100) + doy
    return era * 146097 + doe - 719468
end

--- Civil date (y, m, d) for a day number.
function dates.civil_from_days(z)
    z = z + 719468
    local era = floor(z / 146097)
    local doe = z - era * 146097
    local yoe = floor((doe - floor(doe / 1460) + floor(doe / 36524) - floor(doe / 146096)) / 365)
    local doy = doe - (365 * yoe + floor(yoe / 4) - floor(yoe / 100))
    local mp = floor((5 * doy + 2) / 153)
    local d = doy - floor((153 * mp + 2) / 5) + 1
    local m = mp < 10 and mp + 3 or mp - 9
    local y = yoe + era * 400
    if m <= 2 then y = y + 1 end
    return y, m, d
end

--- "YYYY-MM-DD" -> y, m, d (numbers), or nil if malformed.
function dates.parse(s)
    if type(s) ~= "string" then return nil end
    local y, m, d = s:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)$")
    if not y then return nil end
    return tonumber(y), tonumber(m), tonumber(d)
end

--- "YYYY-MM-DD" -> day number, or nil.
function dates.to_day(s)
    local y, m, d = dates.parse(s)
    if not y then return nil end
    return dates.days_from_civil(y, m, d)
end

--- Day number -> "YYYY-MM-DD".
function dates.from_day(n)
    local y, m, d = dates.civil_from_days(n)
    return string.format("%04d-%02d-%02d", y, m, d)
end

--- Weekday of a day number: 0 = Sunday ... 6 = Saturday (1970-01-01 was a Thursday).
function dates.weekday(n)
    return (n + 4) % 7
end

function dates.is_leap(y)
    return (y % 4 == 0 and y % 100 ~= 0) or y % 400 == 0
end

function dates.days_in_year(y)
    return dates.is_leap(y) and 366 or 365
end

local MONTH_DAYS = { 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 }
function dates.days_in_month(y, m)
    if m == 2 and dates.is_leap(y) then return 29 end
    return MONTH_DAYS[m]
end

--- 1-based day of year for "YYYY-MM-DD".
function dates.day_of_year(s)
    local y = dates.parse(s)
    return dates.to_day(s) - dates.days_from_civil(y, 1, 1) + 1
end

--- Unix timestamps bounding a year in the device's local time zone:
--- [start, stop) = local midnight Jan 1 to local midnight Jan 1 of the next year.
--- Uses os.time, which applies the same libc time zone as SQLite's 'localtime'.
function dates.year_bounds(year)
    local start = os.time({ year = year, month = 1, day = 1, hour = 0, min = 0, sec = 0 })
    local stop = os.time({ year = year + 1, month = 1, day = 1, hour = 0, min = 0, sec = 0 })
    return start, stop
end

--- Local "YYYY-MM-DD" for a unix timestamp.
function dates.local_date(ts)
    return os.date("%Y-%m-%d", ts)
end

return dates
