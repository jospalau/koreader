--[[--
Screen 4, Streak: the streak card in gray. The longest run of reading days as
a giant number on the white "paper" poster, then the year as twelve pixel
calendars: read days in grays by amount, the streak itself in solid ink.
--]]

local chrome = require("wrapped/ui/widgets/chrome")
local dates = require("wrapped/core/dates")
local draw = require("wrapped/ui/draw")
local fonts = require("wrapped/ui/fonts")
local format = require("wrapped/core/format")
local layout = require("wrapped/core/layout")
local poster = require("wrapped/ui/poster")
local shapes = require("wrapped/core/shapes")

local floor, min = math.floor, math.min

local screen = { hint = "Tap to continue →" }

-- Level 0 = no reading; 1..4 = quartile of reading time among days read.
-- Level 4 stops well short of black so the streak (ink) stands out.
local LEVELS = { [0] = 0xEC, 0xC8, 0xA4, 0x80, 0x5C }

function screen.sentence(streak)
    if not streak or (streak.days or 0) == 0 then return "Your first streak is still ahead." end
    if streak.days == 1 then return "Every streak starts with one day." end
    return format.date_short(streak.start) .. " to " .. format.date_short(streak["end"]) .. ", every single day."
end

--- Set of "YYYY-MM-DD" dates inside the streak.
local function streak_days(streak)
    local set = {}
    if not streak or not streak.start or (streak.days or 0) <= 0 then return set end
    local first = dates.to_day(streak.start)
    if not first then return set end
    for k = 0, streak.days - 1 do set[dates.from_day(first + k)] = true end
    return set
end

local function calendars(ctx, area, y0, cell, cg, block_w, row_h)
    local bb, S, data = ctx.bb, ctx.S, ctx.data
    local levels = layout.heat_levels(data.heatmap or {})
    local in_streak = streak_days(data.streak)
    local col_gap = (area.w - 4 * block_w) / 3
    local mface = fonts.face("sans_bold", 10 * S)
    local mt = poster.track(10 * S, 0.14)
    for mo = 1, 12 do
        local bx = floor(area.x + ((mo - 1) % 4) * (block_w + col_gap))
        local by = y0 + floor((mo - 1) / 4) * (row_h + floor(10 * S))
        draw.text(bb, mface, format.month_short(mo):upper(), bx, by + floor(9 * S), ctx.m.soft, mt)
        local offset, days = shapes.month_grid(data.year, mo)
        for d = 1, days do
            local slot = offset + d - 1
            local x = bx + (slot % 7) * (cell + cg)
            local y = by + floor(14 * S) + floor(slot / 7) * (cell + cg)
            local date = string.format("%04d-%02d-%02d", data.year, mo, d)
            local color = in_streak[date] and draw.INK or draw.gray(LEVELS[levels[date] or 0])
            draw.rect(bb, x, y, cell, cell, color)
        end
    end
end

function screen.paint(ctx)
    local area = poster.frame(ctx, "paper", "03 · Consistency")
    local bb, S, m = ctx.bb, area.S, area.m
    local data = ctx.data
    local st = data.streak or { days = 0 }
    local days = st.days or 0

    local cell = floor((area.compact and 6.4 or 8) * S)
    local cg = math.max(1, floor(1.2 * S))
    local block_w = 7 * cell + 6 * cg
    local row_h = floor(14 * S) + 6 * (cell + cg)
    local cal_h = 3 * row_h + 2 * floor(10 * S)
    local foot_h = floor(26 * S)
    local num = min(floor(140 * S), floor((area.bottom - area.top - cal_h - foot_h - 76 * S) / 0.92))
    local hero_h = floor(60 * S) + floor(num * 0.92)
    local tops = poster.stack(area, { hero_h, cal_h, foot_h })

    poster.lead(ctx, "Your longest streak", area.x, tops[1])
    local y = tops[1] + floor(poster.LEAD_H * S)
    local size, nw = poster.huge_number(ctx, days, area.x, y, num, floor(190 * S), draw.INK, m.accent, floor(6 * S))
    local us = min(floor(34 * S), floor(size * 0.42))
    local uface = fonts.face("display_italic", us)
    local base = y + floor(size * 0.8)
    local nx = area.x + nw + floor(16 * S)
    draw.text(bb, uface, days == 1 and "day" or "days", nx, base - floor(us * 1.18), draw.INK)
    draw.text(bb, uface, "in a row.", nx, base, draw.INK)
    local lface = fonts.face("serif", 16 * S)
    draw.text(bb, lface, draw.wrap(lface, screen.sentence(st), area.w, 1)[1] or "", area.x,
        tops[1] + hero_h - floor(4 * S), m.soft)

    calendars(ctx, area, tops[2], cell, cg, block_w, row_h)

    local fface = fonts.face("sans_bold", 13 * S)
    local fy = tops[3] + floor(18 * S)
    draw.text(bb, fface, (data.totals.days_read or 0) .. " of " .. (data.days_in_year or 365) .. " days with a book",
        area.x, fy, draw.INK)
    if data.biggest_day then
        poster.text_at(bb, fface, "best day " .. format.hm(data.biggest_day.seconds), area.x + area.w, fy, m.soft, "right")
    end

    chrome.footer(ctx, screen.hint)
end

return screen
