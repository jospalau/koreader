--[[--
Screen 6, Top 5 books: the top-5 card in gray. A list on the mid-gray "hot"
poster with outlined rank numerals, real covers framed in ink with a hard
shadow, title, author, a time bar (the first in white) and the time.
Fewer than five books: "Your top 3" etc.
--]]

local chrome = require("wrapped/ui/widgets/chrome")
local cover = require("wrapped/ui/widgets/cover")
local draw = require("wrapped/ui/draw")
local fonts = require("wrapped/ui/fonts")
local format = require("wrapped/core/format")
local poster = require("wrapped/ui/poster")

local floor, max, min = math.floor, math.max, math.min

local screen = { hint = "Tap to continue →", uses_covers = true }

function screen.heading(n)
    if n == 1 then return "Your top book" end
    return "Your top " .. n
end

function screen.paint(ctx)
    local area = poster.frame(ctx, "hot", "05 · Top 5", function(bb, S, m)
        poster.halftone(bb, ctx.W - floor(190 * S), 0, floor(190 * S), floor(150 * S), floor(9 * S), m.dots, "tr")
    end)
    local bb, S, m = ctx.bb, area.S, area.m
    local books = {}
    for i = 1, min(5, #(ctx.data.top_books or {})) do books[i] = ctx.data.top_books[i] end
    if #books == 0 then
        poster.empty(ctx, area, "Your top 5", "Your most-read books of the year will line up here.")
        chrome.footer(ctx, screen.hint)
        return
    end

    -- Rows share the space under the heading (at most 110 units); roomy rows get 2-line titles.
    local rule = max(1, floor(2 * S))
    local head_h, head_gap = floor((area.compact and 46 or 58) * S), floor((area.compact and 14 or 22) * S)
    local avail = area.bottom - area.top - head_h - head_gap - (#books - 1) * rule
    local row_h = min(floor(110 * S), floor(avail / #books))
    local title_max = row_h >= 100 * S and 2 or 1
    local list_h = #books * row_h + (#books - 1) * rule
    local top = poster.stack(area, { head_h + head_gap + list_h })[1]

    local hface = fonts.face("display", head_h)
    local htrack = poster.track(head_h, -0.03)
    local hw = poster.shadow_text(bb, hface, screen.heading(#books), area.x, top + floor(head_h * 0.83),
        draw.INK, draw.PAPER, floor(4 * S), htrack)
    poster.star(bb, area.x + hw + floor(24 * S), top + floor(head_h * 0.35), 2.4 * S, draw.PAPER, draw.INK)

    local y = top + head_h + head_gap
    local most = max(1, books[1].seconds or 1)
    local rank_face = fonts.face("display", min(50 * S, row_h * 0.8))
    local time_face = fonts.face("sans_bold", 15 * S)
    local title_face = fonts.face("serif_bold", 19 * S)
    local author_face = fonts.face("serif_italic", 14 * S)
    for i, b in ipairs(books) do
        poster.outline_text(bb, rank_face, tostring(i), area.x, y + floor(row_h / 2 + min(18 * S, row_h * 0.29)),
            draw.INK, m.bg, max(1, floor(0.8 * S)))
        local cw = floor(min(48 * S, (row_h - 20 * S) * 0.68))
        local ch = floor(cw / 0.68)
        local cx = area.x + floor(40 * S)
        cover.draw(ctx, b, cx, y + floor((row_h - ch) / 2) - floor(2 * S), cw, ch,
            { border = max(2, floor(1.5 * S)), shadow = floor(3 * S), shadow_color = draw.INK })

        local time = format.hm(b.seconds or 0)
        local tw_time = draw.width(time_face, time)
        local tx = cx + cw + floor(16 * S)
        local tw = area.x + area.w - tw_time - floor(14 * S) - tx
        local title = draw.wrap(title_face, b.title or "", tw, title_max)
        local block = #title * floor(23 * S) + floor(22 * S) + floor(12 * S)
        local ty = y + floor((row_h - block) / 2) + floor(17 * S)
        poster.lines(bb, title_face, title, tx, ty, floor(23 * S), draw.INK)
        ty = ty + (#title - 1) * floor(23 * S)
        draw.text(bb, author_face, draw.wrap(author_face, b.author or "", tw, 1)[1] or "", tx, ty + floor(22 * S), m.soft)
        local bar = max(floor(4 * S), floor((b.seconds or 0) / most * min(tw, 180 * S)))
        draw.rect(bb, tx, ty + floor(32 * S), bar, floor(6 * S), i == 1 and draw.PAPER or draw.INK)
        poster.text_at(bb, time_face, time, area.x + area.w, y + floor(row_h / 2 + 6 * S), draw.INK, "right")

        y = y + row_h
        if i < #books then
            draw.rect(bb, area.x, y, area.w, rule, draw.gray(0x80))
            y = y + rule
        end
    end

    chrome.footer(ctx, screen.hint)
end

return screen
