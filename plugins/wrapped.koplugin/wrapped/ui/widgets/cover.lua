--[[--
Draws one book cover: the REAL cover from ui/covers.lua when there is one, else
the typographic cover (SCREENS.md "Covers: real covers only").

The typographic cover is for books that truly have no cover image (or only a
scanned title page, D20). It is a quiet "printed" cover, not a placeholder box:
  large (>= 70 mockup px wide): pale sheet, double rule frame, author in spaced
         caps, the title in Literata italic, and a dinkus (rule, diamond, rule)
  medium (>= 50): the sheet, one frame, the title in italic and the dinkus
  small: the same sheet with the title's first letter and a small diamond
  tiny (< 18 px): just the sheet and a diamond
--]]

local draw = require("wrapped/ui/draw")
local fonts = require("wrapped/ui/fonts")

local floor, max, min, abs = math.floor, math.max, math.min, math.abs

local cover = {}

local INK = draw.INK
local SHEET = draw.gray(0xEE)     -- a shade off the page, so the cover reads as an object
local RULE = draw.gray(0x55)
local SOFT = draw.gray(0x44)

--- Filled diamond (a square on its point), drawn row by row.
local function diamond(bb, cx, cy, r, color)
    for dy = -r, r do
        local half = r - abs(dy)
        draw.rect(bb, cx - half, cy + dy, 2 * half + 1, 1, color)
    end
end

--- The doodle: a short rule, a diamond, a short rule, centered on cx.
local function dinkus(bb, cx, cy, width, r, line)
    local arm = floor((width - 2 * r) / 2 - r)
    if arm > 2 then
        draw.rect(bb, cx - r - r - arm, cy - floor(line / 2), arm, line, RULE)
        draw.rect(bb, cx + r + r + 1, cy - floor(line / 2), arm, line, RULE)
    end
    diamond(bb, cx, cy, r, INK)
end

--- First letter worth showing: skips a leading "The", "A" or "An"; UTF-8 safe.
function cover.initial(title)
    local t = (title or ""):gsub("^%s+", "")
    local rest = t:match("^[Tt][Hh][Ee]%s+(.+)") or t:match("^[Aa][Nn]?%s+(.+)") or t
    -- One UTF-8 character: a lead byte, then any continuation bytes.
    local ch = rest:match("^[%z\1-\127\194-\244][\128-\191]*") or "?"
    return ch:upper()
end

--- Sheet + frame shared by every size.
local function sheet(bb, x, y, w, h, u)
    draw.rect(bb, x, y, w, h, SHEET)
    draw.outline(bb, x, y, w, h, max(1, floor(u / 2)), RULE)
end

