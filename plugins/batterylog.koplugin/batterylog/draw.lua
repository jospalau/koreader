-- Fills, text, icons and lines for the pages. The look follows Kobalt, an e-ink
-- reader: serif figures, small capitals for captions, thin rules from edge
-- to edge, and solid black for what is selected. Every meaning has its own
-- pattern, so it reads on a black-and-white screen; on a colour one the large
-- fills are tinted too.

local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Font = require("ui/font")
local FontList = require("fontlist")
local RenderImage = require("ui/renderimage")
local TextWidget = require("ui/widget/textwidget")
local lfs = require("libs/libkoreader-lfs")
local Screen = Device.screen

local DIR = debug.getinfo(1, "S").source:match("^@(.*/)batterylog/draw%.lua$") or "./"

-- KOReader up to v2026.07 looks for every font inside its own fonts folder, even
-- one given as a path, so the way here starts from there. Newer versions also
-- take "./" and "/" paths, which is the second try. If neither loads: KOReader's font.
local FROM_FONTS = (DIR:match("^/") and ("../"):rep(20) or "../") .. DIR:gsub("^%.?/", "") .. "fonts/"

local bold = Font.FORCE_SYNTHETIZED_BOLD or true

local function loadFace(file, size, stroke, fallback)
    local found
    if lfs.attributes(FontList.fontdir .. "/" .. FROM_FONTS .. file, "mode") == "file" then
        found = Font:getFace(FROM_FONTS .. file, size)
    elseif lfs.attributes(DIR .. "fonts/" .. file, "mode") == "file" then
        found = Font:getFace((DIR:match("^%.?/") and "" or "./") .. DIR .. "fonts/" .. file, size)
    end
    if not found then return Font:getFace(fallback or "cfont", size) end
    -- XText caches the adjusted face and glyphs by hash. Give the lighter
    -- stroke its own cache key so no other KOReader widget inherits it.
    if stroke and Font.FORCE_SYNTHETIZED_BOLD and Font.getAdjustedFace
            and found.hash and found.size then
        local private = setmetatable({ hash = found.hash .. ":batterylog" }, { __index = found })
        local adjusted = Font:getAdjustedFace(private, bold)
        -- Kobalt adds 3/256 em. FreeType takes half that in 1/64 pixels.
        if adjusted.hash == private.hash then
            adjusted.embolden_half_strength = math.floor(found.size * 3 / 8 + 0.5)
            return private
        end
    end
    return found
end

local SERIF = "InstrumentSerif-Regular.ttf"

local Draw = {
    -- the grays e-ink has levels for; text is always black, since gray text is dithered
    band = Blitbuffer.Color8(0xDD), divider = Blitbuffer.Color8(0xBB), rule = Blitbuffer.Color8(0x99),
    off = Blitbuffer.Color8(0x88), ink = Blitbuffer.COLOR_BLACK, paper = Blitbuffer.COLOR_WHITE,
}

function Draw.setLarge(large)
    large = large == true
    if Draw.large == large then return end
    local weight = large and "-Medium.ttf" or "-Regular.ttf"
    local sans, mono = "IBMPlexSans" .. weight, "IBMPlexMono" .. weight
    -- Only regular faces need a synthetic stroke. Keep the same serif
    -- treatment in both modes, including titles and inline figures.
    local faces, strokes = {}, {}
    local function face(name, file, size, fallback)
        local stroke = (file == SERIF or not large) and bold
        faces[name] = loadFace(file, size, stroke, fallback)
        strokes[name] = stroke
    end
    face("huge", SERIF, 62)
    face("figure", SERIF, 40)
    face("compact", SERIF, 32)
    face("row", SERIF, large and 32 or 28)
    face("title", SERIF, large and 30 or 24)
    face("normal", sans, large and 21 or 17)
    face("small", sans, large and 18 or 14.5)
    face("caption", mono, large and 16 or 13.5, "infont")
    Draw.face, Draw.bold = faces, strokes
    Draw.large = large
end
Draw.setLarge(false)

function Draw.px(n) return Screen:scaleBySize(n) end
-- the size of a finger, whatever the screen
function Draw.mm(n) return math.ceil(n * Screen:getDPI() / 25.4) end
local px = Draw.px

-- gray: on black-and-white. color: instead of it, far apart in brightness as
-- well as hue, since Kaleido screens wash colours out. hatch: black stripes on
-- top. dots: black dots on it, between two thin lines. outline: a border only. "rough" marks a figure there's too little data for.
local STYLES = {
    awake = { gray = Blitbuffer.COLOR_BLACK, color = "#0A4A9C" },
    sleep = { gray = Blitbuffer.COLOR_GRAY, color = "#9ED8A8" },
    charging = { gray = Blitbuffer.COLOR_WHITE, color = "#FFB648", hatch = true },
    closed = { gray = Blitbuffer.COLOR_WHITE, dots = true },
    other = { gray = Blitbuffer.COLOR_WHITE, outline = true }, -- not the one it's about
    charted = { gray = Blitbuffer.COLOR_BLACK }, -- records in charts, and those kept out of them
    compressed = { gray = Blitbuffer.COLOR_WHITE, dots = true },
    rough = { gray = Blitbuffer.COLOR_WHITE, outline = true },
}

