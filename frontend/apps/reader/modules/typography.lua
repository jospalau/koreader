--[[--
Typography of the book on screen: the figures everyone shows, in one place.

  - x-height of the font at the size now set, with the rem factor of the book (calibre.lua, or the CSS of the epub),
    asked to the engine / FreeType, and checked against the x-height measured on the page
  - line spacing: lF = distance between baselines / x-height, safe_min, the bands (compact, balanced, airy...), the
    word and the 1.2 em estimate
  - characters per line, measured on the text of the page
  - measuring the page with legibility.lua (pixel analysis and grade), a few pages after each settings change
  - the averages of the reading session for the statistics database

The top bar (topbar.lua), which is always there, owns one:  topbar.legi = Typography.new{ ui = ui, topbar = topbar }
and everybody asks it through the top bar: topbar.legi:getMeasuredLeading(), topbar.legi:getFontXHeightInfo(face)...
]]

local Legibility = require("apps/reader/modules/legibility")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")

local Typography = {}
Typography.__index = Typography

function Typography.new(o)
    local self = setmetatable(o or {}, Typography)
    return self
end

-- The legibility module (pixel analysis and grade)
function Typography:getLegibilityModule() return Legibility end

local Device = require("device")
local Font = require("ui/font")
local Screen = Device.screen

local DEBUG_LOG = false
local function dlog(...)
    if DEBUG_LOG then require("logger").dbg("[Legibility]", ...) end
end

-- Real pixels per inch of the screen, to turn pixel rows into millimetres: see physical_dpi.lua (the DPI the system
-- reports on Android is not the real ppi of the panel). pt -> px conversions keep the system DPI.
local screenDPI = require("physical_dpi")

-- Name of the face the book is using now
local function currentFace(ui)
    return ui and ui.font and ui.font.font_face
end

-- Font hinting: 0 = off, 1 = native, 2 = auto (KOReader's "Font Hinting" option)
local function getHinting(ui)
    return ui.document.configurable.font_hinting
        or G_reader_settings:readSetting("copt_font_hinting")
        or 2
end

-- State of a style tweak by its id: the book's own choice wins over the global one
local function tweakIdOn(st, id)
    if not (st and id) then return false end
    local t = st.doc_tweaks
    if t and t[id] ~= nil then return t[id] and true or false end
    t = st.global_tweaks
    return (t and t[id]) and true or false
end

-- x-height of a font ------------------------------------------------------
-- The simplest measurement: the x-height stored in the font file (what
-- face.ftsize:getXHeight() returns), read ONCE per face and cached. It is a
-- fraction of the em, so for any size:  x-height (mm) = ratio * pt * 25.4 / 72.

local FontList = require("fontlist")
local _face_cache = {}   -- [family name] = path or guessed name

-- Real file of the Regular style of a family, found through KOReader's
-- font list. Falls back to the old "Name-Regular" guess.
local function resolveFace(raw_name)
    if _face_cache[raw_name] then return _face_cache[raw_name] end
    local function norm(s) return (s:gsub("%s+", ""):lower()) end
    local want = norm(raw_name)

    FontList:getFontList()   -- makes sure fontinfo is filled
    local best, any
    for path, info in pairs(FontList.fontinfo or {}) do
        for __, f in ipairs(info) do
            if f.name and norm(f.name) == want then
                -- tie-break on path so the result doesn't depend on pairs() order
                if not f.bold and not f.italic then
                    if not best or path < best then best = path end
                elseif not any or path < any then
                    any = path
                end
            end
        end
    end

    -- No family called like that: look at the file names ("NV_Scarlet-Regular.ttf" for
    -- "NVScarlet"), ignoring case and everything that is not a letter or a digit
    if not best and not any then
        local function alnum(x) return (x:lower():gsub("[^%w]", "")) end
        local w = alnum(raw_name)
        for path in pairs(FontList.fontinfo or {}) do
            local stem = alnum((path:match("([^/]+)$") or path):gsub("%.%w+$", ""))
            if stem == w .. "regular" or stem == w then
                if not best or path < best then best = path end
            end
        end
    end

    -- Only cache real matches. The "Name-Regular" guess is not cached
    -- (the font list may not be ready yet).
    if best or any then
        _face_cache[raw_name] = best or any
        return best or any
    end
    return (raw_name:gsub("%s+", "") .. "-Regular")
end

-- Font:getFace keeps every face it loads in Font.faces for good, and a face is a
-- whole font file mapped in memory. The face made only to read the x-height is
-- taken out of that cache right away.
local function releaseFace(face)
    if not face then return end
    local faces = Font.faces
    if type(faces) == "table" then
        for k, v in pairs(faces) do
            if v == face then faces[k] = nil; break end
        end
    end
end

local XH_READ_PX = 100
local _ratio_cache = {}   -- [font file] = x-height / em  (false when it can't be read)

local function xHeightRatioOfPath(path)
    local cached = _ratio_cache[path]
    if cached ~= nil then return cached or nil end
    local ratio = false
    local face = Font:getFace(path, XH_READ_PX, 0, true)
    if face and face.ftsize then
        local size = face.size or XH_READ_PX
        local ok, xh = pcall(function() return face.ftsize:getXHeight() end)
        if ok and xh and xh > 0 and size > 0 then
            ratio = ((xh < 1) and xh or (xh / size))
        end
    end
    releaseFace(face)
    _ratio_cache[path] = ratio
    dlog("xHeightRatio:", path, "->", ratio)
    return ratio or nil
end

-- Rows of the x-height as crengine draws them --------------------------------
-- What the eye sees is a whole number of pixel rows, not the design value of the
-- font file: crengine draws whole pixel sizes, and the hinting snaps the letters to
-- the pixel grid. So the number shown is the height in rows of the typical letters
-- (round ones included, the way the eye judges them), measured at the pixel size
-- really drawn and with the hinting in use:
--   1) asked to the engine itself (patched koreader-base: doc:getGlyphTops, only for
--      the face now in the book);
--   2) else FreeType, opened directly with the load flags crengine uses for the
--      hinting mode (shown with a "~"; it does not apply the base weight);
--   3) else the design value ratio * px (also "~").