--- The large typographic cover, designed at 210 x 300 and scaled to w x h.
local function typographic(ctx, book, x, y, w, h)
    local bb, u = ctx.bb, ctx.u
    local k = w / 210
    sheet(bb, x, y, w, h, u)
    -- Double rule frame: a firm outer line, a hairline inside it.
    local inset, line = floor(12 * k), max(1, floor(2 * k))
    draw.outline(bb, x + inset, y + inset, w - 2 * inset, h - 2 * inset, line, INK)
    local gap = inset + line + max(2, floor(4 * k))
    draw.outline(bb, x + gap, y + gap, w - 2 * gap, h - 2 * gap, max(1, floor(k)), RULE)

    local ix, iy, iw, ih = x + gap, y + gap, w - 2 * gap, h - 2 * gap
    local text_w = iw - 2 * floor(12 * k)

    -- Author, spaced caps, near the top.
    local author = (book.author or ""):upper()
    local top = iy + floor(20 * k)
    if author ~= "" then
        local afont = fonts.face("sans_bold", max(6, 10 * k))
        local tracking = floor(0.22 * 10 * k)
        local a = draw.wrap(afont, author, text_w, 1, tracking)[1] or ""
        local alh = floor(10 * 1.4 * k)
        local aw = draw.width(afont, a, tracking)
        draw.text(bb, afont, a, ix + floor((iw - aw) / 2), draw.baseline(afont, top, alh), SOFT, tracking)
    end

    -- Title: Literata italic, up to 4 lines, shrinking until every line fits.
    local title = book.title ~= "" and book.title or "Untitled"
    local size, face, lines = 30 * k, nil, nil
    for _ = 1, 10 do
        face = fonts.face("display_italic", size)
        lines = draw.wrap(face, title, text_w, 99)
        local widest = 0
        for _, l in ipairs(lines) do widest = max(widest, draw.width(face, l)) end
        if #lines <= 4 and widest <= text_w then break end
        size = size * 0.9
    end
    lines = draw.wrap(face, title, text_w, 4)
    local lh = floor(size * 1.12)

    -- Title and dinkus are centered together in the sheet, a little above the middle.
    local r = max(2, floor(5 * k))
    local block = #lines * lh + floor(16 * k) + 2 * r
    local ty = iy + floor((ih - block) / 2)
    draw.paragraph(bb, face, lines, ix + floor((iw - text_w) / 2), ty, lh, INK, "center", text_w)
    dinkus(bb, ix + floor(iw / 2), ty + #lines * lh + floor(16 * k) + r, floor(iw * 0.5), r, max(1, floor(k)))
end

--- Small covers: the sheet, the title's first letter, a little diamond.
local function small(ctx, book, x, y, w, h)
    local bb, u = ctx.bb, ctx.u
    sheet(bb, x, y, w, h, u)
    local r = max(1, floor(w * 0.06))
    if w < 18 then
        diamond(bb, x + floor(w / 2), y + floor(h / 2), r, INK)
        return
    end
    local letter = cover.initial(book.title)
    local face = fonts.face("display_italic", w * 0.62)
    local lw = draw.width(face, letter)
    -- Letter centered in the upper three quarters; the diamond sits below any
    -- descender (J, Q), near the bottom edge.
    local lh = floor(h * 0.7)
    draw.text(bb, face, letter, x + floor((w - lw) / 2), draw.baseline(face, y + floor(h * 0.04), lh), INK)
    diamond(bb, x + floor(w / 2), y + floor(h * 0.84), r, INK)
end

--- Medium covers (library wall with few books): one frame, the title, the diamond.
--- Falls back to the initial when the title cannot be set at a readable size.
local function medium(ctx, book, x, y, w, h)
    local bb, u = ctx.bb, ctx.u
    local inset = max(3, floor(w * 0.07))
    local text_w = w - 2 * inset - floor(w * 0.08)
    local title = book.title ~= "" and book.title or "Untitled"
    local min_size = 7 * u     -- below this, e-ink type stops being readable
    local size, face, lines = w * 0.17, nil, nil
    while true do
        face = fonts.face("display_italic", size)
        lines = draw.wrap(face, title, text_w, 99)
        local widest = 0
        for _, l in ipairs(lines) do widest = max(widest, draw.width(face, l)) end
        if #lines <= 4 and widest <= text_w then break end
        if size * 0.9 < min_size then
            local word_fits = widest <= text_w
            if not word_fits then return small(ctx, book, x, y, w, h) end
            break   -- readable, just long: cut to 4 lines with an ellipsis
        end
        size = size * 0.9
    end
    lines = draw.wrap(face, title, text_w, 4)
    sheet(bb, x, y, w, h, u)
    draw.outline(bb, x + inset, y + inset, w - 2 * inset, h - 2 * inset, max(1, floor(u * 0.75)), INK)
    local lh = floor(size * 1.12)
    local r = max(2, floor(w * 0.035))
    local gap = floor(w * 0.08)
    local ty = y + floor((h - (#lines * lh + gap + 2 * r)) / 2)
    draw.paragraph(bb, face, lines, x + floor((w - text_w) / 2), ty, lh, INK, "center", text_w)
    dinkus(bb, x + floor(w / 2), ty + #lines * lh + gap + r, floor(w * 0.45), r, 1)
end

--- Draws `book` (needs cover_key, title, author) at x, y in a w x h box.
--- opts.shadow: offset in device px for a hard shadow in opts.shadow_color (#888).
--- opts.border: width of a frame around the cover in opts.line (ink), the cards' look.
--- Returns true when the real cover was drawn.
function cover.draw(ctx, book, x, y, w, h, opts)
    opts = opts or {}
    local bb, u = ctx.bb, ctx.u
    x, y, w, h = floor(x), floor(y), floor(w), floor(h)
    local b = floor(opts.border or 0)
    if opts.shadow then
        draw.rect(bb, x - b + opts.shadow, y - b + opts.shadow, w + 2 * b, h + 2 * b, opts.shadow_color or draw.gray(0x88))
    end
    if b > 0 then draw.rect(bb, x - b, y - b, w + 2 * b, h + 2 * b, opts.line or draw.INK) end

    local img = ctx.covers and book and ctx.covers:get(book.cover_key, w, h)
    if img then
        bb:blitFrom(img, x, y, 0, 0, w, h)
        -- A hairline keeps pale covers from melting into the paper.
        draw.outline(bb, x, y, w, h, max(1, floor(u / 2)))
        return true
    end
    -- Still loading (not "no cover"): ask the viewer for one redraw when covers are ready.
    if ctx.covers and not ctx.covers.ready and not ctx.covers.demo and ctx.viewer then
        ctx.viewer.cover_pending = true
    end

    if w >= 70 * u then
        typographic(ctx, book or {}, x, y, w, h)
    elseif w >= 50 * u then
        medium(ctx, book or {}, x, y, w, h)
    else
        small(ctx, book or {}, x, y, w, h)
    end
    return false
end

return cover
