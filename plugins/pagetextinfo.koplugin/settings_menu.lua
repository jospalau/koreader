-- Quick settings menu: rows of buttons (font size, line spacing, margins, weight...)
-- Same look and gesture handling as the fonts menu.
--
-- Lives next to main.lua. Load it from main.lua, after PageTextInfo is defined:
--     require("settings_menu")(PageTextInfo)
--
-- It adds these methods to PageTextInfo:
--     onShowSettingsMenu, getFontXHeightInfo, applyFontSizePt
-- (plus empty stand-ins, so code in main.lua / the patches that still calls them
-- keeps working: isXHeightMode, applyDefaultXHeight, hasRemStyles,
-- reapplyFontCompensation, warmUpOnReady, warmUpCaches)
--
-- The size presets (~1.5 / ~1.6 / ~1.7 / ~1.8 / ~1.9 mm, and "Reset defaults") are x-heights in mm, rem of
-- the book included: the size in pt is worked out from the x-height the title shows. A long press on a preset
-- makes it the default (size for new books, the face now in the book, and the x-height "Reset defaults" applies).
-- The fine size buttons step to the next size with another x-height (one row of pixels). The x-height shown in the title is
-- measured as the eye sees it (rows of pixels): asked to the engine when the patched
-- koreader-base is there (doc:getGlyphTops), else read through FreeType with the same
-- load flags crengine uses (shown with a "~"), else the design value stored in the
-- font file. The rem factor of the book's text is read from calibre_data or, as a
-- fallback, estimated from the epub (once per book, cached).

local Device = require("device")
local Font = require("ui/font")
local Screen = Device.screen

-- Input inhibition while a change is being applied.
-- ReaderRolling:onUpdatePos calls Input:inhibitInput(true) before the re-layout and
-- Input:inhibitInputUntil(0.2) after it, which drops all input for the whole
-- re-layout. On slow devices (Paperwhite) a tap outside the menu made in that window
-- never reaches it. The menu already protects itself with `settings_busy`, so while a
-- change is being applied those requests are ignored (not for the screen rotation,
-- where the input is better dropped). Set to false to go back to KOReader's behaviour.
local ALLOW_INPUT_DURING_CHANGE = true
-- Seconds after a change before the menu is refreshed for the last time (the page
-- refresh that comes first can leave it grey) and starts accepting taps again (the ones
-- made while the book was being laid out are delivered right before and dropped).
-- Lower = the menu settles sooner; too low and the two refreshes collide (flashes on
-- the Paperwhite) or a queued tap starts a second change.
local SETTLE_DELAY = 0.2
local active_plugin   -- the plugin whose settings menu is on screen
if ALLOW_INPUT_DURING_CHANGE then
    pcall(function()
        local input = Device.input
        if input and not input._pti_settings_inhibit_wrapped then
            local orig = input.inhibitInput
            input.inhibitInput = function(self_, toggle, ...)
                if toggle and active_plugin and active_plugin.settings_busy
                        and not active_plugin.settings_rotating then
                    return
                end
                return orig(self_, toggle, ...)
            end
            input._pti_settings_inhibit_wrapped = true
        end
    end)
end

-- Debug logging: every message of this file starts with the same tag, so a
-- single grep shows the whole flow:
--     ./kodev run | grep -F "[PTI]"
-- Set DEBUG_LOG to false to silence it (warnings and errors are always logged).
local DEBUG_LOG = false
local PTI_TAG = "[PTI]"
local function dlog(...)
    if DEBUG_LOG then require("logger").dbg(PTI_TAG, ...) end
end

return function(PageTextInfo)

local FONT_STEP_PT = 0.5          -- one tap of the fine size buttons when the x-height cannot be measured
-- Buttons tapped while a change is being applied are remembered (see applyButtons);
-- this is the most that are kept
local MAX_QUEUED_TAPS = 6

-- Width of a text in the "cfont" face at a given size (needed to find the biggest
-- font that fits a button). Widths never change during a session: measured once.
local _tw_cache, _tw_count = {}, 0
local function textWidth(text, size, bold)
    local key = size .. (bold and "b|" or "|") .. text
    local w = _tw_cache[key]
    if w then return w end
    local tw = require("ui/widget/textwidget"):new{
        text = text, face = Font:getFace("cfont", size), bold = bold and true or false }
    w = tw:getSize().w
    tw:free()
    if _tw_count >= 600 then _tw_cache, _tw_count = {}, 0 end
    _tw_cache[key] = w
    _tw_count = _tw_count + 1
    return w
end

-- Font sizes are in points and are the biggest wanted: the window lowers them
-- only as much as needed for its texts to fit.
local WINDOW_W_RATIO = 0.92            -- window width, as a fraction of the screen
local BTN_FONT_SIZE, BTN_FONT_MIN = 16, 10     -- buttons
local LABEL_FONT_SIZE, LABEL_FONT_MIN = 15, 9  -- section labels
local TITLE_FONT_SIZE, TITLE_FONT_MIN = 14, 9  -- title block

local CONTRAST_MIN, CONTRAST_MAX = 0, 56
local CONTRAST_DEFAULT = 15

-- Size presets, as { x-height of the text in mm (rem of the book included), pt used when it cannot be measured }: the
-- size in pt is worked out from the x-height the title shows (getFontXHeightInfo), so the same preset gives the same
-- x-height in every font and book.
local XH_PRESETS = {
    { 1.50, 8.5 }, { 1.60, 9 }, { 1.70, 9.5 }, { 1.80, 10.25 }, { 1.90, 11 },
}
-- What "Reset defaults" applies until a preset is made the default with a long press
local XH_DEFAULT = 1.70
local PT_DEFAULT_SIZE = 9.5
-- Set in KOReader's global settings by a long press on a preset (see saveSizeAsDefault)
local DEFAULT_XH_KEY = "pti_default_xheight_mm"
local function defaultXHeight()
    local mm = tonumber(G_reader_settings:readSetting(DEFAULT_XH_KEY))
    return (mm and mm >= 1 and mm <= 3) and mm or XH_DEFAULT
end
-- Size in pt when the x-height cannot be measured: the one saved as default for new books, else PT_DEFAULT_SIZE
local function defaultFontSize()
    local pt = tonumber(G_reader_settings:readSetting("copt_font_size"))
    return (pt and pt > 0) and pt or PT_DEFAULT_SIZE
end

-- x-height of a face at the size now set, the same figure as the title (rem of the book included and, for the face now
-- in the book, checked against the page). face nil: the face now in the book. nil when it cannot be measured.
local function xHeightInfoOf(ui, face)
    local ok, info = pcall(function()
        return PageTextInfo.getFontXHeightInfo(ui.pagetextinfo or { ui = ui }, face or (ui.font and ui.font.font_face))
    end)
    if ok and info and info.mm and info.mm > 0 then return info end
end

-- Half a pixel of the screen, in mm: an x-height closer than this to the target is already the target (the text is
-- drawn in whole pixels, so it cannot get any closer)
local function xHeightTolerance()
    local dpi = Device:getDeviceScreenDPI() or Screen:getDPI()
    return 25.4 / dpi / 2
end

-- Size in pt that gives target_mm with face (nil: the face now in the book). It returns the size now set when the
-- x-height is already the target, and nil when it cannot be measured.
-- The x-height the title shows is a whole number of pixel rows, so a plain rule of three over it can land one row off,
-- and a second tap could then jump back and forth between two sizes. So the sizes around the rule of three are
-- measured with the same figures as the title (typography.lua, getRawFontXHeightMmAtPx: engine or FreeType, rem of
-- the book included) and the closest one wins. For the face now in the book the title may show the x-height checked
-- against the page: the difference between it and the font's own is kept for the sizes measured (factor).
-- Without typography.lua, or when the pt -> px rule of crengine cannot be confirmed, the plain rule of three is used.
local SEARCH_PX = 3   -- sizes looked at on each side of the rule of three

-- What is needed to measure the x-height at other sizes, with the same figures as the title: nil when it cannot be
-- done (no typography.lua, nothing measured, or the pt -> px rule of crengine is not the one assumed).
--   legi: the object of typography.lua; face; px_now: chosen size in px now drawn; dpi; info: x-height now (title)
--   factor: x-height of the title / the font's own at px_now (for the face now in the book the title may show the one
--           checked against the page; the difference is kept for the sizes measured)
local function xHeightSearch(ui, face)
    local ctx
    pcall(function()
        local cur = ui.font.configurable.font_size
        local info = xHeightInfoOf(ui, face)
        if not (info and cur and cur > 0) then return end
        local tb = ui.view and ui.view.topbar
        local legi = tb and tb.legi
        if not (legi and legi.getRawFontXHeightMmAtPx) then return end
        face = face or (ui.font and ui.font.font_face)
        local px_now = ui.document._document:getFontSize()
        if not (px_now and px_now > 0) then return end
        -- pt -> px as crengine does it: whole pixels at this dpi, rounded down or to the nearest. If neither gives the
        -- size now drawn, the rule is not the one assumed: no search
        local dpi = Device:getDeviceScreenDPI() or Screen:getDPI()
        local exact = cur * dpi / 72
        if px_now ~= math.floor(exact + 1e-6) and px_now ~= math.floor(exact + 0.5) then return end
        local raw_now = legi:getRawFontXHeightMmAtPx(face, px_now)
        if not (raw_now and raw_now > 0) then return end
        ctx = { legi = legi, face = face, px_now = px_now, dpi = dpi, info = info, cur = cur,
                factor = info.mm / raw_now }
    end)
    return ctx
end

-- x-height (mm, as the title would show it) if the chosen size were px pixels
local function xHeightAtPx(ctx, px)
    local ok, mm = pcall(ctx.legi.getRawFontXHeightMmAtPx, ctx.legi, ctx.face, px)
    return ok and mm and mm * ctx.factor or nil
end

-- pt that crengine draws at px pixels: a quarter of a pixel above the whole size, so it is the same px whether
-- crengine rounds down or to the nearest
local function ptForPx(ctx, px)
    return (px + 0.25) * 72 / ctx.dpi
end

