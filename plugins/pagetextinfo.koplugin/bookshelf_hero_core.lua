-- bookshelf_hero_core.lua
--
-- The part that the sleep screen banner (kobo-style-sleepscreen-banner.lua) and the reading motive /
-- bottom hero (main.lua) have in common when they draw bookshelf's "currently reading" card:
-- get the current book, size the cover, build the card with some regions hidden, find the progress,
-- and draw the "42%  [bar]  2h left" row. Each caller keeps its own look and settings and passes them in.
--
-- Every function requires bookshelf's modules (lib/bookshelf_*) only when it runs, so loading this file
-- never fails when bookshelf is not installed. Callers wrap the calls in pcall.

local Bb = require("ffi/blitbuffer")
local Device = require("device")
local Font = require("ui/font")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local TextWidget = require("ui/widget/textwidget")
local util = require("util")
local Screen = Device.screen

local M = {}

-- The book for the card, with its stats and the device state (clock, battery, wifi...).
--   filepath nil: the book bookshelf shows as "currently reading". The open book is saved first, because the
--                 card reads the progress from disk and bookshelf drops the progress bar of a book with no saved
--                 progress; its caches are cleared too.
--   filepath set: that specific book (e.g. the one being opened or closed). The reader that is open is only
--                 touched when it is showing that same book; another open reader is left alone.
-- Returns book, device_state, rui (the reader, only when it shows this book); or nil when there is no book.
function M.prepareBook(rui, filepath)
    local Repo = require("lib/bookshelf_book_repository")
    local BookshelfWidget = require("lib/bookshelf_widget")

    rui = rui or require("apps/reader/readerui").instance
    if filepath and not (rui and rui.document and rui.document.file == filepath) then
        rui = nil
    end
    local file = filepath or (rui and rui.document and rui.document.file)
    if rui and rui.document then
        pcall(function() rui:saveSettings() end)
    end
    if file then
        if Repo.invalidateProgressCache then pcall(Repo.invalidateProgressCache, file) end
        if Repo.invalidateStatsCache then pcall(Repo.invalidateStatsCache, file) end
    end

    local book = filepath and Repo.buildBook(filepath) or Repo.getCurrent()
    if not book then
        return nil
    end
    -- still nothing on disk: take the live value of the open book, or the one of the book's own sidecar
    if not book.book_pct and rui and rui.doc_settings then
        book.book_pct = rui.doc_settings:readSetting("percent_finished")
    end
    if not book.book_pct and filepath and not rui then
        pcall(function()
            local ds = require("docsettings"):open(filepath)
            book.book_pct = ds and ds:readSetting("percent_finished")
        end)
    end
    if Repo.enrichStats then
        Repo.enrichStats(book)
    end
    -- does not use the widget instance
    return book, BookshelfWidget._buildDeviceState({}), rui
end

-- Same proportions bookshelf uses: 2:3 cover, capped so the text column keeps room.
-- Returns cover_w, cover_h, pad.
function M.coverSize(width, height)
    local Space = require("lib/bookshelf_space")
    local pad = math.min(math.floor(Space.padding.fullscreen * 2 * 0.8),
                         math.floor(Screen:getWidth() * 0.03))
    local cover_h = math.max(1, height)
    local cover_w = math.max(1, math.floor(cover_h / 1.5))
    local max_cover_w = math.max(1, math.floor(width * 0.58))
    if cover_w > max_cover_w then
        cover_w = max_cover_w
        cover_h = math.max(1, math.floor(cover_w * 1.5))
    end
    return cover_w, cover_h, pad
end

-- Builds the card. Which regions are drawn is chosen for this build only: Regions.read() is swapped for a
-- patched copy while the card is built and always restored, so the settings of the real shelf are never touched.
--   o.hide_regions  list of region names to hide ("status", "rating", "metadata", "description", "tags"...)
--   o.hide_progress true = also switch off the card's own progress line (the caller draws its own row)
--   the rest (book, device_state, width, height, cover_w, cover_h, pad, has_wallpaper) goes to HeroCard.new
-- Returns the card and bookshelf's progress settings (bar style...); raises an error if the card cannot be built.
function M.newCard(o)
    local HeroCard = require("lib/bookshelf_hero_card")
    local Regions = require("lib/bookshelf_hero_regions")
    local original_read = Regions.read
    local progress_cfg = original_read().progress or {}

    Regions.read = function(...)
        local base = original_read(...)
        local patched = {}
        for key, region in pairs(base) do
            patched[key] = region
        end
        local function withDisabled(key, disabled)
            if type(patched[key]) == "table" then
                local copy = {}
                for k, v in pairs(patched[key]) do copy[k] = v end
                copy.disabled = disabled
                patched[key] = copy
            end
        end
        for _, key in ipairs(o.hide_regions or {}) do
            withDisabled(key, true)
        end
        if o.hide_progress then
            withDisabled("progress", true)
        end
        return patched
    end

    -- Night mode: the card is always built as in day mode. Its cover ImageWidget pre-inverts the image while
    -- Screen.night_mode is on (so a cover looks normal on the inverted screen); here the whole picture is meant to be
    -- shown in negative, cover and text, like the page and the hero of the background. Restored always.
    local was_night = Screen.night_mode
    Screen.night_mode = false
    local ok, card_or_err = pcall(HeroCard.new, HeroCard, {
        book = o.book,
        has_wallpaper = o.has_wallpaper,
        width = o.width,
        height = o.height,
        cover_w = o.cover_w,
        cover_h = o.cover_h,
        pad = o.pad,
        device_state = o.device_state,
    })
    Screen.night_mode = was_night
    Regions.read = original_read    -- always restore
    if not ok then
        error(card_or_err)
    end
    return card_or_err, progress_cfg
