--[[--
Loads the bundled Literata / Inter TTFs at exact pixel sizes.

Why not Font:getFace(): it only finds fonts by name in KOReader's own font
folders and rescales every size by screen DPI (frontend/ui/font.lua:269-344).
The screens derive sizes from the screen width instead, so we open faces with
Freetype directly and build the same face table RenderText expects (ftsize,
hash, orig_size, is_real_bold). If a file is missing or fails to load we fall
back to KOReader's bundled Noto fonts through Font:getFace().
--]]

local Font = require("ui/font")
local Freetype = require("ffi/freetype")
local Screen = require("device").screen
local logger = require("logger")

local fonts = {}

-- role -> { bundled file, is the file already bold?, KOReader fallback }
local ROLES = {
    serif = { "Literata-Regular.ttf", false, "NotoSerif-Regular.ttf" },
    serif_italic = { "Literata-Italic.ttf", false, "NotoSerif-Italic.ttf" },
    serif_bold = { "Literata-ExtraBold.ttf", true, "NotoSerif-Bold.ttf" },
    display = { "Literata72pt-Black.ttf", true, "NotoSerif-Bold.ttf" },
    display_italic = { "Literata72pt-ExtraBoldItalic.ttf", true, "NotoSerif-BoldItalic.ttf" },
    display_black_italic = { "Literata72pt-BlackItalic.ttf", true, "NotoSerif-BoldItalic.ttf" },
    sans = { "Inter-Medium.ttf", false, "NotoSans-Regular.ttf" },
    sans_bold = { "Inter-Bold.ttf", true, "NotoSans-Bold.ttf" },
}

local cache = {}
local font_dir

--- Call once with the plugin folder.
function fonts.init(plugin_path)
    font_dir = plugin_path .. "/assets/fonts/"
end

-- Font:getFace multiplies by this; divide it out to ask for a pixel size.
local function dpi_factor()
    return Screen:scaleBySize(1000) / 1000
end

local function bundled(role, px)
    local spec = ROLES[role]
    local path = font_dir .. spec[1]
    local ok, ftsize = pcall(Freetype.newFaceSize, path, px)
    if not ok then
        logger.warn("Wrapped: cannot load font", path, ftsize)
        return nil
    end
    local face = {
        orig_font = path, realname = path, size = px,
        orig_size = px / dpi_factor(),       -- used by RenderText for glyph fallbacks
        ftsize = ftsize, hash = "wrapped|" .. spec[1] .. "|" .. px,
        is_real_bold = spec[2], hb_features = { "+kern", "+liga" },
    }
    face.getFallbackFont = function() return false end
    return face
end

--- Face for a role ("serif", "display", "sans_bold", ...) at `px` device pixels.
function fonts.face(role, px)
    px = math.max(6, math.floor(px + 0.5))
    local key = role .. "|" .. px
    local face = cache[key]
    if face then return face end
    face = bundled(role, px)
    if not face then
        face = Font:getFace(ROLES[role][3], px / dpi_factor()) or Font:getFace("cfont", px / dpi_factor())
    end
    cache[key] = face
    return face
end

--- Ascender and line height in pixels for a face.
function fonts.metrics(face)
    local height, ascender = face.ftsize:getHeightAndAscender()
    return ascender, height
end

--- Forget cached faces (on close, to free memory).
function fonts.clear()
    cache = {}
end

return fonts
