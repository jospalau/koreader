--[[ 2-genre-cover-sleepscreen.lua ]]
-- Sleep screen with the cover card of the open book (the east swipe one: cover, page / read / today line) inside the
-- picture frame of the main genre of the book (settings/custombg/<genre>.png, see PageTextInfo:getGenreFrameFile in
-- the pagetextinfo plugin), over the reader as it was: the empty middle of the frame is transparent. The card is built by the plugin (PageTextInfo:buildCoverCardContent), this patch only
-- puts it on the sleep screen.
--
-- - Only when its genre has a frame picture: otherwise the sleep screen is left alone. With a book open it is the book;
--   in the file manager it is the last book read (its card is saved when the book is closed).
-- - Only with 'Leave screen as-is' (the sleep screen is built anyway, same trick as 2-kobo-style-sleepscreen.lua, and
--   its content is the card over the reader). The cover / random image / document cover wallpapers are left alone.
-- - Frame: the one of the main genre of the book, or a fixed picture of settings/custombg chosen in the menu.
-- - Menu: Settings > Screen > Sleep screen > Wallpaper > 'Genre frame cover card' (on by default).
--
-- Put it in koreader/patches/. It works with or without the Kobo style patch: if both are on, this one wins.

local UIManager = require("ui/uimanager")
local FrameContainer = require("ui/widget/container/framecontainer")
local logger = require("logger")
local Screen = require("device").screen

-- Debug: how the sleep screen card ends up dithered on this device (log with the debug log on, and the refresh overlay)
local function ditherLog(what, path)
    local last = UIManager._dither_last
    if not last then last = {}; UIManager._dither_last = last end
    local key = "sleep|" .. what
    if last[key] == path then return end
    last[key] = path
    logger.dbg("[dither] " .. what .. ": " .. path)
    local f = UIManager.dither_logger
    if f then pcall(f, what, path) end
end
local _ = require("gettext")

local dbg = logger.dbg

local SETTING = "genre_cover_sleepscreen"

-- picture (file name in settings/custombg) used as frame for every book, instead of the one of its genre. nil = the genre
local FIXED = "genre_cover_fixed_frame"

-- the cover of the book itself, stretched, as the frame (instead of the picture of the genre)
local COVER_FRAME = "genre_cover_cover_as_frame"

local function coverAsFrame()
    return G_reader_settings:isTrue(COVER_FRAME)
end

local function getFixedFrame()
    local f = G_reader_settings:readSetting(FIXED)
    return type(f) == "string" and f ~= "" and f or nil
end