local function sizeForXHeight(ui, target_mm, face)
    local cur = ui.font.configurable.font_size
    local info = xHeightInfoOf(ui, face)
    if not (info and cur and cur > 0) then return nil end
    if math.abs(info.mm - target_mm) <= xHeightTolerance() then return cur end
    local rule_of_three = cur * target_mm / info.mm
    local ctx = xHeightSearch(ui, face)
    if not ctx then return rule_of_three end
    local guess = ctx.px_now * target_mm / info.mm
    local best_px, best_diff
    for px = math.max(4, math.floor(guess) - SEARCH_PX), math.ceil(guess) + SEARCH_PX do
        local mm = xHeightAtPx(ctx, px)
        if mm then
            local diff = math.abs(mm - target_mm)
            -- ties: the size closest to the rule of three
            if not best_diff or diff < best_diff - 1e-9
                    or (math.abs(diff - best_diff) <= 1e-9 and math.abs(px - guess) < math.abs(best_px - guess)) then
                best_px, best_diff = px, diff
            end
        end
    end
    if not best_px then return rule_of_three end
    dlog("sizeForXHeight:", target_mm, "mm: px", ctx.px_now, "->", best_px, "(", best_diff, "mm off )")
    -- the size now set is already the closest one: kept as it is
    if best_px == ctx.px_now then return cur, best_px end
    return ptForPx(ctx, best_px), best_px
end

-- The last size preset applied: { target_mm, px, face }. A preset whose x-height cannot be exactly the target (the
-- text is drawn in whole rows of pixels) shows as active while the book is still at the px it chose, with the same
-- face. Only a number is compared, nothing is measured: opening the menu is as fast as before.
local _last_preset

local function rememberPreset(target_mm, px, face)
    _last_preset = px and { target_mm = target_mm, px = px, face = face } or nil
end

-- Which size preset shows as active (index in presets = { { target_mm, fallback_pt }, ... }), or nil: at most ONE.
-- Each button used to decide on its own, with two different rules (x-height within half a pixel of its target, or
-- being the last preset applied with the book still at the px it chose), so after a change of font two of them
-- could be true at once: the new face lands on one target, and the last preset still matches the px and face.
-- Now: the preset whose target the x-height is within half a pixel of (the closest one if more than one); only
-- when none is, the last preset applied if the book is still at the size it chose. Nothing is measured here (the
-- x-height of the title is given). Without x-height: the size in pt compared with fallback_pt.
local function activeXHeightPreset(ui, info, presets)
    local fs = ui.font.configurable.font_size
    if not info then
        for i, p in ipairs(presets) do
            if fs and math.abs(fs - p[2]) < 0.001 then return i end
        end
        return nil
    end
    local best, best_diff
    local tol = xHeightTolerance()
    for i, p in ipairs(presets) do
        local diff = math.abs(info.mm - p[1])
        if diff <= tol and (not best_diff or diff < best_diff) then best, best_diff = i, diff end
    end
    if best then return best end
    local last = _last_preset
    if not last then return nil end
    local ok, px = pcall(function() return ui.document._document:getFontSize() end)
    if not (ok and px == last.px and last.face == (ui.font and ui.font.font_face)) then return nil end
    for i, p in ipairs(presets) do
        if p[1] == last.target_mm then return i end
    end
    return nil
end

-- Line spacing presets. All my Calibre books were converted so every
-- line-height is a unitless 1.2 (see the Calibre "Transform styles" rules).
-- KOReader's percentage multiplies on top of that, so 100% = the 1.2em
-- baseline, and the other steps are ~1.1em / 1.3em / 1.4em
-- (e.g. 1.1/1.2 = 92%, 1.3/1.2 = 108%, 1.4/1.2 = 117%). These are the same
-- values the fine step (stepLineSpacing) produces, so presets and steps agree.
-- Labels are only accurate with "Book styles" enabled in KOReader and for
-- books that went through that conversion.
local LINE_SPACINGS = {
    { percent = 92,  label = "1.1em" },
    { percent = 100, label = "1.2em" },
    { percent = 108, label = "1.3em" },
    { percent = 117, label = "1.4em" },
}

-- Margin presets: the same four as the tap top left (PageTextInfo.margin_presets in main.lua), in the same order,
-- shown as "1" "2" "3" "4". {left, top, right, bottom}. This copy is only used if main.lua has none.
local FALLBACK_MARGIN_PRESETS = {
    { 15, 15, 15, 15 },
    { 35, 50, 35, 50 },
    { 42, 60, 42, 60 },
    { 100, 50, 100, 50, hidden_top_bottom = 15 },
}
local function marginPresets()
    return PageTextInfo.margin_presets or FALLBACK_MARGIN_PRESETS
end

-- Margins of preset i exactly as the tap top left applies them: hidden_top_bottom when the top bar is "hidden",
-- the bottom of the custombg picture when there is one
local function presetMargins(ui, i)
    local p = marginPresets()[i]
    local t = { p[1], p[2], p[3], p[4] }
    local pti = ui.pagetextinfo
    if pti then
        if p.hidden_top_bottom and pti.view and pti.view.topbar and pti.getTopBarMode
            and pti:getTopBarMode() == "hidden" then
            t[2], t[4] = p.hidden_top_bottom, p.hidden_top_bottom
        end
        local pb = pti.getPictureBottomMargin and pti:getPictureBottomMargin()
        if pb then t[4] = pb end
    end
    return t
end

-- font_gamma: index of KOReader's contrast bar, 15 = the "1" of the bar (gamma 1.0, see GAMMA_TABLE)
local DEFAULTS = { font_face = "Capita", line_spacing = 100, font_base_weight = 0, font_gamma = CONTRAST_DEFAULT,
                   margins = { 15, 15, 15, 15 } }   -- preset 1 (seed for new books)

-- Weight and contrast: the same values and labels as KOReader's bottom bar (ui/data/creoptions), read from KOReader
-- itself; these copies are only used if it cannot be read
local BAR_WEIGHT = { labels = { "-1", "-½", "0", "+½", "1", "+1½", "3" },
                     values = { -1, -0.5, 0, 0.5, 1, 1.5, 3 } }
local BAR_CONTRAST = { labels = { "0.8", "1", "1.45", "1.9", "2.5", "4", "8", "15" },
                       values = { 10, 15, 25, 30, 36, 43, 49, 56 } }
local _bar_read = false
local function readBarOptions()
    if _bar_read then return end
    _bar_read = true
    local ok, opts = pcall(require, "ui/data/creoptions")
    if not ok or type(opts) ~= "table" then return end
    for __, section in ipairs(opts) do
        for __, o in ipairs(section.options or {}) do
            -- only the two options used here: the others (margins...) can have tables as values, and formatting
            -- those as numbers raised an error that broke the menu
            local wanted = o.name == "font_base_weight" or o.name == "font_gamma"
            local values = wanted and (o.values or o.args)
            local numeric = type(values) == "table" and #values > 0
            if numeric then
                for __, v in ipairs(values) do
                    if type(v) ~= "number" then numeric = false break end
                end
            end
            if numeric then
                local labels = {}
                local src = o.toggle or o.labels
                for k, v in ipairs(values) do
                    local l = src and src[k]
                    if type(l) == "number" then l = string.format("%g", l) end
                    labels[k] = type(l) == "string" and l or string.format("%g", v)
                end
                if o.name == "font_base_weight" then
                    BAR_WEIGHT = { labels = labels, values = values }
                elseif o.name == "font_gamma" then
                    BAR_CONTRAST = { labels = labels, values = values }
                end
            end
        end
    end
end

local GAMMA_TABLE = { 0.3, 0.35, 0.4, 0.45, 0.5, 0.55, 0.6, 0.65, 0.7, 0.75, 0.8, 0.85, 0.9,
    0.95, 0.98, 1, 1.02, 1.05, 1.1, 1.15, 1.2, 1.25, 1.3, 1.35, 1.4, 1.45,
    1.5, 1.6, 1.7, 1.8, 1.9, 2, 2.1, 2.2, 2.3, 2.4, 2.5, 2.6, 2.7, 2.8, 2.9,
    3, 3.5, 4, 4.5, 5, 5.5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15 }

local function close(self)
    local UIManager = require("ui/uimanager")
    local d = self.settings_dialog
    self.settings_dialog = nil
    self.settings_offset = nil   -- the next time it opens it is at its place again
    self.settings_queue = nil    -- taps remembered for a change that will not come now
    -- No menu on screen any more: the input hook must not look at this plugin
    if active_plugin == self then active_plugin = nil end
    dlog("settings menu closed")
    -- The window may have been moved: refresh where it is now
    if d then UIManager:close(d, "ui", (d.frame and d.frame.dimen) or d.frame_rect) end
end

-- A change has finished: the menu accepts taps again, and a tap outside that came
-- meanwhile closes it now. Closing in the middle of the page refresh and of the
-- menu's own refresh makes the two collide and leaves glitches, so the close waits.
local function releaseBusy(plugin)
    plugin.settings_busy = nil
    plugin.settings_rotating = nil
    if plugin.settings_close_pending then
        plugin.settings_close_pending = nil
        close(plugin)
    end
end

-- The screen changed size (rotation): rebuild the window for the new size, once.
-- Called from the window's own resize event (so it is replaced BEFORE the first
-- paint at the new size) and, as a fallback, right after the rotation call.
local function rebuildIfResized(plugin, dlg)
    if plugin.settings_dialog ~= dlg or dlg.built_w == Screen:getWidth() then return end
    dlog("screen resized: rebuilding menu", dlg.built_w, "->", Screen:getWidth())
    -- the old offset belongs to the old orientation
    if dlg.movable then pcall(dlg.movable.setMovedOffset, dlg.movable, { x = 0, y = 0 }) end
    plugin:onShowSettingsMenu()
end

-- Actions ---------------------------------------------------------------

-- Name of the face the book is using now
local function currentFace(ui)
    return ui.font and ui.font.font_face
end

local function setFontFace(ui, face)
    if not face or face == "" then return end
    dlog("setFontFace:", face, "rolling=", ui.rolling and true or false)
    if ui.rolling then  -- only reflowable (CRE) documents support font faces
        ui.font:onSetFont(face)
    end
end

local function setFontSize(ui, pt)
    pt = math.floor(math.max(4, math.min(pt, 255)) * 100 + 0.5) / 100
    ui.font:onSetFontSize(pt, true)
    -- Keep both configurables in sync (harmless if they are the same table)
    ui.document.configurable.font_size = pt
    ui.font.configurable.font_size = pt
    dlog("setFontSize:", pt)
end

