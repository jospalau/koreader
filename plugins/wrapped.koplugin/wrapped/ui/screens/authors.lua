--[[--
Screen 7, Top authors: the authors card in gray. A type poster on white
"paper": names shrink by rank, the top one with a hard gray shadow, and a
monogram sticker with a pixel star for the top author.
--]]

local chrome = require("wrapped/ui/widgets/chrome")
local draw = require("wrapped/ui/draw")
local fonts = require("wrapped/ui/fonts")
local format = require("wrapped/core/format")
local poster = require("wrapped/ui/poster")

local floor, max = math.floor, math.max

local screen = { hint = "Tap to continue →" }

local UTF8_CHAR = "[%z\1-\127\194-\244][\128-\191]*"
local SIZES = { 60, 44, 36, 31, 27 }

--- "Fyodor Dostoevsky" -> "FD"; "Homer" -> "H"; works for accented initials.
function screen.initials(name)
    local words = {}
    for w in (name or ""):gmatch("[^%s%.]+") do words[#words + 1] = w end
    if #words == 0 then return "?" end
    local first = words[1]:match(UTF8_CHAR) or ""
    local last = #words > 1 and (words[#words]:match(UTF8_CHAR) or "") or ""
    return (first .. last):upper()
end

-- Authors of books finished outside KOReader's statistics have no time (D22):
-- they show their book count instead of "0m".
local function timed(a) return (a.seconds or 0) >= 60 end

--- "4h 10m · 2 books" or "2 books finished".
function screen.stat_line(a)
    local books = format.plural(a.books or 0, "book")
    if not timed(a) then return books .. " finished" end
    return format.hm(a.seconds) .. "  ·  " .. books
end

local function sticker(bb, S, m, name, x, y)
    local r = floor(28 * S)
    draw.circle(bb, x + floor(4 * S), y + floor(4 * S), r, draw.INK)
    draw.circle(bb, x, y, r, m.accent)
    poster.ring(bb, x, y, r - floor(1 * S), 2 * S, draw.INK)
    local face = fonts.face("display", 22 * S)
    poster.text_at(bb, face, screen.initials(name), x, y + floor(8 * S), draw.INK, "center")
    poster.star(bb, x + floor(r * 0.8), y - floor(r * 0.8), 1.8 * S, draw.PAPER, draw.INK, m.accent)
end

function screen.paint(ctx)
    local area = poster.frame(ctx, "paper", "06 · Authors")
    local bb, S, m = ctx.bb, area.S, area.m
    local authors = {}
    for i = 1, math.min(5, #(ctx.data.top_authors or {})) do authors[i] = ctx.data.top_authors[i] end
    if #authors == 0 then
        poster.empty(ctx, area, "Your top authors", "The writers you spend the most time with will show up here.")
        chrome.footer(ctx, screen.hint)
        return
    end

    local lim = area.w - floor(6 * S)
    local rows = {}
    local list_h = 0
    for i, a in ipairs(authors) do
        local role = i == 1 and "display" or "display_black_italic"
        local face, px = poster.fit(role, floor(SIZES[i] * S), a.name or "", lim, -0.02, floor(18 * S))
        local h = floor(14 * S) + floor(px * 0.92) + floor((area.compact and 8 or 22) * S)
        rows[i] = { a = a, face = face, px = px, h = h }
        list_h = list_h + h
    end
    local lead_h, gap = floor(40 * S), floor((area.compact and 8 or 12) * S)
    list_h = list_h + (#rows - 1) * gap
    local top = poster.stack(area, { lead_h + list_h })[1]

    poster.lead(ctx, #authors == 1 and "Your top author" or "Your top authors", area.x, top)
    sticker(bb, S, m, authors[1].name, area.x + area.w - floor(32 * S), top + floor(18 * S))

    local y = top + lead_h
    local rank_face = fonts.face("sans_bold", 11 * S)
    local stat_face = fonts.face("sans", 12 * S)
    for i, r in ipairs(rows) do
        draw.text(bb, rank_face, string.format("%02d", i), area.x, y + floor(10 * S), draw.gray(0x77),
            poster.track(11 * S, 0.18))
        local tr = poster.track(r.px, -0.02)
        local name = draw.wrap(r.face, r.a.name or "", lim, 1, tr)[1] or ""
        local base = y + floor(14 * S) + floor(r.px * 0.8)
        if i == 1 then
            poster.shadow_text(bb, r.face, name, area.x, base, draw.INK, m.accent, floor(4 * S), tr)
        else
            draw.text(bb, r.face, name, area.x, base, draw.INK, tr)
        end
        local stat = screen.stat_line(r.a)
        if area.compact then
            -- Beside the rank number; the top row leaves room for the sticker.
            poster.text_at(bb, stat_face, stat, area.x + area.w - (i == 1 and floor(70 * S) or 0),
                y + floor(10 * S), m.soft, "right")
        else
            draw.text(bb, stat_face, stat, area.x, y + floor(14 * S) + floor(r.px * 0.92) + floor(16 * S), m.soft)
        end
        y = y + r.h + gap
    end

    chrome.footer(ctx, screen.hint)
end

return screen
