local BD = require("ui/bidi")
local Blitbuffer = require("ffi/blitbuffer")
local BookList = require("ui/widget/booklist")
local ButtonDialog = require("ui/widget/buttondialog")
local CheckButton = require("ui/widget/checkbutton")
local ConfirmBox = require("ui/widget/confirmbox")
local Device = require("device")
local DeviceListener = require("device/devicelistener")
local DocSettings = require("docsettings")
local DocumentRegistry = require("document/documentregistry")
local Event = require("ui/event")
local FileChooser = require("ui/widget/filechooser")
local FileManagerBookInfo = require("apps/filemanager/filemanagerbookinfo")
local FileManagerCollection = require("apps/filemanager/filemanagercollection")
local FileManagerConverter = require("apps/filemanager/filemanagerconverter")
local FileManagerFileSearcher = require("apps/filemanager/filemanagerfilesearcher")
local FileManagerHistory = require("apps/filemanager/filemanagerhistory")
local FileManagerMenu = require("apps/filemanager/filemanagermenu")
local FileManagerShortcuts = require("apps/filemanager/filemanagershortcuts")
local FrameContainer = require("ui/widget/container/framecontainer")
local InfoMessage = require("ui/widget/infomessage")
local InputContainer = require("ui/widget/container/inputcontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InputDialog = require("ui/widget/inputdialog")
local LanguageSupport = require("languagesupport")
local MultiConfirmBox = require("ui/widget/multiconfirmbox")
local NetworkListener = require("ui/network/networklistener")
local PluginLoader = require("pluginloader")
local ReadCollection = require("readcollection")
local ReaderDeviceStatus = require("apps/reader/modules/readerdevicestatus")
local ReaderDictionary = require("apps/reader/modules/readerdictionary")
local ReaderWikipedia = require("apps/reader/modules/readerwikipedia")
local ReaderRsync = require("apps/reader/modules/readerrsync")
local ReadHistory = require("readhistory")
local Screenshoter = require("ui/widget/screenshoter")
local TitleBar = require("ui/widget/titlebar")
local UIManager = require("ui/uimanager")
local ffiUtil = require("ffi/util")
local filemanagerutil = require("apps/filemanager/filemanagerutil")
local Topbar = require("apps/reader/modules/topbar")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local util = require("util")
local Font = require("ui/font")
local _ = require("gettext")
local C_ = _.pgettext
local N_ = _.ngettext
local Screen = Device.screen
local T = ffiUtil.template

local FileManager = InputContainer:extend{
    title = _("KOReader"),
    active_widgets = nil, -- array
    root_path = lfs.currentdir(),
    disable_double_tap = true,
    clipboard = nil, -- for single file operations
    selected_files = nil, -- for group file operations

    mv_bin = Device:isAndroid() and "/system/bin/mv" or "/bin/mv",
    cp_bin = Device:isAndroid() and "/system/bin/cp" or "/bin/cp",
}



-- function FileManager:paintTo(bb, x, y)
--     -- local UIManager = require("ui/uimanager")
--     -- local Notification = require("ui/widget/notification")
--     -- UIManager:show(Notification:new{
--     --     text = _("entro fm"),
--     -- })
--     -- if G_reader_settings:isTrue("show_top_bar") then
--     --     -- self.topbar:paintTo(bb, x, y)
--     -- end
-- end
local function isFile(file)
    return lfs.attributes(file, "mode") == "file"
end

function FileManager:setRotationMode()
    local locked = G_reader_settings:isTrue("lock_rotation")
    if not locked then
        local mode = G_reader_settings:readSetting("fm_rotation_mode") or Screen.DEVICE_ROTATED_UPRIGHT
        self:onSetRotationMode(mode)
    end
end

function FileManager:onSetRotationMode(mode)
    local old_mode = Screen:getRotationMode()
    if mode ~= nil and mode ~= old_mode then
        Screen:setRotationMode(mode)
        if FileManager.instance then
            self:rotate()
        end
    end
end

function FileManager:initGesListener()
    if not Device:isTouchDevice() then
        return
    end

    self:registerTouchZones({
        {
            id = "filemanager_swipe",
            ges = "swipe",
            screen_zone = {
                ratio_x = 0, ratio_y = 0,
                ratio_w = Screen:getWidth(), ratio_h = Screen:getHeight(),
            },
            handler = function(ges)
                self:onSwipeFM(ges)
            end,
        },
        {
            id = "filemanager_actions_multiswipe",
            ges = "multiswipe",
            screen_zone = {
                ratio_x = 0, ratio_y = 0,
                ratio_w = 1, ratio_h = 1,
            },
            overrides = {
                "multiswipe",
                "filemanager_livelight_multiswipe",
            },
            handler = function(ges)
                local d = ges.multiswipe_directions
                if type(d) == "string" and d:find("^west south") then
                    self:handleEvent(require("ui/event"):new("ShowActionsMenu"))
                    return true
                end
                return false
            end,
        },
        {
            -- Tap in the bottom left corner: library session map, the sessions of all the books
            -- (library_session_map.lua, loaded by PageTextInfo). Same size as the corner zones of the reader
            -- (PageTextInfo.bottom_tap_zone)
            id = "filemanager_tap_bottom_left",
            ges = "tap",
            screen_zone = {
                ratio_x = 0, ratio_y = 1 - 0.08,
                ratio_w = 0.2, ratio_h = 0.08,
            },
            overrides = {
                "tap_left_bottom_corner",
                "filemanager_ext_tap",
                "filemanager_tap",
            },
            handler = function()
                local pti = self.pagetextinfo or FileManager.pagetextinfo
                if pti and pti.onShowLibrarySessionMap then
                    pti:onShowLibrarySessionMap()
                    return true
                end
                return false
            end,
        },
        {
            id = "filemanager_two_finger_swipe",
            ges = "two_finger_swipe",
            screen_zone = {
                ratio_x = 0, ratio_y = 0,
                ratio_w = 1, ratio_h = 1,
            },
            overrides = {
                "two_finger_swipe_east",
                "two_finger_swipe_west",
                "filemanager_two_finger_swipe_east_gestures",
                "filemanager_two_finger_swipe_west_gestures",
                "two_finger_swipe_north",
                "filemanager_two_finger_swipe_north_gestures",
                "two_finger_swipe_south",
                "filemanager_two_finger_swipe_south_gestures",
            },
            handler = function(ges)
                local direction = BD.flipDirectionIfMirroredUILayout(ges.direction)
                -- Two fingers up: cycle the frontlight, same as in the reader
                -- (levels in PageTextInfo.frontlight_cycle_by_device)
                if direction == "north" then
                    local pti = self.pagetextinfo or FileManager.pagetextinfo
                    if pti and pti.cycleFrontlight then
                        pti:cycleFrontlight()
                        return true
                    end
                    return false
                end
                -- Two fingers down: frontlight and warmth off, always (same as in the reader)
                if direction == "south" then
                    local pti = self.pagetextinfo or FileManager.pagetextinfo
                    if pti and pti.turnOffLights then
                        pti:turnOffLights()
                        return true
                    end
                    return false
                end
                local plugin = self.bookshelf
                local bookshelf_showing = plugin and plugin._isShowing and plugin:_isShowing()
                if bookshelf_showing then
                    -- Inside a tag / genre / author of Bookshelf: step through the
                    -- Calibre sorts (east next, west previous). Elsewhere: tbr / mbr.
                    local bw = plugin._widget
                    if bw and bw._cycleCalibreSort then
                        local step = (direction == "east" and 1) or (direction == "west" and -1) or nil
                        if step and bw:_cycleCalibreSort(step) then return true end
                    end
                    if direction == "west" then
                        self:openBookshelfOnStatus("tbr")
                        return true
                    elseif direction == "east" then
                        self:openBookshelfOnStatus("mbr")
                        return true
                    end
                    return false
                end
                -- Bookshelf not showing: east cycles the sort mode, west reverses
                -- the sorting (formerly tap / double tap on the bottom-right corner)
                if direction == "east" then
                    self:onToggleSortByMode(true)
                    return true
                elseif direction == "west" then
                    self:onToggleReverseSorting(true)
                    return true
                end
                return false
            end,
        },
    })
    -- UIManager:scheduleIn(3, function()
    --     for i, z in ipairs(self._ordered_touch_zones or {}) do
    --         if z.def and z.def.ges == "multiswipe" then
    --             print("zone", i, z.def.id)
    --         end
    --     end
    -- end)
end

function FileManager:onSetDimensions(dimen)
    -- update listening according to new screen dimen
    if Device:isTouchDevice() then
        self:updateTouchZonesOnScreenResize(dimen)
    end
end

function FileManager:updateTitleBarPath(path)
    path = path or self.file_chooser.path
    local text = self.folder_shortcuts:getShortcutFullName(path) or BD.directory(filemanagerutil.abbreviate(path))
    self.title_bar:setSubTitle(text)

    -- self.title_bar.center_icon = path == (G_reader_settings:readSetting("home_dir") or filemanagerutil.getDefaultDir()) and true or false
    -- self.title_bar.title = path == (G_reader_settings:readSetting("home_dir") or filemanagerutil.getDefaultDir()) and _("KOReader") or ""
    -- if self.title_bar.toggleCenterICon then
    --     self.title_bar:toggleCenterICon(path ~= (G_reader_settings:readSetting("home_dir") or filemanagerutil.getDefaultDir()))
    -- end
end

FileManager.onPathChanged = FileManager.updateTitleBarPath

function FileManager:setupLayout()
    self.show_parent = self.show_parent or self
    self.title_bar = TitleBar:new{
        show_parent = self.show_parent,
        fullscreen = "true",
        align = "center",
        title = self.title,
        title_top_padding = Screen:scaleBySize(6),
        subtitle = "",
        subtitle_truncate_left = true,
        subtitle_fullwidth = true,
        button_padding = Screen:scaleBySize(5),
        left_icon = "home",
        left_icon_size_ratio = 1,
        left_icon_tap_callback = function() self:onHome() end,
        left_icon_hold_callback = function() self:onShowFolderMenu() end,
        right_icon = self.selected_files and "check" or "plus",
        right_icon_size_ratio = 1,
        right_icon_tap_callback = function() self:onShowPlusMenu() end,
        right_icon_hold_callback = false, -- propagate long-press to dispatcher
        center_icon = false,
    }

    local Widget = require("ui/widget/widget")
    local EmptyTitleBar = Widget:extend{}

    function EmptyTitleBar:init()
        self.dimen = {
            x = 0,
            y = 0,
            w = Screen:getWidth(),
            h = 0,
        }
    end

    function EmptyTitleBar:getSize() return { w = 0, h = 0 } end
    function EmptyTitleBar:getHeight() return 0 end

    function EmptyTitleBar:paintTo() end
    function EmptyTitleBar:handleEvent() return false end
    function EmptyTitleBar:free() end

    function EmptyTitleBar:setTitle() end
    function EmptyTitleBar:setSubTitle() end
    function EmptyTitleBar:setLeftIcon() end
    function EmptyTitleBar:setRightIcon() end
    function EmptyTitleBar:clear() end
    function EmptyTitleBar:generateHorizontalLayout() return { {} } end
    function EmptyTitleBar:generateVerticalLayout() return { {} } end
    -- self.title_bar = EmptyTitleBar:new{}
    local file_chooser = FileChooser:new{
        name = "filemanager",
        path = self.root_path,
        focused_path = self.focused_file,
        show_parent = self.show_parent,
        file_filter = function(filename) return DocumentRegistry:hasProvider(filename) end,
        close_callback = function() return self:onClose() end,
        -- allow left bottom tap gesture, otherwise it is eaten by hidden return button
        return_arrow_propagation = true,
        -- allow Menu widget to delegate handling of some gestures to GestureManager
        ui = self,
        -- Tell FileChooser (i.e., Menu) to use our own title bar instead of Menu's default one
        custom_title_bar = self.title_bar,
        search_callback = function(search_string)
            self.filesearcher:onShowFileSearch(search_string)
        end,
    }
    self.file_chooser = file_chooser
    self.focused_file = nil -- use it only once

    local file_manager = self

    function file_chooser:onFileSelect(item)
        if file_manager.selected_files then -- toggle selection
            item.dim = not item.dim and true or nil
            file_manager.selected_files[item.path] = item.dim
            self:updateItems(1, true)
        else
            filemanagerutil.openFile(file_manager, item.path)
        end
        return true
    end

    function file_chooser:onFileHold(item)
        if file_manager.selected_files then
            file_manager:onShowPlusMenu()
        else
            self:showFileDialog(item)
        end
    end

    function file_chooser:showFileDialog(item)
        local file = item.path
        local is_file = item.is_file
        local is_not_parent_folder = not item.is_go_up

        local function close_dialog_callback()
            UIManager:close(self.file_dialog)
        end
        local function refresh_callback()
            self:refreshPath()
        end
        local function close_dialog_refresh_callback()
            UIManager:close(self.file_dialog)
            self:refreshPath()
        end

        local buttons = {
            {
                {
                    text = C_("File", "Paste"),
                    enabled = file_manager.clipboard and true or false,
                    callback = function()
                        UIManager:close(self.file_dialog)
                        file_manager:pasteFileFromClipboard(file)
                    end,
                },
                {
                    text = _("Select"),
                    callback = function()
                        UIManager:close(self.file_dialog)
                        file_manager:onToggleSelectMode()
                        if is_file then
                            file_manager.selected_files[file] = true
                            item.dim = true
                            self:updateItems(1, true)
                        end
                    end,
                },
                {
                    text = _("Rename"),
                    enabled = is_not_parent_folder,
                    callback = function()
                        UIManager:close(self.file_dialog)
                        file_manager:showRenameFileDialog(file, is_file)
                    end,
                },
            },
            {
                {
                    text = _("Delete"),
                    enabled = is_not_parent_folder,
                    callback = function()
                        UIManager:close(self.file_dialog)
                        file_manager:showDeleteFileDialog(file, refresh_callback)
                    end,
                },
                {
                    text = _("Cut"),
                    enabled = is_not_parent_folder,
                    callback = function()
                        UIManager:close(self.file_dialog)
                        file_manager:cutFile(file)
                    end,
                },
                {
                    text = C_("File", "Copy"),
                    enabled = is_not_parent_folder,
                    callback = function()
                        UIManager:close(self.file_dialog)
                        file_manager:copyFile(file)
                    end,
                },
            },
            {}, -- separator
        }

        local book_props
        if is_file then
            local has_provider = DocumentRegistry:hasProvider(file)
            local been_opened = BookList.hasBookBeenOpened(file)
            local doc_settings_or_file = file
            if has_provider or been_opened then
                book_props = file_manager.coverbrowser and file_manager.coverbrowser:getBookInfo(file)
                if been_opened then
                    doc_settings_or_file = BookList.getDocSettings(file)
                    if not book_props then
                        local props = doc_settings_or_file:readSetting("doc_props")
                        book_props = FileManagerBookInfo.extendProps(props, file)
                        book_props.has_cover = true -- to enable "Book cover" button, we do not know if cover exists
                    end
                end
                table.insert(buttons, filemanagerutil.genStatusButtonsRow(doc_settings_or_file, close_dialog_refresh_callback))
                table.insert(buttons, {}) -- separator
                table.insert(buttons, {
                    filemanagerutil.genResetSettingsButton(doc_settings_or_file, close_dialog_refresh_callback),
                    file_manager.collections:genAddToCollectionButton(file, close_dialog_callback, refresh_callback),
                })
            end
            if Device:canExecuteScript(file) then
                table.insert(buttons, {
                    filemanagerutil.genExecuteScriptButton(file, close_dialog_callback),
                })
            end
            if FileManagerConverter:isSupported(file) then
                table.insert(buttons, {
                    FileManagerConverter:genConvertButton(file, close_dialog_callback, refresh_callback)
                })
            end
            if been_opened then
                local annotations = doc_settings_or_file:readSetting("annotations")
                if annotations and #annotations > 0 then
                    table.insert(buttons, {
                        file_manager.collections:genExportHighlightsButton({ [file] = true }, close_dialog_callback),
                        file_manager.collections:genBookmarkBrowserButton({ [file] = true }, close_dialog_callback),
                    })
                end
            end
            table.insert(buttons, {
                {
                    text = _("Open with…"),
                    callback = function()
                        UIManager:close(self.file_dialog)
                        file_manager:showOpenWithDialog(file)
                    end,
                },
                filemanagerutil.genBookInformationButton(doc_settings_or_file, book_props, close_dialog_callback),
            })
            if has_provider then
                table.insert(buttons, {
                    filemanagerutil.genBookCoverButton(file, book_props, close_dialog_callback),
                    filemanagerutil.genBookDescriptionButton(file, book_props, close_dialog_callback),
                })
            end
        else -- folder
            local folder = ffiUtil.realpath(file)
            table.insert(buttons, {
                {
                    text = _("Set as HOME folder"),
                    callback = function()
                        UIManager:close(self.file_dialog)
                        file_manager:setHome(folder)
                    end
                },
            })
            table.insert(buttons, {
                file_manager.folder_shortcuts:genAddRemoveShortcutButton(folder, close_dialog_callback, refresh_callback)
            })
        end

        if file_manager.file_dialog_added_buttons ~= nil then
            for _, row_func in ipairs(file_manager.file_dialog_added_buttons) do
                local row = row_func(file, is_file, book_props)
                if row ~= nil then
                    table.insert(buttons, row)
                end
            end
        end

        local title = ""
        if is_file then
            title = BD.filename(file:match("([^/]+)$"))

            local extension = string.lower(string.match(title, ".+%.([^.]+)") or "")
            if extension == "epub" then
                title = title:gsub(".epub","")
            end
            if self.calibre_data[item.text] and self.calibre_data[item.text]["pubdate"]
                and self.calibre_data[item.text]["words"]
                and self.calibre_data[item.text]["grrating"]
                and self.calibre_data[item.text]["grvotes"] then
                    title = title .. ", " ..  self.calibre_data[item.text]["pubdate"]:sub(1, 4) ..
                    " - " .. self.calibre_data[item.text]["grrating"] .. "★ ("  ..
                    self.calibre_data[item.text]["grvotes"] .. ") - " ..
                    tostring(math.floor(self.calibre_data[item.text]["words"]/1000)) .."kw"
            end
        else
            title = BD.directory(file:match("([^/]+)$"))
        end

        self.file_dialog = ButtonDialog:new{
            title = title,
            title_align = "center",
            buttons = buttons,
        }
        UIManager:show(self.file_dialog)
        return true
    end

    local fm_ui = FrameContainer:new{
        padding = 0,
        bordersize = 0,
        background = Blitbuffer.COLOR_WHITE,
        file_chooser,
    }

    self[1] = fm_ui

    -- No need to reinvent the wheel, use FileChooser's layout
    self.layout = file_chooser.layout

    self:registerKeyEvents()
end

function FileManager:registerKeyEvents()
    -- NOTE: We need to be surgical here, because this is called through reinit at runtime.
    if Device:hasKeys() then
        self.key_events.Home = { { "Home" } }
        -- Override the menu.lua way of handling the back key
        self.file_chooser.key_events.Back = { { Device.input.group.Back } }
        -- ToggleWifi = { { "Shift", "Home" } } handled by hotkeys
        if not Device:hasFewKeys() then
            -- Also remove the handler assigned to the "Back" key by menu.lua
            self.file_chooser.key_events.Close = nil
        end
    else
        self.key_events.Home = nil
        self.file_chooser.key_events.Back = nil
        self.file_chooser.key_events.Close = nil
    end
end

function FileManager:registerModule(name, ui_module, always_active)
    if name then
        self[name] = ui_module
        ui_module.name = "filemanager" .. name
    end
    table.insert(self, ui_module)
    if always_active then
        -- to get events even when hidden
        table.insert(self.active_widgets, ui_module)
    end
    -- Add the page text info plugin as a module property as well
    -- since it needs to be used before the instance is assigned in the init() funcion:
    -- FileManager.instance = self
    if name == "pagetextinfo" then
        FileManager.pagetextinfo = ui_module
    end
end

function FileManager:registerPostInitCallback(callback)
    table.insert(self.postInitCallback, callback)
end

-- NOTE: The only thing that will *ever* instantiate a new FileManager object is our very own showFiles below!
function FileManager:init()
    self.calibre_data = (util.loadCalibreData and util.loadCalibreData()) or {}
    self.active_widgets = {}
    self.postInitCallback = {}

    self:registerModule("screenshot", Screenshoter:new{
        prefix = "FileManager",
        ui = self,
    }, true)

    self:registerModule("menu", FileManagerMenu:new{ ui = self })
    self:registerModule("history", FileManagerHistory:new{ ui = self })
    self:registerModule("bookinfo", FileManagerBookInfo:new{ ui = self })
    self:registerModule("collections", FileManagerCollection:new{ ui = self })
    self:registerModule("filesearcher", FileManagerFileSearcher:new{ ui = self })
    self:registerModule("folder_shortcuts", FileManagerShortcuts:new{ ui = self })
    self:registerModule("languagesupport", LanguageSupport:new{ ui = self })
    self:registerModule("dictionary", ReaderDictionary:new{ ui = self })
    self:registerModule("wikipedia", ReaderWikipedia:new{ ui = self })
    self:registerModule("rsync", ReaderRsync:new{ ui = self })
    self:registerModule("devicestatus", ReaderDeviceStatus:new{ ui = self })
    self:registerModule("devicelistener", DeviceListener:new{ ui = self })
    self:registerModule("networklistener", NetworkListener:new{ ui = self })

    -- koreader plugins
    for _, plugin_module in ipairs(PluginLoader:loadPlugins()) do
        if not plugin_module.is_doc_only then
            local ok, plugin_or_err = PluginLoader:createPluginInstance(
                plugin_module, { ui = self, })
            -- Keep references to the modules which do not register into menu.
            if ok then
                self:registerModule(plugin_module.name, plugin_or_err)
                logger.dbg("FM loaded plugin", plugin_module.name,
                            "at", plugin_module.path)
            end
        end
    end


    self:setupLayout()

    -- Not needed after last upstream change delaying the execution
    -- Call again to setupLayout() if hooked by any plugin
    --if FileManager.hooked_fmSetupLayout then
        --self:setupLayout()
    --end
    self:initGesListener()
    self:handleEvent(Event:new("SetDimensions", self.dimen))
    self:handleEvent(Event:new("PathChanged", self.file_chooser.path))

    for _, v in ipairs(self.postInitCallback) do
        v()
    end
    self.postInitCallback = nil

    if FileManager.instance == nil then
        logger.dbg("Spinning up new FileManager instance", tostring(self))
    else
        -- Should never happen, given what we did in showFiles...
        logger.err("FileManager instance mismatch! Opened", tostring(self), "while we still have an existing instance:", tostring(FileManager.instance), debug.traceback())
    end
    FileManager.instance = self
end

function FileChooser:onBack()
    local back_to_exit = G_reader_settings:readSetting("back_to_exit", "prompt")
    local back_in_filemanager = G_reader_settings:readSetting("back_in_filemanager", "default")
    if back_in_filemanager == "default" then
        if back_to_exit == "always" then
            return self:onClose()
        elseif back_to_exit == "disable" then
            return true
        elseif back_to_exit == "prompt" then
            UIManager:show(ConfirmBox:new{
                text = _("Exit KOReader?"),
                ok_text = _("Exit"),
                ok_callback = function()
                    self:onClose()
                end,
            })
            return true
        end
    elseif back_in_filemanager == "parent_folder" then
        self:changeToPath(string.format("%s/..", self.path))
        return true
    end
end

function FileManager:onSwipeFM(ges)
    local direction = BD.flipDirectionIfMirroredUILayout(ges.direction)
    if direction == "west" then
        self.file_chooser:onNextPage()
    elseif direction == "east" then
        self.file_chooser:onPrevPage()
    elseif direction == "north" then
        local is_bookshelf = (UIManager:getTopmostVisibleWidget() or {}).name == "bookshelf"
        if is_bookshelf then return false end
        local x = ges.pos and ges.pos.x or (ges.start_pos and ges.start_pos.x)
        local w = Screen:getWidth()

        -- Ignore vertical swipes that start too close to the left or right edges (10% of screen width)
        -- We avoid this to be triggered when firing one-finger swipes on the edges of the screen
        -- This is even worse for devices like the Kobo Libra 2 in which tearing/papercut glitches occur
        -- because the clash of different kind of refreshes in notifications and here
        local border = math.floor(w / 8) -- Same border width as the gestures plugin implementation
        if x and (x < border or x > (w - border)) then
            return false
        end
        self.disable_double_tap = not self.disable_double_tap
        Device.input.disable_double_tap = self.disable_double_tap
        UIManager:setDirty(self, "ui")
    elseif direction == "south" then
        local is_bookshelf = (UIManager:getTopmostVisibleWidget() or {}).name == "bookshelf"
        if is_bookshelf then return false end
        local x = ges.pos and ges.pos.x or (ges.start_pos and ges.start_pos.x)
        local w = Screen:getWidth()
        local border = math.floor(w * 0.10)
        if x and (x < border or x > (w - border)) then
            return false
        end
        if self.shortcutstoolbar then
            self.shortcutstoolbar:refreshTimeBatteryWifiOnly()
        end
        -- Look at whatever's actually on top of the window stack: if it's
        -- FileManager or Bookshelf itself, this swipe means "toggle
        -- Bookshelf" as usual. Anything else on top (a modal, a menu, a
        -- dialog, etc.) means the swipe should just close that widget
        -- instead of reaching through it to toggle Bookshelf underneath.
        local top_widget = (UIManager.getTopmostVisibleWidget
                and UIManager:getTopmostVisibleWidget())
            or (UIManager._window_stack[#UIManager._window_stack]
                and UIManager._window_stack[#UIManager._window_stack].widget)
        local is_fm = FileManager.instance and top_widget == FileManager.instance
        local ok_bw, BookshelfWidget = pcall(require, "lib/bookshelf_widget")
        local is_bookshelf = ok_bw and BookshelfWidget
            and top_widget and top_widget.is_a and top_widget:is_a("BookshelfWidget")

        if is_fm or is_bookshelf then
            if self.shortcutstoolbar then
                self.shortcutstoolbar:refreshTimeBatteryWifiOnly()
            end
            self:handleEvent(Event:new("ToggleBookshelf"))
        elseif top_widget then
            UIManager:close(top_widget)
        end
    end
    return true
end

function FileManager:addFileDialogButtons(row_id, row_func)
    -- long-press file_dialog in FileManager, History, Collections, FileSearcher
    self.file_dialog_added_buttons = self.file_dialog_added_buttons or { index = {} }
    if self.file_dialog_added_buttons.index[row_id] == nil then
        table.insert(self.file_dialog_added_buttons, row_func)
        self.file_dialog_added_buttons.index[row_id] = #self.file_dialog_added_buttons
    end
end

function FileManager:removeFileDialogButtons(row_id)
    local index = self.file_dialog_added_buttons and self.file_dialog_added_buttons.index[row_id]
    if index ~= nil then
        table.remove(self.file_dialog_added_buttons, index)
        if #self.file_dialog_added_buttons == 0 then
            self.file_dialog_added_buttons = nil
        else
            self.file_dialog_added_buttons.index[row_id] = nil
            for id, idx in pairs(self.file_dialog_added_buttons.index) do
                if idx > index then
                    self.file_dialog_added_buttons.index[id] = idx - 1
                end
            end
        end
    end
end

function FileManager.getMenuInstance()
    return FileManager.instance.file_chooser
end

function FileManager:onToggleSelectMode(do_refresh)
    logger.dbg("toggle select mode")
    local plus = "plus"
    local check = "check"
    local pagetextinfo
    if require("apps/filemanager/filemanager").instance then
        pagetextinfo = require("apps/filemanager/filemanager").instance.pagetextinfo
    else
        pagetextinfo = require("apps/filemanager/filemanager").pagetextinfo
    end
    if pagetextinfo and pagetextinfo.settings:isTrue("enable_change_bar_menu") then
        plus = "plus2"
        check = "check2"
    end
    FileManagerFileSearcher.search_hash = ""
    if self.selected_files then
        self.selected_files = nil
        self.title_bar:setRightIcon(plus)
        if do_refresh then
            self.file_chooser:refreshPath()
        else
            self.file_chooser:selectAllFilesInFolder(false) -- undim
        end
    else
        self.selected_files = {}
        self.title_bar:setRightIcon(check)
    end
    return true
end

function FileManager:getPlusDialogButtons()
    local function close_dialog_callback()
        UIManager:close(self.plus_dialog)
    end

    local title, buttons
    if self.selected_files then
        local function close_dialog_toggle_select_mode_callback()
            UIManager:close(self.plus_dialog)
            self:onToggleSelectMode(true)
        end
        local function toggle_select_mode_callback()
            self:onToggleSelectMode(true)
        end
        local select_count = util.tableSize(self.selected_files)
        local actions_enabled = select_count > 0
        title = actions_enabled and T(N_("1 file selected", "%1 files selected", select_count), select_count)
            or _("No files selected")
        buttons = {
            {
                {
                    text = _("Delete"),
                    enabled = actions_enabled,
                    callback = function()
                        local confirmbox
                        confirmbox = ConfirmBox:new{
                            text = _("Delete selected files?\nIf you delete a file, it is permanently lost.") .. "\n",
                            ok_text = _("Delete"),
                            ok_callback = function()
                                UIManager:close(self.plus_dialog)
                                self:deleteSelectedFiles()
                            end,
                        }
                        self.addMetadataArcCheckButton(confirmbox)
                        UIManager:show(confirmbox)
                    end,
                },
                {
                    text = _("Move here"),
                    enabled = actions_enabled,
                    callback = function()
                        self.cutfile = true
                        self:showCopyMoveSelectedFilesDialog(close_dialog_callback)
                    end,
                },
                {
                    text = _("Copy here"),
                    enabled = actions_enabled,
                    callback = function()
                        self.cutfile = false
                        self:showCopyMoveSelectedFilesDialog(close_dialog_callback)
                    end,
                },
            },
            {}, -- separator
            filemanagerutil.genMultipleStatusButtonsRow(self.selected_files,
                close_dialog_toggle_select_mode_callback, not actions_enabled),
            {}, -- separator
            {
                filemanagerutil.genMultipleResetSettingsButton(self.selected_files,
                    close_dialog_toggle_select_mode_callback, not actions_enabled),
                self.collections:genAddToCollectionButton(self.selected_files,
                    close_dialog_callback, toggle_select_mode_callback, not actions_enabled),
            },
            {
                self.collections:genExportHighlightsButton(self.selected_files, close_dialog_callback, not actions_enabled),
                self.collections:genBookmarkBrowserButton(self.selected_files, close_dialog_callback, not actions_enabled),
            },
            {}, -- separator
            {
                {
                    text = _("New folder"),
                    callback = function()
                        UIManager:close(self.plus_dialog)
                        self:createFolder()
                    end,
                },
                self.folder_shortcuts:genShowFolderShortcutsButton(close_dialog_callback),
            },
            {}, -- separator
            {
                {
                    text = _("Deselect all"),
                    enabled = actions_enabled,
                    callback = function()
                        UIManager:close(self.plus_dialog)
                        for file in pairs (self.selected_files) do
                            self.selected_files[file] = nil
                        end
                        self.file_chooser:selectAllFilesInFolder(false) -- undim
                    end,
                },
                {
                    text = _("Select all files in folder"),
                    callback = function()
                        UIManager:close(self.plus_dialog)
                        self.file_chooser:selectAllFilesInFolder(true)
                    end,
                },
            },
            {
                {
                    text = _("Exit select mode"),
                    callback = function()
                        UIManager:close(self.plus_dialog)
                        self:onToggleSelectMode()
                    end,
                },
                {
                    text = _("Show selected files list"),
                    enabled = actions_enabled,
                    callback = function()
                        UIManager:close(self.plus_dialog)
                        self:showSelectedFilesList()
                    end,
                },
            },
        }

        local refresh_button = self.coverbrowser
            and self.coverbrowser:genMultipleRefreshBookInfoButton(close_dialog_toggle_select_mode_callback, not actions_enabled)
        if refresh_button ~= nil then
            table.insert(buttons, 7, refresh_button) -- before 'select mode' buttons
        end

    else -- no selected files
        local folder = self.file_chooser.path
        local function refresh_titlebar_callback()
            self:updateTitleBarPath(folder)
        end
        title = BD.dirpath(filemanagerutil.abbreviate(folder))
        buttons = {
            {
                {
                    text = _("Select files"),
                    callback = function()
                        UIManager:close(self.plus_dialog)
                        self:onToggleSelectMode()
                    end,
                },
            },
            {
                {
                    text = _("New folder"),
                    callback = function()
                        UIManager:close(self.plus_dialog)
                        self:createFolder()
                    end,
                },
            },
            {
                {
                    text = _("Paste"),
                    enabled = self.clipboard and true or false,
                    callback = function()
                        UIManager:close(self.plus_dialog)
                        self:pasteFileFromClipboard()
                    end,
                },
            },
            {
                {
                    text = _("Set as HOME folder"),
                    callback = function()
                        UIManager:close(self.plus_dialog)
                        self:setHome()
                    end
                },
            },
            {
                {
                    text = _("Go to HOME folder"),
                    callback = function()
                        UIManager:close(self.plus_dialog)
                        self:onHome()
                    end
                },
            },
            {
                {
                    text = _("Open random document"),
                    callback = function()
                        UIManager:close(self.plus_dialog)
                        -- any random document
                        self:openRandomFile(folder, false)
                    end,
                    hold_callback = function()
                        UIManager:close(self.plus_dialog)
                        -- only previously unopened
                        self:openRandomFile(folder, true)
                    end
                },
            },
            {
                self.folder_shortcuts:genShowFolderShortcutsButton(close_dialog_callback),
            },
            {
                self.folder_shortcuts:genAddRemoveShortcutButton(folder, close_dialog_callback, refresh_titlebar_callback),
            },
        }

        if Device:hasExternalSD() then
            table.insert(buttons, 4, { -- after "Paste" or "Import files here" button
                {
                    text_func = function()
                        return Device:isValidPath(folder)
                            and _("Switch to SDCard") or _("Switch to internal storage")
                    end,
                    callback = function()
                        UIManager:close(self.plus_dialog)
                        if Device:isValidPath(folder) then
                            local ok, sd_path = Device:hasExternalSD()
                            if ok then
                                self.file_chooser:changeToPath(sd_path)
                            end
                        else
                            self.file_chooser:changeToPath(Device.home_dir)
                        end
                    end,
                },
            })
        end

        if Device:canImportFiles() then
            table.insert(buttons, 4, { -- always after "Paste" button
                {
                    text = _("Import files here"),
                    enabled = Device:isValidPath(folder),
                    callback = function()
                        UIManager:close(self.plus_dialog)
                        Device.importFile(folder)
                    end,
                },
            })
        end

        local extract_button = self.coverbrowser and self.coverbrowser:genExtractBookInfoButton(close_dialog_callback)
        if extract_button ~= nil then
            table.insert(buttons, {}) -- separator
            table.insert(buttons, extract_button)
        end

    end

    return title, buttons
end

function FileManager:onShowPlusMenu()
    local title, buttons = self:getPlusDialogButtons()
    self.plus_dialog = ButtonDialog:new{
        title = title,
        title_align = "center",
        buttons = buttons,
    }
    UIManager:show(self.plus_dialog)
    return true
end

function FileManager:reinit(path, focused_file)
    path = path or self.path
    focused_file = focused_file or self.focused_file
    UIManager:flushSettings()
    self.dimen = Screen:getSize()
    -- backup the root path and path items
    self.root_path = ffiUtil.realpath(path or self.file_chooser.path)
    local path_items_backup = {}
    for k, v in pairs(self.file_chooser.path_items) do
        path_items_backup[k] = v
    end
    -- reinit filemanager
    self.focused_file = focused_file
    self:setupLayout()
    self:handleEvent(Event:new("SetDimensions", self.dimen))
    self.file_chooser.path_items = path_items_backup
    -- self:init() has already done file_chooser:refreshPath()
    -- (by virtue of rebuilding file_chooser), so this one
    -- looks unnecessary (cheap with classic mode, less cheap with
    -- CoverBrowser plugin's cover image renderings)
    -- self:onRefresh()
end

FileManager.rotate = FileManager.reinit

-- So that the key navigation shortcuts apply right away.
-- This will also naturally call registerKeyEvents
FileManager.onPhysicalKeyboardConnected = FileManager.reinit
FileManager.onPhysicalKeyboardDisconnected = FileManager.reinit

function FileManager:onClose()
    logger.dbg("close filemanager")
    PluginLoader:finalize()
    self:handleEvent(Event:new("SaveSettings"))
    G_reader_settings:flush()
    UIManager:close(self)
    return true
end

function FileManager:onFlushSettings()
    self:handleEvent(Event:new("SaveSettings"))
    G_reader_settings:flush()
end

function FileManager:onCloseWidget()
    if FileManager.instance == self then
        logger.dbg("Tearing down FileManager", tostring(self))
    else
        logger.warn("FileManager instance mismatch! Closed", tostring(self), "while the active one is supposed to be", tostring(FileManager.instance))
    end
    FileManager.instance = nil
end

function FileManager:onShowingReader()
    -- Allows us to optimize out a few useless refreshes in various CloseWidgets handlers...
    self.tearing_down = true
    -- Clear the dither flag to prevent it from infecting the queue and re-inserting a full-screen refresh...
    self.dithered = nil

    self:onClose()
end

-- Same as above, except we don't close it yet. Useful for plugins that need to close custom Menus before calling showReader.
function FileManager:onSetupShowReader()
    self.tearing_down = true
    self.dithered = nil
end

function FileManager:onRefresh()
    self.file_chooser:refreshPath()
    return true
end

FileManager.onRefreshContent = FileManager.onRefresh
FileManager.onBookMetadataChanged = FileManager.onRefresh

function FileManager:onHome()
    UIManager:setSuspendRepaints(false)
    if not self.file_chooser:goHome() then
        self:setHome()
    end
    return true
end

function FileManager:setHome(path)
    path = path or self.file_chooser.path
    UIManager:show(ConfirmBox:new{
        text = T(_("Set '%1' as HOME folder?"), BD.dirpath(path)),
        ok_text = _("Set as HOME"),
        ok_callback = function()
            local path_refreshed = self.folder_shortcuts:updateShortcut("home_dir", path)
            G_reader_settings:saveSetting("home_dir", path)
            self:updateTitleBarPath()
            if not path_refreshed and G_reader_settings:isTrue("lock_home_folder") then
                self.file_chooser:refreshPath()
            end
        end,
    })
    return true
end

function FileManager:openRandomFile(dir, unopened_only)
    local match_func = function(file)
        if unopened_only then
            return DocumentRegistry:hasProvider(file) and not BookList.hasBookBeenOpened(file)
        else
            return DocumentRegistry:hasProvider(file)
        end
    end
    local random_file = filemanagerutil.getRandomFile(dir, match_func)
    if random_file then
        UIManager:show(MultiConfirmBox:new{
            text = T(_("Do you want to open %1?"), BD.filename(ffiUtil.basename(random_file))),
            choice1_text = _("Open"),
            choice1_callback = function()
                local ReaderUI = require("apps/reader/readerui")
                ReaderUI:showReader(random_file)
            end,
            -- @translators Another file. This is a button on the open random file dialog. It presents a file with the choices Open/Another.
            choice2_text = _("Another"),
            choice2_callback = function()
                self:openRandomFile(dir, unopened_only)
            end,
        })
    else
        UIManager:show(InfoMessage:new{
            text = _("File not found"),
        })
    end
end

function FileManager:copyFile(file)
    self.cutfile = false
    self.clipboard = file
end

function FileManager:cutFile(file)
    self.cutfile = true
    self.clipboard = file
end

function FileManager:pasteFileFromClipboard(file)
    if self.file_chooser.path:match("✪ Collections") then
        local Notification = require("ui/widget/notification")
        UIManager:show(Notification:new{
            text = _("Can't copy into a collection"),
        })
        return
    end
    local orig_file = ffiUtil.realpath(self.clipboard)
    local orig_name = ffiUtil.basename(orig_file)
    local dest_path = ffiUtil.realpath(file or self.file_chooser.path)
    dest_path = isFile(dest_path) and dest_path:match("(.*/)") or dest_path
    local dest_file = ffiUtil.joinPath(dest_path, orig_name)
    if orig_file == dest_file or orig_file == dest_path then -- do not paste to itself
        self.clipboard = nil
        return
    end
    local is_file = isFile(orig_file)

    local function doPaste()
        local ok
        if self.cutfile then
            ok = self:moveFile(orig_file, dest_path)
        else
            ok = self:copyRecursive(orig_file, dest_path)
        end
        if ok then
            if is_file then -- move or copy sdr
                DocSettings.updateLocation(orig_file, dest_file, not self.cutfile)
            end
            if self.cutfile then -- for move only
                if is_file then
                    ReadHistory:updateItem(orig_file, dest_file)
                    ReadCollection:updateItem(orig_file, dest_file)
                else
                    ReadHistory:updateItemsByPath(orig_file, dest_file)
                    ReadCollection:updateItemsByPath(orig_file, dest_file)
                    self.folder_shortcuts:updateItemsByPath(orig_file, dest_file) -- will update system folders in settings
                end
            end
            self.clipboard = nil
            self:onRefresh()
        else
            local text = self.cutfile and "Failed to move:\n%1\nto:\n%2"
                                       or "Failed to copy:\n%1\nto:\n%2"
            UIManager:show(InfoMessage:new{
                text = T(_(text), BD.filepath(orig_name), BD.dirpath(dest_path)),
                icon = "notice-warning",
            })
        end
    end

    local mode_dest = lfs.attributes(dest_file, "mode")
    if mode_dest then -- file or folder with target name already exists
        local can_overwrite = (mode_dest == "file") == is_file
        local text = can_overwrite == is_file and T(_("File already exists:\n%1"), BD.filename(orig_name))
                                               or T(_("Folder already exists:\n%1"), BD.directory(orig_name))
        if can_overwrite then
            UIManager:show(ConfirmBox:new{
                text = text,
                ok_text = _("Overwrite"),
                ok_callback = function()
                    doPaste()
                end,
            })
        else
            UIManager:show(InfoMessage:new{
                text = text,
                icon = "notice-warning",
            })
        end
    else
        doPaste()
    end
end

function FileManager:showCopyMoveSelectedFilesDialog(close_callback, folder)
    local text, ok_text
    if self.cutfile then
        text = folder and _("Move selected files?") or _("Move selected files to the current folder?")
        ok_text = _("Move")
    else
        text = folder and _("Copy selected files?") or _("Copy selected files to the current folder?")
        ok_text = _("Copy")
    end
    local confirmbox, check_button_overwrite
    confirmbox = ConfirmBox:new{
        text = text,
        ok_text = ok_text,
        ok_callback = function()
            close_callback()
            self:pasteSelectedFiles(check_button_overwrite.checked, folder)
        end,
    }
    check_button_overwrite = CheckButton:new{
        text = _("overwrite existing files"),
        checked = true,
        parent = confirmbox,
    }
    confirmbox:addWidget(check_button_overwrite)
    UIManager:show(confirmbox)
end

function FileManager:pasteSelectedFiles(overwrite, folder)
    local dest_path = ffiUtil.realpath(folder or self.file_chooser.path)
    local ok_files = {}
    for orig_file in pairs(self.selected_files) do
        local orig_name = ffiUtil.basename(orig_file)
        local dest_file = ffiUtil.joinPath(dest_path, orig_name)
        if ffiUtil.realpath(orig_file) == dest_file then -- do not paste to itself
            self.selected_files[orig_file] = nil
        else
            local ok
            local dest_mode = lfs.attributes(dest_file, "mode")
            if not dest_mode or (dest_mode == "file" and overwrite) then
                if self.cutfile then
                    ok = self:moveFile(orig_file, dest_path)
                else
                    ok = self:copyRecursive(orig_file, dest_path)
                end
            end
            if ok then
                DocSettings.updateLocation(orig_file, dest_file, not self.cutfile)
                ok_files[orig_file] = true
                self.selected_files[orig_file] = nil
            end
        end
    end
    local skipped_nb = util.tableSize(self.selected_files)
    if util.tableSize(ok_files) > 0 then
        if self.cutfile then -- for move only
            ReadHistory:updateItems(ok_files, dest_path)
            ReadCollection:updateItems(ok_files, dest_path)
        end
        if skipped_nb > 0 then
            self:onRefresh()
        end
    end
    if skipped_nb > 0 then -- keep select mode on
        local text = self.cutfile and T(N_("1 file was not moved", "%1 files were not moved", skipped_nb), skipped_nb)
                                   or T(N_("1 file was not copied", "%1 files were not copied", skipped_nb), skipped_nb)
        UIManager:show(InfoMessage:new{
            text = text,
            icon = "notice-warning",
        })
    else
        self:onToggleSelectMode(true)
    end
end

function FileManager:createFolder()
    local input_dialog, check_button_enter_folder
    input_dialog = InputDialog:new{
        title = _("New folder"),
        buttons = {
            {
                {
                    text = _("Cancel"),
                    id = "close",
                    callback = function()
                        UIManager:close(input_dialog)
                    end,
                },
                {
                    text = _("Create"),
                    is_enter_default = true,
                    callback = function()
                        local new_folder_name = input_dialog:getInputText()
                        if new_folder_name == "" then return end
                        UIManager:close(input_dialog)
                        local new_folder = string.format("%s/%s", self.file_chooser.path, new_folder_name)
                        if util.makePath(new_folder) then
                            if check_button_enter_folder.checked then
                                self.file_chooser:changeToPath(new_folder)
                            else
                                self.file_chooser:refreshPath()
                            end
                        else
                            UIManager:show(InfoMessage:new{
                                text = T(_("Failed to create folder:\n%1"), BD.directory(new_folder_name)),
                                icon = "notice-warning",
                            })
                        end
                    end,
                },
            }
        },
    }
    check_button_enter_folder = CheckButton:new{
        text = _("Enter folder after creation"),
        checked = false,
        parent = input_dialog,
    }
    input_dialog:addWidget(check_button_enter_folder)
    UIManager:show(input_dialog)
    input_dialog:onShowKeyboard()
end

function FileManager:showDeleteFileDialog(filepath, post_delete_callback, pre_delete_callback)
    local file = ffiUtil.realpath(filepath)
    if file == nil then
        UIManager:show(InfoMessage:new{
            text = T(_("File not found:\n%1"), BD.filepath(filepath)),
            icon = "notice-warning",
        })
        return
    end
    local is_file = isFile(file)
    local text = (is_file and _("Delete file permanently?") or _("Delete folder permanently?"))
        .. "\n\n" .. BD.filepath(file) .. "\n"
    local confirmbox
    confirmbox = ConfirmBox:new{
        text = text,
        ok_text = _("Delete"),
        ok_callback = function()
            if pre_delete_callback then
                pre_delete_callback()
            end
            if self:deleteFile(file, is_file) and post_delete_callback then
                post_delete_callback()
                if G_reader_settings:isTrue("top_manager_infmandhistory")
                    and util.getFileNameSuffix(filepath) == "epub"
                    and _G.all_files
                    and _G.all_files[filepath] then
                    _G.all_files[filepath] = nil
                    local util = require("util")
                    util.generateStats()
                end
            end
        end,
    }
    if is_file then
        local doc_settings = BookList.hasBookBeenOpened(file) and BookList.getDocSettings(file)
        if doc_settings and doc_settings:has("doc_props") and doc_settings:has("partial_md5_checksum") then
            self.addMetadataArcCheckButton(confirmbox)
        end
    end
    UIManager:show(confirmbox)
end

function FileManager.addMetadataArcCheckButton(confirmbox)
    local folder = G_reader_settings:readSetting("document_metadata_arc_folder")
    local enabled = folder ~= nil and lfs.attributes(folder, "mode") == "directory"
    confirmbox:addWidget(CheckButton:new{
        text = _("save book metadata to archive"),
        enabled = enabled,
        checked = enabled and G_reader_settings:isTrue("document_metadata_arc_on_deletion"),
        parent = confirmbox,
        callback = function()
            G_reader_settings:flipNilOrFalse("document_metadata_arc_on_deletion")
        end,
    })
end

function FileManager:deleteFile(file, is_file)
    if is_file then
        local ok = os.remove(file)
        if ok then
            BookList.resetBookInfoCache(file)
            DocSettings.updateLocation(file) -- delete sdr
            ReadHistory:fileDeleted(file)
            ReadCollection:removeItem(file)
            return true
        end
    else
        local ok = ffiUtil.purgeDir(file)
        if ok then
            ReadHistory:folderDeleted(file) -- will delete sdr
            ReadCollection:removeItemsByPath(file)
            self.folder_shortcuts:updateItemsByPath(nil, file) -- will delete system folders in settings
            return true
        end
    end
    UIManager:show(InfoMessage:new{
        text = T(_("Failed to delete:\n%1"), BD.filepath(file)),
        icon = "notice-warning",
    })
end

function FileManager:deleteSelectedFiles()
    local ok_files = {}
    for orig_file in pairs(self.selected_files) do
        local file_abs_path = ffiUtil.realpath(orig_file)
        local ok = file_abs_path and os.remove(file_abs_path)
        if ok then
            BookList.resetBookInfoCache(file_abs_path)
            DocSettings.updateLocation(file_abs_path) -- delete sdr
            ok_files[orig_file] = true
            self.selected_files[orig_file] = nil
        end
    end
    local skipped_nb = util.tableSize(self.selected_files)
    if util.tableSize(ok_files) > 0 then
        ReadHistory:removeItems(ok_files)
        ReadCollection:removeItems(ok_files)
        if skipped_nb > 0 then
            self:onRefresh()
        end
    end
    if skipped_nb > 0 then -- keep select mode on
        UIManager:show(InfoMessage:new{
            text = T(N_("Failed to delete 1 file.", "Failed to delete %1 files.", skipped_nb), skipped_nb),
            icon = "notice-warning",
        })
    else
        self:onToggleSelectMode(true)
    end
end

function FileManager:showRenameFileDialog(file, is_file)
    local dialog
    dialog = InputDialog:new{
        title = is_file and _("Rename file") or _("Rename folder"),
        input = ffiUtil.basename(file),
        buttons = {{
            {
                text = _("Cancel"),
                id = "close",
                callback = function()
                    UIManager:close(dialog)
                end,
            },
            {
                text = _("Rename"),
                callback = function()
                    local new_name = dialog:getInputText()
                    if new_name ~= "" then
                        UIManager:close(dialog)
                        self:renameFile(file, new_name, is_file)
                        if G_reader_settings:isTrue("top_manager_infmandhistory")
                        and util.getFileNameSuffix(file) == "epub"
                        and _G.all_files
                        and _G.all_files[file] then
                            _G.all_files[new_name] = _G.all_files[file]
                            _G.all_files[file] = nil
                            local util = require("util")
                            util.generateStats()
                        end
                    end
                end,
            },
        }},
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function FileManager:renameFile(file, basename, is_file)
    if ffiUtil.basename(file) == basename then return end
    local dest = ffiUtil.joinPath(ffiUtil.dirname(file), basename)

    local function doRenameFile()
        if self:moveFile(file, dest) then
            if is_file then
                DocSettings.updateLocation(file, dest)
                ReadHistory:updateItem(file, dest) -- (will update "lastfile" if needed)
                ReadCollection:updateItem(file, dest)
            else
                ReadHistory:updateItemsByPath(file, dest)
                ReadCollection:updateItemsByPath(file, dest)
                self.folder_shortcuts:updateItemsByPath(file, dest) -- will update system folders in settings
            end
            self:onRefresh()
        else
            UIManager:show(InfoMessage:new{
                text = T(_("Failed to rename:\n%1\nto:\n%2"), BD.filepath(file), BD.filepath(dest)),
                icon = "notice-warning",
            })
        end
    end

    local mode_dest = lfs.attributes(dest, "mode")
    if mode_dest then
        local text, ok_text
        if (mode_dest == "file") ~= is_file then
            if is_file then
                text = T(_("Folder already exists:\n%1\nFile cannot be renamed."), BD.directory(basename))
            else
                text = T(_("File already exists:\n%1\nFolder cannot be renamed."), BD.filename(basename))
            end
            UIManager:show(InfoMessage:new{
                text = text,
                icon = "notice-warning",
            })
        else
            if is_file then
                text = T(_("File already exists:\n%1\nOverwrite file?"), BD.filename(basename))
                ok_text = _("Overwrite")
            else
                text = T(_("Folder already exists:\n%1\nMove the folder inside it?"), BD.directory(basename))
                ok_text = _("Move")
            end
            UIManager:show(ConfirmBox:new{
                text = text,
                ok_text = ok_text,
                ok_callback = function()
                    doRenameFile()
                end,
            })
        end
    else
        doRenameFile()
    end
end

--- @note: This is the *only* safe way to instantiate a new FileManager instance!
function FileManager:showFiles(path, focused_file, selected_files)
    -- Warn about and close any pre-existing FM instances first...
    if FileManager.instance then
        logger.warn("FileManager instance mismatch! Tried to spin up a new instance, while we still have an existing one:", tostring(FileManager.instance))
        -- Close the old one first!
        FileManager.instance:onClose()
    end

    path = ffiUtil.realpath(path or G_reader_settings:readSetting("lastdir") or filemanagerutil.getDefaultDir())
    G_reader_settings:saveSetting("lastdir", path)
    self:setRotationMode()
    local file_manager = FileManager:new{
        dimen = Screen:getSize(),
        covers_fullscreen = true, -- hint for UIManager:_repaint()
        root_path = path,
        focused_file = focused_file,
        selected_files = selected_files,
    }
    self.topbar = Topbar:new{
        view = nil,
        ui = nil,
        fm = true,
    }
    UIManager:show(file_manager)
end

--- A shortcut to execute mv.
-- @treturn boolean result of mv command
function FileManager:moveFile(from, to)
    return ffiUtil.execute(self.mv_bin, from, to) == 0
end

--- A shortcut to execute cp.
-- @treturn boolean result of cp command
function FileManager:copyFileFromTo(from, to)
    return ffiUtil.execute(self.cp_bin, from, to) == 0
end

--- A shortcut to execute cp recursively.
-- @treturn boolean result of cp command
function FileManager:copyRecursive(from, to)
    return ffiUtil.execute(self.cp_bin, "-r", from, to ) == 0
end

function FileManager:onShowFolderMenu()
    local button_dialog
    local function genButton(button_text, button_path)
        return {{
            text = button_text,
            avoid_text_truncation = false,
            menu_style = true,
            callback = function()
                UIManager:close(button_dialog)
                self.file_chooser:changeToPath(button_path)
            end,
            hold_callback = function()
                return true -- do not move the menu
            end,
        }}
    end

    local curr_path = self.file_chooser.path
    local home_dir = filemanagerutil.getHomeFolder()
    local home_dir_shortened = G_reader_settings:nilOrTrue("shorten_home_dir")
    local home_dir_not_locked = G_reader_settings:nilOrFalse("lock_home_folder")
    local home_dir_suffix = "  \u{f015}" -- "home" character
    local buttons = {}
    -- root folder
    local text
    local path = "/"
    local is_home = path == home_dir
    local home_found = is_home or home_dir_not_locked
    if home_found then
        text = path
        if is_home and home_dir_shortened then
            text = text .. home_dir_suffix
        end
        table.insert(buttons, genButton(text, path))
    end
    -- other folders
    local indent = 0
    for part in curr_path:gmatch("([^/]+)") do
        text = (#buttons == 0 and path or (" "):rep(indent) .. "└ ") .. part
        path = path .. part .. "/"
        is_home = path == home_dir or path == home_dir .. "/"
        if not home_found and is_home then
            home_found = true
        end
        if home_found then
            if is_home and home_dir_shortened then
                text = text .. home_dir_suffix
            end
            table.insert(buttons, genButton(text, path))
            indent = indent + 1
        end
    end
    -- subfolders
    if FileChooser.show_flat_view then
        local subfolders = {}
        local ok, iter, dir_obj = pcall(lfs.dir, curr_path)
        if ok then
            for f in iter, dir_obj do
                if FileChooser.show_hidden or not util.stringStartsWith(f, ".") then
                    local attributes = lfs.attributes(curr_path .. "/" .. f)
                    if attributes and attributes.mode == "directory" and f ~= "." and f ~= ".."
                            and self.file_chooser:show_dir(f) then
                        table.insert(subfolders, { text = f })
                    end
                end
            end
        end
        if #subfolders > 0 then
            if #subfolders > 1 then
                table.sort(subfolders, BookList.getCollateSortFunc())
            end
            table.insert(buttons, {}) -- separator
            local prefix = (" "):rep(indent + 1) .. "└ "
            for _, f in ipairs(subfolders) do
                table.insert(buttons, genButton(prefix .. f.text, curr_path .. "/" .. f.text))
            end
        end
    end

    button_dialog = ButtonDialog:new{
        shrink_unneeded_width = true,
        buttons = buttons,
        anchor = function()
            return self.title_bar.left_button.image.dimen
        end,
    }
    UIManager:show(button_dialog)
end

function FileManager:showSelectedFilesList()
    local selected_files = {}
    for file in pairs(self.selected_files) do
        table.insert(selected_files, {
            text = filemanagerutil.abbreviate(file),
            filepath = file,
            bidi_wrap_func = BD.filepath,
        })
    end
    local sort_func = BookList.getCollateSortFunc()
    local function sorting(a, b)
        local a_path, a_name = util.splitFilePathName(a.text)
        local b_path, b_name = util.splitFilePathName(b.text)
        if a_path == b_path then
            return sort_func({ text = a_name }, { text = b_name })
        end
        return sort_func({ text = a_path }, { text = b_path })
    end
    table.sort(selected_files, sorting)

    local menu
    menu = BookList:new{
        title = T(_("Selected files (%1)"), #selected_files),
        item_table = selected_files,
        truncate_left = true,
        onMenuSelect = function(_, item)
            UIManager:close(menu)
            self.file_chooser:changeToPath(util.splitFilePathName(item.filepath), item.filepath)
        end,
    }
    UIManager:show(menu)
end

function FileManager:onTap(arg, ges_ev)
    self._manager.ui.statistics:onShowCalendarView()
    return true
end

function FileManager:onTapBottomRight(arg, ges_ev)
    return self:onToggleSortByMode()
end

function FileManager:onDoubleTapBottonRight(arg, ges_ev)
    return self:onToggleReverseSorting()
end

function FileManager:showOpenWithDialog(file)
    local file_associated_provider_key = DocumentRegistry:getAssociatedProviderKey(file, false)
    local type_associated_provider_key = DocumentRegistry:getAssociatedProviderKey(file, true)
    local file_provider_key = file_associated_provider_key
                           or type_associated_provider_key
                           or DocumentRegistry:getProvider(file).provider

    -- radio buttons (all providers)
    local function genRadioButton(provider, is_unsupported)
        return {{
            -- @translators %1 is the provider name, such as Cool Reader Engine or MuPDF.
            text = is_unsupported and T(_("%1 ~Unsupported"), provider.provider_name) or provider.provider_name,
            checked = not is_unsupported and provider.provider == file_provider_key,
            provider = provider,
        }}
    end
    local radio_buttons = {}
    local providers = DocumentRegistry:getProviders(file) -- document providers
    if providers then
        for _, provider in ipairs(providers) do
            table.insert(radio_buttons, genRadioButton(provider.provider))
        end
    else
        table.insert(radio_buttons, genRadioButton(DocumentRegistry.known_providers["mupdf"], true))
        table.insert(radio_buttons, genRadioButton(DocumentRegistry.known_providers["crengine"], true))
    end
    for _, provider in ipairs(DocumentRegistry:getAuxProviders()) do -- auxiliary providers
        local is_filetype_supported
        if provider.enabled_func then -- module
            is_filetype_supported = provider.enabled_func(file)
        else -- plugin
            is_filetype_supported = self[provider.provider]:isFileTypeSupported(file)
        end
        if is_filetype_supported then
            table.insert(radio_buttons, genRadioButton(provider))
        end
    end

    -- buttons
    local __, filename_pure = util.splitFilePathName(file)
    filename_pure = BD.filename(filename_pure)
    local filename_suffix = util.getFileNameSuffix(file):lower()
    local dialog
    local buttons = {}
    -- row: wide button
    if file_associated_provider_key then
        table.insert(buttons, {{
            text = _("Reset default for this file"),
            callback = function()
                DocumentRegistry:setProvider(file, nil, false)
                UIManager:close(dialog)
            end,
        }})
    end
    -- row: wide button
    if type_associated_provider_key then
        table.insert(buttons, {{
            text = T(_("Reset default for %1 files"), filename_suffix),
            callback = function()
                DocumentRegistry:setProvider(file, nil, true)
                UIManager:close(dialog)
            end,
        }})
    end
    -- row: wide button
    local associated_providers = DocumentRegistry:getAssociatedProviderKey() -- hash table
    if associated_providers ~= nil and next(associated_providers) ~= nil then
        table.insert(buttons, {{
            text = _("View defaults for file types"),
            callback = function()
                local max_len = 0 -- align extensions
                for extension in pairs(associated_providers) do
                    if max_len < #extension then
                        max_len = #extension
                    end
                end
                local t = {}
                for extension, provider_key in pairs(associated_providers) do
                    local provider = DocumentRegistry:getProviderFromKey(provider_key)
                    if provider then
                        local space = string.rep(" ", max_len - #extension)
                        table.insert(t, T("%1%2: %3", extension, space, provider.provider_name))
                    end
                end
                table.sort(t)
                UIManager:show(InfoMessage:new{
                    text = table.concat(t, "\n"),
                    monospace_font = true,
                })
            end,
        }})
    end
    -- row: 2 buttons
    table.insert(buttons, {
        {
            text = _("Cancel"),
            id = "close",
            callback = function()
                UIManager:close(dialog)
            end,
        },
        {
            text = _("Open"),
            is_enter_default = true,
            callback = function()
                local provider = dialog.radio_button_table.checked_button.provider
                if dialog._check_file_button.checked then -- set this file associated provider
                    UIManager:show(ConfirmBox:new{
                        text = T(_("Always open '%2' with %1?"), provider.provider_name, filename_pure),
                        ok_text = _("Always"),
                        ok_callback = function()
                            DocumentRegistry:setProvider(file, provider, false)
                            FileManager.openFile(self, file, provider)
                            UIManager:close(dialog)
                        end,
                    })
                elseif dialog._check_global_button.checked then -- set file type associated provider
                    UIManager:show(ConfirmBox:new{
                        text = T(_("Always open %2 files with %1?"), provider.provider_name, filename_suffix),
                        ok_text = _("Always"),
                        ok_callback = function()
                            DocumentRegistry:setProvider(file, provider, true)
                            FileManager.openFile(self, file, provider)
                            UIManager:close(dialog)
                        end,
                    })
                else -- open just once
                    FileManager.openFile(self, file, provider)
                    UIManager:close(dialog)
                end
            end,
        },
    })

    local OpenWithDialog = require("ui/widget/openwithdialog")
    dialog = OpenWithDialog:new{
        title = T(_("Open %1 with:"), filename_pure),
        radio_buttons = radio_buttons,
        buttons = buttons,
    }
    UIManager:show(dialog)
end

function FileManager:openFile(file, provider, doc_caller_callback, aux_caller_callback, after_open_callback)
    local is_provider_forced
    if provider then -- called from Open with… dialog
        is_provider_forced = true
    else
        provider, is_provider_forced = DocumentRegistry:getProvider(file, true) -- include auxiliary
    end
    if provider and provider.order then -- auxiliary
        if aux_caller_callback then
            aux_caller_callback()
        end
        if provider.callback then -- module
            provider.callback(file)
        else -- plugin
            self[provider.provider]:openFile(file)
        end
    else -- document
        if doc_caller_callback then
            doc_caller_callback()
        end
        local ReaderUI = require("apps/reader/readerui")
        ReaderUI:showReader(file, provider, nil, is_provider_forced, after_open_callback)
    end
end

-- Dispatcher helpers

function FileManager.getDisplayModeActions()
    local action_names, action_texts = { "classic" }, { _("Classic (filename only)") }
    local ui = FileManager.instance or require("apps/reader/readerui").instance
    if ui.coverbrowser then
        for _, v in ipairs(ui.coverbrowser.modes) do
            local action_text, action_name = unpack(v)
            if action_name then -- skip Classic
                table.insert(action_names, action_name)
                table.insert(action_texts, action_text)
            end
        end
    end
    return action_names, action_texts
end

function FileManager:onSetDisplayMode(mode)
    if self.coverbrowser then
        mode = mode ~= "classic" and mode or nil
        self.coverbrowser:setDisplayMode(mode)
    end
    return true
end

function FileManager.getSortByActions()
    local collates = {}
    for k, v in pairs(FileChooser.collates) do
        table.insert(collates, {
            name = k,
            text = v.text,
            menu_order = v.menu_order,
        })
    end
    table.sort(collates, function(a, b) return a.menu_order < b.menu_order end)

    local action_names, action_texts = {}, {}
    for _, v in ipairs(collates) do
        table.insert(action_names, v.name)
        table.insert(action_texts, v.text)
    end
    return action_names, action_texts
end

function FileManager:onSetSortBy(mode)
    G_reader_settings:saveSetting("collate", mode)
    self.file_chooser:clearSortingCache()
    self.file_chooser:refreshPath()
    return true
end

function FileManager:onSetReverseSorting(toggle)
    G_reader_settings:saveSetting("reverse_collate", toggle or nil)
    self.file_chooser:refreshPath()
    return true
end

function FileManager:onSetMixedSorting(toggle)
    G_reader_settings:saveSetting("collate_mixed", toggle or nil)

    self.file_chooser:refreshPath()
    return true
end

function FileManager:onSetFlatView(toggle)
    FileChooser.show_flat_view = toggle
    G_reader_settings:saveSetting("show_flat_view", toggle)
    self.file_chooser:refreshPath()
    return true
end

function FileManager:onOpenLastDoc()
    local last_file = G_reader_settings:readSetting("lastfile")
    if last_file and lfs.attributes(last_file, "mode") == "file" then
        self:openFile(last_file)
    else
        UIManager:show(InfoMessage:new{ text = _("Cannot open previous document") })
    end
    return true
end

function FileManager:onOpenNextOrPreviousFileInFolder(prev)
    local last_file = G_reader_settings:readSetting("lastfile")
    if not last_file then return true end
    local file = self.file_chooser:getNextOrPreviousFileInFolder(last_file, prev)
    if file then
        self:openFile(file)
    else
        UIManager:show(InfoMessage:new{
            text = prev and _("Last book is the first file in the folder. No previous file to open.")
                         or _("Last book is the last file in the folder. No next file to open."),
        })
    end
    return true
end

-- ignore_double_tap: true when called from the two-finger swipes, which work
-- whether double tap is enabled or not
function FileManager:onToggleReverseSorting(ignore_double_tap)
    if self.bookshelf and self.bookshelf:_isShowing() then return end
    if self.disable_double_tap and ignore_double_tap ~= true then return end
    local DataStorage = require("datastorage")
    if ffiUtil.realpath(DataStorage:getSettingsDir() .. "/calibre.lua") then
        self:onSetReverseSorting(not G_reader_settings:isTrue("reverse_collate"))
        self.file_chooser:onGotoPage(1)
    end
    if G_reader_settings:isTrue("simpleui_enabled") then
        UIManager:setDirty(self.topbar, "ui")
    end

    return true
end

-- ignore_double_tap: true when called from the two-finger swipes, which work
-- whether double tap is enabled or not
function FileManager:onToggleSortByMode(ignore_double_tap)
    if self.bookshelf and self.bookshelf:_isShowing() then return end
    if self.disable_double_tap and ignore_double_tap ~= true then return end
    local DataStorage = require("datastorage")
    if ffiUtil.realpath(DataStorage:getSettingsDir() .. "/calibre.lua") then
        local sort_by_mode = G_reader_settings:readSetting("collate")
        if sort_by_mode == "strcoll" then
            self:onSetSortBy("finished")
        elseif sort_by_mode == "finished" then
            self:onSetSortBy("publication_date")
        elseif sort_by_mode == "publication_date" then
            self:onSetSortBy("word_count")
        elseif sort_by_mode == "word_count" then
            self:onSetSortBy("gr_rating")
        elseif sort_by_mode == "gr_rating" then
            self:onSetSortBy("gr_votes")
        elseif sort_by_mode == "gr_votes" then
            self:onSetSortBy("series")
        elseif sort_by_mode == "series" then
            self:onSetSortBy("strcoll")
        else
            self:onSetSortBy("strcoll")
        end
        self.file_chooser:onGotoPage(1)
    end
    if G_reader_settings:isTrue("simpleui_enabled") then
        UIManager:setDirty(self.topbar, "ui")
    end

    return true
end

-- Id of the Bookshelf chip that shows the books of a status ("tbr", "mbr"...):
-- the one whose id or label is the status, or whose filter has that status.
local function findStatusChipKey(status)
    local ok, TabModel = pcall(require, "lib/bookshelf_tab_model")
    if not ok or not TabModel or not TabModel.getActive then return nil end
    for _i, tab in ipairs(TabModel.getActive()) do
        local label = tostring(tab.label or ""):lower():gsub("[^%w]", "")
        local f = tab.filter
        local by_filter = type(f) == "table" and type(f.statuses) == "table" and f.statuses[status]
        if tab.id == status or label == status or by_filter then
            return tab.id
        end
    end
end

-- Makes `key` the active chip of a Bookshelf widget that is NOT showing (state
-- only, no rebuild or repaint), as top_reading_sessions does.
local function presetChip(widget, key)
    pcall(function()
        if widget._markOpdsNav then widget:_markOpdsNav() end
        widget._opds_fail_url, widget._opds_fail_err = nil, nil
        if widget._clearDpadFocus then widget:_clearDpadFocus() end
        widget._drilldown_path = {}
        widget.chip = key
        widget._cursor = 1
        if widget._syncPageFromCursor then widget:_syncPageFromCursor() end
        widget._switching_shelf = true
    end)
end

-- Saves the active chip, so a Bookshelf widget created later starts on it.
local function saveActiveChip(key)
    pcall(function()
        local Store = require("lib/bookshelf_settings_store")
        local save = Store.saveDeferred or Store.save
        save("active_chip", key)
    end)
end

-- Goes to the chip of a status ("tbr"): if Bookshelf is showing, only changes
-- the chip; if not, opens it already on that chip.
function FileManager:openBookshelfOnStatus(status)
    local plugin = self.bookshelf
    if not plugin then return end

    local key = findStatusChipKey(status)
    local widget = plugin._widget
    local showing = plugin._isShowing and plugin:_isShowing()

    if showing then
        if key and widget and widget._selectChip then widget:_selectChip(key) end
        return
    end

    if key then
        if widget then presetChip(widget, key) end
        saveActiveChip(key)
    end
    self:handleEvent(Event:new("ToggleBookshelf"))

    if not key then
        -- the chip model may not be loaded until Bookshelf shows
        UIManager:nextTick(function()
            local late_key = findStatusChipKey(status)
            local w = plugin._widget
            if late_key and w and w._selectChip then w:_selectChip(late_key) end
        end)
    end
end
return FileManager
