--[[--
Screen 3, Top book: the top-book card in gray. The real cover on a light
"blush" poster, framed in ink with a hard shadow, in a spotlight of rays,
with a "No.1" badge and pixel stars; title, author and an ink stats strip.
--]]

local chrome = require("wrapped/ui/widgets/chrome")
local cover = require("wrapped/ui/widgets/cover")
local draw = require("wrapped/ui/draw")
local fonts = require("wrapped/ui/fonts")
local format = require("wrapped/core/format")
local poster = require("wrapped/ui/poster")

local floor, max, min = math.floor, math.max, math.min

local screen = { hint = "Tap to continue →", uses_covers = true }

local function strip(ctx, area, y, h, book)
    local bb, S, m = ctx.bb, ctx.S, ctx.m
    draw.rect(bb, area.x, y, area.w, h, draw.INK)
    local days = book.days or 1
    local cells = {
        { format.hm(book.seconds or 0), "time spent" },
        { tostring(book.pages or 0), book.pages == 1 and "page" or "pages" },
        { tostring(days), days == 1 and "day" or "days" },
    }
    local cw = area.w / 3
    local lface = fonts.face("sans_bold", 10 * S)
    local lt = poster.track(10 * S, 0.16)
    for i, c in ipairs(cells) do
        local cx = floor(area.x + (i - 1) * cw + cw / 2)
        local vface = poster.fit("display", floor(28 * S), c[1], floor(cw - 16 * S), 0)
        poster.text_at(bb, vface, c[1], cx, y + floor(h / 2 + 1 * S), draw.PAPER, "center")
        poster.text_at(bb, lface, c[2]:upper(), cx, y + floor(h / 2 + 21 * S), m.accent, "center", lt)
        if i > 1 then
            draw.rect(bb, floor(area.x + (i - 1) * cw), y + floor(16 * S), max(1, floor(1.5 * S)), h - floor(32 * S),
                draw.gray(0x55))
        end
    end
end

local function badge(bb, S, m, x, y)
    draw.circle(bb, x, y, floor(30 * S), draw.INK)
    poster.ring(bb, x, y, floor(25 * S), 1.5 * S, m.accent)
    local face = fonts.face("display_black_italic", 21 * S)
    poster.text_at(bb, face, "No.1", x, y + floor(7 * S), draw.PAPER, "center")
end

function screen.paint(ctx)
    local data = ctx.data
    local book = data.top_books and data.top_books[1]
    local S = ctx.W / 360
    local tface = fonts.face("display", 36 * S)
    local ttrack = poster.track(36 * S, -0.02)
    local title_lines = book and draw.wrap(tface, book.title or "", ctx.W - 2 * ctx.pad, 2, ttrack) or {}
    local strip_h = floor(64 * S)
    local text_h = #title_lines * floor(38 * S) + floor(30 * S)

    -- Rays and ring are background: they go behind the header, centred on the cover.
    local ch, tops
    local area = poster.frame(ctx, "blush", "02 · Top book", function(bb, s, _, a)
        if not book then return end
        ch = min(floor(280 * s), a.bottom - a.top - floor(40 * s) - text_h - strip_h - floor(30 * s))
        tops = poster.stack(a, { floor(40 * s) + ch + floor(16 * s) + text_h, strip_h })
        local cy = tops[1] + floor(40 * s) + floor(ch / 2)
        poster.sunburst(bb, ctx.W / 2, cy, ctx.H, 18, draw.gray(0xC4), 0.05)
        poster.ring(bb, ctx.W / 2, cy, ch * 0.72, 2 * s, draw.gray(0xAA))
    end)
    local bb, m = ctx.bb, area.m
    if not book then
        poster.empty(ctx, area, "Your most-read book", "Read any book for five minutes and it will show up here.")
        chrome.footer(ctx, screen.hint)
        return
    end
    local cw = floor(ch * 0.68)

    poster.lead(ctx, "Your most-read book", ctx.W / 2, tops[1], draw.INK, "center")
    local x, y = floor((ctx.W - cw) / 2), tops[1] + floor(40 * S)
    cover.draw(ctx, book, x, y, cw, ch, { border = floor(2 * S), shadow = floor(8 * S), shadow_color = draw.INK })
    badge(bb, S, m, x - floor(6 * S), y + floor(18 * S))
    poster.star(bb, x + cw + floor(4 * S), y + floor(4 * S), 3.2 * S, draw.PAPER, draw.INK, m.accent)
    poster.star(bb, x - floor(2 * S), y + ch - floor(30 * S), 2.2 * S, draw.PAPER, draw.INK, m.accent)

    local ty = y + ch + floor(16 * S)
    for i, line in ipairs(title_lines) do
        poster.text_at(bb, tface, line, ctx.W / 2, ty + floor(32 * S) + (i - 1) * floor(38 * S), draw.INK, "center", ttrack)
    end
    if book.author and book.author ~= "" then
        local aface = fonts.face("serif_italic", 17 * S)
        local a = draw.wrap(aface, book.author, area.w, 1)[1] or ""
        poster.text_at(bb, aface, a, ctx.W / 2, ty + #title_lines * floor(38 * S) + floor(24 * S), m.soft, "center")
    end

    strip(ctx, area, tops[2], strip_h, book)
    chrome.footer(ctx, screen.hint)
end

return screen
