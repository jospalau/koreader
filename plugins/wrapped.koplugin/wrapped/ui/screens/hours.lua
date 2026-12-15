--[[--
Screen 2, Hours: the hours card in gray. The total as a giant number on the
dark "night" poster, a bookshelf with one spine per month (the biggest month
in white under a pixel star), and the biggest-month caption.
--]]

local chrome = require("wrapped/ui/widgets/chrome")
local draw = require("wrapped/ui/draw")
local fonts = require("wrapped/ui/fonts")
local format = require("wrapped/core/format")
local poster = require("wrapped/ui/poster")

local floor, max, min = math.floor, math.max, math.min

local hours = { hint = "Tap to continue →" }

function hours.sentence(total_hours, seconds)
    if seconds <= 0 then return "Open a book and this number starts counting." end
    if total_hours == 0 then return "A first taste. Every reading year starts with a few pages." end
    local d, h = format.days_hours(total_hours)
    if d == 0 then return "That is " .. format.plural(h, "hour") .. " without sleeping." end
    return "That is " .. format.plural(d, "day") .. " and " .. format.plural(h, "hour") .. " without sleeping."
end

--- "October was your biggest month: 21 hours." or nil.
function hours.caption(monthly, top)
    if not top then return nil end
    local secs = monthly[top]
    local amount = secs >= 3600 and format.plural(format.whole_hours(secs), "hour")
        or format.plural(floor(secs / 60), "minute")
    return format.month_name(top) .. " was your biggest month: " .. amount .. "."
end

-- Spine tones for ordinary months; the biggest month is paper white.
local TONES = { 0xD8, 0xA8, 0x80 }

local function shelf(ctx, area, top, h, monthly)
    local bb, S, m = ctx.bb, ctx.S, ctx.m
    local biggest, best = nil, 0
    for i = 1, 12 do
        if (monthly[i] or 0) > best then biggest, best = i, monthly[i] end
    end
    local gap = floor(4 * S)
    local sw = floor((area.w - 11 * gap) / 12)
    local x0 = area.x + floor((area.w - (12 * sw + 11 * gap)) / 2)
    local base = top + h - floor(30 * S)
    local tall = h - floor(64 * S)
    local band = max(1, floor(1.5 * S))
    for i = 1, 12 do
        local v = monthly[i] or 0
        local x = x0 + (i - 1) * (sw + gap)
        if v <= 0 then
            draw.outline(bb, x, base - floor(16 * S), sw, floor(16 * S), band, m.rule)
        else
            local sh = max(floor(22 * S), floor(v / best * tall + 0.5))
            local color = i == biggest and draw.PAPER or draw.gray(TONES[(i - 1) % 3 + 1])
            draw.rect(bb, x, base - sh, sw, sh, color)
            draw.rect(bb, x, base - sh + floor(7 * S), sw, band, draw.gray(0x33))
            draw.rect(bb, x, base - sh + floor(11 * S), sw, band, draw.gray(0x33))
            if i == biggest then
                poster.star(bb, x + floor(sw / 2), base - sh - floor(22 * S), 2.2 * S, draw.PAPER, draw.INK, m.accent)
            end
        end
    end
    draw.rect(bb, area.x - floor(8 * S), base, area.w + floor(16 * S), floor(6 * S), draw.PAPER)
    draw.rect(bb, area.x + floor(10 * S), base + floor(6 * S), floor(6 * S), floor(12 * S), draw.PAPER)
    draw.rect(bb, area.x + area.w - floor(16 * S), base + floor(6 * S), floor(6 * S), floor(12 * S), draw.PAPER)
    local lface = fonts.face("sans_bold", 11 * S)
    for i = 1, 12 do
        poster.text_at(bb, lface, format.month_letter(i), x0 + (i - 1) * (sw + gap) + floor(sw / 2),
            base + floor(30 * S), m.soft, "center")
    end
    return biggest
end

function hours.paint(ctx)
    local area = poster.frame(ctx, "night", "01 · Time", function(bb, S, m)
        poster.halftone(bb, ctx.W - floor(170 * S), 0, floor(170 * S), floor(160 * S), floor(9 * S), m.dots, "tr")
    end)
    local bb, S, m = ctx.bb, area.S, area.m
    local data = ctx.data

    local seconds = data.totals.seconds or 0
    local total = format.whole_hours(seconds)
    -- Under an hour, the big number counts minutes instead of showing "0 hours".
    local big, unit = total, total == 1 and "hour" or "hours"
    if total == 0 then
        big = floor(seconds / 60)
        unit = big == 1 and "minute" or "minutes"
    end

    local sface = fonts.face("serif", 17 * S)
    local sentence = draw.wrap(sface, hours.sentence(total, seconds), area.w, 2)
    local cface = fonts.face("serif", 18 * S)
    local monthly = data.monthly_seconds or {}
    local hero_h = floor(poster.LEAD_H * S) + floor(110 * S * 0.86) + floor(10 * S) + #sentence * floor(24 * S)
    local cap_h = floor(52 * S)
    local shelf_h = min(floor(250 * S), area.bottom - area.top - hero_h - cap_h - floor(32 * S))
    local tops = poster.stack(area, { hero_h, shelf_h, cap_h })

    local y = tops[1]
    poster.lead(ctx, "This year you read for", area.x, y)
    y = y + floor(poster.LEAD_H * S)
    local size, nw = poster.huge_number(ctx, big, area.x, y, floor(110 * S), floor(200 * S),
        draw.PAPER, m.shadow, floor(5 * S))
    local uface = fonts.face("display_italic", 40 * S)
    draw.text(bb, uface, unit .. ".", area.x + nw + floor(12 * S), y + floor(size * 0.8), draw.PAPER)
    y = y + floor(size * 0.86) + floor(10 * S)
    poster.lines(bb, sface, sentence, area.x, y + floor(17 * S), floor(24 * S), m.soft)

    local biggest = shelf(ctx, area, tops[2], shelf_h, monthly)
    local caption = hours.caption(monthly, biggest) or "No reading recorded yet this year."
    poster.lines(bb, cface, draw.wrap(cface, caption, area.w, 2), area.x, tops[3] + floor(20 * S),
        floor(26 * S), draw.PAPER)

    chrome.footer(ctx, hours.hint)
end

return hours
