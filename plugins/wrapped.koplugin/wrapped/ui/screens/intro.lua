--[[--
Screen 1, Intro: the year as a giant number on the "hot" poster (the summary
card's look in gray), "Wrapped." with a pixel star, one line of copy, and a
shelf of book spines.
--]]

local chrome = require("wrapped/ui/widgets/chrome")
local draw = require("wrapped/ui/draw")
local fonts = require("wrapped/ui/fonts")
local poster = require("wrapped/ui/poster")

local floor, max = math.floor, math.max

local intro = { hint = "Tap to begin →" }

-- Spines in card units: width, height, tone (1 ink, 2 paper, 3 gray).
local SPINES = {
    { 20, 64, 1 }, { 16, 47, 2 }, { 23, 79, 3 }, { 17, 56, 1 }, { 15, 70, 2 }, { 21, 51, 3 },
    { 19, 75, 1 }, { 16, 60, 2 }, { 23, 44, 3 }, { 17, 80, 1 }, { 20, 55, 2 }, { 15, 67, 3 },
    { 19, 48, 1 },
}

local BODY = "Every page you turned this year, counted right here on your Kindle."

local function shelf(ctx, area, top, h)
    local bb, S, m = ctx.bb, ctx.S, ctx.m
    local base = top + h - floor(6 * S)
    local line = floor(2 * S)
    local gap = floor(4 * S)
    -- Scale the shelf to the width: the spines were drawn for 300 units.
    local total = 0
    for _, s in ipairs(SPINES) do total = total + s[1] * S + gap end
    local k = math.min(1, (area.w - floor(10 * S)) / total)
    local x = area.x + floor(5 * S)
    local tallest, tx = 0, 0
    for _, s in ipairs(SPINES) do
        local w, sh = floor(s[1] * S * k), floor(s[2] * S)
        local y = base - sh
        if s[3] == 1 then
            draw.rect(bb, x, y, w, sh, draw.INK)
        else
            draw.rect(bb, x, y, w, sh, draw.INK)
            draw.rect(bb, x + line, y + line, w - 2 * line, sh - line, s[3] == 2 and draw.PAPER or draw.gray(0x70))
        end
        -- Two bands near the top, like the hours card's spines.
        local band = s[3] == 1 and m.bg or draw.INK
        draw.rect(bb, x + line, y + floor(7 * S), w - 2 * line, max(1, floor(1.5 * S)), band)
        draw.rect(bb, x + line, y + floor(11 * S), w - 2 * line, max(1, floor(1.5 * S)), band)
        if sh > tallest then tallest, tx = sh, x + floor(w / 2) end
        x = x + w + floor(gap * k)
    end
    draw.rect(bb, area.x, base, area.w, floor(6 * S), draw.INK)
    draw.rect(bb, area.x + floor(10 * S), base + floor(6 * S), floor(6 * S), floor(10 * S), draw.INK)
    draw.rect(bb, area.x + area.w - floor(16 * S), base + floor(6 * S), floor(6 * S), floor(10 * S), draw.INK)
    poster.star(bb, tx, base - tallest - floor(20 * S), 2.2 * S, draw.PAPER, draw.INK)
end

function intro.paint(ctx)
    local area = poster.frame(ctx, "hot", ctx.data.demo and "Sample data" or ctx.device_label, function(bb, S, m)
        poster.halftone(bb, 0, 0, floor(170 * S), floor(150 * S), floor(9 * S), m.dots, "tl")
        poster.ring(bb, ctx.W - floor(14 * S), floor(ctx.pad + 110 * S), floor(78 * S), 10 * S, draw.PAPER)
    end)
    local bb, S, m = ctx.bb, area.S, area.m

    local year = tostring(ctx.data.year or "")
    local _, size = poster.fit("display", floor(190 * S), year, area.w - floor(10 * S), -0.05)
    local body_face = fonts.face("serif", 18 * S)
    local body = draw.wrap(body_face, BODY, area.w, 3)
    local shelf_h = floor(108 * S)
    local hero_h = floor(poster.LEAD_H * S) + floor(size * 0.86) + floor(56 * S) + #body * floor(26 * S)
    local tops = poster.stack(area, { hero_h, shelf_h })

    local y = tops[1]
    poster.lead(ctx, "Your year in books", area.x, y)
    y = y + floor(poster.LEAD_H * S)
    poster.huge_number(ctx, year, area.x, y, size, area.w - floor(10 * S), draw.INK, draw.PAPER, floor(7 * S))
    y = y + floor(size * 0.86)
    local wface = fonts.face("display_italic", 46 * S)
    local base = y + floor(44 * S)
    local ww = draw.text(bb, wface, "Wrapped.", area.x, base, draw.INK)
    poster.star(bb, area.x + ww + floor(26 * S), base - floor(16 * S), 2.6 * S, draw.PAPER, draw.INK)
    poster.lines(bb, body_face, body, area.x, base + floor(12 * S) + floor(26 * S) - floor(8 * S),
        floor(26 * S), m.soft)

    shelf(ctx, area, tops[2], shelf_h)
    chrome.footer(ctx, intro.hint)
end

return intro
