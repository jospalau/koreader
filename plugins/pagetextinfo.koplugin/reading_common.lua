--[[
Code shared by top_reading_sessions.lua, library_session_map.lua and session_book_map.lua: palette, formats, the figures of one day, the
two charts of a day and the day squares of the calendars and the helpers of the session maps. It lives in the plugin folder and must be required at the
top level of those files (the plugin folder is only in package.path while the plugin loads).
]]

local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local Size = require("ui/size")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local Widget = require("ui/widget/widget")
local Screen = Device.screen

local Common = {}

-- ── Palette, fonts and spacing ───────────────────────────────────────────────

local COLOR_TEXT = Blitbuffer.COLOR_BLACK
local COLOR_MUTED = Blitbuffer.Color8(110)  -- secondary text
-- Colour screen: dark green for what is highlighted, mid green for the regular bars (grays otherwise)
local HAS_COLOR = false
pcall(function()
    HAS_COLOR = (Screen.isColorEnabled and Screen:isColorEnabled()) or Device:hasColorScreen() or false
end)
local COLOR_ACCENT = HAS_COLOR and Blitbuffer.ColorRGB32(0x1B, 0x6B, 0x32, 0xFF) or Blitbuffer.Color8(30)  -- highlighted bars and dots
local COLOR_BAR = HAS_COLOR and Blitbuffer.ColorRGB32(0x7B, 0xC4, 0x7F, 0xFF) or Blitbuffer.Color8(150)    -- regular bars and card borders
local COLOR_TRACK = Blitbuffer.Color8(225)  -- grid lines, separators and empty tracks
local COLOR_SOFT = Blitbuffer.Color8(238)   -- card background and empty heatmap cells
Common.COLOR_MUTED, Common.COLOR_ACCENT, Common.COLOR_BAR = COLOR_MUTED, COLOR_ACCENT, COLOR_BAR
Common.COLOR_TRACK, Common.COLOR_SOFT = COLOR_TRACK, COLOR_SOFT

-- ── Colour ramp (colour screens with color rendering on) ─────────────────────
-- One green ramp; in night mode it is shown inverted, like the text.
local logged_color
local logged_night, logged_on
local function colorOn()
    local on = Screen.isColorEnabled and Screen:isColorEnabled() or false
    if logged_color ~= on then
        logged_color = on
        require("logger").warn("reading_common: colour =", on, "night =", Screen.night_mode)
    end
    local night = Screen.night_mode and true or false
    if night ~= logged_night or on ~= logged_on then
        logged_night, logged_on = night, on
        Common.probeNight()
        if Common.syncTones then Common.syncTones() end -- shared colours follow the night mode
    end
    return on
end
Common.colorOn = colorOn

-- One-off diagnostic (written to crash.log): how this KOReader paints an RGB colour on an inverted buffer
function Common.probeNight()
    local ok, err = pcall(function()
        local logger = require("logger")
        local inv = Screen.bb and Screen.bb.getInverse and Screen.bb:getInverse()
        local function px(bb, x, y)
            local c = bb:getPixel(x, y)
            local okc, r, g, b = pcall(function() return c.r, c.g, c.b end)
            if okc and r then return string.format("%d,%d,%d", r, g, b) end
            local okg, v = pcall(function() return c:getColor8().a end)
            return okg and ("gray " .. tostring(v)) or "?"
        end
        local res = {}
        for _i, mode in ipairs({ "setPixel", "paintRect", "paintBorder", "paintRoundedRect", "rectSetter" }) do
            local bb = Blitbuffer.new(12, 12, Blitbuffer.TYPE_BBRGB32)
            bb:fill(Blitbuffer.ColorRGB32(255, 255, 255, 0xFF))
            if inv == 1 and bb.setInverse then bb:setInverse(1) end
            local col = Blitbuffer.ColorRGB32(100, 150, 200, 0xFF)
            if mode == "setPixel" then bb:setPixel(5, 5, col)
            elseif mode == "paintRect" then bb:paintRect(2, 2, 8, 8, col)
            elseif mode == "paintBorder" then bb:paintBorder(1, 1, 10, 10, 2, col)
            elseif mode == "paintRoundedRect" then bb:paintRoundedRect(0, 0, 12, 12, col, 3)
            else bb:paintRect(2, 2, 8, 8, col, function(b, x, y, c) return b:setPixel(x, y, c) end) end
            local x = (mode == "paintBorder") and 1 or 5
            res[#res + 1] = mode .. "=" .. px(bb, x, x)
            bb:free()
        end
        local a, b2 = COLOR_ACCENT, COLOR_BAR
        logger.warn("reading_common PROBE night =", Screen.night_mode, "screen inverse =", inv,
            "hue =", Common.uiHue(), "accent =", a.r, a.g, a.b, "bar =", b2.r, b2.g, b2.b,
            "| painting (100,150,200) gives:", table.concat(res, "  "))
    end)
    if not ok then require("logger").warn("reading_common PROBE failed", err) end
end

-- Blitbuffer:paintRect() / paintRoundedRect() fill a colour screen's colours as grays (only the soft edges of a rounded
-- square kept their colour: those go through setPixel). Every fill of these views goes through Common.rect() and
-- Common.roundedRect(): a colour (RGB32) is filled pixel by pixel with setPixel, which keeps it (and the night mode
-- inversion); grays and everything else go to the normal functions.
-- ── Tone of the colour (setting "ui_color_hue", chosen in the pagetextinfo menu) ─────────────────────────────
-- Every colour of these views is made from one hue (0-359, default 135 = green) with a fixed saturation / value.
local DEFAULT_HUE = 135
local function uiHue()
    local ok, h = pcall(function() return tonumber(G_reader_settings:readSetting("ui_color_hue")) end)
    if ok and h then return h % 360 end
    return DEFAULT_HUE
end
Common.uiHue = uiHue

-- RGB of a hue / saturation / value, as it is for the day
local function hsvRaw(hue, s, v)
    local h = (hue % 360) / 60
    local i = math.floor(h)
    local f = h - i
    local p, q, t = v * (1 - s), v * (1 - s * f), v * (1 - s * (1 - f))
    local r, g, b
    if i == 0 then r, g, b = v, t, p
    elseif i == 1 then r, g, b = q, v, p
    elseif i == 2 then r, g, b = p, v, t
    elseif i == 3 then r, g, b = p, q, v
    elseif i == 4 then r, g, b = t, p, v
    else r, g, b = v, p, q end
    return math.floor(r * 255 + 0.5), math.floor(g * 255 + 0.5), math.floor(b * 255 + 0.5)
end

-- Night mode inverts the whole screen when it is shown (probe: screen inverse = 1), so every colour is given as it is
-- for the day and what appears is its negative, like the text
local hsv = hsvRaw
Common.hsv = hsv

-- name -> { saturation, value }
local UI_TONES = {
    accent = { 0.80, 0.42 },  -- highlighted bars, dots, title bar of the menu
    bar    = { 0.45, 0.80 },  -- regular bars
    active = { 0.75, 0.49 },  -- active toggles of the menu
    header = { 0.12, 0.96 },  -- section headers of the menu
    lvl1 = { 0.25, 0.93 }, lvl2 = { 0.45, 0.82 }, lvl3 = { 0.68, 0.62 }, lvl4 = { 0.80, 0.42 },
    tone0 = { 0.18, 0.92 }, tone1 = { 0.85, 0.36 }, -- slowest -> fastest
}
function Common.uiColor(name)
    local t = UI_TONES[name]
    local r, g, b = hsv(uiHue(), t[1], t[2])
    return Blitbuffer.ColorRGB32(r, g, b, 0xFF)
end

-- COLOR_ACCENT and COLOR_BAR are made once, when the plugin loads: they are these two fixed greens, and they are
-- changed for the colour of the setting when they are painted (so a change of tone needs no restart)
-- COLOR_ACCENT and COLOR_BAR are objects shared by every file (borders, text and bars use them): they are changed in
-- place when the tone changes, so everything that holds them follows it
function Common.syncTones()
    for name, c in pairs({ accent = COLOR_ACCENT, bar = COLOR_BAR }) do
        local ok = pcall(function() return c.r end)
        if ok and c.r ~= nil then
            local t = UI_TONES[name]
            local r, g, b = hsvRaw(uiHue(), t[1], t[2])
            -- colour rendering off: these shared colours (text, borders) are the gray of the tone
            if not (Screen.isColorEnabled and Screen:isColorEnabled()) then
                local y = math.floor(0.299 * r + 0.587 * g + 0.114 * b + 0.5)
                r, g, b = y, y, y
            end
            c.r, c.g, c.b = r, g, b
        end
    end
end
Common.syncTones()