end

-- Night mode, the part that matters: ImageWidget decides to pre-invert its image when it PAINTS (not when it is
-- built), so switching Screen.night_mode while building does nothing for the cover. This wraps a finished widget so
-- that it is PAINTED as in day mode: nothing pre-inverts, and the inverted screen then shows the whole picture
-- (cover and text) in negative, like the page and the hero of the background (custombg). Restored always.
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local DayModePaint = WidgetContainer:extend{}
function DayModePaint:paintTo(bb, x, y)
    local was_night = Screen.night_mode
    Screen.night_mode = false
    local ok, err = pcall(WidgetContainer.paintTo, self, bb, x, y)
    Screen.night_mode = was_night
    if not ok then error(err, 0) end
    -- Black and white: same rule as custombg (color only on a color screen with color rendering on). KOReader's
    -- widgets paint in color on any RGB buffer, so on a gray setting the painted area is turned gray afterwards.
    pcall(M._grayRect, bb, x, y, self:getSize())
end
local function screenHasColor()
    local ok, v = pcall(function()
        if Screen.isColorEnabled then return Screen:isColorEnabled() end
        return require("device"):hasColorScreen()
    end)
    return ok and v and true or false
end

-- Luminance in place over a rectangle of an RGB32 buffer. Luminance commutes with the negative of the night mode, so
-- it is the same on the inverted buffer. Not for rotated buffers (direct memory access): left in color there.
function M._grayRect(bb, x, y, size)
    if screenHasColor() or not size then return end
    local Blitbuffer = require("ffi/blitbuffer")
    if bb:getType() ~= Blitbuffer.TYPE_BBRGB32 or bb:getRotation() ~= 0 then return end
    local ffi = require("ffi")
    local bw, bh = bb:getWidth(), bb:getHeight()
    local x0, y0 = math.max(0, math.floor(x)), math.max(0, math.floor(y))
    local x1, y1 = math.min(bw, math.floor(x + size.w)), math.min(bh, math.floor(y + size.h))
    if x1 <= x0 or y1 <= y0 then return end
    local data = ffi.cast("uint8_t*", bb.data)
    local stride = tonumber(bb.stride)
    for yy = y0, y1 - 1 do
        local d = yy * stride + x0 * 4
        for _ = x0, x1 - 1 do
            local g = math.floor((77 * data[d] + 151 * data[d + 1] + 28 * data[d + 2]) / 256)
            data[d], data[d + 1], data[d + 2] = g, g, g
            d = d + 4
        end
    end
end

function M.dayModePaint(widget)
    if not widget then return widget end
    return DayModePaint:new{ widget }
end

-- Progress of the book (0..1): the saved value, else the live position in the open book. nil if unknown.
function M.currentPct(book, rui)
    local pct = tonumber(book and book.book_pct)
    if not pct and rui and rui.doc_settings then
        pct = tonumber(rui.doc_settings:readSetting("percent_finished"))
    end
    if not pct and rui and rui.document then
        local ok, v = pcall(function()
            return rui.document:getCurrentPage() / rui.document:getPageCount()
        end)
        pct = ok and v or nil
    end
    return pct
end

-- Progress line in bookshelf's own style: "42%   [bar]   2h left".
-- The bar is bookshelf's own widget (lib/bookshelf_hero_bar), with the bar style and colours chosen in
-- bookshelf's settings.
--   style (optional) { fg = text colour, bg = text background, face = font face }
function M.progressRow(width, pct, book, device_state, progress_cfg, style)
    local HeroBar = require("lib/bookshelf_hero_bar")
    style = style or {}
    local fg = style.fg or Bb.COLOR_BLACK
    local bg = style.bg    -- nil = the widget's default
    local face = style.face or Font:getFace("cfont", 17)
    local gap = Screen:scaleBySize(8)

    local function text(t)
        return TextWidget:new{ text = t, face = face, padding = 0, fgcolor = fg, bgcolor = bg }
    end

    local pct_widget = text(string.format("%d%%", math.floor(math.max(0, math.min(1, pct)) * 100 + 0.5)))

    -- time left, as bookshelf words it (empty when unknown)
    local left_text = ""
    pcall(function()
        local Tokens = require("lib/bookshelf_tokens")
        left_text = util.trim(tostring(Tokens.expand("%book_time_left", book, device_state) or ""))
    end)
    local left_widget = left_text ~= "" and text(left_text) or nil

    local used = pct_widget:getSize().w + gap * 2 + (left_widget and left_widget:getSize().w or 0)
    local bar_colors
    if progress_cfg.bar_style ~= "pacman" then
        local ok_cp, CP = pcall(require, "lib/bookshelf_cover_progress")
        if ok_cp and CP and CP.pickedBarColors then
            bar_colors = CP.pickedBarColors()
        end
    end
    local bar = HeroBar:new{
        width = math.max(10, width - used),
        height = Screen:scaleBySize(8),
        percentage = pct,
        style = progress_cfg.bar_style or "bordered",
        colors = bar_colors,
    }

    local row = HorizontalGroup:new{ align = "center", pct_widget, HorizontalSpan:new{ width = gap }, bar }
    if left_widget then
        table.insert(row, HorizontalSpan:new{ width = gap })
        table.insert(row, left_widget)
    end
    return row
end

return M