-- the pictures of settings/custombg that can be a frame
local function listFrames()
    local lfs = require("libs/libkoreader-lfs")
    local dir = require("datastorage"):getSettingsDir() .. "/custombg"
    local names = {}
    pcall(function()
        for name in lfs.dir(dir) do
            local ext = name:match("%.(%w+)$")
            ext = ext and ext:lower()
            if (ext == "png" or ext == "jpg" or ext == "jpeg") and lfs.attributes(dir .. "/" .. name, "mode") == "file" then
                names[#names + 1] = name
            end
        end
    end)
    table.sort(names, function(a, b) return a:lower() < b:lower() end)
    return names
end

-- picture on top of the cover ("folder/file" inside settings, drawn by PageTextInfo:addCoverCardOverlay) and its size
local OVERLAY = "genre_cover_overlay"
local OVERLAY_SIZE = "genre_cover_overlay_size"
local OVERLAY_POS = "genre_cover_overlay_position" -- "center", "middle", or not set: on the right
local OVERLAY_DIRS = { "custombg/sleep", "dogears", "dogear" }

local function getOverlay()
    local f = G_reader_settings:readSetting(OVERLAY)
    return type(f) == "string" and f ~= "" and f or nil
end

local function listOverlays()
    local lfs = require("libs/libkoreader-lfs")
    local root = require("datastorage"):getSettingsDir() .. "/"
    local names = {}
    for _i, folder in ipairs(OVERLAY_DIRS) do
        pcall(function()
            for name in lfs.dir(root .. folder) do
                local ext = name:match("%.(%w+)$")
                ext = ext and ext:lower()
                if (ext == "png" or ext == "jpg" or ext == "jpeg" or ext == "svg") and not name:match("^%._")
                        and lfs.attributes(root .. folder .. "/" .. name, "mode") == "file" then
                    names[#names + 1] = folder .. "/" .. name
                end
            end
        end)
    end
    table.sort(names, function(a, b) return a:lower() < b:lower() end)
    return names
end

-- assigned below (it needs getPlugin)
local warmCard
-- defined below
local getPlugin

-- Preview with no book open (file manager): the card saved when the last book was closed
local function showSavedCard()
    local P, snap = getPlugin()
    if not P then
        logger.dbg("[genre-cover-sleepscreen] no preview:", snap)
        return
    end
    local content = P:buildCoverCardContent(false, true, snap, coverAsFrame())
    if not content then return end
    local Geom = require("ui/geometry")
    local GestureRange = require("ui/gesturerange")
    local Device = require("device")
    local full = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
    local popup = require("ui/widget/container/inputcontainer"):new{ dimen = full, content }
    popup.dithered = true
    popup.ges_events = {
        TapClose = { GestureRange:new{ ges = "tap", range = full } },
        SwipeClose = { GestureRange:new{ ges = "swipe", range = full } },
    }
    if Device:hasKeys() then
        popup.key_events = { AnyKeyPressed = { { Device.input.group.Any } } }
    end
    local function close()
        UIManager:close(popup, "full")
        return true
    end
    popup.onTapClose = close
    popup.onSwipeClose = close
    popup.onAnyKeyPressed = close
    UIManager:show(popup)
end

-- The card of the east swipe from the menu: everything that is over the reader (the menu) is taken out of the window
-- stack (not closed) while the card is shown, and put back as it was when the card closes (tap, swipe, Escape...)
-- try: settings used only for this card (false = not set), e.g. another picture; the saved ones are not changed
local function previewCard(try)
    UIManager:nextTick(function()
        local rui = require("apps/reader/readerui").instance
        local pti = rui and rui.document and rui.pagetextinfo
        local home = rui
        if not rui then
            home = require("apps/filemanager/filemanager").instance
            if not home then return end
        elseif not (pti and pti.showCoverCardPopup) then
            return
        end
        local stack = UIManager._window_stack
        local base
        for i = #stack, 1, -1 do
            if stack[i].widget == home then base = i break end
        end
        if not base then return end
        local hidden = {}
        while #stack > base do table.insert(hidden, 1, table.remove(stack)) end
        local function restore()
            for _i, entry in ipairs(hidden) do table.insert(stack, entry) end
            hidden = {}
            UIManager:setDirty("all", "full")
        end
        -- the popup of the card is caught when it is shown, to know when it closes
        local popup
        local own_show = rawget(UIManager, "show")
        local show = UIManager.show
        UIManager.show = function(um, widget, ...)
            if widget and widget.ges_events and widget.ges_events.TapClose then popup = widget end
            return show(um, widget, ...)
        end
        -- the card is built inside this call, so the saved settings come back right after it
        local saved = {}
        for key, value in pairs(try or {}) do
            saved[key] = { G_reader_settings:readSetting(key) }
            if value == false then
                G_reader_settings:delSetting(key)
            else
                G_reader_settings:saveSetting(key, value)
            end
        end
        local ok, err = pcall(pti and pti.showCoverCardPopup or showSavedCard, pti)
        for key, old in pairs(saved) do
            if old[1] == nil then
                G_reader_settings:delSetting(key)
            else
                G_reader_settings:saveSetting(key, old[1])
            end
        end
        UIManager.show = own_show
        if not ok then logger.warn("[genre-cover-sleepscreen] preview failed:", err) end
        if not popup then
            restore() -- no card (a book without cover, or no saved card)
            if not pti then
                UIManager:show(require("ui/widget/notification"):new{
                    text = _("No saved cover card: open and close a book first"),
                })
            end
            return
        end
        UIManager:setDirty("all", "full")
        local on_close = popup.onCloseWidget
        popup.onCloseWidget = function(this, ...)
            UIManager:nextTick(restore) -- once the card is out of the stack
            if on_close then return on_close(this, ...) end
        end
    end)
end

local function overlayMenuItems()
    local items = {
        {
            text = _("None"),
            radio = true,
            checked_func = function() return getOverlay() == nil end,
            callback = function() G_reader_settings:delSetting(OVERLAY) end,
            hold_keep_menu_open = true,
            hold_callback = function() previewCard({ [OVERLAY] = false }) end,
        },
    }
    for _i, name in ipairs(listOverlays()) do
        items[#items + 1] = {
            text = name,
            radio = true,
            checked_func = function() return getOverlay() == name end,
            callback = function() G_reader_settings:saveSetting(OVERLAY, name); UIManager:nextTick(warmCard) end,
            hold_keep_menu_open = true,
            hold_callback = function() previewCard({ [OVERLAY] = name }) end,
        }
    end
    items[#items].separator = true
    for _i, position in ipairs({ { text = _("Position: right"), value = false },
            { text = _("Position: centered"), value = "center" },
            { text = _("Position: centered middle"), value = "middle" } }) do
        items[#items + 1] = {
            text = position.text,
            radio = true,
            enabled_func = function() return getOverlay() ~= nil end,
            checked_func = function() return (G_reader_settings:readSetting(OVERLAY_POS) or false) == position.value end,
            callback = function()
                if position.value then
                    G_reader_settings:saveSetting(OVERLAY_POS, position.value)
                else
                    G_reader_settings:delSetting(OVERLAY_POS)
                end
            end,
            hold_keep_menu_open = true,
            hold_callback = function() previewCard({ [OVERLAY_POS] = position.value }) end,
        }
    end
    items[#items].separator = true
    for _i, size in ipairs({ 25, 35, 50, 70, 100 }) do
        items[#items + 1] = {
            text = _("Size: ") .. size .. _("% of the cover width"),
            radio = true,
            enabled_func = function() return getOverlay() ~= nil end,
            checked_func = function() return (G_reader_settings:readSetting(OVERLAY_SIZE) or 50) == size end,
            callback = function() G_reader_settings:saveSetting(OVERLAY_SIZE, size); UIManager:nextTick(warmCard) end,
            hold_keep_menu_open = true,
            hold_callback = function() previewCard({ [OVERLAY_SIZE] = size }) end,
        }
    end
    return items
end

local function isOn()
    local saved = G_reader_settings:readSetting(SETTING)
    if saved == nil then return true end
    return saved and true or false
end

-- Where the card comes from. Book open: the plugin of the reader. Otherwise (file manager): the card saved when the last
-- book was closed (main.lua of the plugin, PageTextInfo:saveCardSnapshot), if it is the last book of the history.
-- Returns plugin, snapshot (nil when the book is open); or nil, why (it goes to the log)
function getPlugin()
    local ok, pti, snap = pcall(function()
        local rui = require("apps/reader/readerui").instance
        if rui then
            if not rui.document then return nil, "no document" end
            local p = rui.pagetextinfo
            if not p then return nil, "no pagetextinfo plugin in the reader" end
            if not (p.buildCoverCardContent and p.getGenreFrameFile) then
                return nil, "main.lua of the plugin is old: no buildCoverCardContent / getGenreFrameFile"
            end
            -- with the cover as frame there is no need of a picture for the genre
            if not coverAsFrame() and not p:getGenreFrameFile() then
                return nil, "no frame picture for the genre of this book"
            end
            return p
        end
        -- no book open: the last book read
        local P = package.loaded["pagetextinfo_class"]
        if not (P and P.buildCoverCardContent and P.getGenreFrameFile) then
            return nil, "no reader open (and main.lua of the plugin is old or not loaded)"
        end
        local saved = G_reader_settings:readSetting("genre_cover_last_card")
        if type(saved) ~= "table" or not saved.file then return nil, "no reader open and no saved card of a last book" end
        local last
        pcall(function()
            local ReadHistory = require("readhistory")
            last = ReadHistory.hist and ReadHistory.hist[1] and ReadHistory.hist[1].file
        end)
        if last and last ~= saved.file then
            return nil, "the saved card is not of the last book read"
        end
        if not require("libs/libkoreader-lfs").attributes(saved.file, "mode") then
            return nil, "the file of the last book is gone"
        end
        if not coverAsFrame() and not P:getGenreFrameFile(saved.genre or false) then
            return nil, "no frame picture for the genre of the last book"
        end
        return P, saved
    end)
    if not ok then return nil, tostring(pti) end
    return pti, snap
end

-- Prepares the frame picture right when it is chosen in the menu. The plugin only prepares the frame when a book opens
-- (onReaderReady); a picture chosen later was decoded, scaled and analysed (seconds) on the first east swipe or sleep
-- screen. Here it is done at once and left in the memory cache of the plugin (and in the disk cache), so that first card
-- is as fast as the next ones. With the cover as frame there is no picture to prepare.
local function warmFrame()
    pcall(function()
        if coverAsFrame() then return end
        local pti, snap = getPlugin()
        if not pti then return end
        local ok, err = pcall(pti.getGenreFrameWidget, pti, Screen:getWidth(), Screen:getHeight(), true,
            snap and (snap.genre or false) or nil)
        if not ok then logger.warn("[genre-cover-sleepscreen] could not prepare the frame:", err) end
    end)
end

-- Prepares the picture on the cover right when it (or its size) is chosen: the card is built once and thrown away, so
-- the plugin keeps the scaled picture in memory and the next card does not have to load it
warmCard = function()
    pcall(function()
        local pti, snap = getPlugin()
        if not pti then return end
        local content = pti:buildCoverCardContent(false, true, snap, coverAsFrame())
        if content and content.free then content:free() end
    end)
end

--SLEEP SCREEN WIDGET: its content is replaced by the card
local og_uiMan_show = UIManager.show

function UIManager:show(widget, ...)
    if not widget or widget.name ~= "ScreenSaver" then
        return og_uiMan_show(self, widget, ...)
    end
    if not isOn() then
        dbg("[genre-cover-sleepscreen] off in the menu")
        return og_uiMan_show(self, widget, ...)
    end
    -- the type of the sleep screen that is really in use ("disable" = Leave screen as-is)
    local ss = require("ui/screensaver")
    local ss_type = ss.screensaver_type or G_reader_settings:readSetting("screensaver_type")
    dbg("[genre-cover-sleepscreen] show: type", ss_type, "image_file", tostring(ss.image_file))
    -- the sleep icon of custombg (settings/custombg.lua) is a transparent picture that is the "wallpaper" while it is on:
    -- it counts as Leave screen as-is, so the card wins over it too (it replaces the icon, the banner of the Kobo patch...)
    local file = ss.image_file
    local sleep_icon = type(file) == "string" and file:find("/sleep_%d+x%d+_[^/]*_transparent%.png$") ~= nil
    if ss_type ~= "disable" and not sleep_icon then
        dbg("[genre-cover-sleepscreen] not used: wallpaper type", ss_type, "(only with Leave screen as-is)")
        return og_uiMan_show(self, widget, ...)
    end
    local main_frame, content, card_pti
    local ok, err = pcall(function()
        local pti, snap = getPlugin()
        card_pti = pti
        if not pti then
            dbg("[genre-cover-sleepscreen] not used:", snap)
            return
        end
        main_frame = widget[1]
        if not main_frame then
            dbg("[genre-cover-sleepscreen] not used: the sleep screen widget has no [1]")
            return
        end
        local reason
        -- no white background and a frame with a transparent middle: the reader is seen as it was
        content, reason = pti:buildCoverCardContent(false, true, snap, coverAsFrame())
        if not content then
            dbg("[genre-cover-sleepscreen] not used: no card (" .. tostring(reason) .. ")")
            return
        end
        -- One child in a container of its own: the Kobo style patch, when it runs after this one, takes what is in
        -- main_frame[1] and (with the sleep screen message on) removes its second child to put the banner there, which
        -- took the cover out of the card. With a single child it cannot touch the inside, and if it replaces the whole
        -- thing the card is put back below.
        content = FrameContainer:new{
            bordersize = 0,
            margin = 0,
            padding = 0,
            content,
        }
        main_frame[1] = content
        -- nothing opaque under the card: the page that was on screen stays and is not covered by the wallpaper
        main_frame.background = nil
        widget.covers_fullscreen = false
    end)
    if not ok then
        logger.warn("[genre-cover-sleepscreen] could not build the card:", err)
    end
    local res = og_uiMan_show(self, widget, ...)
    -- the dogear and the marks of the corner of the page (it is seen through the card) are not painted while the card is on
    if content and card_pti and card_pti.setCardWidget then
        pcall(card_pti.setCardWidget, card_pti, widget)
    end
    if content then
        -- KOReader sets dithered = true on its sleep screen widget and shows it with a "full" refresh
        ditherLog("sleep screen card", Screen.hw_dithering and "hardware: the widget has dithered = true, the panel dithers the refresh"
            or (Screen.sw_dithering and "software: the cover is drawn dithered by the code (ImageWidget / frame ditherblitFrom)"
            or "none: this screen has neither hardware nor software dithering"))
    end
    -- Another patch (2-kobo-style-sleepscreen.lua) draws its banner inside the call above, over what we put: when it
    -- ran first it replaces our card. The widget is not painted yet, so the card is put back (it paints after this)
    if content and main_frame and main_frame[1] ~= content then
        main_frame[1] = content
        dbg("[genre-cover-sleepscreen] card put back over another patch")
    elseif content then
        dbg("[genre-cover-sleepscreen] card put on the sleep screen")
    end
    return res
end

--LEAVE SCREEN AS-IS: koreader builds no sleep screen widget then, so one is forced (nothing is saved, the values
-- come back as soon as the widget is built)
local ok_ss, Screensaver = pcall(require, "ui/screensaver")
if ok_ss and type(Screensaver) == "table" and Screensaver.show then
    local og_ss_show = Screensaver.show
    function Screensaver:show(...)
        dbg("[genre-cover-sleepscreen] Screensaver:show(), type =", self.screensaver_type)
        if not isOn() or self.screensaver_type ~= "disable" or not getPlugin() then
            return og_ss_show(self, ...)
        end
        local container_key = "screensaver_message_container"
        local og_container = G_reader_settings:readSetting(container_key)
        local force_container = og_container ~= "banner" and og_container ~= "box"
        if force_container then
            G_reader_settings:saveSetting(container_key, "banner")
        end
        local og_show_message, og_background = self.show_message, self.screensaver_background
        self.show_message = true
        self.screensaver_background = "none"

        local ok, err = pcall(og_ss_show, self, ...)

        self.show_message, self.screensaver_background = og_show_message, og_background
        if force_container then
            if og_container == nil then
                G_reader_settings:delSetting(container_key)
            else
                G_reader_settings:saveSetting(container_key, og_container)
            end
        end
        if not ok then
            error(err, 0)
        end
    end
else
    logger.warn("[genre-cover-sleepscreen] could not hook ui/screensaver:", Screensaver)
end

-- The options of the card, for the Wallpaper menu and for the Page text info menu (some devices have no
-- Screen > Sleep screen menu). 'enabled' greys out the frame options; nil: always enabled
local function cardItems(enabled)
    local items = {}
    table.insert(items, {
        text = _("Cover of the book as frame (instead of the genre one)"),
        help_text = _("On the sleep screen, the frame around the card is the cover of the book itself, stretched to the screen (only its edges are shown), instead of the picture of its genre. It needs no picture in settings/custombg. Also used by the east swipe."),
        enabled_func = enabled,
        checked_func = coverAsFrame,
        callback = function()
            G_reader_settings:saveSetting(COVER_FRAME, not coverAsFrame())
        end,
    })
    table.insert(items, {
        text_func = function()
            local fixed = getFixedFrame()
            return _("Genre frame: ") .. (fixed and fixed:gsub("%.%w+$", "") or _("main genre of the book"))
        end,
        help_text = _("Which picture of settings/custombg is the frame: the one that matches the main genre of the book, or a fixed one for every book (the genre is then not used). Also used by the east swipe."),
        enabled_func = enabled,
        sub_item_table_func = function()
            local items = {
                {
                    text = _("Main genre of the book"),
                    radio = true,
                    checked_func = function() return getFixedFrame() == nil end,
                    callback = function() G_reader_settings:delSetting(FIXED); warmFrame() end,
                    hold_keep_menu_open = true,
                    hold_callback = function() previewCard({ [FIXED] = false, [COVER_FRAME] = false }) end,
                },
            }
            for _i, name in ipairs(listFrames()) do
                items[#items + 1] = {
                    text = (name:gsub("%.%w+$", "")),
                    radio = true,
                    checked_func = function() return getFixedFrame() == name end,
                    callback = function() G_reader_settings:saveSetting(FIXED, name); warmFrame() end,
                    hold_keep_menu_open = true,
                    hold_callback = function() previewCard({ [FIXED] = name, [COVER_FRAME] = false }) end,
                }
            end
            return items
        end,
    })
    -- no enabled_func: the picture is also on the card of the east swipe
    table.insert(items, {
        text_func = function()
            local f = getOverlay()
            return _("Picture on the cover: ") .. (f and f:match("([^/]+)%.%w+$") or _("none"))
        end,
        help_text = _("A picture (dogear, ribbon...) on the top right corner of the cover of the card, from settings/custombg/sleep or settings/dogears. Also used by the east swipe."),
        sub_item_table_func = overlayMenuItems,
    })
    -- the card of the east swipe, to try the frame and the picture without leaving the settings
    table.insert(items, {
        text = _("Preview cover card"),
        help_text = _("Shows the cover card of the east swipe over the page (in the file manager, the one of the last book). Tap or swipe to close it."),
        enabled_func = function()
            local rui = require("apps/reader/readerui").instance
            return rui == nil or (rui.document ~= nil and rui.pagetextinfo ~= nil)
        end,
        keep_menu_open = true,
        callback = function() previewCard() end,
    })
    return items
end

--MENU (Settings > Screen > Sleep screen > Wallpaper)
local function addWallpaperItems(ss_items)
    if type(ss_items) ~= "table" then return end
    local wallpaper
    for _i, item in ipairs(ss_items) do
        if item.text == _("Wallpaper") then
            wallpaper = item
            break
        end
    end
    wallpaper = wallpaper or (ss_items[1] and ss_items[1].sub_item_table and ss_items[1])
    if not wallpaper or wallpaper.genre_cover_items_added then return end
    wallpaper.genre_cover_items_added = true
    -- 'Leave screen as-is' wins over the Kobo banner and the custombg icon while the card is on: it says so
    local function mark(items, depth)
        for _i, item in ipairs(items) do
            if item.text == _("Leave screen as-is") then
                -- item.text stays as it was (other patches find this item by its text). The Kobo patch gives the item a
                -- text_func ("Leave screen as-is (Kobo + Custombg)") when its own menu is added, after this one: it is
                -- caught here (not replaced) and used as the label when the card is off
                local plain = item.text
                local other = rawget(item, "text_func")
                item.text_func = nil
                local function label()
                    if isOn() then
                        -- what is also acting (and is covered by the card): only the ones that are really on
                        local active = {}
                        local saved = G_reader_settings:readSetting("kobo_style_sleepscreen")
                        if saved == nil or saved then active[#active + 1] = "kobo" end
                        local ok_c, mode = pcall(function()
                            return require("luasettings"):open(require("datastorage"):getSettingsDir()
                                .. "/custombg.lua"):readSetting("custombg_sleep_icon_mode")
                        end)
                        if ok_c and mode ~= nil and mode ~= "off" then active[#active + 1] = "custombg" end
                        return plain .. "  →  *GenreCover"
                            .. (#active > 0 and (" (" .. table.concat(active, "+") .. ")") or "")
                    end
                    return other and other() or plain
                end
                setmetatable(item, {
                    __index = function(_t, k)
                        if k == "text_func" then return label end
                    end,
                    __newindex = function(t, k, v)
                        if k == "text_func" then other = v else rawset(t, k, v) end
                    end,
                })
            elseif depth < 3 and type(item.sub_item_table) == "table" then
                mark(item.sub_item_table, depth + 1)
            end
        end
    end
    mark(ss_items, 0)
    table.insert(wallpaper.sub_item_table, {
        text = _("Genre frame cover card (Leave screen as-is)"),
        help_text = _("On the sleep screen, show the cover of the book with its page / read / today line inside a picture frame (settings/custombg), over the page. Only with 'Leave screen as-is'. It takes priority over the Kobo style sleep screen and the custombg plugin background sleep icon. With no book open (file manager) the last book read is used."),
        checked_func = isOn,
        callback = function()
            G_reader_settings:saveSetting(SETTING, not isOn())
        end,
    })
    for _i, item in ipairs(cardItems(isOn)) do
        table.insert(wallpaper.sub_item_table, item)
    end
end

local function safely(fn, ...)
    local ok, err = pcall(fn, ...)
    if not ok then
        logger.warn("[genre-cover-sleepscreen] could not add the menu item:", err)
    end
end

local og_dofile = dofile
dofile = function(path, ...)
    local res = og_dofile(path, ...)
    if type(path) == "string" and path:find("screensaver_menu%.lua$") then
        safely(addWallpaperItems, res)
    end
    return res
end

--MENU (Page text info > Cover card): the same options, for the devices without the Sleep screen menu. They are not
-- greyed out by 'Genre frame cover card' there: they are also used by the east swipe
require("userpatch").registerPatchPluginFunc("pagetextinfo", function(plugin)
    if plugin._genre_cover_menu_patched then return end
    plugin._genre_cover_menu_patched = true

    local og_add = plugin.addToMainMenu
    plugin.addToMainMenu = function(self, menu_items)
        og_add(self, menu_items)
        local root = menu_items.pagetextinfo
        if root and root.sub_item_table then
            table.insert(root.sub_item_table, {
                text = _("Cover card"),
                sub_item_table = cardItems(),
            })
        end
    end
end)