-- Size preset: the size that gives target_mm of x-height (fallback_pt when it cannot be measured). Nothing is done when
-- the x-height is already the target, so tapping the active preset does not lay the book out again.
local function setFontXHeight(ui, target_mm, fallback_pt)
    local pt, px = sizeForXHeight(ui, target_mm)
    pt = pt or fallback_pt
    dlog("setFontXHeight:", target_mm, "mm ->", pt, "pt")
    rememberPreset(target_mm, px, ui.font and ui.font.font_face)
    if pt ~= ui.font.configurable.font_size then setFontSize(ui, pt) end
end

-- Fine step of the size: to the next size up or down whose x-height is different (one row of pixels more or less), so
-- every tap changes the text and the x-height of the title. A plain step in pt often gave the same rows of pixels
-- (the size changed, the x-height shown did not). Without x-height figures: FONT_STEP_PT, as before.
local MAX_STEP_PX = 12   -- sizes tried before giving up (the next row is normally 1 or 2 px away)
local function stepFontSize(ui, dir)
    local cur = ui.font.configurable.font_size or defaultFontSize()
    local ctx = xHeightSearch(ui)
    if ctx then
        local now_mm = ctx.info.mm
        -- a tenth of a pixel row: the same rows give the same figure
        local eps = 25.4 / ctx.dpi / 10
        for k = 1, MAX_STEP_PX do
            local px = ctx.px_now + dir * k
            if px < 4 then break end
            local mm = xHeightAtPx(ctx, px)
            if mm and ((dir > 0 and mm > now_mm + eps) or (dir < 0 and mm < now_mm - eps)) then
                dlog("stepFontSize:", dir, "px", ctx.px_now, "->", px, "x-height", now_mm, "->", mm)
                setFontSize(ui, ptForPx(ctx, px))
                return
            end
        end
        dlog("stepFontSize: no other x-height within", MAX_STEP_PX, "px, plain step")
    end
    setFontSize(ui, cur + dir * FONT_STEP_PT)
end

