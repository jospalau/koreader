--[[--
The poster look of the story cards (web/cards.js), in grayscale for e-ink.
Each screen is a poster in one "mood": the card's colours mapped to gray by
luminance (Hot Pink -> mid gray, Card Pink -> light gray, charcoal -> near black).
Motifs: pixel stars, halftone dots, sunbursts, hard offset shadows, tickets.
Nothing is rotated: the Blitbuffer only turns in 90 degree steps, so the
tilted covers of the cards stand straight here.

Sizes are in card units: S = screen width / 360, the cards' 360-unit grid.
--]]

local draw = require("wrapped/ui/draw")
local fonts = require("wrapped/ui/fonts")
local shapes = require("wrapped/core/shapes")

local floor, ceil, max, min = math.floor, math.ceil, math.max, math.min

local poster = {}

local g = draw.gray
local INK, PAPER = draw.INK, draw.PAPER

-- Pink #FF5CAD has luminance 0x96 and Card Pink #FAC0DA 0xD5; both are lifted a
-- little so black text keeps strong contrast on the panel.
poster.MOODS = {
    hot   = { bg = g(0xB4), fg = INK,   accent = PAPER,   soft = g(0x2A), shadow = INK,     dots = g(0x96), rule = g(0x33) },
    night = { bg = g(0x1E), fg = PAPER, accent = g(0xA8), soft = g(0xB4), shadow = g(0x6E), dots = g(0x3A), rule = g(0x5A) },
    blush = { bg = g(0xDC), fg = INK,   accent = g(0x9A), soft = g(0x3A), shadow = INK,     dots = g(0xC4), rule = g(0x33) },
    paper = { bg = PAPER,   fg = INK,   accent = g(0x9A), soft = g(0x4A), shadow = g(0xA0), dots = g(0xDD), rule = g(0x33) },
}

--- Fills the screen with the mood, calls decorate(bb, S, m, area) for background motifs,
--- draws the header on top and returns the content area
--- { top, bottom, x, w, S, compact, m } (the footer is drawn by the screen, last).
function poster.frame(ctx, mood, label, decorate)
    local chrome = require("wrapped/ui/widgets/chrome")
    local m = poster.MOODS[mood] or poster.MOODS.paper
    local S = ctx.W / 360
    ctx.m, ctx.S = m, S
    draw.rect(ctx.bb, 0, 0, ctx.W, ctx.H, m.bg)
    local top = ctx.pad + chrome.header_height(ctx) + floor(14 * S)
    local bottom = ctx.H - ctx.pad - chrome.footer_height(ctx) - floor(16 * S)
    local area = {
        top = top, bottom = bottom, x = ctx.pad, w = ctx.W - 2 * ctx.pad, S = S, m = m,
        compact = (bottom - top) < 420 * S,
    }
    if decorate then decorate(ctx.bb, S, m, area) end
    chrome.header(ctx, label, "Kindle Wrapped · " .. tostring(ctx.data.year or ""))
    return area
end

