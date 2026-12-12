-- cover-card-lockscreen.lua
-- Saves the cover card (PageTextInfo:buildCoverCardContent) as a JPG image when a book is closed,
-- on every device. On Android it is also saved on suspend (screen off or leaving KOReader) and set as the lock
-- screen wallpaper (needs a KOReader built with the android.permission.SET_WALLPAPER permission).
-- On Android the image is the cover over the whole screen with the page / read / today line; on the other
-- devices it is the cover card.
-- Goes in plugins/pagetextinfo.koplugin/ (loaded by main.lua). The image is koreader/settings/lockscreen_card.jpg

local userpatch = require("userpatch")
local logger = require("logger")

-- JPG on every device (much faster to encode than PNG). The sync app pulls this same file
local FILE_NAME = "lockscreen_card.jpg"

-- Android lock screen, cover over the whole screen: true shows the whole cover (stretched to the screen),
-- false keeps its proportions and cuts what does not fit
local STRETCH_COVER = true

-- KOReader on Android does not write crash.log, so what happens is written to settings/lockscreen_card.log
local function trace(...)
    local parts = {}
    for i = 1, select("#", ...) do parts[#parts + 1] = tostring((select(i, ...))) end
    local line = table.concat(parts, " ")
    logger.info("[card-lockscreen]", line)
    local f = io.open(require("datastorage"):getSettingsDir() .. "/lockscreen_card.log", "a")
    if f then
        f:write(os.date("%Y-%m-%d %H:%M:%S "), line, "\n")
        f:close()
    end
end

-- space under the page / read / today box, as a fraction of the screen height (the lock screen has its own
-- buttons at the bottom)
local INFO_BOTTOM = 0.10

-- White box with the page / read / today line of the cover card, over the cover
local function paintInfo(bb, text)
    local Blitbuffer = require("ffi/blitbuffer")
    local CenterContainer = require("ui/widget/container/centercontainer")
    local Font = require("ui/font")
    local FrameContainer = require("ui/widget/container/framecontainer")
    local Geom = require("ui/geometry")
    local TextWidget = require("ui/widget/textwidget")

    local screen_w, screen_h = bb:getWidth(), bb:getHeight()
    local box_w = math.floor(screen_w * 0.92)
    local box_h = math.floor(screen_h * 0.05)
    -- the biggest size at which the whole line fits in the box
    local size, line = 20, nil
    repeat
        if line then line:free() end
        line = TextWidget:new{ text = text, face = Font:getFace("cfont", size), padding = 0 }
        size = size - 1
    until line:getSize().w <= box_w * 0.95 or size < 8

    local box = FrameContainer:new{
        background = Blitbuffer.COLOR_WHITE,
        bordersize = 2,
        margin = 0,
        padding = 0,
        CenterContainer:new{
            dimen = Geom:new{ w = box_w - 4, h = box_h },
            line,
        },
    }
    box:paintTo(bb, math.floor((screen_w - box_w) / 2), screen_h - math.floor(screen_h * INFO_BOTTOM) - box_h - 4)
    box:free()
end

-- Paints the cover of the book over the whole of bb
local function paintFullCover(bb, doc)
    local cover = require("apps/filemanager/filemanagerbookinfo"):getCoverImage(doc, doc.file)
    if not cover then error("no cover", 0) end
    local screen_w, screen_h = bb:getWidth(), bb:getHeight()
    local w, h = screen_w, screen_h
    if not STRETCH_COVER then
        local scale = math.max(screen_w / cover:getWidth(), screen_h / cover:getHeight())
        w, h = math.ceil(cover:getWidth() * scale), math.ceil(cover:getHeight() * scale)
    end
    local scaled = require("ui/renderimage"):scaleBlitBuffer(cover, w, h, true) -- frees cover
    bb:blitFrom(scaled, 0, 0, math.floor((w - screen_w) / 2), math.floor((h - screen_h) / 2), screen_w, screen_h)
    scaled:free()
end

-- WallpaperManager.setBitmap(bitmap, null, true, FLAG_LOCK) through JNI. Returns true, or false and the reason.
-- No Lua error is raised inside jni:context, so the thread is always detached.
local function setLockScreen(path)
    local android = require("android")
    local ffi = require("ffi")
    local FLAG_LOCK = 2

    return android.jni:context(android.app.activity.vm, function(jni)
        local env = jni.env
        -- a Java exception that is not cleared crashes the app
        local function failed()
            if env[0].ExceptionCheck(env) == 0 then return false end
            env[0].ExceptionDescribe(env)
            env[0].ExceptionClear(env)
            return true
        end

        local jpath = env[0].NewStringUTF(env, path)
        local bitmap = jni:callStaticObjectMethod("android/graphics/BitmapFactory", "decodeFile",
            "(Ljava/lang/String;)Landroid/graphics/Bitmap;", jpath)
        env[0].DeleteLocalRef(env, jpath)
        if failed() or bitmap == nil then return false, "could not read the image" end

        local manager = jni:callStaticObjectMethod("android/app/WallpaperManager", "getInstance",
            "(Landroid/content/Context;)Landroid/app/WallpaperManager;", android.app.activity.clazz)
        if failed() or manager == nil then return false, "no WallpaperManager" end

        -- numbers are passed as int32_t: a Lua number would be passed as a double
        jni:callIntMethod(manager, "setBitmap",
            "(Landroid/graphics/Bitmap;Landroid/graphics/Rect;ZI)I",
            bitmap, ffi.cast("void*", nil), ffi.new("int32_t", 1), ffi.new("int32_t", FLAG_LOCK))
        local refused = failed()

        jni:callVoidMethod(bitmap, "recycle", "()V")
        env[0].DeleteLocalRef(env, bitmap)
        env[0].DeleteLocalRef(env, manager)
        if refused then return false, "refused by Android (is the SET_WALLPAPER permission missing?)" end
        return true
    end)
end

local function saveCard(pti, event)
    trace("event:", event)
    if not (pti.ui and pti.ui.document and pti.buildCoverCardContent) then return end

    local Blitbuffer = require("ffi/blitbuffer")
    local DataStorage = require("datastorage")
    local Device = require("device")
    local Screen = Device.screen

    local path = DataStorage:getSettingsDir() .. "/" .. FILE_NAME
    local tmp = path .. ".tmp"

    -- The image is drawn off screen: always with day mode colors
    local night_mode = Screen.night_mode
    local core = package.loaded["bookshelf_hero_core"]
    Screen.night_mode = false
    package.loaded["bookshelf_hero_core"] = {}

    local time = require("ui/time")
    local t0 = time.now()
    local content, bb
    local ok, err = pcall(function()
        -- gray on screens without color (also needed for software dithering)
        bb = Blitbuffer.new(Screen:getWidth(), Screen:getHeight(),
            Device:hasColorScreen() and Blitbuffer.TYPE_BBRGB24 or Blitbuffer.TYPE_BB8)
        bb:fill(Blitbuffer.COLOR_WHITE)
        if Device:isAndroid() then
            paintFullCover(bb, pti.ui.document)
            -- a failure in the line must not leave the old wallpaper: the cover is still saved
            local info_ok, info_err = pcall(function() paintInfo(bb, pti:getCardSnapshot().page_text) end)
            if not info_ok then trace("could not paint the page line:", info_err) end
        else
            local reason
            -- white background (opaque); hollow frame: reuses the one the plugin already has cached (faster)
            content, reason = pti:buildCoverCardContent(true, true, nil,
                G_reader_settings:isTrue("genre_cover_cover_as_frame"))
            if not content then error(reason, 0) end
            content:paintTo(bb, 0, 0)
        end
        -- the JPG encoder does not take gray buffers (screens without color)
        if not Device:hasColorScreen() then
            local rgb = Blitbuffer.new(bb:getWidth(), bb:getHeight(), Blitbuffer.TYPE_BBRGB24)
            rgb:blitFrom(bb, 0, 0, 0, 0, bb:getWidth(), bb:getHeight())
            bb:free()
            bb = rgb
        end
        local written, write_err = bb:writeToFile(tmp, "jpg", 90)
        if not written then error(write_err or "could not write the JPG", 0) end
        assert(os.rename(tmp, path))
    end)

    -- always restored, whether it failed or not
    Screen.night_mode = night_mode
    package.loaded["bookshelf_hero_core"] = core
    if content and content.free then content:free() end
    if bb then bb:free() end

    if ok then
        trace("saved", path, "ms:", math.floor(time.to_ms(time.since(t0))))
        if Device:isAndroid() then
            local called, done, why = pcall(setLockScreen, path)
            if called and done then
                trace("lock screen set, total ms:", math.floor(time.to_ms(time.since(t0))))
            else
                trace("could not set the lock screen:", called and why or done)
            end
        end
    else
        trace("could not save the card:", err)
    end
end

userpatch.registerPatchPluginFunc("pagetextinfo", function(plugin)
    if plugin._card_lockscreen_patched then return end
    plugin._card_lockscreen_patched = true

    local og_close = plugin.onCloseDocument
    plugin.onCloseDocument = function(self, ...)
        saveCard(self, "CloseDocument") -- with the page where you leave the book
        return og_close(self, ...)
    end

    -- Android sends RequestSuspend when the app is paused. It returns nothing unless another handler did,
    -- so the event keeps reaching everybody else.
    if require("device"):isAndroid() then
        local og_suspend = plugin.onRequestSuspend
        plugin.onRequestSuspend = function(self, ...)
            saveCard(self, "RequestSuspend") -- with the current page, book still open
            if og_suspend then return og_suspend(self, ...) end
        end
    end
end)