-- Tap on the "Fine size" label: the x-heights the fine size buttons go through, around the size now set, in a table.
-- One row per distinct x-height (two sizes in px that give the same rows of pixels are one row): the x-height in mm
-- (▶ the one now set, the biggest on top), the size(s) in px that give it and the size in pt each one would set. The
-- name of the preset is added when the x-height is the one of a preset (~1.5 ... ~1.9). Measured with the same figures
-- as the title and the fine size buttons (engine, weight and hinting of the book, rem included).
local TABLE_PX = 10   -- sizes looked at on each side of the one now set
local function showFineSizeTable(ui)
    local UIManager = require("ui/uimanager")
    local ctx = xHeightSearch(ui)
    if not ctx then
        local InfoMessage = require("ui/widget/infomessage")
        UIManager:show(InfoMessage:new{ text = "The x-height cannot be measured now", timeout = 3 })
        return
    end
    local eps = 25.4 / ctx.dpi / 10   -- the same as the fine size buttons: the same rows give the same figure
    local tol = xHeightTolerance()
    local groups = {}
    for px = math.max(4, ctx.px_now - TABLE_PX), ctx.px_now + TABLE_PX do
        local mm = xHeightAtPx(ctx, px)
        if mm then
            local g = groups[#groups]
            if g and math.abs(mm - g.mm) < eps then
                g.px_max = px
            else
                groups[#groups + 1] = { mm = mm, px_min = px, px_max = px }
            end
        end
    end
    local kv = {}
    local tagged = {}   -- presets that have a row
    for i = #groups, 1, -1 do
        local g = groups[i]
        local now = ctx.px_now >= g.px_min and ctx.px_now <= g.px_max
        local same = g.px_min == g.px_max
        local px_txt = same and string.format("%d", g.px_min) or string.format("%d-%d", g.px_min, g.px_max)
        local pt_txt = same and string.format("%.2f", ptForPx(ctx, g.px_min))
            or string.format("%.2f-%.2f", ptForPx(ctx, g.px_min), ptForPx(ctx, g.px_max))
        local tag, tag_diff, tag_p
        for __, p in ipairs(XH_PRESETS) do
            local d = math.abs(g.mm - p[1])
            if d <= tol and (not tag_diff or d < tag_diff) then tag, tag_diff, tag_p = string.format("~%.1f", p[1]), d, p[1] end
        end
        if tag_p then tagged[tag_p] = true end
        table.insert(kv, {
            (now and "▶ " or "") .. string.format("%.2f mm", g.mm),
            string.format("%s px · %s pt%s", px_txt, pt_txt, tag and (" · " .. tag) or ""),
        })
    end
    -- presets inside the range shown that no step reaches (this face, weight and hinting): they would set the nearest step
    if #groups > 1 then
        local lo, hi = groups[1].mm, groups[#groups].mm
        local missing = {}
        for __, p in ipairs(XH_PRESETS) do
            if not tagged[p[1]] and p[1] >= lo and p[1] <= hi then missing[#missing + 1] = string.format("%.1f", p[1]) end
        end
        if #missing > 0 then
            table.insert(kv, { "No step for", table.concat(missing, ", ") .. " mm" })
        end
    end
    local KeyValuePage = require("ui/widget/keyvaluepage")
    UIManager:show(KeyValuePage:new{
        title = string.format("x-height steps · %s · weight %g", currentFace(ui) or "?",
            ui.document.configurable.font_base_weight or 0),
        kv_pairs = kv,
    })
end

local function setLineSpacing(ui, percent)
    dlog("setLineSpacing: percent=", percent)
    ui.document:setInterlineSpacePercent(percent)
    ui.document.configurable.line_spacing = percent
    ui:handleEvent(require("ui/event"):new("UpdatePos"))
end

-- Fine step of the line spacing: 0.05em up or down (100% = 1.2em, same
-- convention as LINE_SPACINGS), converted back to KOReader's percentage.
local SPACING_STEP_EM = 0.05
local SPACING_MIN, SPACING_MAX = 50, 200

local function stepLineSpacing(ui, dir)
    local cur = ui.document.configurable.line_spacing or 100
    -- Snap the current value to the 0.05em grid so presets (e.g. 109% = 1.308em)
    -- move to the neighbouring grid value instead of drifting
    local cur_em = math.floor(1.2 * cur / 100 / SPACING_STEP_EM + 0.5) * SPACING_STEP_EM
    local new_em = cur_em + dir * SPACING_STEP_EM
    local percent = math.floor(new_em * 100 / 1.2 + 0.5)
    percent = math.max(SPACING_MIN, math.min(percent, SPACING_MAX))
    dlog("stepLineSpacing: dir=", dir, "from", cur, "% to", percent, "%")
    setLineSpacing(ui, percent)
end

local function setMargins(ui, m)
    -- m = {left, top, right, bottom}. The event does not store them, so do it here
    dlog("setMargins: l,t,r,b=", m[1], m[2], m[3], m[4])
    local conf = ui.document.configurable
    conf.h_page_margins = { m[1], m[3] }
    conf.t_page_margin  = m[2]
    conf.b_page_margin  = m[4]
    ui.typeset:onSetPageMargins(m)
end

-- Runs fn with KOReader's Notification popups silenced. ReaderFont's handlers for weight and
-- contrast show "Font weight set to..." / "Font gamma set to..." at the top of the screen; the
-- menu already shows the value, and that popup is painted on top of the page and refreshed
-- again when it goes away a moment later: that was the flicker after each change.
local function withoutNotification(fn)
    local okn, Notification = pcall(require, "ui/widget/notification")
    local orig = okn and type(Notification) == "table" and Notification.notify or nil
    if orig then Notification.notify = function() end end
    local ok, err = pcall(fn)
    if orig then Notification.notify = orig end
    if not ok then error(err, 0) end
end

local function setWeight(ui, w)
    w = math.max(-3, math.min(w, 5))
    dlog("setWeight:", w)
    ui.document.configurable.font_base_weight = w
    withoutNotification(function() ui.font:onSetFontBaseWeight(w) end)
end


-- `apply` is the change itself (it sends its own UpdatePos). It is batched, as KOReader
-- does for several changes, so the page is laid out ONCE and the input is inhibited
-- once, not twice (the change alone, then an extra UpdatePos of our own).
local function rerenderOnce(ui, apply)
    local UIManager = require("ui/uimanager")
    local Event = require("ui/event")
    UIManager:broadcastEvent(Event:new("BatchedUpdate"))
    local ok, err = pcall(apply)
    -- Always close the batch, or the page would never be laid out again
    UIManager:broadcastEvent(Event:new("BatchedUpdateDone"))
    if not ok then require("logger").warn("[PTI] rerenderOnce failed:", err) end
end

local function getContrast(ui)
    local conf = ui.document.configurable
    return conf.font_gamma
        or G_reader_settings:readSetting("copt_font_gamma")
        or CONTRAST_DEFAULT
end

-- Font hinting: 0 = off, 1 = native, 2 = auto (KOReader's "Font Hinting" option)
local function getHinting(ui)
    return ui.document.configurable.font_hinting
        or G_reader_settings:readSetting("copt_font_hinting")
        or 2
end

local function setHinting(ui, mode)
    dlog("setHinting:", mode)
    ui.document.configurable.font_hinting = mode
    ui.font.configurable.font_hinting = mode
    -- Same call KOReader's own option makes (applies it, reflows and shows a notification)
    rerenderOnce(ui, function() ui.font:onSetFontHinting(mode) end)
end

local function setContrast(ui, g)
    g = math.floor(math.max(CONTRAST_MIN, math.min(g, CONTRAST_MAX)) + 0.5)
    dlog("setContrast: index=", g, "gamma=", GAMMA_TABLE[g + 1])
    ui.document.configurable.font_gamma = g
    ui.font.configurable.font_gamma = g

    -- Same call KOReader's own handler makes, without its notification. NOT batched: the
    -- gamma only changes how the page is drawn (KOReader sends RedrawCurrentView, no
    -- re-layout). Batching it forced a needless UpdatePos a tick later, and the menu was
    -- then painted twice (marked in place, then rebuilt 0.2 s later): the second flicker.
    -- Now the page and the rebuilt menu are painted and refreshed together, once.
    withoutNotification(function() ui.font:onSetFontGamma(g) end)
end

-- Save the current font face as KOReader's default for new books (what "Reset
-- defaults" and a new book then use). The size is saved by a long press on a size
-- preset (saveSizeAsDefault). Returns face.
local function saveCurrentFontAsDefault(ui)
    local face = currentFace(ui)
    if not face then return nil end
    dlog("saveCurrentFontAsDefault: saving face=", face)
    G_reader_settings:saveSetting("cre_font", face)
    G_reader_settings:flush()
    return face
end

-- Long press on a size preset (its x-height is target_mm): what is now in the book becomes the default.
--   * the size now set (the pt of the px the preset resolved to) is KOReader's default size for new books
--   * the face now in the book is KOReader's default face (cre_font)
--   * target_mm is the x-height "Reset defaults" applies from now on (worked out again for each face and book, rem
--     included, so it also holds on another screen)
-- Returns the text for the message.
local function saveSizeAsDefault(ui, target_mm)
    local pt = ui.font.configurable.font_size
    local face = saveCurrentFontAsDefault(ui)
    if not (pt and face) then error("nothing to save") end
    local px
    pcall(function() px = ui.document._document:getFontSize() end)
    dlog("saveSizeAsDefault:", target_mm, "mm ->", pt, "pt", px, "px, face", face)
    G_reader_settings:saveSetting("copt_font_size", pt)
    G_reader_settings:saveSetting(DEFAULT_XH_KEY, target_mm)
    G_reader_settings:flush()
    return string.format("Default saved:\n%s, %gpt%s\n(x-height ~%.1fmm)", face, pt,
        px and string.format(" (%d px)", px) or "", target_mm)
end

-- Seven changes, ONE re-layout: everything goes inside a single batch (each setter
-- sends its own UpdatePos, which the batch holds until it is closed).
local function resetDefaults(ui)
    dlog("resetDefaults")
    -- Use the face saved with the long press; fall back to DEFAULTS.font_face
    local face = G_reader_settings:readSetting("cre_font") or DEFAULTS.font_face
    -- The size for the default x-height is worked out BEFORE the face is changed: inside the batch the book is not laid
    -- out yet, so the x-height of the new face could not be checked against the page. Asked for a face that is not the
    -- one in the book, the x-height comes from the font itself (rem of the book included). The weight the book has NOW
    -- is not the one it ends with, so the Reset button checks the size once more when the book is laid out (resetCheck)
    local target = defaultXHeight()
    local pt, px = sizeForXHeight(ui, target, face)
    pt = pt or defaultFontSize()
    rememberPreset(target, px, face)
    rerenderOnce(ui, function()
        setFontFace(ui, face)
        setFontSize(ui, pt)
        setLineSpacing(ui, DEFAULTS.line_spacing)
        setMargins(ui, presetMargins(ui, 1))
        setWeight(ui, DEFAULTS.font_base_weight)
        setContrast(ui, DEFAULTS.font_gamma)
    end)
end

-- Once the book is laid out after "Reset defaults" (weight and face are the final ones now, and the x-height is checked
-- against the page): if the size is not the closest one to the default x-height it is corrected. Nothing happens
-- (no new layout) when it already is. Remove `after = resetCheck` from the Reset button to go without it.
local function resetCheck(ui)
    setFontXHeight(ui, defaultXHeight(), ui.font.configurable.font_size)
end


-- ASSUMPTION: "toggle screen layout" = swap portrait/landscape. Change it to
-- whatever you meant (e.g. footer toggle) in this one function.
local function toggleLayout(ui)
    local Event = require("ui/event")
    dlog("toggleLayout: SwapRotation")
    -- Batched, like the other changes: the book is laid out ONCE for the new
    -- orientation instead of once per step of the rotation
    rerenderOnce(ui, function() ui:handleEvent(Event:new("SwapRotation")) end)
end

-- Applying buttons ----------------------------------------------------------
-- The menu is locked while a change is applied (settings_busy). Taps made meanwhile
-- reach it only AFTER the book has been laid out and the screen refreshed, which on a
-- slow device (Kindle) takes a second or two, and used to be lost. Now every button
-- tapped meanwhile (the step arrows, the size / spacing / margin presets, the hinting
-- and the style tweaks) is remembered, in order, and once the change in progress is done
-- they are all applied TOGETHER in a single layout (the last preset wins, the arrows add
-- up). Not remembered: "Reset defaults" (it wipes settings: a stray tap must not repeat
-- it), the screen rotation and the Face button, which have their own handling.
local applyButtons   -- forward: finishChange and applyButtons call each other

-- A change is done: release the menu and apply what was remembered meanwhile
local function finishChange(plugin)
    releaseBusy(plugin)   -- (also closes the menu if a tap outside came meanwhile)
    -- the message of a long press on a size preset (what was saved as default), shown over the rebuilt menu
    local msg = plugin.settings_default_msg
    plugin.settings_default_msg = nil
    if msg then
        local InfoMessage = require("ui/widget/infomessage")
        require("ui/uimanager"):show(InfoMessage:new{ text = msg, timeout = 3 })
    end
    local queue = plugin.settings_queue
    plugin.settings_queue = nil
    if queue and #queue > 0 and plugin.settings_dialog then
        dlog("settings menu: applying", #queue, "remembered tap(s) in one layout")
        applyButtons(plugin, queue)
    end
end

-- Applies the callbacks of `list` (one button, or the remembered step buttons)
applyButtons = function(plugin, list)
    local UIManager = require("ui/uimanager")
    local dlg = plugin.settings_dialog
    if not dlg then return end
    plugin.settings_busy = true
    -- Like KOReader's own config panel (ConfigDialog:onConfigChoose): the change is
    -- applied two ticks after the tap, not inside the tap handler, so the gesture is
    -- completely handled before the re-layout blocks and inhibits the input. The menu
    -- is rebuilt right after it (active state refreshed).
    UIManager:tickAfterNext(function()
        local ui = plugin.ui
        local batched
        if #list == 1 then
            local ok, err = pcall(list[1].callback, ui)
            dlog("settings menu tap:", list[1].text, ok and "OK" or err)
            batched = list[1].batched
        else
            -- Several taps: ONE layout for all of them
            rerenderOnce(ui, function()
                for __, qb in ipairs(list) do
                    local ok, err = pcall(qb.callback, ui)
                    if not ok then require("logger").warn("[PTI] remembered tap failed:", qb.text, err) end
                end
            end)
            batched = true   -- laid out a tick from now, like contrast / hinting
        end
        -- Rebuild the menu (active buttons, title with the x-height). Not if it was
        -- closed meanwhile (tap outside): don't bring it back
        local function rebuild()
            if plugin.settings_dialog == dlg then
                plugin:onShowSettingsMenu()
                -- NOTE: toggleBar() must act as a REFRESH of the top bar here.
                -- If it is a real on/off switch, it flips on every change.
                if plugin.view and plugin.view.topbar then
                    plugin.view.topbar:toggleBar()
                end
            end
        end
        if batched then
            -- Batched changes (hinting, contrast, reset, several taps): the book is laid
            -- out a tick from now, so the title can only be measured after that. Mark the
            -- active buttons now, in place, and rebuild from the timer.
            if plugin.settings_dialog == dlg then
                local ok2, err2 = pcall(dlg.syncButtonStates, dlg, ui)
                if not ok2 then require("logger").warn("[PTI] syncButtonStates failed:", err2) end
            end
            UIManager:scheduleIn(SETTLE_DELAY, function()
                -- a step that needs the book laid out (Reset: its x-height is checked with the final weight)
                if #list == 1 and list[1].after and plugin.settings_dialog == dlg then
                    local oka, erra = pcall(list[1].after, ui)
                    if not oka then require("logger").warn("[PTI] after-step failed:", list[1].text, erra) end
                end
                rebuild()
                finishChange(plugin)
            end)
        else
            -- The change is synchronous: the book has already been laid out, so the
            -- x-height of the title is right. Rebuild in this same pass: the new menu is
            -- painted together with the new page. The menu stays locked a little longer
            -- so the taps made while the loop was blocked are dealt with.
            rebuild()
            UIManager:scheduleIn(SETTLE_DELAY, function()
                finishChange(plugin)
            end)
        end
    end)
end

-- Menu definition -------------------------------------------------------
-- Each button: text, callback(ui), active(ui) (optional, inverted when true)

local function approx(a, b) return a and b and math.abs(a - b) < 0.001 end

local function marginsMatch(conf, m)
    local h = conf.h_page_margins
    return h and approx(h[1], m[1]) and approx(h[2], m[3])
        and approx(conf.t_page_margin, m[2]) and approx(conf.b_page_margin, m[4])
end

-- KOReader style tweaks (Style tweaks menu) -------------------------------
-- Each tweak id is found at runtime by its title (all `needles` must appear in
-- the lowercase title), so no id is hard-coded. Everything is wrapped in pcall:
-- if the KOReader internals differ, a button just does nothing and logs why.
local TWEAK_BUTTONS = {
    -- Ignore font sizes / Reset main text size conflict in KOReader (conflicts_with):
    -- turning one on turns the other off first (same mechanism as left / justify)
    -- solo = true: the button gets a row of its own (full width)
    { label = "Reset main text size", needles = { "reset main text" },
      excludes = "Ignore font sizes", solo = true },
    { label = "Ignore font sizes",    needles = { "ignore", "font sizes" },
      excludes = "Reset main text size" },
    { label = "Ignore font families",  needles = { "ignore", "font families" } },
    { label = "Ignore page margins",   needles = { "ignore", "page margins" } },
    { label = "Indent first paragraph", needles = { "indent", "first" } },
    { label = "Left align text",       needles = { "left align" },
      excludes = "Justify text" },
    { label = "Justify text",          needles = { "justify most" },
      excludes = "Left align text" },
}
local _tweak_ids = {}   -- [label] = id, or false when not found

-- Looks the id up by title. Several tweaks can match the needles; the walk over the
-- table (pairs) has no fixed order, so the choice must not depend on it: the match with
-- the SHORTEST title wins (the plain tweak, not a variant with extra words), ties go to
-- the smallest id. Every ambiguity is logged.
local function tweakId(def)
    if _tweak_ids[def.label] ~= nil then return _tweak_ids[def.label] or nil end
    local best_id, best_title
    local ok, tweaks = pcall(require, "ui/data/css_tweaks")
    if ok and type(tweaks) == "table" then
        local seen, matches = {}, {}
        local function walk(t)
            if seen[t] then return end
            seen[t] = true
            for _, v in pairs(t) do
                if type(v) == "table" then
                    if type(v.title) == "string" and v.id then
                        local title = v.title:lower()
                        local all = true
                        for _, n in ipairs(def.needles) do
                            if not title:find(n, 1, true) then all = false break end
                        end
                        if all then matches[#matches + 1] = { id = v.id, title = title } end
                    end
                    walk(v)
                end
            end
        end
        walk(tweaks)
        for __, m in ipairs(matches) do
            if not best_id
                    or #m.title < #best_title
                    or (#m.title == #best_title and tostring(m.id) < tostring(best_id)) then
                best_id, best_title = m.id, m.title
            end
        end
        if #matches > 1 then
            dlog("tweakId:", def.label, "is ambiguous,", #matches, "matches; chose", best_id)
        end
    end
    _tweak_ids[def.label] = best_id or false
    dlog("tweakId:", def.label, "->", best_id or false)
    return best_id
end

-- State of a tweak by its id: the book's own choice wins over the global one. The ONE
-- way this file reads the state of a tweak.
local function tweakIdOn(st, id)
    if not (st and id) then return false end
    local t = st.doc_tweaks
    if t and t[id] ~= nil then return t[id] and true or false end
    t = st.global_tweaks
    return (t and t[id]) and true or false
end

local function tweakActive(ui, def)
    return tweakIdOn(ui.styletweak, tweakId(def))
end

local function setTweak(ui, id, want)
    local st = ui.styletweak
    if st.onToggleStyleTweak then
        st:onToggleStyleTweak(id, nil, want)
    else
        st.doc_tweaks = st.doc_tweaks or {}
        st.doc_tweaks[id] = want or nil
        if ui.doc_settings then ui.doc_settings:saveSetting("style_tweaks", st.doc_tweaks) end
        if st.updateCssText then st:updateCssText(true) end
    end
end

local function toggleTweak(ui, def)
    local id = tweakId(def)
    if not (id and ui.styletweak) then
        dlog("toggleTweak:", def.label, "tweak or ReaderStyleTweak not found")
        return
    end
    local want = not tweakActive(ui, def)
    local ok, err = pcall(setTweak, ui, id, want)
    dlog("toggleTweak:", def.label, "want=", want, "ok=", ok, err, "now=", tweakActive(ui, def))
end

local function buildRows(ui)
    local conf = ui.document.configurable

    -- The first button opens the fonts menu (font_selection_menu.lua). Handled in
    -- the dialog's onTap (open_fonts): the callback is not used, because the
    -- settings menu must NOT be reopened over the fonts menu afterwards.
    local font_preset_row = {
        { text = "Face",    open_fonts = true, callback = function() end },
    }
    -- Presets by x-height (see XH_PRESETS): measured once for all the buttons
    local xh_info = xHeightInfoOf(ui)
    local size_presets = XH_PRESETS
    local active_preset = activeXHeightPreset(ui, xh_info, size_presets)
    for i, p in ipairs(size_presets) do
        table.insert(font_preset_row, {
            -- label: the x-height it gives, in mm ("~1.7")
            text = string.format("~%.1f", p[1]),
            callback = function(u) setFontXHeight(u, p[1], p[2]) end,
            active = (i == active_preset),
            xh_target = p[1],   -- long press: make it the default (see dialog:onHold)
        })
    end
    local font_step_row = {
        { text = "▼", callback = function(u) stepFontSize(u, -1) end, repeatable = true },
        { text = "▲", callback = function(u) stepFontSize(u,  1) end, repeatable = true },
    }
    local spacing_row, margins_row = {}, {}
    local spacing_step_row = {
        { text = "▼", callback = function(u) stepLineSpacing(u, -1) end, repeatable = true },
        { text = "▲", callback = function(u) stepLineSpacing(u,  1) end, repeatable = true },
    }
    -- Weight and contrast as a level meter: one bar per value of KOReader's bottom bar, in one row, each one taller
    -- than the one before (like signal bars). The bars up to the value now set are black, the rest white with a black outline, so the
    -- more black bars the more weight / contrast; the lowest value (weight -1, contrast 0.8) is one black bar. The
    -- value itself goes under the row's label.
    readBarOptions()
    local function levelRow(bar, name, now, set, batched)
        -- the value now set, or the closest one when it is not one of the bar's (set elsewhere)
        local cur, cur_diff
        if now ~= nil then
            for k, v in ipairs(bar.values) do
                local d = math.abs(now - v)
                if not cur_diff or d < cur_diff then cur, cur_diff = k, d end
            end
        end
        local row = {}
        for k, v in ipairs(bar.values) do
            table.insert(row, {
                square = true,
                level_k = k,
                level_n = #bar.values,
                text = bar.labels[k],   -- not drawn: for the log and the remembered taps
                callback = function(u) set(u, v) end,
                active = cur ~= nil and k <= cur,
                batched = batched,
            })
        end
        row.title = name
        if cur then row.value = (cur_diff > 0.001 and "~" or "") .. bar.labels[cur] end
        return row
    end
    local weight_row = levelRow(BAR_WEIGHT, "Weight", conf.font_base_weight or 0, setWeight, nil)
    -- not batched: the contrast is applied at once (no re-layout), so the menu is rebuilt in the same pass
    local contrast_row = levelRow(BAR_CONTRAST, "Contrast", getContrast(ui), setContrast, nil)
    local hinting_now = getHinting(ui)
    local hinting_row = {
        { text = "Off",    callback = function(u) setHinting(u, 0) end, active = hinting_now == 0, batched = true },
        { text = "Native", callback = function(u) setHinting(u, 1) end, active = hinting_now == 1, batched = true },
        { text = "Auto",   callback = function(u) setHinting(u, 2) end, active = hinting_now == 2, batched = true },
    }
    local rows = {
        { title = "General",
            -- batched: the five changes are laid out once, a tick after the callback
            { text = "Reset defaults",      callback = resetDefaults, batched = true, no_remember = true,
              after = resetCheck },
            -- rotate = true: handled in the dialog's onTap (close first, rotate,
            -- reopen once), so the menu is never drawn at the old size
            { text = "Toggle screen layout", rotate = true, callback = toggleLayout },
        },
        font_preset_row,
        font_step_row,
        spacing_row,
        spacing_step_row,
        margins_row,
    }
    table.insert(rows, weight_row)
    table.insert(rows, contrast_row)
    table.insert(rows, hinting_row)
    -- Section labels, shown to the left of each row (a row without a title
    -- gets none: it continues the one above)
    font_preset_row.title = "Font"
    font_step_row.title = "Fine size"
    font_step_row.on_label_tap = showFineSizeTable   -- tap on the label: table of x-heights (see showFineSizeTable)
    spacing_row.title = "Line spacing"
    spacing_step_row.title = "Fine spacing"
    margins_row.title = "Margins"
    hinting_row.title = "Hinting"

    local ls = conf.line_spacing
    for __, spacing in ipairs(LINE_SPACINGS) do
        table.insert(spacing_row, {
            text = spacing.label,
            callback = function(u) setLineSpacing(u, spacing.percent) end,
            -- Presets use the same rounded percentages as the fine step, so an
            -- (almost) exact match is enough
            active = ls and math.abs(ls - spacing.percent) < 0.5,
        })
    end
    -- Margin presets 1..4, the same as the tap top left. Active: the preset the top left tap recognizes
    -- (left and right only, so a picture or the hidden top bar changing top/bottom still counts)
    local pti = ui.pagetextinfo
    local margin_idx = pti and pti.getCurrentPresetIndex and pti:getCurrentPresetIndex()
    for i, p in ipairs(marginPresets()) do
        local active
        if pti and pti.getCurrentPresetIndex then
            active = margin_idx == i
        else
            active = marginsMatch(conf, p) and true or false
        end
        table.insert(margins_row, {
            text = tostring(i),
            callback = function(u) setMargins(u, presetMargins(u, i)) end,
            active = active,
        })
    end

    -- KOReader style tweaks, two buttons per row. Left align / justify are
    -- exclusive in KOReader: turning one on turns the other off first.
    local tweak_row
    for i, def in ipairs(TWEAK_BUTTONS) do
        -- New row when there is none yet, the button is solo, the row above is solo
        -- or the row above is full (two buttons)
        if not tweak_row or def.solo or tweak_row.solo or #tweak_row >= 2 then
            tweak_row = { solo = def.solo }
            table.insert(rows, tweak_row)
            if i == 1 then tweak_row.title = "Style tweaks" end
        end
        table.insert(tweak_row, {
            text = def.label,
            callback = function(u)
                if def.excludes and not tweakActive(u, def) then
                    for __, other in ipairs(TWEAK_BUTTONS) do
                        if other.label == def.excludes and tweakActive(u, other) then
                            toggleTweak(u, other)
                        end
                    end
                end
                toggleTweak(u, def)
            end,
            active = tweakActive(ui, def),
        })
    end
    return rows
end

-- x-height of a font ------------------------------------------------------
-- Everything about the x-height (font files, the engine, the rem factor of the book from calibre.lua or the CSS) lives
-- in typography.lua (frontend/apps/reader/modules/), owned by the top bar as topbar.legi. These are only doors to it, with the names
-- the rest of the plugin uses.
-- loaded with pcall: if typography.lua fails, the plugin still loads (the error goes to the log)
local Typography
do
    local ok, mod = pcall(require, "apps/reader/modules/typography")
    if ok then Typography = mod
    else
        require("logger").warn("PageTextInfo: typography.lua not loaded:", mod)
        Typography = {
            resolveFaceName = function(name) return name end,
            bookRemScaleOf = function() return 1 end,
            rawFontXHeightInfo = function() return nil end,
        }
    end
end
local function resolveFace(raw_name) return Typography.resolveFaceName(raw_name) end

-- the object of the top bar (topbar.legi, typography.lua)
local function topbarOf(self)
    local tb = self and self.ui and self.ui.view and self.ui.view.topbar
    local legi = tb and tb.legi
    if legi and legi.getFontXHeightInfo then return legi end
end

PageTextInfo.getBookRemScale = function(self)
    local tb = topbarOf(self)
    if tb then return tb:getBookRemScale() end
    return Typography.bookRemScaleOf(self.ui)
end
PageTextInfo.resolveFace = function(self, name) return resolveFace(name) end
-- Loadable name (real file when it is found) of the face now in the book
PageTextInfo.getFaceName = function(self)
    local tb = topbarOf(self)
    if tb then return tb:getFaceName() end
    local face = currentFace(self.ui)
    return face and resolveFace(face) or nil
end

-- x-height of a face at the size now set (topbar.lua / legibility.lua: rem of the book included and, for the face now
-- in the book, checked against the page). raw = true: the font's own figures only
function PageTextInfo:getFontXHeightInfo(face, raw)
    local tb = topbarOf(self)
    if tb then return tb:getFontXHeightInfo(face, raw) end
    return Typography.rawFontXHeightInfo(self.ui, face)
end

-- Readability rating of a font (HIGH / MEDIUM / LOW) -------------------------
-- Looked up in readability_table.lua, generated by generateFontsInformation.py
-- (main.lua loads it into PageTextInfo.readability_table). Nothing is measured here.
-- The keys the script writes are the file name without extension and, when the
-- font's own names are different, its family / full / PostScript names, each with
-- and without spaces and with and without "-Regular". Every one of those spellings
-- is tried, for the face name the book uses and for the font file.
-- Returns the text of the table ("HIGH: large x-height 52%, ...") or nil.
-- Same name with case, spaces, hyphens, underscores... ignored: "Gentium-Book-Plus" and
-- "gentiumbookplus" are the same key. Built once from the table (sorted, so a clash
-- always resolves to the same key).
local function normName(name)
    return (name:lower():gsub("[^%w]", ""))
end
local _norm_index, _norm_index_of
local function normalizedIndex(t)
    if _norm_index_of ~= t then
        local keys = {}
        for k in pairs(t) do if type(k) == "string" then keys[#keys + 1] = k end end
        table.sort(keys)
        _norm_index = {}
        for __, k in ipairs(keys) do
            local n = normName(k)
            if n ~= "" and _norm_index[n] == nil then _norm_index[n] = k end
        end
        _norm_index_of = t
    end
    return _norm_index
end

local function readabilityText(face, path)
    local t = PageTextInfo.readability_table
    if type(t) ~= "table" then return nil end
    local tried, cands = {}, {}
    local function add(name)
        if name and name ~= "" and not tried[name] then
            tried[name] = true
            cands[#cands + 1] = name
        end
    end
    local base
    if type(path) == "string" then
        base = path:match("([^/]+)$")
        if base then base = base:gsub("%.%w+$", "") end
        add(base)
    end
    if type(face) == "string" then
        local nospace = face:gsub("%s+", "")
        add(face); add(nospace)
        add(face .. "-Regular"); add(nospace .. "-Regular")
    end
    -- 1) the exact spellings the script writes
    for __, name in ipairs(cands) do
        if t[name] then return t[name] end
    end
    -- 2) the same, ignoring case and punctuation
    local idx = normalizedIndex(t)
    -- (explicit calls: ipairs would stop at a nil `base`)
    local function byNorm(name)
        if type(name) ~= "string" or name == "" then return nil end
        local n = normName(name)
        local key = idx[n] or idx[n .. "regular"]
        return key and t[key] or nil
    end
    return byNorm(base) or byNorm(face)
end

-- Just the rating word ("HIGH") and the reason, split from the table text
local function splitReadability(text)
    if not text then return nil end
    local rating, why = text:match("^(%u+):%s*(.+)$")
    return rating or text:match("^(%u+)") or text, why
end

-- Public method (fonts menu, popup): rating, reason of a face (by name, and file path
-- when known), or nil when the font is not in the table
function PageTextInfo:getFontReadability(face, path)
    return splitReadability(readabilityText(face, path))
end

-- Set the font size without a notification, keeping configurables in sync.
function PageTextInfo:applyFontSizePt(pt)
    dlog("applyFontSizePt:", pt)
    setFontSize(self.ui, pt)
end

-- Empty stand-ins for things that no longer exist (the x-height size mode, the
-- rem/em compensation, the cache warm-ups). They are only here so that code in
-- main.lua and in the patches that still calls them doesn't fail.
function PageTextInfo:isXHeightMode() return false end
function PageTextInfo:applyDefaultXHeight() end
function PageTextInfo:hasRemStyles() return false end
function PageTextInfo:reapplyFontCompensation() end
function PageTextInfo:warmUpOnReady() end
function PageTextInfo:warmUpCaches() end

-- New books: seed KOReader's own defaults for margins with DEFAULTS.margins,
-- so a book without settings of its own opens on them (and the matching preset
-- button shows as active). Nothing hooks into the book opening: this only
-- writes KOReader's global defaults, and ONLY when none of them has ever been
-- set, so margins the user later chooses as default in KOReader are not
-- overwritten on the next start.
do
    local m = DEFAULTS.margins
    local unset = G_reader_settings:readSetting("copt_h_page_margins") == nil
        and G_reader_settings:readSetting("copt_t_page_margin") == nil
        and G_reader_settings:readSetting("copt_b_page_margin") == nil
    if unset then
        dlog("default margins: not set yet, saving as KOReader defaults")
        G_reader_settings:saveSetting("copt_h_page_margins", { m[1], m[3] })
        G_reader_settings:saveSetting("copt_t_page_margin", m[2])
        G_reader_settings:saveSetting("copt_b_page_margin", m[4])
        G_reader_settings:flush()
    end
end

-- Title ------------------------------------------------------------------

-- Leading factor, calculated exactly as the top bar does (toggleBar in topbar.lua):
-- 1.2em (the line-height of the converted books) times the size in px and the line
-- spacing, divided by the x-height in px. The word that follows ("balanced"...) is
-- the one of the top bar's own classifyLeading, so both always agree.
local function leadingText(ui, face, info)
    if not (info and info.mm and info.mm > 0) then return "n/a" end
    local conf = ui.document.configurable
    local dpi = Device:getDeviceScreenDPI() or Screen:getDPI()
    local size_px = math.floor(dpi * conf.font_size / 72 + 0.5)
    local x_height = info.mm * dpi / 25.4
    -- info.mm already has the rem factor of the book (the text is drawn that much smaller), and so has the 1.2 em
    -- line: both are multiplied by it, as the top bar does (without it the lF of rem books came out 1/rem too big)
    local topbar = ui.view and ui.view.topbar and ui.view.topbar.legi
    local lf
    if topbar and topbar.estimateLeading then
        lf = topbar:estimateLeading(size_px, info.rem, conf.line_spacing, x_height)
    end
    lf = lf or (1.2 * size_px * (info.rem or 1) * ((conf.line_spacing or 100) / 100)) / x_height
    local measured
    -- the font now in the book: the line spacing measured on the page, the same figure as the top bar
    if face == currentFace(ui) and topbar and topbar.getMeasuredLeading then
        local okm, m = pcall(topbar.getMeasuredLeading, topbar)
        if okm and m and m.lf then lf, measured = m.lf, true end
    end
    local text = string.format("%s%.2f", measured and "" or "~", lf)
    if topbar and topbar.classifyLeading then
        local ok, label = pcall(function()
            local face_base = Font:getFace(resolveFace(face), size_px, 0, true)
            local x_height2, ascender, descender = face_base.ftsize:getAscDesc()
            return topbar:classifyLeading(lf, x_height2, ascender, descender)
        end)
        if ok and label then text = text .. " (" .. label .. ")" end
    end
    return text
end

-- Returns two lines, each a list of segments:
--   face, size, x-height and leading  /  spacing, weight, contrast, hinting
local function buildTitleSegments(ui)
    local configurable = ui.document.configurable
    local pt = ui.font.configurable.font_size

    local line1 = {}
    local font_name = currentFace(ui)
    if font_name and font_name ~= "" then
        table.insert(line1, { text = font_name, bold = true })
        -- How good the font is: HIGH / MEDIUM / LOW (n/a when it is not in the table)
        local rating = splitReadability(readabilityText(font_name, resolveFace(font_name)))
        table.insert(line1, { text = " (" .. (rating or "n/a") .. ")" })
        table.insert(line1, { text = "  |  " })
    end
    table.insert(line1, { text = string.format("%gpt", pt), bold = true })
    table.insert(line1, { text = "  |  x-height " })
    -- Through getFontXHeightInfo, so the rem scale of the book's text is applied
    -- (through the plugin instance when there is one, so the current font gets the x-height checked against the page)
    local pti = ui.pagetextinfo
    local info = PageTextInfo.getFontXHeightInfo(pti or { ui = ui }, font_name)
    table.insert(line1, { text = info and string.format("%s%.2fmm%s", info.estimated and "~" or "", info.mm,
        info.rem and " (rem)" or "") or "n/a", bold = true })
    -- Leading, next to the x-height (same value as the top bar's "lF")
    table.insert(line1, { text = "  |  leading " })
    table.insert(line1, { text = leadingText(ui, font_name, info), bold = true })

    local line2 = {}
    local weight = configurable.font_base_weight or 0
    local idx = getContrast(ui)
    local gamma = GAMMA_TABLE[idx + 1]
    local hinting_names = { [0] = "off", [1] = "native", [2] = "auto" }
    -- Line spacing in em, same convention as LINE_SPACINGS (100% = 1.2em, as
    -- every line-height of the converted books is 1.2). Rounded to the 0.05em grid
    -- of the fine step; trailing zero dropped (1.10 -> 1.1, 1.25 stays)
    local spacing_em = 1.2 * (configurable.line_spacing or 100) / 100
    local em_txt = string.format("%.2f", math.floor(spacing_em / SPACING_STEP_EM + 0.5) * SPACING_STEP_EM)
    em_txt = em_txt:gsub("0$", "")
    table.insert(line2, { text = "spacing " .. em_txt .. "em", bold = true })
    table.insert(line2, { text = "  |  " })
    table.insert(line2, { text = string.format("weight %g", weight), bold = true })
    table.insert(line2, { text = "  |  " })
    table.insert(line2, { text = "contrast " .. (gamma and string.format("%g", gamma) or tostring(idx)), bold = true })
    table.insert(line2, { text = "  |  " })
    table.insert(line2, { text = "hinting " .. (hinting_names[getHinting(ui)] or "?"), bold = true })

    return { line1, line2 }
end

-- Dialog -----------------------------------------------------------------

function PageTextInfo:onShowSettingsMenu()
    local Blitbuffer = require("ffi/blitbuffer")
    local Geom = require("ui/geometry")
    local GestureRange = require("ui/gesturerange")
    local Size = require("ui/size")
    local UIManager = require("ui/uimanager")
    local TextWidget = require("ui/widget/textwidget")
    local FrameContainer = require("ui/widget/container/framecontainer")
    local InputContainer = require("ui/widget/container/inputcontainer")
    local HorizontalGroup = require("ui/widget/horizontalgroup")
    local VerticalGroup = require("ui/widget/verticalgroup")
    local HorizontalSpan = require("ui/widget/horizontalspan")
    local VerticalSpan = require("ui/widget/verticalspan")
    local LineWidget = require("ui/widget/linewidget")
    local LeftContainer = require("ui/widget/container/leftcontainer")
    local CenterContainer = require("ui/widget/container/centercontainer")

    local ui = self.ui
    if not ui or not ui.document or ui.paging or not ui.font or not ui.typeset then
        dlog("onShowSettingsMenu: skipped, not a reflowable book")
        return true
    end
    dlog("onShowSettingsMenu: open, reopen=", self.settings_dialog ~= nil)

    local old_dialog = self.settings_dialog
    -- The old window may have been moved: its real area is the one of its frame
    local old_area = old_dialog and ((old_dialog.frame and old_dialog.frame.dimen) or old_dialog.frame_rect)
    local old_region = old_area and old_area:copy()
    -- Keep the position while the menu is reopened after a button
    if old_dialog and old_dialog.movable then
        self.settings_offset = old_dialog.movable:getMovedOffset()
    end
    self.settings_dialog = nil

    local screen = Screen:getSize()

    -- Layout metrics (scaled to the screen DPI). Each row is a label on the left
    -- and the buttons on the right, so the section captions no longer take a
    -- line of their own and the buttons can be bigger.
    local frame_w = math.floor(screen.w * WINDOW_W_RATIO)
    local outer_pad = Screen:scaleBySize(8)
    -- Inner width available for rows (window width minus padding and border)
    local dialog_w = frame_w - 2 * (outer_pad + Size.border.window)
    local gap = Screen:scaleBySize(5)   -- space between buttons and between rows
    local thin = Screen:scaleBySize(1)
    local label_w = math.floor(dialog_w * 0.2)   -- column with the section labels
    local buttons_w = dialog_w - label_w - gap   -- width left for the buttons of a row
    local buttons = {}
    local label_hits = {}   -- labels that can be tapped (the row's on_label_tap): { frame, callback }

    local menu_rows = buildRows(ui)
    -- The biggest font size at which every button text fits in its button. It is
    -- the same for all the buttons, so the menu looks even. Bold is measured
    -- because the active button is bold.
    local btn_size = BTN_FONT_SIZE
    for __, row_def in ipairs(menu_rows) do
        local n = #row_def
        if n > 0 then
            local max_w = math.floor((buttons_w - gap * (n - 1)) / n) - 2 * Size.padding.small
            for __, b in ipairs(row_def) do
                -- the squares of weight / contrast have no text to fit
                while not b.square and btn_size > BTN_FONT_MIN do
                    if textWidth(b.text, btn_size, true) <= max_w then break end
                    btn_size = btn_size - 1
                end
            end
        end
    end
    -- The biggest label size at which every section label fits its column
    local label_size = LABEL_FONT_SIZE
    for __, row_def in ipairs(menu_rows) do
        if row_def.title then
            while label_size > LABEL_FONT_MIN do
                if textWidth(row_def.title, label_size, false) <= label_w - 2 * gap then break end
                label_size = label_size - 1
            end
        end
    end
    local font_px = Screen:scaleBySize(btn_size)
    local cell_h = math.floor(font_px * 1.8)   -- button height

    local dialog = InputContainer:new{
        dimen = Geom:new{ x = 0, y = 0, w = screen.w, h = screen.h },
        -- Double tap off while this window is on top. KOReader works it out again
        -- every time a widget is closed (UIManager:close) from the topmost widget that
        -- states it, and this one stated nothing: the reader below (with double tap
        -- on) won, so after the window was reopened (show new, close old) taps were
        -- delayed and a second quick tap came as "double_tap", which nobody handled.
        disable_double_tap = true,
        ges_events = {
            Tap = { GestureRange:new{ ges = "tap",
                range = Geom:new{ x = 0, y = 0, w = screen.w, h = screen.h } } },
            Hold = { GestureRange:new{ ges = "hold",
                range = Geom:new{ x = 0, y = 0, w = screen.w, h = screen.h } } },
        },
        key_events = Device:hasKeys() and { Close = { { Device.input.group.Back } } } or {},
    }

    local label_face = Font:getFace("cfont", label_size)
    local btn_face = Font:getFace("cfont", btn_size)

    local grid = VerticalGroup:new{ align = "center" }
    for __, row_def in ipairs(menu_rows) do
        local n = #row_def
        if n > 0 then
            local cell_w = math.floor((buttons_w - gap * (n - 1)) / n)
            local row = HorizontalGroup:new{}

            -- Section label on the left (blank when the row continues the one above)
            if row_def.title then
                -- The value of a level row (weight / contrast) goes after its name on the same line, in the same
                -- font but black, so it reads as "Weight 0" without making the row taller than its bars.
                local value_w
                if row_def.value then
                    value_w = TextWidget:new{ text = row_def.value, face = label_face,
                        fgcolor = Blitbuffer.COLOR_BLACK }
                end
                local value_space = value_w and (value_w:getSize().w + Screen:scaleBySize(6)) or 0
                local label = TextWidget:new{
                    text = row_def.title,
                    face = label_face,
                    fgcolor = Blitbuffer.COLOR_DARK_GRAY,
                    max_width = math.max(1, label_w - gap - value_space),
                }
                if value_w then
                    label = HorizontalGroup:new{
                        align = "center",
                        label,
                        HorizontalSpan:new{ width = Screen:scaleBySize(6) },
                        value_w,
                    }
                end
                local label_cell = LeftContainer:new{
                    dimen = Geom:new{ w = label_w, h = cell_h },
                    HorizontalGroup:new{
                        HorizontalSpan:new{ width = gap },
                        label,
                    },
                }
                if row_def.on_label_tap then
                    -- the whole cell of the label is the tap target (a frame without border: it knows where it is painted)
                    label_cell = FrameContainer:new{ bordersize = 0, margin = 0, padding = 0, label_cell }
                    table.insert(label_hits, { frame = label_cell, callback = row_def.on_label_tap })
                end
                table.insert(row, label_cell)
            else
                table.insert(row, HorizontalSpan:new{ width = label_w })
            end
            table.insert(row, HorizontalSpan:new{ width = gap })

            for j, b in ipairs(row_def) do
                if j > 1 then table.insert(row, HorizontalSpan:new{ width = gap }) end
                if b.square then
                    -- A bar of a level meter (weight / contrast): as wide as its cell, taller the higher its value
                    -- (from a third of the height to all of it), bottom aligned, black up to the value now set and
                    -- white with a black outline after it. The whole cell is the tap target (hit), the bar is what
                    -- changes (frame).
                    -- No grey fill: on e-ink a pixel going from black to grey (or back) makes the controller use a
                    -- flashing waveform (GC16), so the bar went white for an instant before turning grey. Black <->
                    -- white is drawn with the fast waveform, without the flash, like the text buttons. The outline
                    -- is always black, so its pixels never change.
                    local max_h = math.floor(cell_h * 0.78)
                    local bar_h = math.max(math.floor(max_h / 3),
                        math.floor(max_h * (1 + 2 * (b.level_k - 1) / math.max(1, b.level_n - 1)) / 3))
                    local bar_border = math.max(1, thin)
                    local bar = FrameContainer:new{
                        bordersize = bar_border,
                        color = Blitbuffer.COLOR_BLACK,
                        background = b.active and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_WHITE,
                        radius = Screen:scaleBySize(3),
                        margin = 0,
                        padding = 0,
                        HorizontalSpan:new{ width = cell_w - 2 * bar_border },
                    }
                    bar[1].getSize = function()
                        return Geom:new{ w = cell_w - 2 * bar_border, h = bar_h - 2 * bar_border }
                    end
                    local BottomContainer = require("ui/widget/container/bottomcontainer")
                    local hit = FrameContainer:new{
                        bordersize = 0, margin = 0, padding = 0,
                        CenterContainer:new{
                            dimen = Geom:new{ w = cell_w, h = cell_h },
                            BottomContainer:new{ dimen = Geom:new{ w = cell_w, h = max_h }, bar },
                        },
                    }
                    table.insert(row, hit)
                    table.insert(buttons, { frame = bar, hit = hit, square = true, callback = b.callback,
                        text = b.text, batched = b.batched, active = b.active and true or false })
                else
                -- Rounded buttons. The active one is inverted (white text on black),
                -- which reads much better on e-ink than a thicker border.
                -- Shrink the font of a button whose text doesn't fit its cell, so
                -- a label is never cut
                local this_face = btn_face
                do
                    local avail = cell_w - 2 * Size.padding.small
                    local size = btn_size
                    while size > 8 do
                        if textWidth(b.text, size, b.active) <= avail then break end
                        size = size - 1
                    end
                    if size ~= btn_size then this_face = Font:getFace("cfont", size) end
                end
                local text_w = TextWidget:new{
                    text = b.text,
                    face = this_face,
                    fgcolor = b.active and Blitbuffer.COLOR_WHITE or Blitbuffer.COLOR_BLACK,
                    bold = b.active and true or false,
                    max_width = cell_w - 2 * Size.padding.small,
                }
                local frame = FrameContainer:new{
                    bordersize = thin,
                    color = b.active and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_DARK_GRAY,
                    background = b.active and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_WHITE,
                    radius = Size.radius.button,
                    margin = 0,
                    padding = 0,
                    CenterContainer:new{
                        dimen = Geom:new{ w = cell_w - 2 * thin, h = cell_h - 2 * thin },
                        text_w,
                    },
                }
                table.insert(row, frame)
                table.insert(buttons, { frame = frame, callback = b.callback, text = b.text,
                    open_fonts = b.open_fonts, rotate = b.rotate, batched = b.batched,
                    repeatable = b.repeatable, no_remember = b.no_remember,
                    after = b.after, xh_target = b.xh_target,
                    text_w = text_w, active = b.active and true or false })
                end
            end
            table.insert(grid, row)
            table.insert(grid, VerticalSpan:new{ width = gap })
        end
    end

    local title_lines = buildTitleSegments(ui)
    -- The biggest title size at which the longest line fits the window
    local title_size = TITLE_FONT_SIZE
    while title_size > TITLE_FONT_MIN do
        local widest = 0
        for __, line in ipairs(title_lines) do
            local w = 0
            for __, seg in ipairs(line) do
                w = w + textWidth(seg.text, title_size, seg.bold)
            end
            widest = math.max(widest, w)
        end
        if widest <= dialog_w - 2 * gap then break end
        title_size = title_size - 1
    end
    local title_face = Font:getFace("cfont", title_size)
    -- Line height of the title: it follows the title font, not the buttons
    local line_h = math.floor(Screen:scaleBySize(title_size) * 1.6 * 0.85)
    local title_rows = VerticalGroup:new{ align = "center" }
    for __, line in ipairs(title_lines) do
        local group = HorizontalGroup:new{}
        for __, seg in ipairs(line) do
            table.insert(group, TextWidget:new{
                text = seg.text,
                face = title_face,
                bold = seg.bold or false,
            })
        end
        table.insert(title_rows, CenterContainer:new{
            dimen = Geom:new{ w = dialog_w, h = line_h },
            group,
        })
    end
    -- Title block with a thin separator below it (tap / long press target)
    local title_frame = FrameContainer:new{
        bordersize = 0, margin = 0, padding = 0,
        VerticalGroup:new{
            align = "center",
            title_rows,
            VerticalSpan:new{ width = gap },
            LineWidget:new{
                dimen = Geom:new{ w = dialog_w, h = thin },
                background = Blitbuffer.COLOR_DARK_GRAY,
            },
            VerticalSpan:new{ width = gap },
        },
    }

    local frame = FrameContainer:new{
        background = Blitbuffer.COLOR_WHITE,
        bordersize = Size.border.window,
        radius = Size.radius.window,
        padding = outer_pad,
        margin = 0,
        VerticalGroup:new{
            align = "center",
            title_frame,
            grid,
        },
    }
    -- Anchored to the bottom of the screen so the top of the page stays visible
    -- while changing font / spacing / weight
    -- The window can be moved: swipe or drag it. (Hold is not used for moving, because a
    -- long press on the title saves the default font.)
    local BottomContainer = require("ui/widget/container/bottomcontainer")
    local MovableContainer = require("ui/widget/container/movablecontainer")
    local movable = MovableContainer:new{
        frame,
        ignore_events = { "hold", "hold_pan", "hold_release" },
    }
    if self.settings_offset then movable:setMovedOffset(self.settings_offset) end
    dialog[1] = BottomContainer:new{
        dimen = Geom:new{ w = screen.w, h = screen.h },
        movable,
    }
    dialog.movable = movable
    dialog.frame = frame

    local fsize = frame:getSize()
    local offset = movable:getMovedOffset()
    local frame_rect = Geom:new{
        x = math.floor((screen.w - fsize.w) / 2) + offset.x,
        y = screen.h - fsize.h + offset.y,
        w = fsize.w, h = fsize.h,
    }

    function dialog:onTap(arg, ges)
        -- Tap on the title: open the reference popup from typography_popup.lua
        if title_frame.dimen and ges.pos:intersectWith(title_frame.dimen) then
            -- A change is being applied: the book is not laid out yet and the x-height
            -- the popup would show (and keep in its cache) is not the final one
            if self.plugin.settings_busy then return true end
            local plugin_ui = self.plugin.ui
            if plugin_ui and plugin_ui.onShowTypographyReference then
                plugin_ui:onShowTypographyReference()
            else
                require("logger").warn("[PTI] onShowTypographyReference not available")
            end
            return true
        end

        -- Tap on a label with an action (Fine size: table of x-heights). It is not a change, so the menu is not locked
        for __, lh in ipairs(label_hits) do
            local area = lh.frame.dimen
            if area and ges.pos:intersectWith(area) then
                if self.plugin.settings_busy then return true end
                local okl, errl = pcall(lh.callback, self.plugin.ui)
                if not okl then require("logger").warn("[PTI] label tap failed:", errl) end
                return true
            end
        end

        for __, b in ipairs(buttons) do
            local area = (b.hit or b.frame).dimen
            if area and ges.pos:intersectWith(area) then
                -- Font face: swap this window for the fonts menu
                if b.open_fonts then
                    local plugin = self.plugin
                    if plugin.onShowFonts then
                        close(plugin)
                        -- Tells the fonts menu to reopen this menu when it closes
                        plugin.fonts_from_settings = true
                        UIManager:nextTick(function() plugin:onShowFonts() end)
                    else
                        require("logger").warn("[PTI] onShowFonts not available (font_selection_menu not loaded)")
                    end
                    return true
                end
                -- Screen rotation: the window never disappears. The screen size is
                -- already the new one when the rotation call returns, so the new window
                -- is built right away (show new, close old, in one go) at its place.
                if b.rotate then
                    local plugin = self.plugin
                    if plugin.settings_busy then return true end
                    plugin.settings_busy = true
                    plugin.settings_rotating = true   -- the input stays inhibited for this one
                    UIManager:tickAfterNext(function()
                        local ok, err = pcall(b.callback, plugin.ui)
                        dlog("settings menu rotate:", ok and "OK" or err)
                        -- Normally the window already rebuilt itself from the resize
                        -- event; this only catches the case where that event didn't come
                        rebuildIfResized(plugin, plugin.settings_dialog)
                        releaseBusy(plugin)
                    end)
                    return true
                end
                -- A change is being applied: the taps that come meanwhile are remembered
                -- and applied together afterwards (see applyButtons), except "Reset
                -- defaults". Kept in the plugin, because the dialog is replaced by a new
                -- one after every change.
                local plugin = self.plugin
                if plugin.settings_busy then
                    if not b.no_remember and not plugin.settings_close_pending then
                        local q = plugin.settings_queue or {}
                        if #q < MAX_QUEUED_TAPS then q[#q + 1] = b end
                        plugin.settings_queue = q
                        dlog("settings menu tap remembered:", b.text, "remembered=", #q)
                    end
                    return true
                end
                applyButtons(plugin, { b })
                return true
            end
        end
        -- Tap outside the window (it may have been moved: use where it is painted)
        if not ges.pos:intersectWith(frame.dimen or frame_rect) then
            if self.plugin.settings_busy then
                self.plugin.settings_close_pending = true   -- closed when the change ends
            else
                close(self.plugin)
            end
        end
        return true
    end

    -- Long press inside the window:
    --   * on a size preset (~1.5 ... ~1.9): the preset is applied (nothing happens if it already is) and the size it
    --     gives (as px, saved as pt) and the face now in the book become the defaults (saveSizeAsDefault)
    --   * on the title: the face now in the book becomes the default face
    function dialog:onHold(arg, ges)
        local plugin = self.plugin
        for __, b in ipairs(buttons) do
            local area = b.xh_target and b.frame.dimen
            if area and ges.pos:intersectWith(area) then
                -- a change is being applied: the size is not final yet
                if plugin.settings_busy then return true end
                -- Applied like a tap, in the same pass: the book is laid out by the time the size is saved
                applyButtons(plugin, { {
                    text = b.text .. " (hold)",
                    no_remember = true,
                    callback = function(u)
                        b.callback(u)
                        plugin.settings_default_msg = saveSizeAsDefault(u, b.xh_target)
                    end,
                } })
                return true
            end
        end
        if not (title_frame.dimen and ges.pos:intersectWith(title_frame.dimen)) then
            return true
        end
        local ok, face = pcall(saveCurrentFontAsDefault, plugin.ui)
        local text
        if ok and face then
            text = string.format("Default font saved:\n%s\n(default x-height: %.2fmm)", face, defaultXHeight())
        else
            -- face holds the error message when pcall fails
            require("logger").warn("[PTI] saveCurrentFontAsDefault failed:", face)
            text = "Could not save the default font"
        end

        -- Reopen the menu first, then show the message box on top of it in a
        -- later tick, so the menu can't be painted over the message
        UIManager:tickAfterNext(function()
            plugin:onShowSettingsMenu()
            UIManager:nextTick(function()
                local InfoMessage = require("ui/widget/infomessage")
                UIManager:show(InfoMessage:new{ text = text })
            end)
        end)
        return true
    end

    -- Invert the buttons that are active now and restore the ones that are not (same
    -- look as when the menu is built), without rebuilding it. The bold of the active
    -- button and the title are refreshed by the rebuild that follows.
    function dialog:syncButtonStates(book_ui)
        local region
        local i = 0
        for __, row_def in ipairs(buildRows(book_ui)) do
            for __, b in ipairs(row_def) do
                i = i + 1
                local btn = buttons[i]
                local on = b.active and true or false
                if btn and btn.active ~= on and btn.frame.dimen then
                    btn.active = on
                    btn.frame.background = on and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_WHITE
                    -- the bars of weight / contrast keep their black outline (see the bars in onShowSettingsMenu)
                    btn.frame.color = (on or btn.square) and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_DARK_GRAY
                    if btn.text_w then btn.text_w.fgcolor = on and Blitbuffer.COLOR_WHITE or Blitbuffer.COLOR_BLACK end
                    region = region and region:combine(btn.frame.dimen) or btn.frame.dimen:copy()
                end
            end
        end
        if region then UIManager:setDirty(self, "ui", region) end
    end

    -- Back key: like a tap outside, it waits for a change in progress to finish
    function dialog:onClose()
        if self.plugin.settings_busy then
            self.plugin.settings_close_pending = true
        else
            close(self.plugin)
        end
        return true
    end

    -- Screen rotated: replace this window before anything is painted at the new size
    function dialog:onScreenResize() rebuildIfResized(self.plugin, self) end
    function dialog:onSetDimensions() rebuildIfResized(self.plugin, self) end

    dialog.built_w = screen.w
    dialog.plugin = self
    dialog.frame_rect = frame_rect
    self.settings_dialog = dialog
    active_plugin = self

    local region = frame_rect
    if old_region then region = region:combine(old_region) end
    UIManager:show(dialog, "ui", region)
    if old_dialog then UIManager:close(old_dialog, "ui", region) end
    return true
end

end -- return function(PageTextInfo)