local ACCENT_KEY, BAR_KEY = 0x1B6B32, 0x7BC47F
local function remapTone(c)
    -- the two shared colours are always repainted with the current tone (hue and night mode), whatever they hold
    local same_accent, same_bar = pcall(function() return rawequal(c, COLOR_ACCENT) or c == COLOR_ACCENT end)
    if same_accent and (rawequal(c, COLOR_ACCENT) or c == COLOR_ACCENT) then return Common.uiColor("accent") end
    if same_bar and (rawequal(c, COLOR_BAR) or c == COLOR_BAR) then return Common.uiColor("bar") end
    local ok, key = pcall(function() return c.r * 65536 + c.g * 256 + c.b end)
    if not ok then return c end
    if key == ACCENT_KEY then return Common.uiColor("accent") end
    if key == BAR_KEY then return Common.uiColor("bar") end
    return c
end

local function slowSetter(bb, x, y, c) return bb:setPixel(x, y, c) end
local function isRGB(c)
    if not c then return false end
    local ok, r = pcall(function() return c.r end)
    return ok and r ~= nil
end

-- A colour as the gray it is on a black and white screen
local function toGray(c)
    return Blitbuffer.Color8(math.floor(0.299 * c.r + 0.587 * c.g + 0.114 * c.b + 0.5))
end

function Common.rect(bb, x, y, w, h, color, setter)
    if setter == nil and isRGB(color) then
        color = remapTone(color)
        -- color rendering off (or a black and white screen): the same, in gray
        if not (Screen.isColorEnabled and Screen:isColorEnabled()) then
            return bb:paintRect(x, y, w, h, toGray(color))
        end
        return Blitbuffer.paintRectColor(bb, x, y, w, h, color)
    end
    return bb:paintRect(x, y, w, h, color, setter)
end

-- (kept on the Blitbuffer table so it is the same function for every file)
function Blitbuffer.paintRectColor(bb, x, y, w, h, color)
    if w <= 0 or h <= 0 then return end
    return bb:paintRect(x, y, w, h, color, slowSetter)
end

function Common.roundedRect(bb, x, y, w, h, color, radius)
    radius = radius or 0
    if isRGB(color) then color = remapTone(color) end
    if isRGB(color) and not (Screen.isColorEnabled and Screen:isColorEnabled()) then
        color = toGray(color)
    end
    if isRGB(color) and radius > 0 then
        local r = math.min(radius, math.floor(math.min(w, h) / 2))
        for i = 0, r - 1 do
            local d = r - i - 0.5
            local inset = r - math.floor(math.sqrt(math.max(0, r * r - d * d)) + 0.5)
            Common.rect(bb, x + inset, y + i, w - 2 * inset, 1, color)
            Common.rect(bb, x + inset, y + h - 1 - i, w - 2 * inset, 1, color)
        end
        if h - 2 * r > 0 then Common.rect(bb, x, y + r, w, h - 2 * r, color) end
        return
    end
    if bb.paintRoundedRect and radius > 0 then
        return bb:paintRoundedRect(x, y, w, h, color, radius)
    end
    return bb:paintRect(x, y, w, h, color)
end

local function hexRGB(h)
    return math.floor(h / 65536) % 256, math.floor(h / 256) % 256, h % 256
end

-- Colour to paint so that r, g, b is what is shown on the screen
local function shownColor(r, g, b)
    -- Night mode: nothing to do, the buffer shows the negative of what is painted (as with the text)
    return Blitbuffer.ColorRGB32(r, g, b, 0xFF)
end
Common.shownColor = shownColor

-- Colour of a tone between the slowest (t = 0) and the fastest (t = 1), in the hue of the setting
local function toneRGB(t)
    local a, b = UI_TONES.tone0, UI_TONES.tone1
    return hsv(uiHue(), a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t)
end

local FONT_CAPTION = 13

function Common.getFace(size)
    -- every view asks for its fonts when it is built, before its first paint: the shared colours (borders, text) are
    -- brought up to date here with the colour rendering and the night mode of that moment
    colorOn()
    return Font:getFace("cfont", size)
end
local getFace = Common.getFace

local SPACE = {
    xs = Screen:scaleBySize(2),
    s  = Screen:scaleBySize(4),
    m  = Screen:scaleBySize(6),
    l  = Screen:scaleBySize(8),
    xl = Screen:scaleBySize(10),
}
Common.SPACE = SPACE

-- Distance from the top of a TextWidget to the middle of its digits, as they are drawn (not of its line box, whose
-- room above and below the digits changes with the font). To center a number in a box of height h at y:
--     top = y + math.floor(h / 2 - Common.digitsMiddle(widget) + 0.5)
function Common.digitsMiddle(widget)
    local ok, middle = pcall(function()
        -- the glyph of "0": t is how far it rises above the baseline, its bitmap how tall it is
        local glyph = require("ui/rendertext"):getGlyph(widget.face, string.byte("0"), widget.bold)
        return widget:getBaseline() - glyph.t + glyph.bb:getHeight() / 2
    end)
    if ok and middle then return middle end
    return widget:getSize().h / 2
end

-- ── Formats ──────────────────────────────────────────────────────────────────

-- "1h 8m" / "25m"
function Common.shortHM(seconds)
    seconds = math.max(0, math.floor(tonumber(seconds) or 0))
    local h, m = math.floor(seconds / 3600), math.floor((seconds % 3600) / 60)
    if h > 0 then return string.format("%dh %dm", h, m) end
    return string.format("%dm", m)
end

-- Hours with one decimal below 10, rounded above (keeps chart labels short)
function Common.formatHours(h)
    if h >= 10 then
        return string.format("%d", math.floor(h + 0.5))
    elseif h == math.floor(h) then
        return string.format("%d", h)
    end
    return string.format("%.1f", h)
end

-- Rounds a value up to a "nice" axis maximum (1, 2, 5 times a power of ten)
function Common.niceCeil(v)
    if v <= 0 then return 1 end
    local exp = 10 ^ math.floor(math.log(v) / math.log(10))
    local f = v / exp
    local nice = (f <= 1 and 1) or (f <= 2 and 2) or (f <= 5 and 5) or 10
    return nice * exp
end

-- ── Day squares of the calendars ─────────────────────────────────────────────

-- A day still to come: only an outline
function Common.paintFutureCell(bb, x, y, size, radius)
    Common.roundedRect(bb, x, y, size, size, COLOR_TRACK, radius)
    Common.roundedRect(bb, x + Size.border.thin, y + Size.border.thin, size - 2 * Size.border.thin,
        size - 2 * Size.border.thin, Blitbuffer.COLOR_WHITE, math.max(0, radius - Size.border.thin))
end

-- Today: a ring around the color of the day
function Common.paintRingedCell(bb, x, y, size, radius, ring, ring_color, fill)
    Common.roundedRect(bb, x, y, size, size, ring_color, radius)
    Common.roundedRect(bb, x + ring, y + ring, size - 2 * ring, size - 2 * ring, fill, math.max(0, radius - ring))
end

-- ── One day ──────────────────────────────────────────────────────────────────

local SESSION_GAP = 120   -- seconds: readings closer than this are one session

