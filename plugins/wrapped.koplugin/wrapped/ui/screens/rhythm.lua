--[[--
Screen 5, Rhythm: the rhythm card in gray. The reading archetype in big
italic type with an outlined echo on the dark "night" poster, its sentence,
and a 24-hour clock of when you read (the peak hour in white).
--]]

local chrome = require("wrapped/ui/widgets/chrome")
local draw = require("wrapped/ui/draw")
local fonts = require("wrapped/ui/fonts")
local format = require("wrapped/core/format")
local poster = require("wrapped/ui/poster")

local floor, max, min, pi = math.floor, math.max, math.min, math.pi

local screen = { hint = "Tap to continue →" }

--- Largest size (from `size`, card units) where the name fits in at most two lines.
local function name_layout(name, max_w, size, S)
    local face, lines
    while true do
        face = fonts.face("display_black_italic", size * S)
        local tr = poster.track(size * S, -0.03)
        lines = draw.wrap(face, name, max_w, nil, tr)
        local widest = 0
        for _, l in ipairs(lines) do widest = max(widest, draw.width(face, l, tr)) end
        if (#lines <= 2 and widest <= max_w) or size < 30 then break end
        size = size * 0.94
    end
    if #lines > 2 then lines = draw.wrap(face, name, max_w, 2, poster.track(size * S, -0.03)) end
    return face, lines, size * S
end

--- Wraps `text` in at most `max_lines`, dropping whole trailing sentences rather
--- than cutting one off ("...2 AM. Your p…"); the ellipsis is the last resort.
function screen.sentences(face, text, max_w, max_lines)
    local parts = {}
    for s in text:gmatch("[^%.!?]+[%.!?]*%s*") do parts[#parts + 1] = s end
    for n = #parts, 1, -1 do
        local lines = draw.wrap(face, (table.concat(parts, "", 1, n):gsub("%s+$", "")), max_w)
        if #lines <= max_lines then return lines end
    end
    return draw.wrap(face, text, max_w, max_lines)
end

local function clock(ctx, cx, cy, R)
    local bb, S, m, data = ctx.bb, ctx.S, ctx.m, ctx.data
    local hourly = data.hourly_seconds or {}
    local most = 0
    for h = 1, 24 do most = max(most, hourly[h] or 0) end
    local r0 = max(floor(34 * S), floor(R * 0.41))
    poster.ring(bb, cx, cy, r0 - floor(8 * S), 1.5 * S, draw.gray(0x66))
    poster.ring(bb, cx, cy, R + floor(4 * S), 1 * S, draw.gray(0x48))
    for h = 0, 23 do
        local ang = h / 24 * 2 * pi - pi / 2
        local v = hourly[h + 1] or 0
        if most > 0 and v > 0 then
            local len = max(5 * S, v / most * (R - r0))
            local color = h == data.peak_hour and draw.PAPER or m.accent
            poster.radial_bar(bb, cx, cy, ang, r0, r0 + len, 7 * S, color)
        else
            draw.circle(bb, floor(cx + math.cos(ang) * (r0 + 3 * S)), floor(cy + math.sin(ang) * (r0 + 3 * S)),
                max(1, floor(1.5 * S)), draw.gray(0x55))
        end
    end
    local lface = fonts.face("sans_bold", 10 * S)
    poster.text_at(bb, lface, "MIDNIGHT", cx, cy - R - floor(12 * S), m.soft, "center")
    poster.text_at(bb, lface, "NOON", cx, cy + R + floor(20 * S), m.soft, "center")
    draw.text(bb, lface, "6 AM", cx + R + floor(10 * S), cy + floor(4 * S), m.soft)
    poster.text_at(bb, lface, "6 PM", cx - R - floor(10 * S), cy + floor(4 * S), m.soft, "right")
    if data.peak_hour then
        local pface = fonts.face("sans_bold", 8 * S)
        poster.text_at(bb, pface, "PEAK", cx, cy - floor(8 * S), m.accent, "center", poster.track(8 * S, 0.2))
        local hface = fonts.face("display", 19 * S)
        poster.text_at(bb, hface, format.hour_label(data.peak_hour), cx, cy + floor(14 * S), draw.PAPER, "center")
    end
end

function screen.paint(ctx)
    local S = ctx.W / 360
    local R, clock_h, tops
    local arch = ctx.data.archetype or {}
    local max_w = ctx.W - 2 * ctx.pad - floor(6 * S)
    local name_face, name_lines, size = name_layout(arch.name or "Reader", max_w, 64, S)
    local name_track = poster.track(size, -0.03)
    local body_face = fonts.face("serif", 18 * S)
    -- Keep "10 PM" together on one line (no-break space).
    local detail = (arch.detail or ""):gsub("(%d) ([AP]M)", "%1\194\160%2")
    local body = screen.sentences(body_face, detail, ctx.W - 2 * ctx.pad, 3)

    local area = poster.frame(ctx, "night", "04 · Rhythm", function(bb, s, m, a)
        local function hero(runner)
            return floor(34 * s) + #name_lines * floor(size * 0.95) + floor(12 * s) + #body * floor(26 * s)
                + (runner and floor(28 * s) or 0)
        end
        local function radius(runner)
            return min(floor(98 * s), floor((a.bottom - a.top - hero(runner) - 46 * s) / 2))
        end
        -- The clock gives way first: drop the runner-up line, then the third line of the sentence.
        local runner = arch.runner_up
        R = radius(runner)
        if runner and R < 70 * s then
            runner = nil
            R = radius(nil)
        end
        if #body > 2 and R < 60 * s then
            body = screen.sentences(body_face, detail, ctx.W - 2 * ctx.pad, 2)
            R = radius(nil)
        end
        R = max(floor(52 * s), R)
        a.runner = runner
        clock_h = 2 * R + floor(36 * s)
        tops = poster.stack(a, { hero(runner), clock_h })
        local cy = tops[2] + floor(clock_h / 2)
        poster.halftone(bb, ctx.W / 2 - R - floor(30 * s), cy - R - floor(10 * s), 2 * R + floor(60 * s),
            2 * R + floor(20 * s), floor(9 * s), m.dots, "br")
    end)
    local bb, m = ctx.bb, area.m

    poster.lead(ctx, arch.key == "getting_started" and "So far, you are" or "That makes you a", area.x, tops[1])
    local y = tops[1] + floor(34 * S)
    local off = floor(size * 0.065)
    local t = max(1, floor(size * 0.016))
    for i, line in ipairs(name_lines) do
        local base = y + floor(size * 0.8) + (i - 1) * floor(size * 0.95)
        poster.outline_text(bb, name_face, line, area.x + off, base + off, m.accent, m.bg, t, name_track)
        draw.text(bb, name_face, line, area.x, base, draw.PAPER, name_track)
    end
    y = y + #name_lines * floor(size * 0.95) + floor(12 * S)
    poster.lines(bb, body_face, body, area.x, y + floor(18 * S), floor(26 * S), draw.PAPER)
    y = y + #body * floor(26 * S)
    if area.runner then
        local rface = fonts.face("serif_italic", 15 * S)
        draw.text(bb, rface, "Also a bit of a " .. area.runner .. ".", area.x, y + floor(22 * S), m.soft)
    end

    clock(ctx, floor(ctx.W / 2), tops[2] + floor(clock_h / 2), R)
    chrome.footer(ctx, screen.hint)
end

return screen
