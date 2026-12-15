--[[--
Painting helpers over KOReader's Blitbuffer: text with letter-spacing, wrapped
paragraphs, solid / outlined / dithered rectangles. The screens are drawn with
these directly (no widget tree), which keeps each screen one cheap paint pass.
--]]

local Blitbuffer = require("ffi/blitbuffer")
local RenderText = require("ui/rendertext")
local util = require("util")
local dither = require("wrapped/core/dither")
local fonts = require("wrapped/ui/fonts")
local textwrap = require("wrapped/core/textwrap")

local floor = math.floor

local draw = {}

draw.INK = Blitbuffer.COLOR_BLACK
draw.PAPER = Blitbuffer.COLOR_WHITE

--- Gray from a mockup hex value (0x33 = #333). The warm mockup grays map to
--- their luminance: #B5B2A8 -> 0xB2, #DAD7CD -> 0xD7.
function draw.gray(v) return Blitbuffer.Color8(v) end

local HUGE = 100000

-- Text ----------------------------------------------------------------------------

--- Width of `text` in pixels; `tracking` = extra pixels between characters.
function draw.width(face, text, tracking)
    if not tracking or tracking == 0 then
        return RenderText:sizeUtf8Text(0, HUGE, face, text, true, false).x
    end
    local w, chars = 0, util.splitToChars(text)
    for i, ch in ipairs(chars) do
        w = w + RenderText:sizeUtf8Text(0, HUGE, face, ch, false, false).x
        if i < #chars then w = w + tracking end
    end
    return w
end

--- Paints one line with its baseline at `baseline`; returns the width painted.
function draw.text(bb, face, text, x, baseline, color, tracking)
    x, baseline = floor(x), floor(baseline)
    color = color or draw.INK
    if not tracking or tracking == 0 then
        return RenderText:renderUtf8Text(bb, x, baseline, face, text, true, false, color) or 0
    end
    local pen = x
    for _, ch in ipairs(util.splitToChars(text)) do
        RenderText:renderUtf8Text(bb, pen, baseline, face, ch, false, false, color)
        pen = pen + RenderText:sizeUtf8Text(0, HUGE, face, ch, false, false).x + tracking
    end
    return pen - x - tracking
end

--- Baseline of a CSS-style line box of height `line_h` starting at `top`.
function draw.baseline(face, top, line_h)
    local asc, height = fonts.metrics(face)
    return floor(top + (line_h - height) / 2 + asc + 0.5)
end

--- Wraps `text` to `max_w` (optionally `max_lines`) and returns the lines.
--- Word-wraps `text` to `max_w`; pass the same tracking draw.text will use.
function draw.wrap(face, text, max_w, max_lines, tracking)
    return textwrap.wrap(text, max_w, function(s) return draw.width(face, s, tracking) end, max_lines)
end

--- Paints wrapped lines from `top`, each `line_h` tall. align: "left" | "center" | "right"
--- within [x, x + box_w]. Returns the total height used.
function draw.paragraph(bb, face, lines, x, top, line_h, color, align, box_w)
    for i, line in ipairs(lines) do
        local lx = x
        if align == "center" or align == "right" then
            local w = draw.width(face, line)
            lx = align == "center" and x + floor((box_w - w) / 2) or x + box_w - w
        end
        draw.text(bb, face, line, lx, draw.baseline(face, top + (i - 1) * line_h, line_h), color)
    end
    return #lines * line_h
end

-- Shapes --------------------------------------------------------------------------

function draw.rect(bb, x, y, w, h, color)
    x, y, w, h = floor(x), floor(y), floor(w), floor(h)
    if w > 0 and h > 0 then bb:paintRect(x, y, w, h, color or draw.INK) end
end

--- Outline of thickness `t` drawn inside the box.
function draw.outline(bb, x, y, w, h, t, color)
    color = color or draw.INK
    draw.rect(bb, x, y, w, t, color)
    draw.rect(bb, x, y + h - t, w, t, color)
    draw.rect(bb, x, y, t, h, color)
    draw.rect(bb, x + w - t, y, t, h, color)
end

--- Filled disc, or a ring when `line_w` is given.
function draw.circle(bb, cx, cy, r, color, line_w)
    bb:paintCircle(cx, cy, r, color or draw.INK, line_w)
end

-- Dither --------------------------------------------------------------------------
-- One screen-sized pattern buffer is built once (by doubling an 8x8 tile, about 20
-- blits) and every dithered shape copies its rectangle from it. Copying at the
-- same coordinates keeps the dots aligned across neighbouring shapes.

local pattern

local function build_pattern(w, h, period)
    local bb = Blitbuffer.new(w, h, Blitbuffer.TYPE_BB8)
    bb:fill(draw.PAPER)
    for y, row in ipairs(dither.mask(period)) do
        for x, ink in ipairs(row) do
            if ink then bb:setPixel(x - 1, y - 1, draw.INK) end
        end
    end
    local filled = period
    while filled < w do       -- double the first `period` rows horizontally
        local n = math.min(filled, w - filled)
        bb:blitFrom(bb, filled, 0, 0, 0, n, period)
        filled = filled + n
    end
    filled = period
    while filled < h do       -- then double all rows vertically
        local n = math.min(filled, h - filled)
        bb:blitFrom(bb, 0, filled, 0, 0, w, n)
        filled = filled + n
    end
    return bb
end

--- Fills a rectangle with the dot texture. `period` = dot spacing in device px.
function draw.dither(bb, x, y, w, h, period)
    if w <= 0 or h <= 0 then return end
    local bw, bh = bb:getWidth(), bb:getHeight()
    if not pattern or pattern:getWidth() < bw or pattern:getHeight() < bh then
        if pattern then pattern:free() end
        pattern = build_pattern(bw, bh, period or 8)
    end
    bb:blitFrom(pattern, x, y, x, y, w, h)
end

--- Release the pattern buffer (call when the viewer closes).
function draw.free()
    if pattern then pattern:free() end
    pattern = nil
end

return draw