-- Figures of the day [day_start, day_end) from rows { book, title, start, duration, device (optional) }, oldest first.
-- Each of the hour_segments is { from, to, device, rank of the book (nil when there is only one book) }. Returns
--   { total, first, last, books = { {id, rank, title, seconds}... }, hours = { [1..24] = { [rank] = seconds } },
--     hour_segments, best_hour, best_secs, longest, longest_start, day_start }
-- (times in seconds from midnight), or nil when nothing was read that day.
function Common.summarizeDay(rows, day_start, day_end)
    -- sessions clipped to the day, and the time of each book
    local periods, by_book = {}, {}
    for _i, r in ipairs(rows) do
        local s = math.max(r.start, day_start) - day_start
        local f = math.min(r.start + r.duration, day_end) - day_start
        if f > s then
            periods[#periods + 1] = { book = r.book, s = s, f = f, device = r.device }
            local b = by_book[r.book]
            if not b then
                b = { id = r.book, title = r.title, seconds = 0 }
                by_book[r.book] = b
            end
            b.seconds = b.seconds + (f - s)
        end
    end
    if #periods == 0 then return nil end
    -- books ranked by time (1 = the longest)
    local books = {}
    for _id, b in pairs(by_book) do books[#books + 1] = b end
    table.sort(books, function(a, b)
        if a.seconds ~= b.seconds then return a.seconds > b.seconds end
        return a.id < b.id
    end)
    local rank_of, total = {}, 0
    for i, b in ipairs(books) do
        b.rank = i
        rank_of[b.id] = i
        total = total + b.seconds
    end

    -- minutes per hour and book, first and last moment, longest session
    local out = { total = total, books = books, hours = {} }
    for h = 1, 24 do out.hours[h] = {} end
    local hour_total = {}
    local cur_s, cur_f
    out.longest, out.longest_start = 0, 0
    for _i, p in ipairs(periods) do
        if not out.first or p.s < out.first then out.first = p.s end
        if not out.last or p.f > out.last then out.last = p.f end
        local rank = rank_of[p.book]
        for h = math.floor(p.s / 3600), math.floor((p.f - 1) / 3600) do
            if h >= 0 and h < 24 then
                local sec = math.min(p.f, (h + 1) * 3600) - math.max(p.s, h * 3600)
                if sec > 0 then
                    out.hours[h + 1][rank] = (out.hours[h + 1][rank] or 0) + sec
                    hour_total[h] = (hour_total[h] or 0) + sec
                end
            end
        end
        -- readings less than SESSION_GAP apart count as one session
        if cur_f and p.s - cur_f <= SESSION_GAP then
            cur_f = math.max(cur_f, p.f)
        else
            cur_s, cur_f = p.s, p.f
        end
        if cur_f - cur_s > out.longest then
            out.longest, out.longest_start = cur_f - cur_s, cur_s
        end
    end
    out.best_hour, out.best_secs = 0, 0
    for h, sec in pairs(hour_total) do
        if sec > out.best_secs then out.best_hour, out.best_secs = h, sec end
    end
    out.day_start = day_start

    -- the stretches read inside each hour (seconds from the start of the hour), readings of one book and device that touch merged
    out.hour_segments = {}
    for h = 1, 24 do out.hour_segments[h] = {} end
    for _i, p in ipairs(periods) do
        for h = math.floor(p.s / 3600), math.floor((p.f - 1) / 3600) do
            if h >= 0 and h < 24 then
                local a = math.max(p.s, h * 3600) - h * 3600
                local b = math.min(p.f, (h + 1) * 3600) - h * 3600
                if b > a then
                    local list = out.hour_segments[h + 1]
                    list[#list + 1] = { a, b, p.device, #books > 1 and rank_of[p.book] or nil }
                end
            end
        end
    end
    for h = 1, 24 do
        local list = out.hour_segments[h]
        table.sort(list, function(x, y) return x[1] < y[1] end)
        local merged = {}
        for _i, seg in ipairs(list) do
            local last = merged[#merged]
            if last and last[3] == seg[3] and last[4] == seg[4] and seg[1] <= last[2] + SESSION_GAP / 4 then
                last[2] = math.max(last[2], seg[2])
            else
                merged[#merged + 1] = { seg[1], seg[2], seg[3], seg[4] }
            end
        end
        out.hour_segments[h] = merged
    end
    return out
end

-- ── Charts of a day ──────────────────────────────────────────────────────────

local RANK_COLORS = { "red", "orange", "yellow", "green", "olive", "cyan", "blue", "purple" }

-- Look of the book with the given rank. Colour screens: one colour per rank.
-- Black and white: solid dark with white text, or white with a thick black
-- outline, alternating. The rank number is always drawn, so books can be told
-- apart without colour. Returns text colour, fill colour and border width.
function Common.rankStyle(rank)
    if Screen.isColorEnabled and Screen:isColorEnabled() then
        -- one colour per book: the hue of the setting, moved a bit for each rank so they can be told apart
        local offsets = { 0, 40, -40, 80, -80, 120, -120, 160 }
        local r, g, b = Common.hsv(Common.uiHue() + offsets[(rank - 1) % #offsets + 1], 0.55, 0.88)
        return Blitbuffer.COLOR_BLACK, Blitbuffer.ColorRGB32(r, g, b, 0xFF), Size.border.thin
    end
    if rank % 2 == 1 then
        return Blitbuffer.COLOR_WHITE, Blitbuffer.Color8(48), Size.border.thin
    end
    return Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_WHITE, Screen:scaleBySize(2)
end

-- Stacked bar chart of the day: one bar per hour, as tall as the minutes read
-- in it, split in a segment per book (bottom: book 1).
local TodayChart = Widget:extend{
    width = 0,
    height = 0,
    hours = nil,        -- hours[1..24] = { [rank] = seconds }
    ranks = nil,        -- ranks to stack, in order
    current = nil,      -- index (1..24) of the current hour
    font_size = FONT_CAPTION,
}

function TodayChart:init()
    self.dimen = Geom:new{ w = self.width, h = self.height }
    local face = getFace(self.font_size)
    self.totals = {}
    local max_total = 0
    for h = 1, 24 do
        local t = 0
        for _r, sec in pairs(self.hours[h]) do t = t + sec end
        self.totals[h] = t
        if t > max_total then max_total = t end
    end
    local max_min = max_total / 60
    -- axis maximum in minutes: 15, 30, 60, or a multiple of 60
    self.y_max = (max_min <= 15 and 15) or (max_min <= 30 and 30) or (math.ceil(max_min / 60) * 60)

    self.value_widgets, self.hour_widgets, self.tick_widgets = {}, {}, {}
    for h = 1, 24 do
        if self.totals[h] >= 30 then
            self.value_widgets[h] = TextWidget:new{
                text = tostring(math.floor(self.totals[h] / 60 + 0.5)), face = face, fgcolor = COLOR_TEXT,
            }
        end
        if (h - 1) % 3 == 0 or h == self.current then
            self.hour_widgets[h] = TextWidget:new{
                text = string.format("%02d", h - 1), face = face,
                bold = (h == self.current),
                fgcolor = (h == self.current) and COLOR_TEXT or COLOR_MUTED,
            }
        end
    end
    for i = 0, 2 do
        self.tick_widgets[i + 1] = TextWidget:new{
            text = string.format("%d", self.y_max * i / 2), face = face, fgcolor = COLOR_MUTED,
        }
    end
    self.text_h = self.tick_widgets[1]:getSize().h
    self.axis_w = self.tick_widgets[3]:getSize().w + SPACE.l
end

function TodayChart:getSize()
    return self.dimen
end

function TodayChart:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    local top_pad = self.text_h + SPACE.s                      -- room for the value labels
    local plot_top = y + top_pad
    local plot_h = self.height - top_pad - self.text_h - SPACE.l
    local plot_x = x + self.axis_w
    local plot_w = self.width - self.axis_w
    local base = plot_top + plot_h
    local slot = plot_w / 24
    local bar_w = math.max(2, math.floor(slot * 0.74))

    -- grid: 0, half and full scale, with their labels
    for i = 0, 2 do
        local gy = base - math.floor(plot_h * i / 2)
        Common.rect(bb, plot_x, gy, plot_w, Size.line.thin, i == 0 and COLOR_BAR or COLOR_TRACK)
        local tw = self.tick_widgets[i + 1]
        local ts = tw:getSize()
        tw:paintTo(bb, plot_x - SPACE.l - ts.w, gy - math.floor(ts.h / 2))
    end

    for h = 1, 24 do
        local cx = plot_x + math.floor((h - 0.5) * slot)
        local bx = cx - math.floor(bar_w / 2)
        if h == self.current then
            -- soft column behind the current hour
            Common.rect(bb, plot_x + math.floor((h - 1) * slot), plot_top - SPACE.s,
                math.ceil(slot), plot_h + SPACE.s, COLOR_SOFT)
        end
        local cursor = base
        for _i, rank in ipairs(self.ranks) do
            local sec = self.hours[h][rank]
            if sec and sec > 0 then
                local sh = math.max(2, math.floor(plot_h * (sec / 60) / self.y_max + 0.5))
                local _fg, fill, border = Common.rankStyle(rank)
                local sy = cursor - sh
                local b = math.min(border, math.floor(bar_w / 2), math.floor(sh / 2))
                Common.rect(bb, bx, sy, bar_w, sh, Blitbuffer.COLOR_BLACK)
                if b > 0 and sh - 2 * b > 0 then
                    Common.rect(bb, bx + b, sy + b, bar_w - 2 * b, sh - 2 * b, fill)
                end
                cursor = sy
            end
        end
        local vw = self.value_widgets[h]
        if vw and cursor < base then
            local vs = vw:getSize()
            vw:paintTo(bb, cx - math.floor(vs.w / 2), cursor - vs.h - SPACE.xs)
        end
        local hw = self.hour_widgets[h]
        if hw then
            local hs = hw:getSize()
            hw:paintTo(bb, cx - math.floor(hs.w / 2), base + SPACE.l)
        end
    end
end

function TodayChart:free()
    for _i, list in ipairs({ self.value_widgets, self.hour_widgets, self.tick_widgets }) do
        for _k, w in pairs(list) do w:free() end
    end
end

Common.TodayChart = TodayChart

-- An hour with less reading than this is not listed
local HOURS_MIN_LISTED_SECONDS = 30
local FONT_DEVICE = 11  -- device name on the stretches

-- Look of the bars of the hours chart: green on a color screen, dark gray on black and white
function Common.hoursFill()
    if Screen.isColorEnabled and Screen:isColorEnabled() then
        local r, g, b = Common.hsv(Common.uiHue(), 0.65, 0.78)
        return Blitbuffer.ColorRGB32(r, g, b, 0xFF)
    end
    return Blitbuffer.Color8(90)
end

-- The hourly chart of the Today view turned on its side: one row per hour with reading (the hours without it are
-- skipped), a bar as long as the time read in that hour over ALL the sessions, a light grid with its axis in hours
-- on top, the hour on the left and the time on the right. The current hour has a soft band behind it.
local HoursBarsChart = Widget:extend{
    width = 0,
    hours = nil,       -- hours[1..24] = seconds
    current = nil,     -- hour (1..24) to highlight
    minutes = false,   -- true: the axis is in minutes (one day); false: in hours (all the reading)
    segments = nil,    -- segments[1..24] = { { from, to, device, book rank }, ... } seconds inside the hour: draws each stretch read
    device_label = nil, -- function(device) -> { full, short, code }: names each stretch: book number and device
    max_h = nil,       -- the rows get thinner so the chart fits in this height (nil: no limit)
    font_size = FONT_CAPTION,
}

function HoursBarsChart:init()
    local face = getFace(self.font_size)
    self.rows = {}
    local max_secs = 0
    for h = 1, 24 do
        local v = self.hours[h]
        if v >= HOURS_MIN_LISTED_SECONDS then
            self.rows[#self.rows + 1] = { hour = h, secs = v }
            if v > max_secs then max_secs = v end
        end
    end
    if #self.rows == 0 then  -- very little reading: list every hour that has some
        for h = 1, 24 do
            local v = self.hours[h]
            if v > 0 then
                self.rows[#self.rows + 1] = { hour = h, secs = v }
                if v > max_secs then max_secs = v end
            end
        end
    end
    self.max_secs = max_secs
    if self.segments then
        self.y_max = 60  -- the bar is the hour itself, in minutes
    elseif self.minutes then
        -- axis maximum in minutes: 15, 30, 60, or a multiple of 60 (as the chart of the Today view)
        local max_min = max_secs / 60
        self.y_max = (max_min <= 15 and 15) or (max_min <= 30 and 30) or (math.ceil(max_min / 60) * 60)
    else
        self.y_max = Common.niceCeil(max_secs / 3600)  -- axis maximum in hours
    end
    self.unit_secs = self.minutes and 60 or 3600

    local peak
    for _i, row in ipairs(self.rows) do
        if row.secs == max_secs then peak = row.hour end
        row.label_widget = TextWidget:new{
            text = string.format("%02d", row.hour - 1), face = face,
            bold = (row.hour == self.current or row.hour == peak),
            fgcolor = (row.hour == self.current) and COLOR_TEXT or COLOR_MUTED,
        }
        row.value_widget = TextWidget:new{ text = Common.shortHM(row.secs), face = face, fgcolor = COLOR_TEXT }
    end
    self.peak = peak
    self.tick_widgets = {}
    for i = 0, 2 do
        self.tick_widgets[i + 1] = TextWidget:new{
            text = self.minutes and string.format("%d", self.y_max * i / 2) or Common.formatHours(self.y_max * i / 2),
            face = face, fgcolor = COLOR_MUTED,
        }
    end

    self.label_w, self.value_w = 0, 0
    for _i, row in ipairs(self.rows) do
        self.label_w = math.max(self.label_w, row.label_widget:getSize().w)
        self.value_w = math.max(self.value_w, row.value_widget:getSize().w)
    end
    self.label_w = self.label_w + SPACE.l
    self.value_w = self.value_w + SPACE.l
    self.text_h = self.tick_widgets[1]:getSize().h
    self.head_h = self.text_h + SPACE.s
    self.row_h = math.max(Screen:scaleBySize(26), self.text_h + SPACE.m)
    if self.max_h then
        local fit = math.floor((self.max_h - self.head_h) / math.max(1, #self.rows))
        self.row_h = math.max(self.text_h + 2, math.min(self.row_h, fit))
    end
    self.fill = Common.hoursFill()
    self:layoutRows()
    self.dimen = Geom:new{ w = self.width, h = self.head_h + self.rows_h + SPACE.s }
end

-- Left edge and width of a stretch, from the start of the plot
local function segmentSpan(seg, plot_w)
    local sx = math.floor(plot_w * seg[1] / 3600)
    local sw = math.max(3, math.floor(plot_w * (seg[2] - seg[1]) / 3600 + 0.5))
    return sx, math.min(sw, plot_w - sx)
end

-- Height of every row, and where the names (book number and device) go: inside the stretch when the full or the short name fits,
-- otherwise above it (that row gets taller). Names above never overlap: a repeated one is left out.
function HoursBarsChart:layoutRows()
    local plot_w = self.width - self.label_w - self.value_w
    local bar_h = math.floor(self.row_h * 0.62)
    local margin = math.floor((self.row_h - bar_h) / 2)
    local face = getFace(FONT_DEVICE)
    -- black (as shown) on the green of a color screen, white on the dark gray
    local inside_color = (Screen.isColorEnabled and Screen:isColorEnabled())
        and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_WHITE
    local function widget(text, color)
        return TextWidget:new{ text = text, face = face, fgcolor = color, padding = 0 }
    end

    local seen, devices, last_device = {}, 0, nil
    for _i, row in ipairs(self.rows) do
        for _k, seg in ipairs(self.segments and self.segments[row.hour] or {}) do
            if seg[3] and not seen[seg[3]] then seen[seg[3]], devices = true, devices + 1 end
        end
    end

    self.rows_h = 0
    for _i, row in ipairs(self.rows) do
        row.names = {}
        local above_h, free_x, last_above = 0, 0, nil
        local segments = self.device_label and self.segments and self.segments[row.hour] or {}
        for _k, seg in ipairs(segments) do
            if seg[3] or seg[4] then
                -- the device is named only when it changes (never when the whole day was read on one)
                local names = devices > 1 and seg[3] and seg[3] ~= last_device and self.device_label(seg[3])
                last_device = seg[3] or last_device
                if seg[4] then
                    local n = tostring(seg[4])
                    names = names and { n .. " \xC2\xB7 " .. names[1], n .. " \xC2\xB7 " .. names[2],
                        n .. "\xC2\xB7" .. names[3] } or { n, n, n }
                end
                local key = names and names[3]  -- same book and device
                local sx, sw = segmentSpan(seg, plot_w)
                local placed
                for _n, text in ipairs(names and { names[1], names[2] } or {}) do
                    local w = widget(text, inside_color)
                    local size = w:getSize()
                    if size.w + 2 * SPACE.s <= sw and size.h <= bar_h then
                        placed = { widget = w, x = sx + math.floor((sw - size.w) / 2), inside = true }
                        break
                    end
                    w:free()
                end
                if names and not placed then
                    for _n, text in ipairs({ names[2], names[3] }) do
                        local w = widget(text, COLOR_TEXT)
                        local size = w:getSize()
                        local x = math.max(free_x, math.min(sx, plot_w - size.w))
                        -- it must stay over its own stretch and inside the plot
                        if x <= sx + sw and x + size.w <= plot_w then
                            placed = { widget = w, x = x }
                            free_x = x + size.w + SPACE.s
                            above_h = math.max(above_h, size.h)
                            last_above = key
                            break
                        end
                        w:free()
                    end
                    -- no room next to the previous name: fine if it says the same
                    if not placed and last_above ~= key then
                        local w = widget(names[3], COLOR_TEXT)
                        local size = w:getSize()
                        placed = { widget = w, x = math.min(free_x, plot_w - size.w) }
                        above_h = math.max(above_h, size.h)
                        last_above = key
                    end
                end
                if placed then row.names[#row.names + 1] = placed end
            end
        end
        row.extra = math.max(0, above_h - margin)  -- more height for the names above
        row.top = self.rows_h
        self.rows_h = self.rows_h + self.row_h + row.extra
    end
end

function HoursBarsChart:getSize()
    return self.dimen
end

function HoursBarsChart:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    local plot_x = x + self.label_w
    local plot_w = self.width - self.label_w - self.value_w
    local top = y + self.head_h
    local rows_h = self.rows_h

    -- soft band behind the current hour
    for _i, row in ipairs(self.rows) do
        if row.hour == self.current then
            Common.rect(bb, x, top + row.top, self.width, self.row_h + row.extra, COLOR_SOFT)
        end
    end

    -- grid: 0, half and full scale, with the axis on top
    for i = 0, 2 do
        local gx = plot_x + math.floor(plot_w * i / 2)
        Common.rect(bb, gx, top, Size.line.thin, rows_h, i == 0 and COLOR_BAR or COLOR_TRACK)
        local tw = self.tick_widgets[i + 1]
        local ts = tw:getSize()
        local tx = gx - math.floor(ts.w / 2)
        tx = math.max(x, math.min(tx, x + self.width - ts.w))
        tw:paintTo(bb, tx, y)
    end

    local bar_h = math.floor(self.row_h * 0.62)
    local border = Size.border.thin
    for _i, row in ipairs(self.rows) do
        local ry = top + row.top + row.extra  -- the bar's part of the row, under the names above
        local by = ry + math.floor((self.row_h - bar_h) / 2)
        if self.segments then
            -- the hour as a light track, with each stretch read where it happened inside the hour
            Common.rect(bb, plot_x, by, plot_w, bar_h, COLOR_TRACK)
            for _k, seg in ipairs(self.segments[row.hour] or {}) do
                local sx, sw = segmentSpan(seg, plot_w)
                sx = plot_x + sx
                Common.rect(bb, sx, by, sw, bar_h, Blitbuffer.COLOR_BLACK)
                if sw - 2 * border > 0 and bar_h - 2 * border > 0 then
                    Common.rect(bb, sx + border, by + border, sw - 2 * border, bar_h - 2 * border, self.fill)
                end
            end
        else
            local bw = math.max(3, math.floor(plot_w * (row.secs / self.unit_secs) / self.y_max + 0.5))
            Common.rect(bb, plot_x, by, bw, bar_h, Blitbuffer.COLOR_BLACK)
            if bw - border > 0 and bar_h - 2 * border > 0 then
                Common.rect(bb, plot_x, by + border, bw - border, bar_h - 2 * border, self.fill)
            end
        end
        for _k, name in ipairs(row.names) do
            local size = name.widget:getSize()
            local ny = name.inside and (by + math.floor((bar_h - size.h) / 2)) or (by - size.h)
            name.widget:paintTo(bb, plot_x + name.x, ny)
        end
        local ls, vs = row.label_widget:getSize(), row.value_widget:getSize()
        row.label_widget:paintTo(bb, x + self.label_w - SPACE.l - ls.w, ry + math.floor((self.row_h - ls.h) / 2))
        row.value_widget:paintTo(bb, x + self.width - vs.w, ry + math.floor((self.row_h - vs.h) / 2))
    end
end

function HoursBarsChart:free()
    for _i, row in ipairs(self.rows) do
        row.label_widget:free()
        row.value_widget:free()
        for _k, name in ipairs(row.names) do name.widget:free() end
    end
    for _k, w in ipairs(self.tick_widgets) do w:free() end
end

Common.HoursBarsChart = HoursBarsChart

-- ── Session maps (library_session_map.lua and session_book_map.lua) ─────────

-- A one finger swipe that starts in this bottom part of the screen turns the screens, like two fingers do
local BOTTOM_SWIPE_RATIO = 1 / 12
local NOTE_GAP = Size.padding.small
local DAY_PARTS = {
    { "night", 0, 5, "at night" }, { "morning", 6, 11, "in the morning" },
    { "afternoon", 12, 17, "in the afternoon" }, { "evening", 18, 23, "in the evening" },
}

function Common.paintText(bb, str, face, x, y, max_width)
    local w = TextWidget:new{ text = str, face = face, padding = 0, max_width = max_width }
    w:paintTo(bb, x, y)
    local width = w:getWidth()
    w:free()
    return width
end

function Common.textWidth(str, face)
    local w = TextWidget:new{ text = str, face = face, padding = 0 }
    local width = w:getWidth()
    w:free()
    return width
end

function Common.shortDuration(secs)
    secs = tonumber(secs) or 0
    local h = math.floor(secs / 3600)
    local m = math.floor((secs % 3600) / 60)
    if h > 0 then
        return string.format("%dh%02d", h, m)
    end
    return string.format("%d min", m)
end

function Common.longDuration(secs)
    secs = tonumber(secs) or 0
    local h = math.floor(secs / 3600)
    local m = math.floor((secs % 3600) / 60)
    if h > 0 then
        return string.format("%d h %02d min", h, m)
    end
    return string.format("%d min", m)
end

function Common.buildNotes(notes, width)
    local faces = {
        head = Font:getFace("smallinfofont", 15),
        line = Font:getFace("smallinfofont", 13),
        muted = Font:getFace("smallinfofont", 12),
    }
    local bullet = Screen:scaleBySize(5)
    local indent = bullet + Size.padding.default
    local items, h = {}, Size.padding.default + Size.line.thin + Size.padding.default
    for _, n in ipairs(notes) do
        local kind = n[1]
        local ind = kind == "line" and indent or 0
        local tb = TextBoxWidget:new{
            text = n[2],
            face = faces[kind],
            bold = kind == "head",
            fgcolor = kind == "muted" and Blitbuffer.COLOR_DARK_GRAY or Blitbuffer.COLOR_BLACK,
            width = width - ind,
        }
        local th = tb:getSize().h
        table.insert(items, { tb = tb, kind = kind, indent = ind, h = th,
                              line_h = TextWidget.getTextHeight("0", faces[kind]) })
        h = h + th + NOTE_GAP
        if kind == "head" then h = h + Size.padding.small end
    end
    return { items = items, h = h, bullet = bullet }
end

function Common.paintNotes(bb, block, x, y, width)
    Common.rect(bb, x, y + Size.padding.default, width, Size.line.thin, Blitbuffer.COLOR_LIGHT_GRAY)
    local ty = y + Size.padding.default + Size.line.thin + Size.padding.default
    for _, it in ipairs(block.items) do
        if it.kind == "line" then
            local b = block.bullet
            Common.rect(bb, x + 1, ty + math.floor((it.line_h - b) / 2), b, b, Blitbuffer.COLOR_DARK_GRAY)
        end
        it.tb:paintTo(bb, x + it.indent, ty)
        it.tb:free()
        ty = ty + it.h + NOTE_GAP
        if it.kind == "head" then ty = ty + Size.padding.small end
    end
end

function Common.sessionSpeed(s)
    if s.words and s.read_secs and s.read_secs > 0 and s.words > 0 then
        return s.words * 60 / s.read_secs, s.read_secs
    end
    if s.wpm and s.wpm > 0 and s.duration and s.duration > 0 then
        return s.wpm, s.duration
    end
end

function Common.weightedQuantile(list, q)
    if #list == 0 then return nil end
    local sorted = {}
    for i, e in ipairs(list) do sorted[i] = e end
    table.sort(sorted, function(a, b) return a[1] < b[1] end)
    local total = 0
    for _, e in ipairs(sorted) do total = total + e[2] end
    local acc = 0
    for _, e in ipairs(sorted) do
        acc = acc + e[2]
        if acc >= q * total then return e[1] end
    end
    return sorted[#sorted][1]
end

function Common.weightedSlope(list)
    local n = #list
    if n < 4 then return nil end
    local sw, sx, sy = 0, 0, 0
    for _, e in ipairs(list) do sw = sw + e[3]; sx = sx + e[1] * e[3]; sy = sy + e[2] * e[3] end
    local mx, my = sx / sw, sy / sw
    local sxx, sxy = 0, 0
    for _, e in ipairs(list) do
        local w = e[3] * n / sw
        sxx = sxx + w * (e[1] - mx) ^ 2
        sxy = sxy + w * (e[1] - mx) * (e[2] - my)
    end
    if sxx <= 0 then return nil end
    local b = sxy / sxx
    local rss = 0
    for _, e in ipairs(list) do
        local w = e[3] * n / sw
        rss = rss + w * (e[2] - my - b * (e[1] - mx)) ^ 2
    end
    return b, math.sqrt(rss / (n - 2) / sxx)
end

function Common.compareSpeed(a, b)
    if not b or b <= 0 then return "" end
    local d = (a - b) / b * 100
    if math.abs(d) < 2 then return "about the same as" end
    return string.format("%d%% %s than", math.floor(math.abs(d) + 0.5), d > 0 and "faster" or "slower")
end

function Common.newAcc()
    return { secs = 0, words = 0, read_secs = 0, wpm_dur = 0, dur = 0, pages = 0, sessions = 0 }
end

function Common.accAdd(acc, s, fraction)
    fraction = fraction or 1
    acc.secs = acc.secs + s.duration * fraction
    if s.words and s.read_secs and s.read_secs > 0 then
        acc.words = acc.words + s.words * fraction
        acc.read_secs = acc.read_secs + s.read_secs * fraction
    end
    if s.wpm > 0 then
        acc.wpm_dur = acc.wpm_dur + s.wpm * s.duration * fraction
        acc.dur = acc.dur + s.duration * fraction
    end
end

function Common.accWpm(acc)
    if acc.read_secs > 0 and acc.words > 0 then
        return math.floor(acc.words / (acc.read_secs / 60))
    elseif acc.dur > 0 then
        return math.floor(acc.wpm_dur / acc.dur)
    end
    return 0
end

function Common.midnight(ts)
    local t = os.date("*t", ts)
    return os.time{ year = t.year, month = t.month, day = t.day, hour = 0 }
end

function Common.dayIndex(from_midnight, ts)
    return math.floor((Common.midnight(ts) - from_midnight) / 86400 + 0.5)
end

function Common.dashedLine(bb, x1, y1, x2, y2, thickness, color)
    local len = math.max(math.abs(x2 - x1), math.abs(y2 - y1))
    local dash, gap = Screen:scaleBySize(8), Screen:scaleBySize(5)
    local pos = 0
    while pos <= len do
        if pos % (dash + gap) < dash then
            local t = len > 0 and pos / len or 0
            Common.rect(bb, math.floor(x1 + (x2 - x1) * t), math.floor(y1 + (y2 - y1) * t), thickness, thickness, color)
        end
        pos = pos + 1
    end
end

function Common.toneColor(v, lo, hi)
    local t = 1
    if hi > lo then t = (v - lo) / (hi - lo) end
    t = math.max(0, math.min(1, t))
    if colorOn() then
        return shownColor(toneRGB(t))
    end
    return Blitbuffer.Color8(math.floor(0xC8 * (1 - t)))
end

-- Green stand-in for a gray of the data bars/dots on a color screen (same darkness order); the gray itself otherwise
local INK_TONE = { black = 1, dark = 0.8, gray = 0.5, gray5 = 0.35, light = 0.2 }
function Common.ink(kind)
    if colorOn() then return Common.toneColor(INK_TONE[kind], 0, 1) end
    return ({ black = Blitbuffer.COLOR_BLACK, dark = Blitbuffer.COLOR_DARK_GRAY, gray = Blitbuffer.COLOR_GRAY,
              gray5 = Blitbuffer.COLOR_GRAY_5, light = Blitbuffer.COLOR_LIGHT_GRAY })[kind]
end

-- Words of the notes under the charts: at night the tones are negatives, so what is darker by day is lighter
function Common.dk() return Screen.night_mode and "light" or "dark" end

function Common.bottomSwipeDir(ges)
    local limit = math.floor(Screen:getHeight() * (1 - BOTTOM_SWIPE_RATIO))
    if not (ges and ges.pos and ges.pos.y >= limit) then return nil end
    local d = ges.direction or ""
    -- a slightly slanted swipe ("northwest", "southeast"...) counts as left / right
    if d:find("west") then return 1 end
    if d:find("east") then return -1 end
end

function Common.nextIn(list, current)
    for i, v in ipairs(list) do
        if v == current then return list[i % #list + 1] end
    end
    return list[1]
end

function Common.prevIn(list, current)
    for i, v in ipairs(list) do
        if v == current then return list[(i - 2) % #list + 1] end
    end
    return list[1]
end

function Common.scrollRows(self, dir)
    local new = self.first + dir * self.rows_per_screen
    if new > #self.items then new = 1 end -- past the last screen: back to the first one
    if new < 1 then return end
    self.first = new
end

function Common.paintHeader(self, bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    local W = self.width - 2 * self.pad
    local n = #self.tiles
    local tw = W / n
    local ty = y + Size.padding.default
    for i, t in ipairs(self.tiles) do
        local tx = x + self.pad + math.floor((i - 1) * tw)
        local w = math.floor(i * tw) - math.floor((i - 1) * tw)
        local value = TextWidget:new{ text = t[1], face = self.value_face, bold = true, padding = 0, max_width = w }
        value:paintTo(bb, tx + math.floor((w - value:getWidth()) / 2), ty)
        value:free()
        local label = TextWidget:new{ text = t[2], face = self.label_face, padding = 0, max_width = w,
                                      fgcolor = Blitbuffer.COLOR_DARK_GRAY }
        label:paintTo(bb, tx + math.floor((w - label:getWidth()) / 2), ty + self.value_h + Size.padding.small)
        label:free()
        if i > 1 then
            Common.rect(bb, tx, ty + Size.padding.small, Size.line.thin,
                         self.value_h + self.label_h - Size.padding.small, Blitbuffer.COLOR_LIGHT_GRAY)
        end
    end
    -- A rule under the tiles, between the header and the view
    Common.rect(bb, x + self.pad, y + self.height - Size.line.medium - Size.padding.small, W, Size.line.medium,
                 Blitbuffer.COLOR_BLACK)
end

function Common.hoursInit(self, sessions)
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.height }
    self.face = Font:getFace("smallinfofont", 14)
    self.text_h = TextWidget.getTextHeight("0", self.face)
    self.pad = Size.padding.large
    self.hours = {}
    for h = 0, 23 do self.hours[h] = Common.newAcc() end
    -- Each session split by the hours it covers
    for _, s in ipairs(sessions) do
        local t, left = s.start_time, s.duration
        while left > 0 do
            local lt = os.date("*t", t)
            local chunk = math.min(left, 3600 - (lt.min * 60 + lt.sec))
            if chunk <= 0 then chunk = math.min(left, 3600) end
            Common.accAdd(self.hours[lt.hour], s, s.duration > 0 and chunk / s.duration or 1)
            t, left = t + chunk, left - chunk
        end
    end
    self.max_secs, self.min_wpm, self.max_wpm = 0, nil, 0
    self.most, self.fastest, self.slowest = nil, nil, nil
    for h = 0, 23 do
        local acc = self.hours[h]
        acc.wpm = Common.accWpm(acc)
        if acc.secs > self.max_secs then self.max_secs = acc.secs; self.most = h end
        if acc.secs >= 300 and acc.wpm > 0 then -- at least 5 minutes to count for speed
            if acc.wpm > self.max_wpm then self.max_wpm = acc.wpm; self.fastest = h end
            if not self.min_wpm or acc.wpm < self.min_wpm then self.min_wpm = acc.wpm; self.slowest = h end
        end
    end
    self.min_wpm = self.min_wpm or 0
end

function Common.hoursPaint(self, bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    local face, th = self.face, self.text_h
    local cx0 = x + self.pad
    local cw = self.width - 2 * self.pad
    local notes = Common.buildNotes(self:getNotes(), cw)
    local cy0 = y + th
    local ch = self.height - 3 * th - 2 * Size.padding.default - notes.h
    local base = cy0 + ch
    local slot = cw / 24
    local gap = slot >= 6 and Screen:scaleBySize(2) or 0
    for h = 0, 23 do
        local acc = self.hours[h]
        local bx = cx0 + math.floor(h * slot)
        local bw = math.max(1, math.floor((h + 1) * slot) - math.floor(h * slot) - gap)
        if acc.secs > 0 and self.max_secs > 0 then
            local bh = math.max(2, math.floor(acc.secs * ch / self.max_secs))
            Common.rect(bb, bx, base - bh, bw, bh, Common.toneColor(acc.wpm, self.min_wpm, self.max_wpm))
            Common.rect(bb, bx, base - bh, bw, Size.line.thick, Blitbuffer.COLOR_BLACK)
        end
        if h % 3 == 0 then
            local str = tostring(h)
            Common.paintText(bb, str, face, bx + math.floor((bw - Common.textWidth(str, face)) / 2),
                      base + Size.line.thick + Size.padding.small)
        end
    end
    Common.rect(bb, cx0, base, cw, Size.line.thick, Blitbuffer.COLOR_BLACK)
    Common.paintNotes(bb, notes, cx0, base + Size.line.thick + Size.padding.small + th, cw)
end

-- texts = { empty, head (hour, time, share), muted }
function Common.hoursNotes(self, avg, texts)
    local notes = {}
    if not self.most then
        return { { "muted", texts.empty } }
    end
    local total = 0
    for h = 0, 23 do total = total + self.hours[h].secs end
    local most = self.hours[self.most]
    table.insert(notes, { "head", string.format(texts.head, self.most,
        Common.shortDuration(most.secs), math.floor(most.secs / math.max(1, total) * 100 + 0.5)) })
    local parts, best = {}, nil
    for _, dp in ipairs(DAY_PARTS) do
        local acc = Common.newAcc()
        for h = dp[2], dp[3] do
            local a = self.hours[h]
            acc.secs = acc.secs + a.secs
            acc.words = acc.words + a.words
            acc.read_secs = acc.read_secs + a.read_secs
            acc.wpm_dur = acc.wpm_dur + a.wpm_dur
            acc.dur = acc.dur + a.dur
        end
        if acc.secs >= 60 then
            local wpm = Common.accWpm(acc)
            table.insert(parts, string.format("%s %s (%d%%)%s", dp[1], Common.shortDuration(acc.secs),
                math.floor(acc.secs / math.max(1, total) * 100 + 0.5), wpm > 0 and string.format(" at %d wpm", wpm) or ""))
            if acc.secs >= 1200 and wpm > 0 and (not best or wpm > best[2]) then best = { dp[4], wpm } end
        end
    end
    if #parts > 0 then
        local txt = table.concat(parts, " · ")
        table.insert(notes, { "line", txt:sub(1, 1):upper() .. txt:sub(2) .. "." })
    end
    if best and avg > 0 then
        table.insert(notes, { "line", string.format("You are fastest %s: %d wpm, %s your average of %d wpm.",
            best[1], best[2], Common.compareSpeed(best[2], avg), avg) })
    end
    if self.fastest and self.slowest and self.fastest ~= self.slowest then
        local function hourTxt(h, wpm)
            local secs = self.hours[h].secs
            local t = string.format("%d h, %d wpm in %s", h, wpm, Common.shortDuration(secs))
            if secs < 1200 then t = t .. " (too little to trust)" end
            return t
        end
        table.insert(notes, { "line", "Fastest hour: " .. hourTxt(self.fastest, self.max_wpm) ..
            " · slowest: " .. hourTxt(self.slowest, self.min_wpm) .. "." })
    end
    table.insert(notes, { "muted", texts.muted })
    return notes
end

-- Totals of the sessions with each font, the fastest first. pages_of(s) gives the pages of a session; the books are
-- counted when the sessions say their book (id_book). Returns the rows and the highest wpm (at least 1).
function Common.byFont(sessions, pages_of)
    local by_font, order = {}, {}
    for _, s in ipairs(sessions) do
        local name = (s.font_name and s.font_name ~= "") and s.font_name or "—"
        local acc = by_font[name]
        if not acc then
            acc = Common.newAcc()
            acc.name = name
            acc.leg_sum, acc.leg_n = 0, 0
            acc.books = {}
            by_font[name] = acc
            table.insert(order, acc)
        end
        Common.accAdd(acc, s)
        acc.pages = acc.pages + pages_of(s)
        acc.sessions = acc.sessions + 1
        if s.id_book then acc.books[s.id_book] = true end
        if s.legibility then
            acc.leg_sum = acc.leg_sum + s.legibility
            acc.leg_n = acc.leg_n + 1
        end
    end
    local max_wpm = 1
    for _, acc in ipairs(order) do
        acc.wpm = Common.accWpm(acc)
        acc.nb_books = 0
        for _ in pairs(acc.books) do acc.nb_books = acc.nb_books + 1 end
        if acc.wpm > max_wpm then max_wpm = acc.wpm end
    end
    table.sort(order, function(a, b) return a.wpm > b.wpm end)
    return order, max_wpm
end

-- ── Reading heatmap card ─────────────────────────────────────────────────────
-- Shared by library_session_map.lua (long press on its calendar) and top_reading_sessions.lua (long press on the
-- calendar of the month). Open it with Common.showHeatmap(on_month, data).
do
local DataStorage = require("datastorage")
local GestureRange = require("ui/gesturerange")
local InfoMessage = require("ui/widget/infomessage")
local InputContainer = require("ui/widget/container/inputcontainer")
local UIManager = require("ui/uimanager")
local logger = require("logger")

local midnight = Common.midnight
local shortDuration = Common.shortDuration
local textWidth = Common.textWidth
local MONTH_NAMES = { "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" }
local function monthKey(t) return t.year * 12 + (t.month - 1) end

-- Level of a day by the seconds read, and the fill of each level (0 = a day without reading, 4 = almost black):
-- the same in the calendar of the library map and in the card
local function dayLevel(secs)
    if not secs or secs < 60 then return 0 end
    if secs < 15 * 60 then return 1 end
    if secs < 30 * 60 then return 2 end
    if secs < 60 * 60 then return 3 end
    return 4
end
Common.dayLevel = dayLevel
local LEVEL_FILL = { [0] = 0xEE, 0xC8, 0x9B, 0x64, 0x1E }
local LEGEND_LABELS = { "< 15m", "< 30m", "< 1h", "1h +" }
Common.LEVEL_FILL, Common.LEGEND_LABELS = LEVEL_FILL, LEGEND_LABELS

-- Fill of a day square: the gray ramp, or the green one on a color screen (an empty day stays gray)
function Common.levelFill(level)
    if level > 0 and colorOn() then
        local tn = UI_TONES["lvl" .. level]
        return shownColor(hsv(uiHue(), tn[1], tn[2]))
    end
    return Blitbuffer.Color8(LEVEL_FILL[level])
end

-- A rounded square (plain rectangle where the framebuffer has no rounded one)
local function roundedRect(bb, x, y, w, h, color, radius)
    return Common.roundedRect(bb, x, y, w, h, color, radius)
end


-- Text in a color, returns its width
local function paintColored(bb, str, face, x, y, color, bold, max_width)
    local w = TextWidget:new{ text = str, face = face, padding = 0, fgcolor = color, bold = bold,
                              max_width = max_width }
    w:paintTo(bb, x, y)
    local width = w:getWidth()
    w:free()
    return width
end

Common.paintColored = paintColored

-- One grid per year (January 1st to December 31st, newest first), one column per week and one row per weekday
-- (Monday first), the month names on top, days still to come as an outline, the year with its time and days read
-- on its title row. A tap on a month closes it and calls on_month. Two fingers left / right (or a swipe left /
-- right): older / newer years. A tap outside the window, a swipe up or down, a multiswipe or Back closes it.
local HEATMAP_YEARS = 4     -- years shown at a time, newest first
local HEATMAP_MAX_COLS = 54 -- columns of the widest year: every year gets the same square size

local HeatmapCard = InputContainer:extend{
    modal = true,
    data = nil,     -- { day_secs = { [midnight] = seconds }, first_time = start of the first session }
    on_month = nil, -- function(year, month): a tap on a month, with the card already closed
}

function HeatmapCard:init()
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    self.pad = Screen:scaleBySize(18)
    self.width = math.floor(math.min(sw, sh) * 0.94)
    self.inner_w = self.width - 2 * self.pad
    self.title_face = Font:getFace("smallinfofont", 20)
    self.year_face = Font:getFace("smallinfofont", 18)
    self.total_face = Font:getFace("smallinfofont", 13)
    self.label_face = Font:getFace("smallinfofont", 11)
    self.small_face = Font:getFace("smallinfofont", 12)
    self.title_h = TextWidget.getTextHeight("0", self.title_face)
    self.year_h = TextWidget.getTextHeight("0", self.year_face)
    self.label_h = TextWidget.getTextHeight("0", self.label_face)
    self.small_h = TextWidget.getTextHeight("0", self.small_face)
    local now = os.date("*t")
    self.now_year = now.year
    self.first_year = os.date("*t", self.data.first_time).year
    self.newest = self.now_year -- newest year of the page shown
    if Device:isTouchDevice() then
        local full = Geom:new{ x = 0, y = 0, w = sw, h = sh }
        self.ges_events = {
            TapClose = { GestureRange:new{ ges = "tap", range = full } },
            SwipeClose = { GestureRange:new{ ges = "swipe", range = full } },
            MultiSwipeClose = { GestureRange:new{ ges = "multiswipe", range = full } },
            TwoFingerSwipe = { GestureRange:new{ ges = "two_finger_swipe", range = full } },
        }
    end
    if Device:hasKeys() then
        self.key_events = { Close = { { Device.input.group.Back } } }
    end
    self:build()
end

-- One year: its squares (column, row, level, month), the month marks and its totals. Weeks start on Monday.
function HeatmapCard:buildYear(year)
    local data = self.data
    local today = midnight(os.time())
    local start_t = os.time{ year = year, month = 1, day = 1, hour = 12 }
    local end_t = os.time{ year = year, month = 12, day = 31, hour = 12 }
    local offset = (os.date("*t", start_t).wday - 2) % 7 -- Monday = 0
    local info = { year = year, cells = {}, marks = {}, total = 0, active = 0, cols = 1 }
    local index, ts = offset, start_t
    while ts <= end_t do
        local d = os.date("*t", ts)
        local day = midnight(ts)
        local col, row = math.floor(index / 7), index % 7
        local secs = data.day_secs[day] or 0
        local level = dayLevel(secs)
        table.insert(info.cells, { col = col, row = row, level = level, month = d.month, future = day > today })
        if day <= today and level > 0 then
            info.total = info.total + secs
            info.active = info.active + 1
        end
        if d.day == 1 then table.insert(info.marks, { col = col, month = d.month }) end
        info.cols = col + 1
        index = index + 1
        ts = ts + 86400
    end
    return info
end

-- Data and layout of the page of years shown (again after changing page: the number of years changes the height)
function HeatmapCard:build()
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    self.label_w = Screen:scaleBySize(16)
    self.cell = math.max(4, math.min(math.floor((self.inner_w - self.label_w) / HEATMAP_MAX_COLS), Screen:scaleBySize(30)))
    self.gap = self.cell < 12 and 1 or math.max(2, math.floor(self.cell * 0.14))
    self.years = {}
    local oldest = math.max(self.first_year, self.newest - HEATMAP_YEARS + 1)
    local y = self.pad + self.title_h + Size.padding.large
    local head_h = math.max(self.year_h, TextWidget.getTextHeight("0", self.total_face))
    for year = self.newest, oldest, -1 do
        local info = self:buildYear(year)
        info.y = y                                   -- title row of the year (relative to the window)
        info.gy = y + head_h + Size.padding.small + self.label_h + Size.padding.small -- first row of squares
        y = info.gy + 7 * self.cell + Size.padding.large + Size.padding.default
        table.insert(self.years, info)
    end
    self.head_h = head_h
    self.legend_y = y
    self.height = y + self.small_h + self.pad
    self.title = oldest == self.newest and tostring(oldest) or string.format("%d – %d", oldest, self.newest)
    self.dimen = Geom:new{
        x = math.floor((sw - self.width) / 2),
        y = math.max(0, math.floor((sh - self.height) / 2)),
        w = self.width,
        h = self.height,
    }
end

function HeatmapCard:paintTo(bb, x, y)
    local d = self.dimen
    local x0, y0 = d.x, d.y
    local ix, W = x0 + self.pad, self.inner_w
    -- Window: white, thick black border, a light shadow on the right and bottom
    local shadow = Screen:scaleBySize(4)
    Common.rect(bb, x0 + shadow, y0 + shadow, d.w, d.h, Blitbuffer.COLOR_GRAY)
    Common.rect(bb, x0, y0, d.w, d.h, Blitbuffer.COLOR_WHITE)
    bb:paintBorder(x0, y0, d.w, d.h, Size.border.thick, Blitbuffer.COLOR_BLACK)
    paintColored(bb, "Reading heatmap  ·  " .. self.title, self.title_face, ix, y0 + self.pad, COLOR_MUTED, true, W)
    local size = self.cell - self.gap
    local radius = math.floor(size / 4)
    local ring = math.max(2, Screen:scaleBySize(2))
    local today = midnight(os.time())
    local letters = { [1] = "T", [3] = "T", [5] = "S" } -- Tuesday, Thursday and Saturday, as in the reading-stats window
    for _, yr in ipairs(self.years) do
        -- Title row: the year on the left, its time and days read on the right
        local str = tostring(yr.year)
        paintColored(bb, str, self.year_face, ix, y0 + yr.y, yr.year == self.now_year and Blitbuffer.COLOR_BLACK or COLOR_MUTED, true)
        local tot = yr.active > 0 and string.format("%s  ·  %d %s", shortDuration(yr.total), yr.active,
            yr.active == 1 and "day read" or "days read") or "Nothing read"
        local tw = math.min(W - textWidth(str, self.year_face) - Size.padding.large, textWidth(tot, self.total_face))
        paintColored(bb, tot, self.total_face, ix + W - tw, y0 + yr.y + self.head_h - TextWidget.getTextHeight("0", self.total_face),
                     COLOR_MUTED, false, tw)
        -- Month names over the column where each month starts, weekday letters, squares
        local gx = ix + self.label_w
        local ly = y0 + yr.gy - self.label_h - Size.padding.small
        for _, mark in ipairs(yr.marks) do
            paintColored(bb, MONTH_NAMES[mark.month], self.label_face, gx + mark.col * self.cell, ly, COLOR_MUTED)
        end
        for r, letter in pairs(letters) do
            paintColored(bb, letter, self.label_face, ix,
                         y0 + yr.gy + r * self.cell + math.floor((self.cell - self.label_h) / 2), COLOR_MUTED)
        end
        for _, c in ipairs(yr.cells) do
            local cx, cy = gx + c.col * self.cell, y0 + yr.gy + c.row * self.cell
            if c.future then
                Common.paintFutureCell(bb, cx, cy, size, radius)
            else
                roundedRect(bb, cx, cy, size, size, Common.levelFill(c.level), radius)
            end
        end
    end
    -- Legend, aligned to the right: [] < 15m  [] < 30m  [] < 1h  [] 1h +
    local ey = y0 + self.legend_y
    local sq = math.floor(self.small_h * 0.85)
    local item_gap = Size.padding.large + Size.padding.default
    local legend_w = 0
    for i, label in ipairs(LEGEND_LABELS) do
        legend_w = legend_w + sq + Size.padding.small + textWidth(label, self.small_face) + (i > 1 and item_gap or 0)
    end
    local lx = ix + W - legend_w
    for level = 1, 4 do
        roundedRect(bb, lx, ey + math.floor((self.small_h - sq) / 2), sq, sq, Common.levelFill(level),
                    math.floor(sq / 4))
        lx = lx + sq + Size.padding.small
        lx = lx + paintColored(bb, LEGEND_LABELS[level], self.small_face, lx, ey, COLOR_MUTED) + item_gap
    end
end

-- The month (key, see monthKey) under a screen position (on a square or on the month names), or nil. Months still
-- to come and months before the first session give nil.
function HeatmapCard:getMonthAt(p)
    local d = self.dimen
    local gx = d.x + self.pad + self.label_w
    for _, yr in ipairs(self.years) do
        local top = d.y + yr.gy - self.label_h - Size.padding.small -- the row of month names
        local bottom = d.y + yr.gy + 7 * self.cell
        if p.y >= top and p.y < bottom then
            local col = math.floor((p.x - gx) / self.cell)
            if col < 0 or col >= yr.cols then return nil end
            local month
            if p.y < d.y + yr.gy then
                -- on the names: the month whose name starts at or before this column
                for _, mark in ipairs(yr.marks) do
                    if mark.col <= col then month = mark.month end
                end
            else
                local row = math.floor((p.y - d.y - yr.gy) / self.cell)
                for _, c in ipairs(yr.cells) do
                    if c.col == col and c.row == row then month = c.month break end
                end
            end
            if not month then return nil end
            local key = monthKey({ year = yr.year, month = month })
            local now_key = monthKey(os.date("*t", os.time()))
            if key > now_key or key < monthKey(os.date("*t", self.data.first_time)) then return nil end
            return key
        end
    end
end

-- Older (-1) / newer (+1) years
function HeatmapCard:move(step)
    local new = self.newest + step * HEATMAP_YEARS
    if step < 0 and new < self.first_year + HEATMAP_YEARS - 1 and self.newest - HEATMAP_YEARS < self.first_year then
        return true -- nothing older
    end
    if new > self.now_year then return true end
    self.newest = new
    local old = self.dimen
    self:build()
    UIManager:setDirty("all", "ui", old) -- the old window may have been taller
    UIManager:setDirty(self, function() return "ui", self.dimen end)
    return true
end

function HeatmapCard:onTwoFingerSwipe(_, ges)
    local direction = ges and ges.direction
    if direction == "west" then return self:move(-1) end
    if direction == "east" then return self:move(1) end
    return true
end

function HeatmapCard:onSwipeClose(_, ges)
    local direction = ges and ges.direction
    if direction == "west" then return self:move(-1) end
    if direction == "east" then return self:move(1) end
    return self:onClose()
end

function HeatmapCard:onTapClose(_, ges)
    local d, p = self.dimen, ges and ges.pos
    if not p or p.x < d.x or p.x >= d.x + d.w or p.y < d.y or p.y >= d.y + d.h then
        return self:onClose() -- outside the window
    end
    local key = self:getMonthAt(p)
    if key then
        UIManager:close(self)
        self.on_month(math.floor(key / 12), key % 12 + 1) -- back to the calendar, on that month
    end
    return true
end

function HeatmapCard:onShow()
    UIManager:setDirty(self, function() return "ui", self.dimen end)
    return true
end

function HeatmapCard:onClose()
    UIManager:close(self)
    UIManager:setDirty(nil, "ui")
    return true
end
HeatmapCard.onMultiSwipeClose = HeatmapCard.onClose

-- Time read per day of every saved session (split at midnight), and the start of the first one
local function loadDaySecs()
    local data = { day_secs = {} }
    local ok, err = pcall(function()
        local SQ3 = require("lua-ljsqlite3/init")
        local conn = SQ3.open(DataStorage:getSettingsDir() .. "/statistics.sqlite3")
        local stmt = conn:prepare("SELECT start_time, duration FROM wpm_stat_data WHERE duration > 0 ORDER BY start_time;")
        local res, nb = stmt:reset():resultset("i")
        stmt:close()
        conn:close()
        for i = 1, res and nb or 0 do
            local t, left = tonumber(res[1][i]) or 0, tonumber(res[2][i]) or 0
            data.first_time = data.first_time or t
            while left > 0 do
                local day = midnight(t)
                local dt = os.date("*t", day)
                local next_day = os.time{ year = dt.year, month = dt.month, day = dt.day + 1, hour = 0 }
                local chunk = math.min(left, math.max(1, next_day - t))
                data.day_secs[day] = (data.day_secs[day] or 0) + chunk
                t, left = t + chunk, left - chunk
            end
        end
    end)
    if not ok then
        logger.warn("reading heatmap: error reading statistics.sqlite3:", err)
        return nil, "Could not read the statistics database:\n" .. tostring(err)
    end
    if not data.first_time then return nil, "There are no sessions in wpm_stat_data yet." end
    return data
end

-- on_month(year, month): a tap on a month. data: { day_secs, first_time } when the caller already has it.
function Common.showHeatmap(on_month, data)
    local err
    if not data then data, err = loadDaySecs() end
    if not data then
        UIManager:show(InfoMessage:new{ text = err })
        return
    end
    UIManager:show(HeatmapCard:new{ data = data, on_month = on_month })
end
end

return Common