--- CSS justify-content: space-between; a single block is centred.
function poster.stack(area, heights)
    local used = 0
    for _, h in ipairs(heights) do used = used + h end
    local free = area.bottom - area.top - used
    if #heights == 1 then return { area.top + floor(max(0, free) / 2) } end
    local gap = free / (#heights - 1)
    local tops, y = {}, area.top
    for i, h in ipairs(heights) do
        tops[i] = floor(y)
        y = y + h + gap
    end
    return tops
end

-- Text -----------------------------------------------------------------------------

--- Letter spacing in px for a size and an em amount (the cards' letterSpacing).
function poster.track(px, em) return em and floor(em * px + (em < 0 and -0.5 or 0.5)) or 0 end

--- Face of `role` at the largest size <= px where `text` fits `max_w` (not below min_px).
function poster.fit(role, px, text, max_w, em, min_px)
    local face = fonts.face(role, px)
    local w = draw.width(face, text, poster.track(px, em))
    if w > max_w and w > 0 then
        px = max(min_px or 8, floor(px * max_w / w))
        face = fonts.face(role, px)
        -- Rounding can leave a pixel or two over: step down until it fits.
        while px > (min_px or 8) and draw.width(face, text, poster.track(px, em)) > max_w do
            px = px - 1
            face = fonts.face(role, px)
        end
    end
    return face, px
end

--- Text drawn twice: a copy offset down-right in `shadow`, then the text.
function poster.shadow_text(bb, face, text, x, base, color, shadow, off, tracking)
    draw.text(bb, face, text, x + off, base + off, shadow, tracking)
    return draw.text(bb, face, text, x, base, color, tracking)
end

--- Outlined text (the cards' strokeText): the text in `line` at offsets around a
--- ring of radius t, then the text again in `fill` on top.
function poster.outline_text(bb, face, text, x, base, line, fill, t, tracking)
    for dy = -t, t, max(1, floor(t / 2)) do
        for dx = -t, t, max(1, floor(t / 2)) do
            if dx ~= 0 or dy ~= 0 then draw.text(bb, face, text, x + dx, base + dy, line, tracking) end
        end
    end
    return draw.text(bb, face, text, x, base, fill, tracking)
end

--- Right-aligned or centred single line. align: "right" | "center".
function poster.text_at(bb, face, text, x, base, color, align, tracking)
    local w = draw.width(face, text, tracking)
    local lx = align == "right" and x - w or align == "center" and x - floor(w / 2) or x
    draw.text(bb, face, text, lx, base, color, tracking)
    return w
end

--- The serif lead line ("This year I read for") with its baseline 22 units below top.
function poster.lead(ctx, text, x, top, color, align)
    local S = ctx.S
    local face = fonts.face("serif", 21 * S)
    poster.text_at(ctx.bb, face, text, x, top + floor(21 * S), color or ctx.m.fg, align)
end
poster.LEAD_H = 32   -- units from the lead's top to the next block

--- A huge black-weight number with a hard text shadow, shrunk to max_w.
--- Returns the size used and the drawn width.
function poster.huge_number(ctx, value, x, top, px, max_w, color, shadow, off)
    local text = tostring(value)
    local face
    face, px = poster.fit("display", px, text, max_w, -0.05, floor(50 * ctx.S))
    local tr = poster.track(px, -0.05)
    local base = top + floor(px * 0.8)
    local w = poster.shadow_text(ctx.bb, face, text, x - floor(px * 0.02), base, color, shadow, off or floor(6 * ctx.S), tr)
    return px, w
end

--- Lines of text with a fixed line height, from a first baseline.
function poster.lines(bb, face, lines, x, first_base, lh, color, align, box_w)
    for i, line in ipairs(lines) do
        local lx = x
        if align == "center" then lx = x + floor(box_w / 2) elseif align == "right" then lx = x + box_w end
        poster.text_at(bb, face, line, lx, first_base + (i - 1) * lh, color, align)
    end
end

-- Shapes ---------------------------------------------------------------------------

--- 4-point pixel sparkle: `fill` centre, `line` outline, optional `edge` outer glow.
function poster.star(bb, cx, cy, px, fill, line, edge)
    local cells, n = shapes.star_cells()
    local x0, y0 = cx - n * px / 2, cy - n * px / 2
    local function layer(grow, color)
        for _, c in ipairs(cells) do
            local x = floor(x0 + (c[1] - grow) * px)
            local y = floor(y0 + (c[2] - grow) * px)
            local x1 = floor(x0 + (c[1] + 1 + grow) * px)
            local y1 = floor(y0 + (c[2] + 1 + grow) * px)
            draw.rect(bb, x, y, x1 - x, y1 - y, color)
        end
    end
    if edge then layer(2, edge) end
    layer(1, line or INK)
    layer(0, fill or PAPER)
end

--- Dots on a `gap` grid that grow toward `corner` ("tl" | "tr" | "bl" | "br").
function poster.halftone(bb, x, y, w, h, gap, color, corner)
    for yy = y + gap / 2, y + h, gap do
        for xx = x + gap / 2, x + w, gap do
            local r = shapes.dot_radius((xx - x) / w, (yy - y) / h, corner, gap)
            if r >= 1 then draw.circle(bb, floor(xx), floor(yy), floor(r + 0.5), color) end
        end
    end
end

--- Filled triangle, one 1-px scanline at a time, clipped to `clip` {y0, y1}.
function poster.triangle(bb, a, b, c, color, clip)
    local y0 = max(floor(min(a[2], b[2], c[2])), clip and clip[1] or 0)
    local y1 = min(ceil(max(a[2], b[2], c[2])), clip and clip[2] or bb:getHeight() - 1)
    for y = y0, y1 do
        local xl, xr = shapes.triangle_span(a, b, c, y + 0.5)
        if xl then
            local l, r = floor(xl + 0.5), floor(xr + 0.5)
            if r > l then draw.rect(bb, l, y, r - l, 1, color) end
        end
    end
end

--- Rays from (cx, cy), each half a slice wide, clipped to rows clip = {y0, y1}.
function poster.sunburst(bb, cx, cy, r, rays, color, turn, clip)
    for i = 0, rays - 1 do
        local p, q, s = shapes.ray(cx, cy, r, i, rays, turn)
        poster.triangle(bb, p, q, s, color, clip)
    end
end

--- A bar from radius r0 to r1 pointing at `angle` (radians, 0 = 3 o'clock).
function poster.radial_bar(bb, cx, cy, angle, r0, r1, width, color)
    local t1, t2 = shapes.radial_bar(cx, cy, angle, r0, r1, width)
    poster.triangle(bb, t1[1], t1[2], t1[3], color)
    poster.triangle(bb, t2[1], t2[2], t2[3], color)
end

--- Circle outline of `width` centred on radius r (the canvas stroke).
function poster.ring(bb, cx, cy, r, width, color)
    width = max(1, floor(width + 0.5))
    draw.circle(bb, floor(cx), floor(cy), floor(r + width / 2), color, width)
end

--- A box with an ink border and a hard offset shadow (the style guide's windows).
function poster.ticket(ctx, x, y, w, h, fill, line, shadow)
    local S = ctx.S
    local lw, o = floor(2 * S), floor(4 * S)
    if shadow then draw.rect(ctx.bb, x + o, y + o, w, h, shadow) end
    draw.rect(ctx.bb, x, y, w, h, line or INK)
    draw.rect(ctx.bb, x + lw, y + lw, w - 2 * lw, h - 2 * lw, fill or PAPER)
end

--- "Nothing here yet" poster: the lead, a soft italic sentence and a star.
function poster.empty(ctx, area, heading, text)
    local S, m = ctx.S, ctx.m
    local face = fonts.face("serif_italic", 24 * S)
    local lines = draw.wrap(face, text, area.w, 3)
    local lh = floor(34 * S)
    -- One block, centred: the lead, a gap for the star, the sentence.
    local gap = floor(70 * S)
    local top = poster.stack(area, { floor(poster.LEAD_H * S) + gap + #lines * lh })[1]
    poster.lead(ctx, heading, area.x, top, m.fg)
    local text_top = top + floor(poster.LEAD_H * S) + gap
    poster.lines(ctx.bb, face, lines, area.x, text_top + floor(24 * S), lh, m.soft)
    poster.star(ctx.bb, ctx.W - area.x - floor(30 * S), text_top - floor(30 * S), 3 * S, PAPER, INK,
        m.bg ~= poster.MOODS.hot.bg and m.accent or nil)
end

return poster
