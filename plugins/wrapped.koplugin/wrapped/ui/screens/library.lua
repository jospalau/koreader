--[[--
Screen 8, All covers: the library card in gray. Every finished book's real
cover on the dark "night" poster with faint rays. Few books are pinned up
with white frames and gray hard shadows; the grid adapts from 1 to 200+
books (core/layout.lua cover_wall, unit-tested).
--]]

local chrome = require("wrapped/ui/widgets/chrome")
local cover = require("wrapped/ui/widgets/cover")
local draw = require("wrapped/ui/draw")
local fonts = require("wrapped/ui/fonts")
local layout = require("wrapped/core/layout")
local poster = require("wrapped/ui/poster")

local floor, min = math.floor, math.min

local screen = { hint = "Tap to continue →", uses_covers = true }

function screen.paint(ctx)
    local area = poster.frame(ctx, "night", "07 · Library", function(bb, S)
        poster.sunburst(bb, ctx.W / 2, floor(ctx.H * 0.62), ctx.H, 20, draw.gray(0x2A), 0)
    end)
    local bb, S, m = ctx.bb, area.S, area.m
    local books = ctx.data.library or {}

    poster.lead(ctx, "Every book you finished", area.x, area.top)
    local y = area.top + floor(poster.LEAD_H * S)
    local size, nw = poster.huge_number(ctx, #books, area.x, y, floor((area.compact and 84 or 120) * S),
        floor(170 * S), draw.PAPER, m.shadow, floor(5 * S))
    local us = min(floor(34 * S), floor(size * 0.36))
    local uface = fonts.face("display_italic", us)
    local base = y + floor(size * 0.8)
    local nx = area.x + nw + floor(14 * S)
    draw.text(bb, uface, #books == 1 and "book" or "books", nx, base - floor(us * 1.08), draw.PAPER)
    draw.text(bb, uface, "finished.", nx, base, draw.PAPER)

    local wall_top = y + floor(size * 0.86) + floor(26 * S)
    if #books == 0 then
        local face = fonts.face("serif_italic", 20 * S)
        local lines = draw.wrap(face, "Mark a book as finished in KOReader and its cover joins this wall.", area.w, 3)
        poster.lines(bb, face, lines, area.x, floor((wall_top + area.bottom) / 2), floor(28 * S), m.soft)
        chrome.footer(ctx, screen.hint)
        return
    end

    local few = #books <= 16
    local inset = few and floor(10 * S) or 0
    local wall = layout.cover_wall(#books, {
        x = area.x + inset, y = wall_top + inset, w = area.w - 2 * inset, h = area.bottom - wall_top - 2 * inset,
    }, S * 0.95)
    for i, cell in ipairs(wall.cells) do
        if few then
            cover.draw(ctx, books[i], cell.x, cell.y, cell.w, cell.h,
                { border = math.max(2, floor(1.5 * S)), line = draw.PAPER, shadow = floor(4 * S), shadow_color = m.shadow })
        elseif #books <= 60 then
            cover.draw(ctx, books[i], cell.x, cell.y, cell.w, cell.h, { shadow = floor(2.5 * S), shadow_color = m.shadow })
        else
            cover.draw(ctx, books[i], cell.x, cell.y, cell.w, cell.h)
        end
    end
    if few then
        local c = wall.cells[1]
        poster.star(bb, c.x + c.w - floor(2 * S), c.y + floor(4 * S), 2 * S, draw.PAPER, draw.INK, m.accent)
    end

    chrome.footer(ctx, screen.hint)
end

return screen