-- Draws one of the fills; true if it used colour (the page then needs a colour
-- refresh). Time that isn't known has no style and stays blank.
function Draw.fill(bb, x, y, w, h, style)
    local s = STYLES[style]
    if not s or w < 1 or h < 1 then return false end
    -- at night the screen is inverted, colours included: stay with gray there
    local colored = s.color and Screen:isColorEnabled() and not Screen.night_mode
    if colored then
        local color = Blitbuffer.colorFromString(s.color)
        if Device:hasBGRFrameBuffer() then color.r, color.b = color.b, color.r end
        bb:paintRectRGB32(x, y, w, h, color) -- paintRect would turn it gray
    else
        bb:paintRect(x, y, w, h, s.gray)
    end
    if s.hatch then bb:hatchRect(x, y, w, h, px(2), Blitbuffer.COLOR_BLACK) end
    if s.dots then
        local size, step = px(1.5), px(5)
        local row = 0
        for at = y + px(3), y + h - size - px(1), step do
            for left = x + (row % 2 == 0 and px(1) or px(1) + math.floor(step / 2)), x + w - size, step do
                bb:paintRect(left, at, size, size, Blitbuffer.COLOR_BLACK)
            end
            row = row + 1
        end
        Draw.across(bb, x, y, w, Draw.off)
        Draw.across(bb, x, y + h - px(1), w, Draw.off)
    end
    if s.outline or s.hatch then bb:paintBorder(x, y, w, h, math.min(px(1), w, h), Blitbuffer.COLOR_BLACK) end
    return colored
end

--- Edge-to-edge line across; color defaults to the light divider.
function Draw.across(bb, x, y, w, color, thick) bb:paintRect(x, y, w, thick or px(1), color or Draw.divider) end
--- Line down, between cells.
function Draw.down(bb, x, y, h, color) bb:paintRect(x, y, px(1), h, color or Draw.rule) end

--- Dots along a line across.
function Draw.dots(bb, x, y, w)
    local size = px(1)
    for at = x, x + w - size, size * 4 do bb:paintRect(at, y, size, size, Draw.off) end
end

--- One line of text. opts: face, max (width), align ("right", "center": x
--  is then that edge or the middle), color, base (y is the baseline, not the
--  top). Returns its size.
function Draw.text(bb, x, y, text, opts)
    opts = opts or {}
    if opts.max and opts.max < 1 then return { w = 0, h = 0 } end
    local name = opts.face or "normal"
    local w = TextWidget:new{ text = text, bold = Draw.bold[name], face = Draw.face[name],
                              max_width = opts.max, fgcolor = opts.color }
    local size = w:getSize()
    if opts.align == "right" then x = x - size.w
    elseif opts.align == "center" then x = x - math.floor(size.w / 2) end
    if bb then w:paintTo(bb, x, opts.base and y - w:getBaseline() or y) end
    w:free()
    return size
end

function Draw.measure(text, opts) return Draw.text(nil, 0, 0, text, opts) end

local function upper(text)
    local ok, Utf8Proc = pcall(require, "ffi/utf8proc")
    return ok and Utf8Proc.uppercase_dumb and Utf8Proc.uppercase_dumb(text) or text:upper()
end

--- Measure and draw capitals with the same weight and spacing as other text.
function Draw.caption(bb, x, y, text, opts)
    opts = opts or {}
    if text == "" then return 0 end
    return Draw.text(bb, x, y, upper(text), { face = "caption", base = true,
        max = opts.max, align = opts.align, color = opts.color }).w
end

local icons = {}

--- An icon from this plugin's icons folder, centred on x, y.
function Draw.icon(bb, x, y, name, size)
    size = px(size or 20)
    local key = name .. size
    icons[key] = icons[key] or RenderImage:renderSVGImageFile(DIR .. "icons/" .. name .. ".svg", size, size)
    local i = icons[key]
    if i then
        bb:alphablitFrom(i, x - math.floor(i:getWidth() / 2), y - math.floor(i:getHeight() / 2), 0, 0,
            i:getWidth(), i:getHeight())
    end
end

--- Lets go of the icons, when the last page closes.
function Draw.free()
    for key, i in pairs(icons) do
        i:free()
        icons[key] = nil
    end
end

--- White on black, for what is selected.
function Draw.invert(bb, x, y, w, h) bb:invertRect(x, y, w, h) end

--- A white exclamation mark on black.
function Draw.warning(bb, x, y, size)
    bb:paintRect(x, y, size, size, Blitbuffer.COLOR_BLACK)
    local bar = math.max(2, math.floor(size / 7))
    local cx = x + math.floor((size - bar) / 2)
    bb:paintRect(cx, y + math.floor(size * 0.2), bar, math.floor(size * 0.38), Blitbuffer.COLOR_WHITE)
    bb:paintRect(cx, y + math.floor(size * 0.7), bar, bar, Blitbuffer.COLOR_WHITE)
end

return Draw