-- Letters whose top is at the x-height, with their frequency in English text (%)
local TYPICAL_LETTERS = {
    e = 12.7, a = 8.2, o = 7.5, n = 6.7, s = 6.3, r = 6.0, c = 2.8, u = 2.8,
    m = 2.4, w = 2.4, g = 2.0, y = 2.0, p = 1.9, v = 1.0, x = 0.15, q = 0.1, z = 0.07,
}

-- The round letters (e a o s c g...) overshoot the x-height line a little and the arches of n m r too, so the rows
-- above are about 3-5% taller than the design x-height. true = measure only letters with a flat top at the x-height
-- (u v w x z), the classic typographic x-height. Changes the figures: keep it as it is to stay comparable with the
-- sessions already saved in the statistics database.
local XH_FLAT_LETTERS_ONLY = false
local FLAT_LETTERS = { u = 2.8, w = 2.4, v = 1.0, x = 0.15, z = 0.07 }
local XH_LETTERS = XH_FLAT_LETTERS_ONLY and FLAT_LETTERS or TYPICAL_LETTERS

local function weightedMedian(tops)   -- tops: { { top, weight }, ... }
    if #tops == 0 then return nil end
    table.sort(tops, function(a, b) return a[1] < b[1] end)
    local total = 0
    for __, t in ipairs(tops) do total = total + t[2] end
    local acc = 0
    for __, t in ipairs(tops) do
        acc = acc + t[2]
        if acc >= total / 2 then return t[1] end
    end
    return tops[#tops][1]
end

-- The load flags crengine uses (lvfntman.cpp): [hinting mode] = flags
local FT_LOAD_NO_HINTING, FT_LOAD_RENDER = 0x2, 0x4
local FT_LOAD_FORCE_AUTOHINT, FT_LOAD_NO_AUTOHINT = 0x20, 0x8000
local FT_LOAD_TARGET_LIGHT = 0x10000
local HINT_LOAD_FLAGS = {
    [0] = FT_LOAD_RENDER + FT_LOAD_TARGET_LIGHT + FT_LOAD_NO_AUTOHINT + FT_LOAD_NO_HINTING,   -- off
    [1] = FT_LOAD_RENDER + FT_LOAD_TARGET_LIGHT + FT_LOAD_NO_AUTOHINT,                        -- native
    [2] = FT_LOAD_RENDER + FT_LOAD_TARGET_LIGHT + FT_LOAD_FORCE_AUTOHINT,                     -- auto
}

-- Same library KOReader's own ffi/freetype.lua uses; the load name changes with the
-- version / platform, so several are tried. Loaded and initialised once.
local _ft   -- { ffi, lib, library }, or false when FreeType can't be reached
local function getFreeType()
    if _ft ~= nil then return _ft or nil end
    _ft = false
    local ok = pcall(function()
        local ffi = require("ffi")
        require("ffi/freetype_h")   -- C declarations (FT_Library, FT_Face, ...)
        pcall(require, "ffi/loadlib")
        local lib
        for __, try in ipairs({
            function() return ffi.loadlib("freetype", "6") end,
            function() return ffi.load("freetype") end,
            function() return ffi.load("libs/libfreetype.so.6") end,
            function() return ffi.load("libfreetype.so.6") end,
        }) do
            local ok2, l = pcall(try)
            if ok2 and l then lib = l; break end
        end
        if not lib then return end
        local library = ffi.new("FT_Library[1]")   -- one for the whole session
        if lib.FT_Init_FreeType(library) == 0 then
            _ft = { ffi = ffi, lib = lib, library = library }
        end
    end)
    if not ok then _ft = false end
    return _ft or nil
end

local _rows_cache = {}   -- [key] = rows, or false when it can't be measured

-- Rows of the typical letters at `px`, loaded straight through FreeType
local function freeTypeRows(path, px, hint)
    local flags = HINT_LOAD_FLAGS[hint]
    if not flags or type(path) ~= "string" or not path:find("/", 1, true) then return nil end
    local key = path .. "|" .. hint .. "|" .. px .. "|ft"
    if _rows_cache[key] ~= nil then return _rows_cache[key] or nil end
    local rows = false
    pcall(function()
        local ft = getFreeType()
        if not ft then return end
        local face = ft.ffi.new("FT_Face[1]")
        pcall(function()
            if ft.lib.FT_New_Face(ft.library[0], path, 0, face) ~= 0 then return end
            if ft.lib.FT_Set_Pixel_Sizes(face[0], 0, px) ~= 0 then return end
            local tops = {}
            for ch, w in pairs(XH_LETTERS) do
                local gi = ft.lib.FT_Get_Char_Index(face[0], string.byte(ch))
                if gi ~= 0 and ft.lib.FT_Load_Glyph(face[0], gi, flags) == 0 then
                    local t = tonumber(face[0].glyph.bitmap_top)
                    if t and t > 0 then tops[#tops + 1] = { t, w } end
                end
            end
            rows = weightedMedian(tops) or false
        end)
        -- Always release the face, even if the measurement failed
        if face[0] ~= nil then pcall(function() ft.lib.FT_Done_Face(face[0]) end) end
    end)
    _rows_cache[key] = rows
    return rows or nil
end

-- Rows of the typical letters asked to the engine for the face now in the book
-- (needs the getGlyphTops patch; nil without it, or when the engine scaled the size)
local _letters
local function engineRows(ui, px, hint)
    local d = ui.document and ui.document._document
    if not (d and d.getGlyphTops) then
        dlog("engineRows: doc:getGlyphTops is NOT available")
        return nil
    end
    local weight = ui.document.configurable.font_base_weight or 0
    local key = tostring(ui.font and ui.font.font_face) .. "|" .. hint .. "|" .. px .. "|" .. weight .. "|eng"
    if _rows_cache[key] ~= nil then return _rows_cache[key] or nil end
    if not _letters then
        local l = {}
        for ch in pairs(XH_LETTERS) do l[#l + 1] = ch end
        _letters = table.concat(l)
    end
    local rows = false
    local ok, t, used = pcall(d.getGlyphTops, d, _letters, px)
    dlog("engineRows: asked px=", px, "used=", used, "ok=", ok)
    if ok and type(t) == "table" and used == px then
        local tops = {}
        for ch, w in pairs(XH_LETTERS) do
            local v = t[ch]
            if v and v > 0 then tops[#tops + 1] = { v, w } end
        end
        rows = weightedMedian(tops) or false
    end
    _rows_cache[key] = rows
    return rows or nil
end

-- Public method (used by the fonts menu in font_selection_menu.lua): x-height of a
-- face (by name) at the size now set in the book. Returns { ratio, mm, pt, px, rows,
-- estimated } or nil when it can't be read. `ratio` is the design x-height as a
-- fraction of the em (from the font file); `mm` is the one drawn (rows of pixels).
-- `estimated` is true when it did not come from the engine.
-- px_at (optional): the chosen size in px to measure at, instead of the one now set in the book (the size presets of
-- the settings menu look at the sizes around the current one)
local function xHeightInfo(ui, face, scale, px_at)
    if not (ui and ui.document and face) then return nil end
    local t0 = os.clock()
    local ok, info = pcall(function()
        local path = resolveFace(face)
        local ratio = xHeightRatioOfPath(path)
        if not ratio then return nil end
        local pt = ui.font.configurable.font_size
        local dpi = screenDPI()
        dlog("dpi used:", dpi, "| reported:", Device:getDeviceScreenDPI(), "| Screen:getDPI():", Screen:getDPI(),
            "| screen px:", Screen:getWidth(), Screen:getHeight())
        -- Pixel size really drawn (whole pixels, as crengine does it)
        local px
        local okp, n = pcall(function() return ui.document._document:getFontSize() end)
        if px_at then px = px_at
        elseif okp and n and n > 0 then px = n else px = math.floor((Device:getDeviceScreenDPI() or Screen:getDPI()) * pt / 72 + 1e-6) end
        -- Book text in rem: the pixel size really drawn is the chosen one times the factor
        if scale then px = math.max(1, math.floor(px * scale + 0.5)) end
        local hint = getHinting(ui)
        local rows, estimated
        if face == currentFace(ui) then rows = engineRows(ui, px, hint) end
        if not rows then
            rows = freeTypeRows(path, px, hint)
            estimated = true
        end
        if not rows then rows = ratio * px end
        dlog("xHeightInfo:", face, "px=", px, "hint=", hint,
            "weight=", ui.document.configurable.font_base_weight, "rows=", rows,
            estimated and "(FreeType/design)" or "(engine)", string.format("%.1f ms", (os.clock() - t0) * 1000))
        return { ratio = ratio, mm = rows * 25.4 / dpi, pt = pt, px = px, rows = rows,
                 estimated = estimated and true or false }
    end)
    if not ok then
        require("logger").warn("[PTI] getFontXHeightInfo failed:", info)
        return nil
    end
    return info
end

-- rem scale of the book's main text ---------------------------------------------
-- Many epubs set the main text in rem (0.88rem, 0.75rem...), so what is really on
-- screen is smaller than the size chosen. The book's own style is read here (once
-- per book, cached): the stylesheets and a sample of the larger chapters of the epub.
-- The class most used by the main text (p, div, li, blockquote) with a font-size in rem
-- gives the factor. The x-height shown is multiplied by it, unless a style tweak that
-- puts the main text at the chosen size is on ("Reset main text font size" or
-- "Ignore publisher font sizes").
local REM_MIN_SHARE = 0.30   -- the class must be on at least 30% of the main text blocks

-- Pure calculation: htmls / csss are lists of texts. Returns the factor or nil.
local function bodyRemFromContent(htmls, csss)
    local MAIN = { p = true, div = true, li = true, blockquote = true }
    local counts, total = {}, 0
    for __, h in ipairs(htmls) do
        for raw_tag, attrs in h:gmatch("<(%a[%w]*)([^>]*)>") do
            local tag = raw_tag:lower()
            if MAIN[tag] then
                total = total + 1
                counts[tag] = (counts[tag] or 0) + 1
                local cls = attrs:match('%sclass%s*=%s*"([^"]*)"') or attrs:match("%sclass%s*=%s*'([^']*)'")
                if cls then
                    for c in cls:gmatch("%S+") do
                        counts["." .. c] = (counts["." .. c] or 0) + 1
                    end
                end
            end
        end
    end
    if total == 0 then return nil end

    local rules = {}    -- ".class" or "p" -> font-size in rem (the last rule wins)
    for __, css in ipairs(csss) do
        css = (css:gsub("/%*.-%*/", ""))
        for head, body in css:gmatch("([^{}]+){([^{}]*)}") do
            local v = body:match("font%-size%s*:%s*([%d%.]+)%s*rem")
            v = v and tonumber(v)
            if v then
                for sel in head:gmatch("[^,]+") do
                    local last = sel:match("([^%s>+~]+)%s*$")
                    if last and not last:find(":", 1, true) and not last:find("[", 1, true) then
                        local cls = last:match("^%a*%.([%w_-]+)$")      -- .x  or  p.x
                        local key = cls and ("." .. cls)
                            or (MAIN[last:lower()] and last:lower()) or nil
                        if key then rules[key] = v end
                    end
                end
            end
        end
    end

    local best_key, best_n
    for key in pairs(rules) do
        local n = counts[key] or 0
        if not best_n or n > best_n then best_key, best_n = key, n end
    end
    dlog("bodyRem: main blocks=", total, "best class=", best_key, "blocks=", best_n,
        "rem=", best_key and rules[best_key])
    if not best_key or best_n / total < REM_MIN_SHARE then return nil end
    local v = rules[best_key]
    if math.abs(v - 1) < 0.01 then return nil end
    return v
end

-- Reads the stylesheets and the largest chapters of the epub (KOReader's archiver).
local function loadEpubContent(path)
    local ok, Archiver = pcall(require, "ffi/archiver")
    if not ok then return nil end
    local arc = Archiver.Reader:new()
    if not arc:open(path) then return nil end
    local css_names, html_files = {}, {}
    for entry in arc:iterate() do
        if entry.mode == "file" then
            local low = entry.path:lower()
            if low:match("%.css$") and (entry.size or 0) < 2000000 then
                css_names[#css_names + 1] = entry.path
            elseif (low:match("%.xhtml$") or low:match("%.html?$")) and (entry.size or 0) > 3000 then
                html_files[#html_files + 1] = { path = entry.path, size = entry.size or 0 }
            end
        end
    end
    table.sort(html_files, function(a, b) return a.size > b.size end)
    local csss, htmls = {}, {}
    for __, name in ipairs(css_names) do
        csss[#csss + 1] = arc:extractToMemory(name) or ""
    end
    for i = 1, math.min(10, #html_files) do
        htmls[#htmls + 1] = arc:extractToMemory(html_files[i].path) or ""
    end
    arc:close()
    return htmls, csss
end

-- The factor comes first from the global calibre_data (loaded from calibre.lua, key =
-- file name; "rem" is the field written by executeGenerateCollections). The estimate
-- from the epub is only the fallback.
local function calibreRem(path)
    local data = _G.calibre_data
    local entry = type(data) == "table" and data[path:match("([^/]+)$")]
    local v = type(entry) == "table" and tonumber(entry.rem)
    if v and v > 0 and v <= 1.5 then return v end
    return nil
end

local _rem_cache = {}   -- [book path] = factor, or false when there is none
local function bookRemFactor(path)
    if type(path) ~= "string" or not path:lower():match("%.epub$") then return nil end
    local c = _rem_cache[path]
    if c == nil then
        c = false
        local from_calibre = calibreRem(path)
        if from_calibre then
            c = (from_calibre ~= 1) and from_calibre or false   -- 1.0 = no rem factor
        else
            local ok, scale = pcall(function()
                local htmls, csss = loadEpubContent(path)
                return htmls and bodyRemFromContent(htmls, csss)
            end)
            if ok and scale then c = scale
            elseif not ok then require("logger").warn("[PTI] book rem scale failed:", scale) end
        end
        dlog("bookRemFactor:", path, c, from_calibre and "(calibre)" or "(estimate)")
        _rem_cache[path] = c
    end
    return c or nil
end

local function bookRemScale(ui)
    local scale = bookRemFactor(ui and ui.document and ui.document.file)
    dlog("bookRemScale: factor=", scale, "styletweak=", ui and ui.styletweak ~= nil)
    if not scale then return nil end
    -- Tweaks that put the main text at the chosen size: the factor no longer applies.
    -- Read the same way as the tweak buttons (tweakIdOn), not through another API.
    local st = ui.styletweak
    if st then
        for __, id in ipairs({ "font_size_most_reset", "font_size_all_inherit" }) do
            if tweakIdOn(st, id) then dlog("bookRemScale: off,", id, "is on"); return nil end
        end
    end
    return scale
end

-- The font's own x-height at the size now set, rem factor of the book included (no page check).
-- px_at (optional): at this chosen size in px instead of the one now set
local function rawFontXHeightInfo(ui, face, px_at)
    local xi = xHeightInfo(ui, face, nil, px_at)
    local scale = xi and bookRemScale(ui)
    if scale then
        -- Asked again to the engine at the size really drawn (chosen size x factor)
        local xs = xHeightInfo(ui, face, scale, px_at)
        if xs then
            xs.rem = scale                   -- shown as "(rem)"
            xs.mm_nominal = xi.mm            -- at the size chosen, without the book's scale
            return xs
        end
    end
    return xi
end

-- Without an instance (used by page text info when there is no top bar, which should not happen)
Typography.resolveFaceName = resolveFace
Typography.bookRemScaleOf = bookRemScale
Typography.rawFontXHeightInfo = rawFontXHeightInfo
Typography.currentFace = currentFace



-- Line spacing: THE place where it is defined. Everything else (top bar, settings menu, fonts menu, typography popup,
-- legibility grade) asks this object (topbar.legi), so the formula and the bands are the same everywhere.
-- lF = distance between baselines / x-height. safe_min = (ascender + descender) / x-height of the font: below it the
-- lines touch. Bands above safe_min:
Typography.LEADING_COMPACT = 0.15    -- collision < safe_min <= compact < +0.15
Typography.LEADING_BALANCED = 0.40   -- balanced < +0.40
Typography.LEADING_AIRY = 0.60       -- airy < +0.60, very airy above (feels like children's books or UI)

-- safe_min of a face, from TextWidget/FreeType metrics: ftsize:getAscDesc() returns x-height, ascender, descender
function Typography:leadingSafeMin(x_height, ascender, descender)
    if not x_height or x_height == 0 or not ascender or not descender then return nil end
    return (ascender + descender) / x_height
end

function Typography:classifyLeading(lf, x_height, ascender, descender)
    local safe_min = self:leadingSafeMin(x_height, ascender, descender)
    if not safe_min then return "invalid" end
    return self:classifyLeadingSafeMin(lf, safe_min)
end

function Typography:classifyLeadingSafeMin(lf, safe_min)
    if lf < safe_min then return "collision"
    elseif lf < safe_min + Typography.LEADING_COMPACT then return "compact"
    elseif lf < safe_min + Typography.LEADING_BALANCED then return "balanced"
    elseif lf < safe_min + Typography.LEADING_AIRY then return "airy"
    else return "very airy"
    end
end

-- lF estimated before the page is measured (and for fonts not in use): the line of the converted books is 1.2 em
-- (all of them have line-height 1.2 in Calibre) times the line spacing of KOReader; the text, and so the line, is drawn
-- at size x the rem factor of the book. size_px: chosen size in px; x_height_px: the one really drawn (rem included)
function Typography:estimateLeading(size_px, rem, line_spacing_pct, x_height_px)
    if not (x_height_px and x_height_px > 0 and size_px) then return nil end
    return (1.2 * size_px * (rem or 1) * ((line_spacing_pct or 100) / 100)) / x_height_px
end


-- x-height of a face at the size now set, rem factor of the book included (calibre.lua, or the CSS of the epub).
-- For the face now in the book, once a page has been measured, the figure checked against the page is given instead,
-- so everyone shows the same x-height: the font's own with the rem factor, the font's own without it (the factor
-- was wrong), or the one measured on the page when the font's does not agree (source = "page", estimated = true).
-- raw = true: the font's own figures only (used by the measurement itself).
-- Returns { ratio, mm, pt, px, rows, estimated, rem, mm_nominal, source } or nil
function Typography:getFontXHeightInfo(face, raw)
    local ui = self.ui
    local xi = rawFontXHeightInfo(ui, face)
    if raw or not xi then return xi end
    if face ~= currentFace(ui) then return xi end
    local ok, mm, source = pcall(self.getVerifiedXHeightMm, self)
    if not (ok and mm) then return xi end
    local out = {}
    for k, v in pairs(xi) do out[k] = v end
    out.source = source
    if source == "font-norem" then
        -- the book's text is not scaled after all: the x-height without the factor
        out.mm, out.rem, out.mm_nominal = xi.mm_nominal or mm, nil, nil
    elseif source == "page" then
        out.mm = mm
        out.estimated = true
    end
    local dpi = screenDPI()
    out.rows = out.mm * dpi / 25.4
    return out
end

-- The font's own x-height (mm, rem factor of the book included, no page check) if the chosen size were px pixels.
-- Same measurement as getFontXHeightInfo(face, true) at the size now set. Used by the size presets of the settings
-- menu to find the size whose x-height is the closest to the one wanted. nil when it cannot be read
function Typography:getRawFontXHeightMmAtPx(face, px)
    if not (px and px > 0) then return nil end
    local xi = rawFontXHeightInfo(self.ui, face, px)
    return xi and xi.mm
end

-- rem factor of the book's main text (nil: none, or a style tweak puts the text at the chosen size)
function Typography:getBookRemScale() return bookRemScale(self.ui) end
-- Real file of a family (resolveFace) and of the face now in the book
function Typography:resolveFace(name) return resolveFace(name) end
function Typography:getFaceName()
    local ui = self.ui
    local face = ui and ui.font and ui.font.font_face
    if not face and ui and ui.document and ui.document._document then
        face = ui.document._document:getFontFace()
    end
    return face and resolveFace(face) or nil
end
-- ==========================================================================
-- Legibility (legibility.lua): THE owner of everything about it
-- ==========================================================================
-- The top bar is always there, so it measures the page and keeps the figures: the tracker of the pages read with the
-- current settings, the line spacing lF measured on the page, the x-height checked against the page and the averages
-- of the reading session for the statistics database. Everything else (page text info: big message and word counter
-- banner, settings menu, fonts menu, typography popup, statistics) asks the top bar.
-- Only the x-height of the font and the rem factor of the book are asked to page text info (settings_menu.lua:
-- getFontXHeightInfo / getBookRemScale / getFaceName), which reads the font files and calibre.lua.


-- Characters of each FULL line of the page, counted on the text the engine gives for that line (spaces included,
-- leading and trailing ones not): the exact characters per line (cpl). Full line = as wide as the widest lines of the
-- page (last lines of paragraphs, headings and centered lines are left out). nil when the engine gives nothing
local function pageLineChars(doc)
    local res = doc:getTextFromPositions({ x = 0, y = 0 }, { x = Screen:getWidth(), y = Screen:getHeight() }, true)
    if not (res and res.pos0 and res.pos1) then return nil end
    local boxes = doc:getScreenBoxesFromPositions(res.pos0, res.pos1, true)
    if not boxes then return nil end
    -- one entry per visual line (the engine can give several boxes for one line: italics, links...)
    local lines, by_y = {}, {}
    for _i, box in ipairs(boxes) do
        if box.h ~= 0 then
            local key = math.floor(box.y)
            local line = by_y[key]
            if line then
                line.x = math.min(line.x, box.x)
                line.r = math.max(line.r, box.x + box.w)
            else
                line = { x = box.x, y = box.y, r = box.x + box.w }
                by_y[key] = line
                lines[#lines + 1] = line
            end
        end
    end
    if #lines == 0 then return nil end
    local widths = {}
    for i, line in ipairs(lines) do widths[i] = line.r - line.x end
    table.sort(widths)
    local full_w = widths[math.max(1, math.floor(0.9 * #widths + 0.5))]
    local engine, sw = doc._document, Screen:getWidth()
    local out = {}
    for _i, line in ipairs(lines) do
        if line.r - line.x >= 0.97 * full_w then
            local t = engine:getTextFromPositions(line.x, line.y, sw, line.y, false, false)
            local text = t and t.text
            if text then
                text = text:gsub("^%s+", ""):gsub("%s+$", "")
                local n = select(2, text:gsub("[^\128-\191]", ""))   -- characters, not bytes
                if n > 0 then out[#out + 1] = n end
            end
        end
    end
    return out
end

-- Measures the current page (the bitmap crengine keeps in document.buffer, nothing is rendered again). Once per page
-- and settings. Returns the tracker (its result is nil when the page cannot be measured: images, 2 pages, scroll
-- mode, too little text), or nil
-- Every measurement goes through here (top bar, word counter banner, big message): it logs the pages really analyzed,
-- with their time and what came out, and nothing for pages already measured. Errors go up to the callers' pcall
function Typography:measureLegibility()
    local doc = self.ui and self.ui.document
    local okp, pageno = pcall(function() return doc:getCurrentPage() end)
    local okh, hash = pcall(function() return doc:getDocumentRenderingHash(true) end)
    local before = self.legibility
    local cached = okp and okh and before and before:has(hash, pageno)
    local t0 = os.clock()
    local tracker = self:measureLegibilityPage()
    if not DEBUG_LOG or cached or not (okp and okh) then return tracker end
    local ms = (os.clock() - t0) * 1000
    local logger = require("logger")
    local t = self.legibility
    if not (t and t:has(hash, pageno)) then
        logger.info(string.format("[Legibility] p.%d not measured (images, 2 pages, scroll or no text), %.0f ms", pageno, ms))
        return tracker
    end
    local r, m = t.result, t.metrics
    local okl, lead = pcall(self.getMeasuredLeading, self)
    local lf = okl and lead and lead.lf
    logger.info(string.format("[Legibility] p.%d measured in %.0f ms: xh %s mm · cpl %s · lF %s · %s (%d/%d pages%s)",
        pageno, ms,
        r and r.xh_mm and string.format("%.2f", r.xh_mm) or "-",
        m and m.cpl and string.format("%.0f", m.cpl) or "-",
        lf and string.format("%.2f", lf) or "-",
        r and r.score and (r.score .. "/100") or "no grade",
        #t.order, Legibility.MAX_PAGES,
        (m and m.rough) and ", rough" or ""))
    return tracker
end

-- The measurement itself (measureLegibility above wraps it with the log)
function Typography:measureLegibilityPage()
    local doc = self.ui and self.ui.document
    if not (doc and doc.provider == "crengine" and doc.buffer and doc._document) then return nil end
    if doc._view_mode ~= doc.PAGE_VIEW_MODE or doc:getVisiblePageCount() ~= 1 then return nil end
    if (doc._drawn_images_count or 0) > 0 then return nil end
    local L = Legibility
    self.legibility = self.legibility or L.newTracker()
    local bb = doc.buffer
    local pageno = doc:getCurrentPage()
    local hash = doc:getDocumentRenderingHash(true)
    if self.legibility:has(hash, pageno) then return self.legibility end
    local m = doc:getPageMargins() or {}
    local w, h = bb:getWidth(), bb:getHeight()
    local dpi = screenDPI()
    local chars
    local ok0, xp0 = pcall(doc.getPageXPointer, doc, pageno)
    local ok1, xp1 = pcall(doc.getPageXPointer, doc, pageno + 1)
    if ok0 and ok1 and xp0 and xp1 then
        local okt, text = pcall(doc.getTextFromXPointers, doc, xp0, xp1)
        if okt and type(text) == "string" then
            chars = L.utf8len((text:gsub("[\n\r]", "")))
        end
    end
    -- x-height of the font (raw: the font's own figures, not the ones already checked against the page, which come
    -- from here): with the rem factor of the book (calibre.lua) and without it; legibility.lua keeps the one that
    -- agrees with the x-height measured on the page
    local xi
    if self.ui.font then
        local okx, res = pcall(self.getFontXHeightInfo, self, self.ui.font.font_face, true)
        if okx and res and res.mm and res.mm > 0 then xi = res end
    end
    local xh_mm = xi and xi.mm
    local xh_mm_nominal = xi and xi.rem and xi.mm_nominal or nil
    -- rem books (main text at 0.88rem...): the text really drawn is the chosen size x the factor of the book
    local rem
    do
        local okr, f = pcall(self.getBookRemScale, self)
        if okr and type(f) == "number" and f > 0 and f ~= 1 then rem = f end
    end
    -- Line spacing figures of the font, once per settings: safe_min, bands and word of this top bar
    if self._legibility_lead_hash ~= hash then
        self._legibility_lead_hash = hash
        self._legibility_lead = nil
        pcall(function()
            local cfg = doc.configurable
            -- the pixel size really drawn (what xHeightInfo uses). The fallback converts pt to px with the DPI KOReader
            -- itself uses to draw the text (the one the system reports), not with physical_dpi()
            local okf, real_px = pcall(doc.getFontSize, doc)
            local size_px = (okf and real_px and real_px > 0) and real_px
                or math.floor((Device:getDeviceScreenDPI() or Screen:getDPI()) * cfg.font_size / 72 + 0.5)
            local face_name = self:getFaceName()
                or (doc._document:getFontFace():gsub("%s+", "") .. "-Regular")
            local face = Font:getFace(face_name, size_px, 0, true)
            if not face then return end
            local x_height
            if xi then
                x_height = xi.mm * dpi / 25.4
            else
                local xh = face.ftsize:getXHeight()
                x_height = ((xh < 1) and (xh * size_px) or xh) * (rem or 1)
            end
            local sm = self:leadingSafeMin(face.ftsize:getAscDesc())
            if not (sm and x_height > 0) then return end
            self._legibility_lead = {
                xh_px = x_height,
                safe_min = sm,
                bands = { Typography.LEADING_COMPACT, Typography.LEADING_BALANCED, Typography.LEADING_AIRY },
                classify = function(lf) return self:classifyLeadingSafeMin(lf, sm) end,
                lf_estimate = self:estimateLeading(size_px, rem, cfg.line_spacing, x_height),
            }
        end)
    end
    local okl, line_chars = pcall(pageLineChars, doc)
    if not okl then line_chars = nil end
    self.legibility:addPage(bb, {
        line_chars = line_chars,
        leading = self._legibility_lead,
        hash = hash, pageno = pageno, px = doc:getFontSize() * (rem or 1), rem = rem,
        box = { m.left or 0, m.top or 0, w - 1 - (m.right or 0), h - 1 - (m.bottom or 0) },
        chars = chars, dpi = dpi, xh_mm = xh_mm, xh_mm_nominal = xh_mm_nominal,
        margin_px = math.min(m.left or 0, m.right or 0),
        word_expansion = doc.configurable and doc.configurable.word_expansion or 0,
    })
    pcall(self.storeTypography, self)
    return self.legibility
end

-- The tracker when it holds figures of the settings now in use, or nil
function Typography:getCurrentLegibility()
    local t = self.legibility
    if not (t and t.result and t.hash) then return nil end
    local doc = self.ui and self.ui.document
    local ok, hash = pcall(doc.getDocumentRenderingHash, doc, true)
    if not ok or hash ~= t.hash then return nil end
    return t
end

-- Line spacing measured on the page for the current settings: { lf, safe_min } or nil when nothing has been measured
-- yet with these settings. lF = measured distance between baselines / x-height checked against the page
function Typography:getMeasuredLeading()
    local t = self:getCurrentLegibility()
    local lead = self._legibility_lead
    if not (t and t.metrics and t.metrics.pitch_px and lead and self._legibility_lead_hash == t.hash) then return nil end
    local lf = t.result.leading
    if not (lf and lf > 0) then lf = t.metrics.pitch_px / lead.xh_px end
    return { lf = lf, safe_min = lead.safe_min }
end

-- x-height (mm) of the current settings checked against the page: the font's one (with or without the rem factor of
-- the book, whichever agrees with the page) or, if neither does, the one measured on the page. nil until a page has
-- been measured with these settings. Second value: "font", "font-norem" or "page"
function Typography:getVerifiedXHeightMm()
    local t = self:getCurrentLegibility()
    local r = t and t.result
    if not (r and r.xh_mm and r.xh_mm > 0) then return nil end
    return r.xh_mm, r.xh_source
end

-- Pages measured with the same settings before the figures are taken as settled (no more measuring until the next
-- settings change; with the word counter banner of page text info on, every page is measured anyway)
Typography.TYPO_SETTLED_PAGES = 3

function Typography:typographySettled()
    if not self:getMeasuredLeading() then return false end
    local m = self.legibility and self.legibility.metrics
    return m and not m.rough and (m.n_pages or 0) >= Typography.TYPO_SETTLED_PAGES or false
end

-- The top bar again, with its lF / x-height now measured
function Typography:refreshLegibilityFigures()
    local tb = self.topbar
    if not (tb and tb.toggleBar and tb.view) then return end
    tb:toggleBar()
    UIManager:setDirty(tb.view.dialog, function()
        return "ui", Geom:new{ w = Screen:getWidth(), h = tb:getHeight(), y = 0 }
    end)
end

-- Seconds a page has to stay on screen before it is measured: the same 10 s the statistics plugin needs to count a
-- page as read (DEFAULT_MIN_READ_SEC), so pages skimmed through never get into the figures. The word counter banner
-- measures its own pages straight away, without this wait.
Typography.MEASURE_DELAY = 10

-- Measured once the page has been on screen MEASURE_DELAY seconds (a page turn before that cancels it), and only until
-- the figures of these settings are settled: a few pages after each settings change, nothing after that
function Typography:scheduleLegibilityMeasure()
    if self:typographySettled() then return end
    if self._leading_measure then UIManager:unschedule(self._leading_measure) end
    self._leading_measure = function()
        self._leading_measure = nil
        local had = self:getMeasuredLeading() ~= nil
        local ok = pcall(self.measureLegibility, self)
        if ok and not had and self:getMeasuredLeading() then self:refreshLegibilityFigures() end
    end
    UIManager:scheduleIn(Typography.MEASURE_DELAY, self._leading_measure)
end

-- Every page turn (called from onPageUpdate, before anything else there)
function Typography:onPageUpdate()
    pcall(self.accumulateSessionTypography, self)
    pcall(self.scheduleLegibilityMeasure, self)
end

function Typography:onCloseDocument()
    if self._leading_measure then
        UIManager:unschedule(self._leading_measure)
        self._leading_measure = nil
    end
end

-- ===== Typography of the reading session (statistics database) =====
-- x-height (mm, rem of the book included), characters per line and lF, the same figures shown everywhere, and the font
-- of the configuration read the longest in the session (time per page counted up to 5 min). The statistics plugin
-- asks for them when it saves the session and writes them in the columns of wpm_stat_data that exist (xh_mm, cpl, lf)
-- and in its font column.

-- Kept in the module, not in the object: after a typesetting change KOReader reloads the book (partial rerendering,
-- then a seamless reloadDocument), which makes a new top bar and a new object. The statistics session goes on through
-- the reload (PreserveCurrentSession), so the time and figures of each configuration must survive it too. One book at
-- a time: opening another one starts again. by_hash = figures of each configuration, acc = time of the session
local _session_store = { file = nil, by_hash = {}, acc = nil }
local function sessionStore(self)
    local doc = self.ui and self.ui.document
    local file = doc and doc.file
    if _session_store.file ~= file then
        _session_store = { file = file, by_hash = {}, acc = nil }
    end
    return _session_store
end

-- Figures of the settings the tracker has now, kept per rendering hash
function Typography:storeTypography()
    local t = self.legibility
    local r, m = t and t.result, t and t.metrics
    if not (r and m and t.hash) then return end
    local lead = self:getMeasuredLeading()
    sessionStore(self).by_hash[t.hash] = { xh_mm = r.xh_mm, cpl = m.cpl, lf = lead and lead.lf or nil, score = r.score }
end

-- Credits the page left (from the last call until now) to its configuration (rendering hash) and starts timing the
-- page now on screen. Time is kept per configuration, measured or not yet: the values are looked up at the end
function Typography:accumulateSessionTypography()
    local stats = self.ui and self.ui.statistics
    local sid = stats and stats.start_current_period
    if not sid then return end
    local store = sessionStore(self)
    local acc = store.acc
    if not acc or acc.sid ~= sid then
        acc = { sid = sid, time = {}, font = {} }
        store.acc = acc
    end
    local now = os.time()
    local last = acc.last
    if last and last.hash then
        local dt = math.min(now - last.t, 300)   -- a long pause counts 5 minutes at most
        -- pages left before MEASURE_DELAY (10 s) were skimmed, not read: they do not count, as in statistics
        if dt >= Typography.MEASURE_DELAY then acc.time[last.hash] = (acc.time[last.hash] or 0) + dt end
        if last.font then acc.font[last.hash] = last.font end
    end
    local doc = self.ui.document
    local ok, hash = pcall(doc.getDocumentRenderingHash, doc, true)
    -- the same name the statistics plugin stores in its font column
    local okf, font = pcall(function() return doc._document:getFontFace() end)
    acc.last = { t = now, hash = ok and hash or nil, font = okf and font or nil }
end

-- Typography of the session that started at start_time (statistics' start_current_period): the configuration read
-- the longest among the measured ones, with its real values (not an average of different configurations, which would
-- describe a page never seen). Returns { xh_mm, cpl, lf, score, font, share } or nil when nothing was measured. share: part
-- of the measured time read with it (0-1). The page on screen is credited up to now first
function Typography:getSessionTypography(start_time)
    pcall(self.storeTypography, self)
    pcall(self.accumulateSessionTypography, self)
    local store = sessionStore(self)
    local acc = store.acc
    if not acc or (start_time and acc.sid ~= start_time) then return nil end
    local by_hash = store.by_hash
    local best, best_t, total = nil, 0, 0
    for hash, t in pairs(acc.time) do
        local v = by_hash[hash]
        if v and (v.xh_mm or v.cpl or v.lf) then
            total = total + t
            if t > best_t then best, best_t = hash, t end
        end
    end
    if not best then return nil end
    local v = by_hash[best]
    return { xh_mm = v.xh_mm, cpl = v.cpl, lf = v.lf, score = v.score, font = acc.font[best],
             share = total > 0 and best_t / total or nil }
end

return Typography
