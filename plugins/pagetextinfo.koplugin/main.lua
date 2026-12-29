-- if true then
--     return { disabled = true, }
-- end

local BD = require("ui/bidi")
local CenterContainer = require("ui/widget/container/centercontainer")
local Dispatcher = require("dispatcher")  -- luacheck:ignore
local InfoMessage = require("ui/widget/infomessage")
local Notification = require("ui/widget/notification")
local UIManager = require("ui/uimanager")
local InputContainer = require("ui/widget/container/inputcontainer")
local Font = require("ui/font")
local TextWidget = require("ui/widget/textwidget")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local MovableContainer = require("ui/widget/container/movablecontainer")
local OverlapGroup = require("ui/widget/overlapgroup")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local LineWidget = require("ui/widget/linewidget")
local Blitbuffer = require("ffi/blitbuffer")
local FrameContainer = require("ui/widget/container/framecontainer")
local TextViewer = require("ui/widget/textviewer")
local CrashLog = require("crashlog_overlay")
local MemoryOverlay = require("memory_overlay")
local WidgetTimeOverlay = require("widget_time_overlay")
local RefreshOverlay = require("refresh_overlay")
local ExitTiming = require("exit_timing")
local Geom = require("ui/geometry")
local Size = require("ui/size")
local Screen = require("device").screen
local LuaSettings = require("luasettings")
local DataStorage = require("datastorage")
local Event = require("ui/event")
local ffiUtil = require("ffi/util")
local datetime = require("datetime")
local Device = require("device")
local ConfirmBox = require("ui/widget/confirmbox")
local logger = require("logger")

-- Times: to the debug log at once, and to the "DIT" lines of the refresh overlay at the next page painting (the
-- moment the dithering lines are sent): sent while loading, before the refresh, they were not seen there
local function timeLog(what, text)
    logger.dbg("[pagetextinfo time] " .. what .. ": " .. text)
    local q = UIManager._pending_times or {}
    UIManager._pending_times = q
    q[#q + 1] = { what, text }
    if #q > 20 then table.remove(q, 1) end
end

local function flushTimes()
    local q, f = UIManager._pending_times, UIManager.dither_logger
    if not (q and f) then return end
    UIManager._pending_times = nil
    for _i, t in ipairs(q) do pcall(f, "TIME " .. t[1], t[2]) end
end

-- Debug: which dithering path was used for what (software, hardware or none). One line each time it changes, in the log
-- (logger.dbg: needs the debug log on) and in the refresh overlay (lines "DIT ..."). Nothing is done when both are off.
local function ditherLog(what, path)
    local last = UIManager._dither_last
    if not last then last = {}; UIManager._dither_last = last end
    local key = "pti|" .. what
    if last[key] == path then return end
    last[key] = path
    logger.dbg("[dither] " .. what .. ": " .. path)
    local f = UIManager.dither_logger
    if f then pcall(f, what, path) end
end

-- the way a widget that only gives the hint (dithered = true) ends up dithered on this device
local function hintPath()
    if Screen.hw_dithering then return "hardware: hint dithered=true, the panel dithers the refresh" end
    if Screen.sw_dithering then return "software: hint has no effect, the pictures are drawn dithered by the code" end
    return "none: this screen has neither hardware nor software dithering"
end
local util = require("util")
-- splitToWords2 only exists in my util.lua: with the stock one, splitToWords
local splitToWords2 = util.splitToWords2 or util.splitToWords

local SQ3 = require("lua-ljsqlite3/init")
local _ = require("gettext")
local T = require("ffi/util").template



local FileManager = require("apps/filemanager/filemanager")
local TitleBar = require("titlebar")
local FileChooser = require("ui/widget/filechooser")
local DocumentRegistry = require("document/documentregistry")
local FileManagerMenu = require("apps/filemanager/filemanagermenu")
local _FileManager_setupLayout_orig = FileManager.setupLayout
local _FileManager_updateTitleBarPath_orig = FileManager.updateTitleBarPath
local C_ = _.pgettext
local DocSettings = require("docsettings")
local filemanagerutil = require("apps/filemanager/filemanagerutil")
local FileManagerConverter = require("apps/filemanager/filemanagerconverter")
local ButtonDialog = require("ui/widget/buttondialog")
local BookList = require("ui/widget/booklist")
local Version = require("version")
local lfs = require("libs/libkoreader-lfs")

local PageTextInfo = InputContainer:extend{
    is_enabled = nil,
    name = "pagetextinfo",
    is_doc_only = false,
}

-- Style of KOReader's top menu (read by the modified touchmenu.lua). Off unless enabled in this plugin's menu;
-- read once at load, so a change needs a restart
local menu_style = G_reader_settings:isTrue("pagetextinfo_menu_style")
package.loaded["pagetextinfo_menu_style"] = {
    tight = menu_style,     -- shorter rows in every tab and submenu
    groups = menu_style,    -- Tools tab in groups, with the arrows at the right
    light_bar = menu_style, -- thin tab bar with a color mark under the open tab
}

PageTextInfo.readability_table = dofile("plugins/pagetextinfo.koplugin/readability_table.lua")
PageTextInfo.genres_table = dofile("plugins/pagetextinfo.koplugin/genres_table.lua")

local function onFolderUp()
    if not (G_reader_settings:isTrue("lock_home_folder") and
        FileManager.instance.file_chooser.path == G_reader_settings:readSetting("home_dir")) then
            FileManager.instance.file_chooser:changeToPath(string.format("%s/..", FileManager.instance.file_chooser.path), FileManager.instance.file_chooser.path)
    end
end

function PageTextInfo:updateTitleBarPath(path)
    -- We dont need the original function
    -- We dont use that title bar and we dont use the subtitle
end

-- Same as in filemanager.lua but using the custom title bar widget
function PageTextInfo:setupLayout()
    self.show_parent = self.show_parent or self
    self.title_bar = TitleBar:new{
        show_parent = self.show_parent,
        fullscreen = "true",
        align = "center",
        title = "",
        title_top_padding = Screen:scaleBySize(6),
        subtitle = "",
        subtitle_truncate_left = true,
        subtitle_fullwidth = true,
        button_padding = Screen:scaleBySize(5),
        -- home
        left_icon = "home2",
        left_icon_size_ratio = 1,
        left_icon_tap_callback = function() self:onHome() end,
        left_icon_hold_callback = function() self:onShowFolderMenu() end,
        -- favorites
        left2_icon = "favorites",
        left2_icon_size_ratio = 1,
        left2_icon_tap_callback = function() FileManager.instance.collections:onShowCollList() end,
        left2_icon_hold_callback = function() FileManager.instance.folder_shortcuts:onShowFolderShortcutsDialog() end,
        -- history
        left3_icon = "history",
        left3_icon_size_ratio = 1,
        left3_icon_tap_callback = function() FileManager.instance.history:onShowHist() end,
        left3_icon_hold_callback = false,
        -- plus menu
        right_icon = self.selected_files and "check2" or "plus2",
        right_icon_size_ratio = 1,
        right_icon_tap_callback = function() self:onShowPlusMenu() end,
        right_icon_hold_callback = false, -- propagate long-press to dispatcher
        -- up folder
        right2_icon = "go_up",
        right2_icon_size_ratio = 1,
        right2_icon_tap_callback = function() onFolderUp() end,
        right2_icon_hold_callback = false,
        -- open last file
        right3_icon = "last_document",
        right3_icon_size_ratio = 1,
        right3_icon_tap_callback = function() FileManager.instance.menu:onOpenLastDoc() end,
        right3_icon_hold_callback = false,
        -- centered logo
        center_icon = "hero",
        center_icon_size_ratio = 1.25, -- larger "hero" size compared to rest of titlebar icons
        center_icon_tap_callback = false,
        center_icon_hold_callback = function()
            UIManager:show(InfoMessage:new{
                text = T(_("KOReader %1\nhttps://koreader.rocks\n\nProject Title v0.01\nhttps://projtitle.github.io\n\nLicensed under Affero GPL v3.\nAll dependencies are free software."), BD.ltr(Version:getShortVersion())),
                show_icon = false,
                alignment = "center",
            })
        end,
    }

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
    }
    self.file_chooser = file_chooser
    self.focused_file = nil -- use it only once

    local file_manager = self

    function file_chooser:onFileSelect(item)
        if file_manager.selected_files then -- toggle selection
            item.dim = not item.dim and true or nil
            file_manager.selected_files[item.path] = item.dim
            self:updateItems()
        else
            file_manager:openFile(item.path)
        end
        return true
    end

    function file_chooser:onFileHold(item)
        if file_manager.selected_files then
            file_manager:tapPlus()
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
                    text = C_("File", "Copy"),
                    enabled = is_not_parent_folder,
                    callback = function()
                        UIManager:close(self.file_dialog)
                        file_manager:copyFile(file)
                    end,
                },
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
                            self:updateItems()
                        end
                    end,
                },
            },
            {
                {
                    text = _("Cut"),
                    enabled = is_not_parent_folder,
                    callback = function()
                        UIManager:close(self.file_dialog)
                        file_manager:cutFile(file)
                    end,
                },
                {
                    text = _("Delete"),
                    enabled = is_not_parent_folder,
                    callback = function()
                        UIManager:close(self.file_dialog)
                        file_manager:showDeleteFileDialog(file, refresh_callback)
                    end,
                },
                {
                    text = _("Rename"),
                    enabled = is_not_parent_folder,
                    callback = function()
                        UIManager:close(self.file_dialog)
                        file_manager:showRenameFileDialog(file, is_file)
                    end,
                }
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
                        local FileManagerBookInfo = require("apps/filemanager/filemanagerbookinfo")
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

    self.menu = FileManagerMenu:new{
        ui = self
    }



    -- No need to reinvent the wheel, use FileChooser's layout
    self.layout = file_chooser.layout

    self:registerKeyEvents()
end

-- Since the real function setupLayout() is called in the file manager init() function before initializing plugins it won't work on start
-- With the emulator works because the environment variables EMULATE_READER_W and EMULATE_READER_H used when launching kodev trigger a resize in the window
-- To make it work, we have to call it again after initializing the plugins. We do it in the filemanager.lua source
-- Another option is to call self.ui:setupLayout() in the refreshFileManagerInstance() function of the main.lua source of the cover browser plugin
local settings = LuaSettings:open(DataStorage:getSettingsDir() .. "/pagetextinfo.lua")
if settings:isTrue("enable_change_bar_menu") then
    FileManager.setupLayout = PageTextInfo.setupLayout
    FileManager.updateTitleBarPath = PageTextInfo.updateTitleBarPath
    FileManager.hooked_fmSetupLayout = true
end

local _original_setupLayout = nil
local _original_filechooser_init = nil

function PageTextInfo:_hookSetupLayout()
    if not _original_setupLayout then
        _original_setupLayout = FileManager.setupLayout
    end
    local FileChooser = require("ui/widget/filechooser")
    if not _original_filechooser_init then
        _original_filechooser_init = FileChooser.init
    end

    FileManager.setupLayout = function(instance, ...)
        local orig_init = _original_filechooser_init
        FileChooser.init = function(fc, ...)
            local Widget = require("ui/widget/widget")
            local EmptyTitleBar = Widget:extend{}
            function EmptyTitleBar:init()
                self.dimen = { x = 0, y = 0, w = Screen:getWidth(), h = 0 }
            end
            function EmptyTitleBar:getSize()                  return { w = 0, h = 0 } end
            function EmptyTitleBar:getHeight()                return 0 end
            function EmptyTitleBar:paintTo()                  end
            function EmptyTitleBar:handleEvent()              return false end
            function EmptyTitleBar:free()                     end
            function EmptyTitleBar:setTitle()                 end
            function EmptyTitleBar:setSubTitle()              end
            function EmptyTitleBar:setLeftIcon()              end
            function EmptyTitleBar:setRightIcon()             end
            function EmptyTitleBar:clear()                    end
            function EmptyTitleBar:generateHorizontalLayout() return {} end
            function EmptyTitleBar:generateVerticalLayout()   return {} end
            fc.custom_title_bar = EmptyTitleBar:new{}
            orig_init(fc, ...)
        end
        _original_setupLayout(instance, ...)
        FileChooser.init = orig_init
    end
end

function PageTextInfo:_unhookSetupLayout()
    if _original_setupLayout then
        FileManager.setupLayout = _original_setupLayout
        _original_setupLayout = nil
    end
    local FileChooser = require("ui/widget/filechooser")
    if _original_filechooser_init then
        FileChooser.init = _original_filechooser_init
        _original_filechooser_init = nil
    end
end

if settings:isTrue("enable_no_bar_menu") then
    PageTextInfo._hookSetupLayout(PageTextInfo)
end

function PageTextInfo:onDispatcherRegisterActions()
    Dispatcher:registerAction("gesturetimes_toggle", {category="none", event="ToggleGestureTimes", title=_("Gesture times: on/off"), general=true,})
    Dispatcher:registerAction("toggle_dots_bg", {category="none", event="ToggleDotsAndBackground", title=_("Toggle dots / background"), general=true,})
    Dispatcher:registerAction("pagetextinfo_action", {category="none", event="PageTextInfo", title=_("Page text info widget"), general=true,})
    Dispatcher:registerAction("series", {category="none", event="ShowSeriesList", title=_("Series"), general=true,})
    Dispatcher:registerAction("generate_favorites", {category="none", event="GenerateFavorites", title=_("Generate favorites"), general=true,})
    Dispatcher:registerAction("filemanager_scripts", {category="none", event="Scripts", title=_("File browser scripts"), general=true, separator=true,})
    Dispatcher:registerAction("filemanager", {category="none", event="Home", title=_("File browser"), general=true,})
    Dispatcher:registerAction("notebook_file", {category="none", event="ShowNotebookFile", title=_("Notebook file"), general=true, separator=true,})
    Dispatcher:registerAction("random_profile", {category="none", event="RandomProfile", title=_("Random profile"), general=true, separator=true,})
    Dispatcher:registerAction("get_styles", {category="none", event="GetStyles", title=_("Get styles"), general=true, separator=true,})
    Dispatcher:registerAction("synchronize_code", {category="none", event="SynchronizeCode", title=_("Synchronize code"), general=true, separator=true,})
    Dispatcher:registerAction("synchronize_code_phone", {category="none", event="SynchronizeCodePhone", title=_("Synchronize code phone"), general=true, separator=true,})
    Dispatcher:registerAction("install_last_version", {category="none", event="InstallLastVersion", title=_("Install last KOReader version"), general=true, separator=true,})
    Dispatcher:registerAction("synchronize_statistics", {category="none", event="SynchronizeStatistics", title=_("Synchronize statistics script"), general=true, separator=true,})
    Dispatcher:registerAction("toggle_ssh", {category="none", event="ToggleSSH", title=_("Toggle SSH server"), general=true, separator=true,})
    Dispatcher:registerAction("get_tbr", {category="none", event="GetTBR", title=_("Get TBR"), general=true, separator=true,})
    Dispatcher:registerAction("sync_books", {category="none", event="SyncBooks", title=_("Synchronize Books"), general=true, separator=true,})
    Dispatcher:registerAction("pull_config", {category="none", event="PullConfig", title=_("Pull configuration"), general=true, separator=true,})
    Dispatcher:registerAction("push_config", {category="none", event="PushConfig", title=_("Push configuration"), general=true, separator=true,})
    Dispatcher:registerAction("get_last_pushing_config", {category="none", event="GetLastPushingConfig", title=_("Who pushed last config"), general=true, separator=true,})
    Dispatcher:registerAction("pull_sidecar_files", {category="none", event="PullSidecarFiles", title=_("Pull sidecar files"), general=true, separator=true,})
    Dispatcher:registerAction("push_sidecar_files", {category="none", event="PushSidecarFiles", title=_("Push sidecar files"), general=true, separator=true,})
    Dispatcher:registerAction("get_last_pushing_sidecars", {category="none", event="GetLastPushingSidecars", title=_("Who pushed last sidecars"), general=true, separator=true,})
    Dispatcher:registerAction("wifi_on_kindle", {category="none", event="TurnOnWifiKindle", title=_("Turn on Wi-Fi Kindle"), general=true, separator=true,})
    Dispatcher:registerAction("print_chapter_left_fbink", {category="none", event="PrintChapterLeftFbink", title=_("Print chapter left Fbink"), general=true, separator=true,})
    Dispatcher:registerAction("print_session_duration_fbink", {category="none", event="PrintSessionDurationFbink", title=_("Print session duration Fbink"), general=true, separator=true,})
    Dispatcher:registerAction("print_progress_book_fbink", {category="none", event="PrintProgressBookFbink", title=_("Print progress book Fbink"), general=true, separator=true,})
    Dispatcher:registerAction("print_clock_fbink", {category="none", event="PrintClockFbink", title=_("Print clock Fbink"), general=true, separator=true,})
    Dispatcher:registerAction("print_duration_chapter_fbink", {category="none", event="PrintDurationChapterFbink", title=_("Print duration chapter Fbink"), general=true, separator=true,})
    Dispatcher:registerAction("print_duration_next_chapter_fbink", {category="none", event="PrintDurationNextChapterFbink", title=_("Print duration next chapter Fbink"), general=true, separator=true,})
    Dispatcher:registerAction("toggle_rsyncd", {category="none", event="ToggleRsyncdService", title=_("Toggle Rsyncd service"), general=true, separator=true,})
    Dispatcher:registerAction("print_wpm_session_fbink", {category="none", event="PrintWpmSessionFbink", title=_("Print wpm session Fbink"), general=true, separator=true,})
    Dispatcher:registerAction("show_db_stats", {category="none", event="ShowDbStats", title=_("Show db stats"), general=true, separator=true,})
    Dispatcher:registerAction("move_status_bar", {category="none", event="MoveStatusBar", title=_("Move status bar"), general=true, separator=true,})
    Dispatcher:registerAction("switch_status_bar_text", {category="none", event="SwitchStatusBarText", title=_("Switch status bar text"), general=true, separator=true,})
    Dispatcher:registerAction("switch_top_bar", {category="none", event="SwitchTopBar", title=_("Switch top bar"), general=true, separator=true,})
    Dispatcher:registerAction("test", {category="none", event="Test", title=_("Test"), general=true, separator=true,})
    Dispatcher:registerAction("toggle_horizontal_vertical", {category="none", event="ToggleHorizontalVertical", title=_("Toggle screen layout"), general=true, separator=true,})
    Dispatcher:registerAction("search_dictionary", {category="none", event="SearchDictionary", title=_("Search dictionary"), general=true, separator=true,})
    Dispatcher:registerAction("show_heatmap", {category="none", event="ShowHeatmapView", title=_("Show heatmap"), general=true, separator=true,})
    Dispatcher:registerAction("show_general_stats", {category="none", event="ShowGeneralStats", title=_("Show general stats"), general=true, separator=true,})
    Dispatcher:registerAction("adjust_margins_topbar", {category="none", event="AdjustMarginsTopbar", title=_("Adjust margins topbar"), general=true, separator=true,})
    Dispatcher:registerAction("show_notes_footer", {category="none", event="ShowNotesFooter", title=_("Show notes on footer"), general=true, separator=true,})
    Dispatcher:registerAction("file_search", {category="none", event="ShowFileSearch", title=_("File search"), filemanager=true, separator=true,})
    Dispatcher:registerAction("file_search_all", {category="none", event="ShowFileSearchLists", title=_("File search all"), filemanager=true, separator=true,})
    Dispatcher:registerAction("file_search_all_recent", {category="none", event="ShowFileSearchLists", arg={recent = true}, title=_("File search all recent"), filemanager=true, separator=true,})
    Dispatcher:registerAction("file_search_all_completed", {category="none", event="ShowFileSearchAllCompleted", title=_("File search all recent"), filemanager=true, separator=true,})
    Dispatcher:registerAction("mbr", {category="none", event="ShowHistMBR", title=_("MBR"), general=true,})
    Dispatcher:registerAction("tbr", {category="none", event="ShowHistTBR", title=_("TBR"), general=true,})
    Dispatcher:registerAction("toggle_status_bar", {category="none", event="ToggleFooterMode", title=_("Toggle status bar cycle"), reader=true,})
    Dispatcher:registerAction("toggle_status_bar_back", {category="none", event="ToggleFooterModeBack", title=_("Toggle status bar cycle back"), reader=true,})
    Dispatcher:registerAction("toggle_status_bar_onoff", {category="none", event="ToggleStatusBarOnOff", title=_("Toggle status bar on/off"), reader=true,})
    Dispatcher:registerAction("status_bar_just_progress_bar", {category="none", event="StatusBarJustProgressBar", title=_("Status bar just progress bar"), reader=true, separator=true,})
    Dispatcher:registerAction("toggle_reclaim_height", {category="none", event="ToggleReclaimHeight", title=_("Toggle reclaim height"), reader=true,})
    Dispatcher:registerAction("toggle_hyphenation", {category="none", event="ToggleHyphenation", title=_("Toggle hyphenation"), reader=true, separator=true,})
    Dispatcher:registerAction("increase_weight", {category="none", event="IncreaseWeightSize", title=_("Increase weight size"), rolling=true,})
    Dispatcher:registerAction("decrease_weight", {category="none", event="DecreaseWeightSize", title=_("Decrease weight size"), rolling=true,})
    Dispatcher:registerAction("toggle_sort_by_mode", {category="none", event="ToggleSortByMode", title=_("Toggle sort by mode"), general=true,})
    Dispatcher:registerAction("notebook_file_render", {category="none", event="ShowNotebookFileRender", title=_("Notebook file render"), general=true,})
    Dispatcher:registerAction("toggle_debug_verbose", {category="none", event="ToggleDebugVerbose", title=_("Toggle verbose logging"), general=true,})
    Dispatcher:registerAction("show_fonts_menu", {category="none", event="ShowFonts", title=_("Show fonts menu"), reader=true, separator=true,})
    Dispatcher:registerAction("show_style_tweaks_menu", {category="none", event="ShowTweaks", title=_("Show style tweaks menu"), reader=true, separator=true,})
end

function PageTextInfo:onPageTextInfo()
    self.is_enabled = not self.is_enabled
    self.settings:saveSetting("is_enabled", self.is_enabled)
    self.settings:flush()
    if self.is_enabled then
        local Screen = require("device").screen
        self:paintTo(Screen.bb, 0, 0)
    end
    UIManager:setDirty("all", "ui")
    -- local popup = InfoMessage:new{
    --     text = _("Test"),
    -- }
    -- UIManager:show(popup)
end

-- Size of the bottom left / bottom right tap zones (ratio of the screen width / height)
PageTextInfo.bottom_tap_zone = { ratio_w = 0.2, ratio_h = 0.08 }

-- Memory monitor on / off: a shell loop that writes KOReader and free memory on top of the screen with fbink.
-- Its pid is kept in a file, so it is found again after a document reload. It ends by itself if KOReader exits.
local MEMORY_PID_FILE = "/tmp/koreader_memory_monitor.pid"

-- Without fbink KOReader paints the message itself (only over the reader)
PageTextInfo.show_memory = false

function PageTextInfo:paintMemory(bb)
    local function readMB(path, key)
        local f = io.open(path, "r")
        if not f then return "?" end
        local kb = f:read("*a"):match(key .. ":%s*(%d+)")
        f:close()
        return kb and math.floor(tonumber(kb) / 1024) or "?"
    end
    local box = require("ui/widget/container/framecontainer"):new{
        background = require("ffi/blitbuffer").COLOR_WHITE,
        bordersize = Screen:scaleBySize(1),
        padding = Screen:scaleBySize(4),
        require("ui/widget/textwidget"):new{
            text = string.format("KOReader %s MB | libre %s MB",
                readMB("/proc/self/status", "VmRSS"), readMB("/proc/meminfo", "MemAvailable")),
            face = require("ui/font"):getFace("cfont", 16),
        },
    }
    local size = box:getSize()
    local x, y = math.floor((Screen:getWidth() - size.w) / 2), 0
    box:paintTo(bb, x, y)
    box:free()
    return x, y, size.w, size.h
end

-- Painted straight on the screen every 3 s: the page is not drawn again and no widget is added
function PageTextInfo:startMemoryTick()
    if self._memory_tick then UIManager:unschedule(self._memory_tick) end
    self._memory_tick = function()
        if not (PageTextInfo.show_memory and self.ui.document) then return end
        local top = UIManager:getTopmostVisibleWidget()
        if top and top.name == "ReaderUI" then
            Screen:refreshUI(self:paintMemory(Screen.bb))
        end
        UIManager:scheduleIn(3, self._memory_tick)
    end
    self._memory_tick()
end

-- Same big fading text as "Double tap on / off"
local function notifyMonitor(plugin, on)
    plugin:showSessionOverlay({ on and "Monitoring on" or "Monitoring off" })
end

function PageTextInfo:onToggleMemoryReadout()
    local fbink = io.open("./fbink", "r")
    if fbink then
        fbink:close()
    else
        PageTextInfo.show_memory = not PageTextInfo.show_memory
        if PageTextInfo.show_memory then
            self:startMemoryTick()
        else
            if self._memory_tick then UIManager:unschedule(self._memory_tick) end
            UIManager:setDirty(self.view.dialog, "ui")
        end
        notifyMonitor(self, PageTextInfo.show_memory)
        return true
    end
    local f = io.open(MEMORY_PID_FILE, "r")
    local pid = f and tonumber(f:read("*l"))
    if f then f:close() end
    if pid and os.execute("kill " .. pid .. " 2>/dev/null") == 0 then
        os.remove(MEMORY_PID_FILE)
        UIManager:setDirty(self.view.dialog, "full")
        notifyMonitor(self, false)
        return true
    end
    require("ffi/posix_h")
    local koreader_pid = tonumber(require("ffi").C.getpid())
    local loop = [[(while kill -0 KOPID 2>/dev/null; do ./fbink -q -y 1 " KOReader $(awk '/VmRSS/{print int($2/1024)}' /proc/KOPID/status) MB | libre $(awk '/MemAvail/{print int($2/1024)}' /proc/meminfo) MB "; sleep 3; done) >/dev/null 2>&1 & echo $! > PIDFILE]]
    loop = loop:gsub("KOPID", tostring(koreader_pid)):gsub("PIDFILE", MEMORY_PID_FILE)
    os.execute(loop)
    notifyMonitor(self, true)
    return true
end

function PageTextInfo:getMemoryZoneAction()
    return self.settings:readSetting("memory_zone_action") or "review"
end

function PageTextInfo:onMemoryZoneTap()
    if not self.initialized then return false end
    if self:getMemoryZoneAction() == "memory" then
        return self:onToggleMemoryReadout()
    end
    return require("reading_review").show(self)
end

function PageTextInfo:getMemoryZoneMenuItem()
    local function choice(text, value)
        return {
            text = text,
            radio = true,
            checked_func = function() return self:getMemoryZoneAction() == value end,
            callback = function()
                -- the monitor can't be turned off with a tap once the zone opens the review
                if value == "review" and PageTextInfo.show_memory then self:onToggleMemoryReadout() end
                self.settings:saveSetting("memory_zone_action", value)
                self.settings:flush()
            end,
        }
    end
    return {
        text = _("Tap above the bottom right corner"),
        sub_item_table = {
            choice(_("Review words and quotes"), "review"),
            choice(_("Memory monitor on / off"), "memory"),
        },
    }
end

function PageTextInfo:initGesListener()
    if not Device:isTouchDevice() then return end
    self.ui:registerTouchZones({
        {
            id = "pagetextinfo_tap",
            ges = "tap",
            screen_zone = {
                ratio_x = 0, ratio_y = 0, ratio_w = 1, ratio_h = 1,
            },
            overrides = {
                "readerconfigmenu_tap",
                "readerhighlight_tap_select_mode",
            },
            handler = function(ges) return self:onTap(nil, ges) end,
        },
        {
            id = "pagetextinfo_double_tap",
            ges = "double_tap",
            screen_zone = {
                ratio_x = 0, ratio_y = 0, ratio_w = 1, ratio_h = 1,
            },
            handler = function(ges) return self:onDoubleTap(nil, ges) end,
        },
        {
            id = "pagetextinfo_swipe",
            ges = "swipe",
            overrides = {
                "rolling_swipe",
                "paging_swipe",
            },
            screen_zone = {
                ratio_x = 0, ratio_y = 0, ratio_w = 1, ratio_h = 1,
            },
            handler = function(ges) return self:onSwipe(nil, ges) end,
        },
        {
            id = "pagetextinfo_multiswipe",
            ges = "multiswipe",
            overrides = {
                "rolling_swipe",
                "paging_swipe",
                "readerhighlight_swipe",
            },
            screen_zone = {
                ratio_x = 0, ratio_y = 0, ratio_w = 1, ratio_h = 1,
            },
            handler = function(ges) return self:onMultiSwipe(nil, ges) end,
        },
        {
            -- Two fingers swipe. Up: frontlight cycle. Down: not ours, it goes through to KOReader's own gesture.
            id = "pagetextinfo_two_finger_swipe",
            ges = "two_finger_swipe",
            overrides = {
                "rolling_swipe",
                "paging_swipe",
                "readerhighlight_swipe",
                "two_finger_swipe_north",
                "two_finger_swipe_south",
                "two_finger_swipe_west",
            },
            screen_zone = {
                ratio_x = 0, ratio_y = 0, ratio_w = 1, ratio_h = 1,
            },
            handler = function(ges) return self:onTwoFingerSwipe(nil, ges) end,
        },
        {
            -- Pinch (fingers together): warm light max / min, only the warmth (see toggleWarmLight). Spread (fingers
            -- apart): free, not ours (the lights on / off are on the bottom right tap, see onBottomTap)
            id = "pagetextinfo_pinch",
            ges = "pinch",
            screen_zone = {
                ratio_x = 0, ratio_y = 0, ratio_w = 1, ratio_h = 1,
            },
            overrides = { "pinch_gesture" },
            handler = function() return self:toggleWarmLight() end,
        },
        {
            -- Tap in the bottom left corner: session map (see onBottomTap)
            id = "pagetextinfo_tap_bottom_left",
            ges = "tap",
            screen_zone = {
                ratio_x = 0, ratio_y = 1 - PageTextInfo.bottom_tap_zone.ratio_h,
                ratio_w = PageTextInfo.bottom_tap_zone.ratio_w, ratio_h = PageTextInfo.bottom_tap_zone.ratio_h,
            },
            overrides = {
                "pagetextinfo_tap",
                "tap_backward",
                "tap_forward",
                "tap_left_bottom_corner",
                "readerfooter_tap",
                "readerconfigmenu_tap",
            },
            handler = function(ges) return self:onBottomTap("left", ges) end,
        },
        {
            -- Tap in the bottom right corner: right half (next to the corner) top reading sessions, left half lights
            -- on / off (see onBottomTap)
            id = "pagetextinfo_tap_bottom_right",
            ges = "tap",
            screen_zone = {
                ratio_x = 1 - PageTextInfo.bottom_tap_zone.ratio_w, ratio_y = 1 - PageTextInfo.bottom_tap_zone.ratio_h,
                ratio_w = PageTextInfo.bottom_tap_zone.ratio_w, ratio_h = PageTextInfo.bottom_tap_zone.ratio_h,
            },
            overrides = {
                "pagetextinfo_tap",
                "tap_backward",
                "tap_forward",
                "tap_right_bottom_corner",
                "readerfooter_tap",
                "readerconfigmenu_tap",
            },
            handler = function(ges) return self:onBottomTap("right", ges) end,
        },
        {
            -- Tap above the review panel zone, same size: double tap detection on / off (see onAboveBottomRightTap)
            id = "pagetextinfo_tap_above_bottom_right",
            ges = "tap",
            screen_zone = {
                ratio_x = 1 - PageTextInfo.bottom_tap_zone.ratio_w, ratio_y = 1 - 3 * PageTextInfo.bottom_tap_zone.ratio_h,
                ratio_w = PageTextInfo.bottom_tap_zone.ratio_w, ratio_h = PageTextInfo.bottom_tap_zone.ratio_h,
            },
            overrides = {
                "pagetextinfo_tap",
                "tap_backward",
                "tap_forward",
                "tap_right_bottom_corner",
                "readerfooter_tap",
                "readerconfigmenu_tap",
            },
            handler = function() return self:onAboveBottomRightTap() end,
        },
        {
            -- Tap just above the bottom right corner, same size: review panel (reading_review.lua) or memory readout,
            -- chosen in the menu (Page text info > Tap above the double tap zone)
            id = "pagetextinfo_tap_memory",
            ges = "tap",
            screen_zone = {
                ratio_x = 1 - PageTextInfo.bottom_tap_zone.ratio_w, ratio_y = 1 - 2 * PageTextInfo.bottom_tap_zone.ratio_h,
                ratio_w = PageTextInfo.bottom_tap_zone.ratio_w, ratio_h = PageTextInfo.bottom_tap_zone.ratio_h,
            },
            overrides = {
                "pagetextinfo_tap",
                "tap_backward",
                "tap_forward",
                "tap_right_bottom_corner",
                "readerfooter_tap",
                "readerconfigmenu_tap",
            },
            handler = function() return self:onMemoryZoneTap() end,
        },
        {
            -- Tap just above the bottom left corner, same size: what was read and highlighted on this day in past
            -- years (reading_review.lua)
            id = "pagetextinfo_tap_on_this_day",
            ges = "tap",
            screen_zone = {
                ratio_x = 0, ratio_y = 1 - 2 * PageTextInfo.bottom_tap_zone.ratio_h,
                ratio_w = PageTextInfo.bottom_tap_zone.ratio_w, ratio_h = PageTextInfo.bottom_tap_zone.ratio_h,
            },
            overrides = {
                "pagetextinfo_tap",
                "tap_backward",
                "tap_forward",
                "tap_left_bottom_corner",
                "readerfooter_tap",
                "readerconfigmenu_tap",
            },
            handler = function() return self:onOnThisDayTap() end,
        },
        {
            -- Tap above the "on this day" zone, same size: next page, inverted page turn (see onAboveBottomLeftTap)
            id = "pagetextinfo_tap_above_bottom_left",
            ges = "tap",
            screen_zone = {
                ratio_x = 0, ratio_y = 1 - 3 * PageTextInfo.bottom_tap_zone.ratio_h,
                ratio_w = PageTextInfo.bottom_tap_zone.ratio_w, ratio_h = PageTextInfo.bottom_tap_zone.ratio_h,
            },
            overrides = {
                "pagetextinfo_tap",
                "tap_backward",
                "tap_forward",
                "tap_left_bottom_corner",
                "readerfooter_tap",
                "readerconfigmenu_tap",
            },
            handler = function() return self:onAboveBottomLeftTap() end,
        },
        {
            -- Tap in a vertical strip in the middle of the screen (30% of its width, not the top and bottom bands, where
            -- the menu and the footer have their own zones): the same big texts as above the bottom right corner (clock,
            -- session time, wpm) and what has been read today, in clock time (see onCenterTap)
            id = "pagetextinfo_tap_center_strip",
            ges = "tap",
            screen_zone = {
                ratio_x = 0.35, ratio_y = 0.15, ratio_w = 0.3, ratio_h = 0.7,
            },
            overrides = {
                "pagetextinfo_tap",
                "tap_backward",
                "tap_forward",
                "readerfooter_tap",
                "readerconfigmenu_tap",
            },
            handler = function() return self:onCenterTap() end,
        },
        {
            -- Double tap in the bottom left corner: lines on / off (see onBottomDoubleTap)
            id = "pagetextinfo_double_tap_bottom_left",
            ges = "double_tap",
            screen_zone = {
                ratio_x = 0, ratio_y = 1 - PageTextInfo.bottom_tap_zone.ratio_h,
                ratio_w = PageTextInfo.bottom_tap_zone.ratio_w, ratio_h = PageTextInfo.bottom_tap_zone.ratio_h,
            },
            overrides = {
                "pagetextinfo_double_tap",
                "double_tap_left_side",
                "double_tap_bottom_left_corner",
            },
            -- Disabled: it returns false, so the double tap goes on to the next handler (the normal double tap).
            -- Set PageTextInfo.bottom_double_tap_enabled = true to have it back.
            handler = function(ges)
                if not PageTextInfo.bottom_double_tap_enabled then return false end
                return self:onBottomDoubleTap("left", ges)
            end,
        },
        {
            -- Double tap in the bottom right corner: background (picture) on / off (see onBottomDoubleTap)
            id = "pagetextinfo_double_tap_bottom_right",
            ges = "double_tap",
            screen_zone = {
                ratio_x = 1 - PageTextInfo.bottom_tap_zone.ratio_w, ratio_y = 1 - PageTextInfo.bottom_tap_zone.ratio_h,
                ratio_w = PageTextInfo.bottom_tap_zone.ratio_w, ratio_h = PageTextInfo.bottom_tap_zone.ratio_h,
            },
            overrides = {
                "pagetextinfo_double_tap",
                "double_tap_right_side",
                "double_tap_bottom_right_corner",
            },
            -- Disabled: it returns false, so the double tap goes on to the next handler (the normal double tap).
            -- Set PageTextInfo.bottom_double_tap_enabled = true to have it back.
            handler = function(ges)
                if not PageTextInfo.bottom_double_tap_enabled then return false end
                return self:onBottomDoubleTap("right", ges)
            end,
        },
        {
            -- Tap in the bottom center (same zone as the stock footer / bookends): see onBottomCenterTap
            id = "pagetextinfo_tap_bottom_center",
            ges = "tap",
            screen_zone = (function()
                local z = G_defaults:readSetting("DTAP_ZONE_MINIBAR")
                return { ratio_x = z.x, ratio_y = z.y, ratio_w = z.w, ratio_h = z.h }
            end)(),
            overrides = {
                "bookends_footer_tap",
                "readerfooter_tap",
                "pagetextinfo_tap",
            },
            handler = function(ges) return self:onBottomCenterTap(ges) end,
        },
        {
            -- Hold in the bottom center: settings of the background when one is showing (see onBottomCenterHold)
            id = "pagetextinfo_hold_bottom_center",
            ges = "hold",
            screen_zone = (function()
                local z = G_defaults:readSetting("DTAP_ZONE_MINIBAR")
                return { ratio_x = z.x, ratio_y = z.y, ratio_w = z.w, ratio_h = z.h }
            end)(),
            overrides = {
                "readerfooter_hold",
                "readerhighlight_hold",
            },
            handler = function(ges) return self:onBottomCenterHold(ges) end,
        },
    })
end

-- Frontlight cycle, in % of the range of the device (Kindle, Kobo... have different ranges):
--   off -> level 1 -> level 2 -> ... -> off   (any other current value goes to off)
-- The next step is decided from the current state, so nothing is stored.
-- TO CHANGE THE LEVELS: edit the lists below (% of the range of the device, any number of steps, increasing).
-- Each device family has its own list; "default" is used for any other device (emulator, Android, PocketBook...).
PageTextInfo.frontlight_cycle_by_device = {
    kobo   = { 3, 10 },
    kindle = { 25, 40 },
    default = { 5, 10 },
}

function PageTextInfo:getFrontlightCyclePercents()
    local cfg = PageTextInfo.frontlight_cycle_by_device
    if Device:isKobo() then return cfg.kobo or cfg.default end
    if Device:isKindle() then return cfg.kindle or cfg.default end
    return cfg.default
end

-- Device intensities of the steps of the cycle (percent -> device intensity, never 0, which would be off;
-- strictly increasing). Shared by cycleFrontlight() and getCurrentFrontlightStep()
function PageTextInfo:getFrontlightCycleLevels()
    local powerd = Device:getPowerDevice()
    local fl_min = powerd.fl_min or 0
    local fl_max = powerd.fl_max or 100
    local pcts = self:getFrontlightCyclePercents()
    local levels = {}
    for i, pct in ipairs(pcts) do
        local level = math.floor(fl_min + (fl_max - fl_min) * pct / 100 + 0.5)
        level = math.max(level, fl_min + 1, (levels[i - 1] or 0) + 1)
        level = math.min(level, fl_max)
        levels[i] = level
    end
    return levels
end

-- Step of the frontlight cycle the light is on now: 1, 2... ; 0 = off; nil = on but at a level that is
-- not any step (changed with the slider, for instance). Shown by the top bar light indicator (☼1, ☼2)
function PageTextInfo:getCurrentFrontlightStep()
    if not Device:hasFrontlight() then return nil end
    local powerd = Device:getPowerDevice()
    if not powerd:isFrontlightOn() then return 0 end
    local current = powerd:frontlightIntensity()
    for i, level in ipairs(self:getFrontlightCycleLevels()) do
        if current == level then return i end
    end
    return nil
end

function PageTextInfo:cycleFrontlight()
    if not Device:hasFrontlight() then return false end
    local powerd = Device:getPowerDevice()
    -- local fl_min = powerd.fl_min or 0
    -- local fl_max = powerd.fl_max or 100
    -- -- percent -> device intensity (never 0, which would be off; strictly increasing)
    -- local pcts = self:getFrontlightCyclePercents()
    -- local levels = {}
    -- for i, pct in ipairs(pcts) do
    --     local level = math.floor(fl_min + (fl_max - fl_min) * pct / 100 + 0.5)
    --     level = math.max(level, fl_min + 1, (levels[i - 1] or 0) + 1)
    --     level = math.min(level, fl_max)
    --     levels[i] = level
    -- end
    -- Moved to getFrontlightCycleLevels(), also used by getCurrentFrontlightStep() for the top bar
    local levels = self:getFrontlightCycleLevels()
    local next_idx = nil -- nil = off
    if not powerd:isFrontlightOn() then
        next_idx = 1
    else
        local current = powerd:frontlightIntensity()
        for i, level in ipairs(levels) do
            if current == level and levels[i + 1] then
                next_idx = i + 1
                break
            end
        end
    end
    if not next_idx then
        powerd:turnOffFrontlight()
        -- "Off" big over the page, same style and fade as the bottom right tap (showSessionOverlay)
        -- the sun is the frontlight symbol of the KOReader footer; a line is painted over it
        self:showSessionOverlay({ "☼ " .. _("Off") }, "☼")
    else
        -- The "Off" big text may still be fading out (swipe again right after turning the light off). It is the
        -- topmost widget then, and TopBar:onFrontlightStateChanged only refreshes when the reader is on top, so the
        -- sun and the level were not drawn. The "Off" is wrong by now anyway: it goes before the event.
        if self.session_overlay then self:closeSessionOverlay() end
        powerd:setIntensity(levels[next_idx])
    end
    -- Remember the new state for the next resume, as KOReader's own light toggle / slider do (DeviceListener).
    -- Without this fl_was_on kept the state of before the last suspend, so a light turned off here was turned
    -- back on by the resume (Kobo: KoboPowerD:_resumeFrontlight trusts fl_was_on over the real state).
    if powerd.updateResumeFrontlightState then powerd:updateResumeFrontlightState() end
    UIManager:broadcastEvent(Event:new("FrontlightStateChanged"))
    return true
end

-- Frontlight AND warmth off, always (two fingers down). Unlike cycleFrontlight() it never turns anything on:
-- if the light is already off it is still made sure that the warmth is at its minimum.
function PageTextInfo:turnOffLights()
    if not Device:hasFrontlight() then return false end
    local powerd = Device:getPowerDevice()
    if powerd:isFrontlightOn() then
        powerd:turnOffFrontlight()
    end
    if Device.hasNaturalLight and Device:hasNaturalLight() and powerd.setWarmth then
        pcall(powerd.setWarmth, powerd, powerd.fl_warmth_min or 0)
    end
    if self.session_overlay then self:closeSessionOverlay() end
    self:showSessionOverlay({ "☼ " .. _("Off") }, "☼")
    if powerd.updateResumeFrontlightState then powerd:updateResumeFrontlightState() end
    UIManager:broadcastEvent(Event:new("FrontlightStateChanged"))
    return true
end

-- Warmth now (0..100), 0 when the device has no warm light or it cannot be read
function PageTextInfo:getCurrentWarmth(powerd)
    local current = powerd.fl_warmth
    if current == nil and powerd.frontlightWarmth then
        local ok, value = pcall(powerd.frontlightWarmth, powerd)
        if ok then current = value end
    end
    return current or 0
end

-- Everything off / on (spread). Off: frontlight AND warmth off (turnOffLights), after remembering the warmth it had.
-- On: the frontlight comes back at the level it had (KOReader remembers it) and the warmth is put back to what it
-- was. The warmth is only remembered while KOReader is running: after a restart with the light off, the warmth is
-- left as it is.
function PageTextInfo:toggleFrontlight()
    if not Device:hasFrontlight() then return false end
    local powerd = Device:getPowerDevice()
    local has_warmth = Device.hasNaturalLight and Device:hasNaturalLight() and powerd.setWarmth
    if powerd:isFrontlightOn() then
        self.saved_warmth = has_warmth and self:getCurrentWarmth(powerd) or nil
        self.saved_intensity = powerd:frontlightIntensity()
        return self:turnOffLights()
    end
    -- A "Off" still fading out would hide the sun and level of the top bar (see cycleFrontlight)
    if self.session_overlay then self:closeSessionOverlay() end
    powerd:turnOnFrontlight()
    -- The brightness is put back explicitly: it does not depend on the level KOReader remembers while off
    if self.saved_intensity and self.saved_intensity > (powerd.fl_min or 0) then
        powerd:setIntensity(self.saved_intensity)
    end
    self.saved_intensity = nil
    if has_warmth and self.saved_warmth ~= nil then
        pcall(powerd.setWarmth, powerd, self.saved_warmth)
    end
    -- warmth now, to say in the overlay if the warm light is on or off (nil: this device has no warm light)
    local warm_now = has_warmth and (self.saved_warmth or self:getCurrentWarmth(powerd)) or nil
    self.saved_warmth = nil
    if powerd.updateResumeFrontlightState then powerd:updateResumeFrontlightState() end
    -- The event goes first: the top bar only refreshes when the reader is on top, and the overlay would cover it
    UIManager:broadcastEvent(Event:new("FrontlightStateChanged"))
    -- "On" and the brightness in % of the range of the device, big over the page (same style as the "Off")
    local fl_min, fl_max = powerd.fl_min or 0, powerd.fl_max or 100
    local percent = fl_max > fl_min
        and math.floor((powerd:frontlightIntensity() - fl_min) / (fl_max - fl_min) * 100 + 0.5) or 0
    local warm_text = ""
    if warm_now ~= nil then
        warm_text = " · " .. (warm_now > (powerd.fl_warmth_min or 0) and _("Warm on") or _("Warm off"))
    end
    self:showSessionOverlay({ "☼ " .. _("On") .. " " .. percent .. " %" .. warm_text }, "☼")
    return true
end

-- Warmth max / min (pinch). Only the warmth: the frontlight is not turned on or off. If the warmth is above its
-- minimum it goes to the minimum, otherwise to 100 %.
function PageTextInfo:toggleWarmLight()
    if not (Device:hasFrontlight() and Device.hasNaturalLight and Device:hasNaturalLight()) then return false end
    local powerd = Device:getPowerDevice()
    if not powerd.setWarmth then return false end
    local current = self:getCurrentWarmth(powerd)
    local min = powerd.fl_warmth_min or 0
    local level = current > min and min or 100
    if self.session_overlay then self:closeSessionOverlay() end
    powerd:setWarmth(level)
    self:showSessionOverlay({ "☼ " .. (level > min and (level .. " %") or _("Warm off")) }, "☼")
    if powerd.updateResumeFrontlightState then powerd:updateResumeFrontlightState() end
    UIManager:broadcastEvent(Event:new("FrontlightStateChanged"))
    return true
end

-- Warm light only, level 0..100 (not used by a gesture now). A level above 0 also turns the frontlight on if it is
-- off (the warm light would not be seen); level 0 leaves the frontlight as it is.
function PageTextInfo:setWarmLight(level)
    if not (Device:hasFrontlight() and Device.hasNaturalLight and Device:hasNaturalLight()) then return false end
    local powerd = Device:getPowerDevice()
    if self.session_overlay then self:closeSessionOverlay() end
    if level > 0 and not powerd:isFrontlightOn() then
        powerd:turnOnFrontlight()
    end
    powerd:setWarmth(level)
    self:showSessionOverlay({ "☼ " .. (level > 0 and (level .. " %") or _("Warm off")) }, "☼")
    if powerd.updateResumeFrontlightState then powerd:updateResumeFrontlightState() end
    UIManager:broadcastEvent(Event:new("FrontlightStateChanged"))
    return true
end

-- Double tap detection on / off. Disabled = page turns are immediate (no waiting to see if a second tap comes).
-- Disabled also means "hold corners ignored" (lock icon of the top bar) and no vocabulary highlight.
-- Turning the detection off also turns the vocabulary highlight off.
function PageTextInfo:isDoubleTapDisabled()
    return self.ui.disable_double_tap and true or false
end

function PageTextInfo:setDoubleTapDisabled(disabled)
    if self:isDoubleTapDisabled() == disabled then return end
    self.ui.disable_double_tap = disabled
    -- We need also to change this, otherwise the toggle does not work just with self.ui.disable_double_tap
    Device.input.disable_double_tap = disabled
    if self.ui.gestures then self.ui.gestures:onIgnoreHoldCorners(disabled) end
    if disabled and self.settings:readSetting("highlight_all_words_vocabulary_builder_and_notes") then
        -- turns the highlight off and refreshes the top bar
        self:toggleHighlightAllWordsVocabulary(false)
        return
    end
    pcall(function() self.view.topbar:toggleBar() end)
    UIManager:setDirty(self.view.dialog, "ui")
end

-- Vocabulary mode: double tap detection ON (to look words up) + vocabulary / notes highlighted.
PageTextInfo.vocabulary_ignores_hold_corners = true

function PageTextInfo:enterVocabularyMode()
    self.ui.disable_double_tap = false
    Device.input.disable_double_tap = false
    -- The corner mark of the top bar follows "hold corners ignored" (ignore_hold_corners):
    --   off -> no mark (double tap on, normal),  on + vocabulary -> striped triangle,  on + no vocabulary -> solid triangle
    -- So it has to be ON here for the striped "vocabulary" mark to show (and the corner words can be double tapped).
    if self.ui.gestures then
        self.ui.gestures:onIgnoreHoldCorners(PageTextInfo.vocabulary_ignores_hold_corners and true or false)
    end
    return self:toggleHighlightAllWordsVocabulary(true)
end

-- ===== Session overlay: session time (top half) and wpm (bottom half), big, grey, no background =====
-- It is painted straight over the page text (no frame, no background) and it fades out: the text is repainted a few
-- times with a lighter grey and then removed. Everything to tune is in this table.
PageTextInfo.session_overlay_cfg = {
    font_size = 100,                 -- biggest size (points); it is reduced if the text does not fit the screen width
    min_font_size = 24,
    width_ratio = 0.92,              -- max width of the text (ratio of the screen width)
    font = "NotoSans-Bold.ttf",      -- fallback only, used if the font of the document cannot be loaded
    color = 0x77,                    -- grey of the text (0x00 black ... 0xFF white)
    hold = 0.8,                      -- seconds fully visible
    fade_colors = { 0x99, 0xBB, 0xDD },  -- greys of the fade out steps (each one is a refresh)
    fade_interval = 0.2,             -- seconds between fade steps
    fade_end = 0xDD,                 -- last grey of the fade out (used when the color is chosen in the menu)
}

-- Kindle: the fade steps are skipped (its slow refresh showed the last grey instead of the chosen color) and the text
-- appears with "partial"
PageTextInfo.session_overlay_kindle = Device:isKindle()

-- Colors to choose in the menu ("Big texts color"); setting "overlay_color", without it cfg.color
PageTextInfo.session_overlay_colors = {
    { _("Black"), 0x00 },
    { _("Dark grey"), 0x44 },
    { _("Grey"), 0x77 },
    { _("Light grey"), 0xAA },
}

-- Colors in color (only offered when the screen is a color one, see the menu): palette + a free hue. They are saved in
-- "overlay_color" as a "#rrggbb" string; the greys above stay numbers (0x00 ... 0xFF), so old settings keep working.
-- On a screen that is not color a saved "#rrggbb" is shown as its grey (luminance).
PageTextInfo.session_overlay_palette = {
    { _("Red"), "#b3261e" },
    { _("Orange"), "#c2570c" },
    { _("Gold"), "#a67c00" },
    { _("Green"), "#2e7d32" },
    { _("Teal"), "#00796b" },
    { _("Blue"), "#1565c0" },
    { _("Indigo"), "#3949ab" },
    { _("Purple"), "#7b1fa2" },
    { _("Pink"), "#c2185b" },
    { _("Brown"), "#6d4c41" },
}

-- True on a color screen with color rendering on (Kaleido, Gallery, the emulator with color rendering...)
function PageTextInfo.screenHasColor()
    local ok, is_color = pcall(function()
        if Screen.isColorEnabled then return Screen:isColorEnabled() end
        return Device:hasColorScreen()
    end)
    return ok and is_color and true or false
end

local function parseHexColor(s)
    if type(s) ~= "string" then return nil end
    local r, g, b = s:match("^#(%x%x)(%x%x)(%x%x)$")
    if not r then return nil end
    return tonumber(r, 16), tonumber(g, 16), tonumber(b, 16)
end
PageTextInfo.parseHexColor = parseHexColor

-- Hue (0-359) to "#rrggbb" with a fixed saturation / value that reads well over a white page
function PageTextInfo.hueToHex(hue, s, v)
    s, v = s or 0.85, v or 0.62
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
    return string.format("#%02x%02x%02x", math.floor(r * 255 + 0.5), math.floor(g * 255 + 0.5), math.floor(b * 255 + 0.5))
end

-- Approximate hue (0-359) of a "#rrggbb" (to start the hue spinner where the current color is)
function PageTextInfo.hexToHue(hex)
    local r, g, b = parseHexColor(hex)
    if not r then return 0 end
    r, g, b = r / 255, g / 255, b / 255
    local mx, mn = math.max(r, g, b), math.min(r, g, b)
    local d = mx - mn
    if d == 0 then return 0 end
    local h
    if mx == r then h = ((g - b) / d) % 6
    elseif mx == g then h = (b - r) / d + 2
    else h = (r - g) / d + 4 end
    return math.floor(h * 60 + 0.5) % 360
end

-- Value saved in "overlay_color" (a grey number or a "#rrggbb") to the Blitbuffer color for the text
function PageTextInfo.overlayToColor(v)
    local r, g, b = parseHexColor(v)
    if r then
        if PageTextInfo.screenHasColor() then return Blitbuffer.ColorRGB32(r, g, b, 0xFF) end
        return Blitbuffer.Color8(math.floor(0.299 * r + 0.587 * g + 0.114 * b + 0.5))
    end
    return Blitbuffer.Color8(tonumber(v) or PageTextInfo.session_overlay_cfg.color)
end

function PageTextInfo:getOverlayColor()
    local raw = self.settings and self.settings:readSetting("overlay_color")
    if parseHexColor(raw) then return raw:lower() end
    local c = tonumber(raw)
    return c or PageTextInfo.session_overlay_cfg.color
end

-- Seconds fully visible to choose in the menu ("Big texts duration"); setting "overlay_hold", without it cfg.hold
PageTextInfo.session_overlay_holds = { 0.3, 0.5, 0.8, 1.2, 1.5, 2, 3, 5 }

function PageTextInfo:getOverlayHold()
    local h = tonumber(self.settings and self.settings:readSetting("overlay_hold"))
    return h or PageTextInfo.session_overlay_cfg.hold
end

-- Menu entry "Big texts color": the greys, and on a color screen also a palette and a free hue.
-- (It is used in two menus, so it is made here once.)
function PageTextInfo:overlayColorMenuItem()
    local function save(value, label)
        self.settings:saveSetting("overlay_color", value)
        self.settings:flush()
        self:showSessionOverlay({ label }) -- preview
    end
    local function nameOf(cur)
        for _i, c in ipairs(PageTextInfo.session_overlay_colors) do
            if c[2] == cur then return c[1] end
        end
        for _i, c in ipairs(PageTextInfo.session_overlay_palette) do
            if c[2] == cur then return c[1] end
        end
        if parseHexColor(cur) then return _("Custom hue") end
        return nil
    end
    return {
        text_func = function()
            local name = nameOf(self:getOverlayColor())
            if name then return T(_("Big texts color: %1"), name) end
            return _("Big texts color")
        end,
        help_text = _([[Color of the big texts over the page (frontlight "Off", margin preset, background of the bottom tap, clock / session time / wpm). The fade out goes from this color to a light grey. On a color screen there are also colors and a free hue.]]),
        sub_item_table_func = function()
            local items = {}
            local function add(c)
                items[#items + 1] = {
                    text = c[1],
                    radio = true,
                    checked_func = function() return self:getOverlayColor() == c[2] end,
                    callback = function() save(c[2], c[1]) end,
                }
            end
            for _i, c in ipairs(PageTextInfo.session_overlay_colors) do add(c) end
            if PageTextInfo.screenHasColor() then
                items[#items].separator = true
                for _i, c in ipairs(PageTextInfo.session_overlay_palette) do add(c) end
                items[#items + 1] = {
                    text_func = function()
                        local cur = self:getOverlayColor()
                        if parseHexColor(cur) and nameOf(cur) == _("Custom hue") then
                            return T(_("Custom hue: %1"), PageTextInfo.hexToHue(cur))
                        end
                        return _("Custom hue...")
                    end,
                    radio = true,
                    checked_func = function()
                        local cur = self:getOverlayColor()
                        return parseHexColor(cur) ~= nil and nameOf(cur) == _("Custom hue")
                    end,
                    keep_menu_open = true,
                    callback = function(touchmenu_instance)
                        local SpinWidget = require("ui/widget/spinwidget")
                        local cur = self:getOverlayColor()
                        UIManager:show(SpinWidget:new{
                            title_text = _("Hue (0 red, 120 green, 240 blue)"),
                            value = parseHexColor(cur) and PageTextInfo.hexToHue(cur) or 0,
                            value_min = 0,
                            value_max = 359,
                            value_step = 5,
                            value_hold_step = 30,
                            wrap = true,
                            callback = function(spin)
                                save(PageTextInfo.hueToHex(spin.value), T(_("Hue %1"), spin.value))
                                if touchmenu_instance then touchmenu_instance:updateItems() end
                            end,
                        })
                    end,
                }
            end
            return items
        end,
    }
end

-- Tone of the colour of the session maps, the reading summary and the actions menu (reading_common.lua): one hue,
-- saved in the global setting "ui_color_hue" (0-359). Only offered on a color screen. Default: green (135).
PageTextInfo.ui_color_palette = {
    { _("Green"), 135 },
    { _("Teal"), 170 },
    { _("Blue"), 215 },
    { _("Indigo"), 235 },
    { _("Purple"), 285 },
    { _("Pink"), 335 },
    { _("Red"), 5 },
    { _("Orange"), 25 },
    { _("Gold"), 45 },
}

function PageTextInfo.getUiHue()
    local h = tonumber(G_reader_settings:readSetting("ui_color_hue"))
    return h and (h % 360) or 135
end

function PageTextInfo:uiColorMenuItem()
    local function save(hue)
        G_reader_settings:saveSetting("ui_color_hue", hue)
        G_reader_settings:flush()
        local ok, Common = pcall(require, "reading_common")
        if ok and Common and Common.syncTones then Common.syncTones() end -- the shared colors take the new tone
        UIManager:setDirty("all", "ui") -- what is on the screen is painted again with the new tone
    end
    local function nameOf(hue)
        for _i, c in ipairs(PageTextInfo.ui_color_palette) do
            if c[2] == hue then return c[1] end
        end
        return T(_("Hue %1"), hue)
    end
    return {
        text_func = function()
            return T(_("Interface color: %1"), nameOf(PageTextInfo.getUiHue()))
        end,
        help_text = _([[Tone of the colors of the session maps, the reading summary, the charts and the actions menu on a color screen. Pick a color or a free hue. Black and white screens (or color rendering off) are not affected.]]),
        enabled_func = function() return PageTextInfo.screenHasColor() end,
        keep_menu_open = true,
        sub_item_table_func = function()
            local items = {}
            for _i, c in ipairs(PageTextInfo.ui_color_palette) do
                items[#items + 1] = {
                    text = c[1],
                    radio = true,
                    checked_func = function() return PageTextInfo.getUiHue() == c[2] end,
                    callback = function(touchmenu_instance)
                        save(c[2])
                        if touchmenu_instance then touchmenu_instance:updateItems() end
                    end,
                }
            end
            items[#items + 1] = {
                text_func = function()
                    local hue = PageTextInfo.getUiHue()
                    for _i, c in ipairs(PageTextInfo.ui_color_palette) do
                        if c[2] == hue then return _("Custom hue...") end
                    end
                    return T(_("Custom hue: %1"), hue)
                end,
                radio = true,
                checked_func = function()
                    local hue = PageTextInfo.getUiHue()
                    for _i, c in ipairs(PageTextInfo.ui_color_palette) do
                        if c[2] == hue then return false end
                    end
                    return true
                end,
                keep_menu_open = true,
                callback = function(touchmenu_instance)
                    local SpinWidget = require("ui/widget/spinwidget")
                    UIManager:show(SpinWidget:new{
                        title_text = _("Hue (0 red, 120 green, 240 blue)"),
                        value = PageTextInfo.getUiHue(),
                        value_min = 0,
                        value_max = 359,
                        value_step = 5,
                        value_hold_step = 30,
                        wrap = true,
                        callback = function(spin)
                            save(spin.value)
                            if touchmenu_instance then touchmenu_instance:updateItems() end
                        end,
                    })
                end,
            }
            return items
        end,
    }
end

-- Fade greys from the chosen color to cfg.fade_end (with the default color: cfg.fade_colors as before)
function PageTextInfo:getOverlayFadeColors(color)
    local cfg = PageTextInfo.session_overlay_cfg
    if color == cfg.color then return cfg.fade_colors end
    local n = #cfg.fade_colors
    local steps = {}
    local cr, cg, cb = parseHexColor(color)
    if cr then
        -- a color: each channel goes from the chosen color to the light grey of the end of the fade
        local e = cfg.fade_end
        for i = 1, n do
            local t = i / n
            steps[i] = string.format("#%02x%02x%02x",
                math.floor(cr + (e - cr) * t + 0.5), math.floor(cg + (e - cg) * t + 0.5), math.floor(cb + (e - cb) * t + 0.5))
        end
        return steps
    end
    for i = 1, n do
        steps[i] = math.floor(color + (cfg.fade_end - color) * i / n + 0.5)
    end
    return steps
end

local SessionOverlay = WidgetContainer:extend{
    name = "pagetextinfo_session_overlay",
    toast = true, -- painted over everything and it does not take the events (the page below keeps working)
}

local function formatSessionTime(secs)
    secs = math.max(0, math.floor(secs))
    local h = math.floor(secs / 3600)
    local m = math.floor((secs % 3600) / 60)
    if h > 0 then
        return string.format("%dh %02dm", h, m)
    end
    return string.format("%dm %02ds", m, secs % 60)
end

-- Face of the font of the document at a given size (falls back to cfg.font)
function SessionOverlay:getFace(size)
    local cfg = PageTextInfo.session_overlay_cfg
    for _i, name in ipairs(self.font_candidates or {}) do
        local ok, face = pcall(Font.getFace, Font, name, size)
        if ok and face then return face end
    end
    return Font:getFace(cfg.font, size)
end

-- Three texts, one per vertical third of the screen: clock, session time, wpm
function SessionOverlay:buildTexts(color)
    local cfg = PageTextInfo.session_overlay_cfg
    for _i, w in ipairs(self.widgets or {}) do w:free() end
    self.widgets = {}
    self.sizes = self.sizes or {}
    local max_w = math.floor(Screen:getWidth() * cfg.width_ratio)
    -- and the height of its own part of the screen (with many texts, like the legibility message, 100 pt overlapped)
    local max_h = math.floor(Screen:getHeight() / math.max(1, #self.texts) * 0.85)
    for i, text in ipairs(self.texts) do
        local size = self.sizes[i] or cfg.font_size
        local w
        while true do
            w = TextWidget:new{ text = text, face = self:getFace(size), fgcolor = color, padding = 0 }
            local sz = w:getSize()
            if (sz.w <= max_w and sz.h <= max_h) or size <= cfg.min_font_size then break end
            w:free()
            size = size - 6
        end
        self.widgets[i] = w
        self.sizes[i] = size
    end
    self.color = color
    -- strike_icon: the first text starts with this icon, a diagonal line is painted over it (see paintTo)
    if self.strike_icon and self.widgets[1] then
        local iw = TextWidget:new{ text = self.strike_icon, face = self:getFace(self.sizes[1]), fgcolor = color, padding = 0 }
        self.strike_w = iw:getSize().w
        iw:free()
    end
end

function SessionOverlay:init()
    local cfg = PageTextInfo.session_overlay_cfg
    -- self:buildTexts(Blitbuffer.Color8(cfg.color))
    self:buildTexts(PageTextInfo.overlayToColor(self.text_color or cfg.color))
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    local n = #self.widgets
    self.positions, self.regions = {}, {}
    local x1, y1, x2, y2
    for i, w in ipairs(self.widgets) do
        local sz = w:getSize()
        -- each text is centred in its own part of the screen (1/6, 3/6, 5/6 of the height with three texts)
        local cy = sh * (2 * i - 1) / (2 * n)
        local pos = { x = math.floor((sw - sz.w) / 2), y = math.floor(cy - sz.h / 2) }
        self.positions[i] = pos
        -- separate regions, so the e-ink does not refresh the page in between
        -- a little wider than the text: glyphs like the f overhang their box and left a ghost outside the refreshed area
        local pad = math.ceil((self.sizes[i] or cfg.font_size) * 0.2)
        self.regions[i] = Geom:new{ x = math.max(0, pos.x - pad), y = math.max(0, pos.y - pad),
            w = math.min(sw, sz.w + 2 * pad), h = sz.h + 2 * pad }
        x1 = x1 and math.min(x1, pos.x) or pos.x
        y1 = y1 and math.min(y1, pos.y) or pos.y
        x2 = x2 and math.max(x2, pos.x + sz.w) or (pos.x + sz.w)
        y2 = y2 and math.max(y2, pos.y + sz.h) or (pos.y + sz.h)
    end
    self.dimen = Geom:new{ x = x1, y = y1, w = x2 - x1, h = y2 - y1 }
end

function SessionOverlay:setColor(grey)   -- a grey number or a "#rrggbb" (fade step)
    self:buildTexts(PageTextInfo.overlayToColor(grey))
end

function SessionOverlay:paintTo(bb, x, y)
    for i, w in ipairs(self.widgets) do
        w:paintTo(bb, self.positions[i].x, self.positions[i].y)
    end
    -- line over the icon: from bottom left to top right, made of small squares (same grey as the text)
    if self.strike_w and self.widgets[1] then
        local pos = self.positions[1]
        local h = self.widgets[1]:getSize().h
        local bw = self.strike_w
        local thick = math.max(2, math.floor(self.sizes[1] / 10))
        local x0, y0 = pos.x, pos.y + math.floor(h * 0.85)
        local x1, y1 = pos.x + bw, pos.y + math.floor(h * 0.15)
        local steps = math.max(math.abs(x1 - x0), math.abs(y1 - y0))
        for s = 0, steps do
            local px = math.floor(x0 + (x1 - x0) * s / steps - thick / 2)
            local py = math.floor(y0 + (y1 - y0) * s / steps - thick / 2)
            if Blitbuffer.isColor8 and not Blitbuffer.isColor8(self.color) and bb.paintRectRGB32 then
                bb:paintRectRGB32(px, py, thick, thick, self.color)   -- a color (not a grey)
            else
                bb:paintRect(px, py, thick, thick, self.color)
            end
        end
    end
end

function SessionOverlay:handleEvent(event)
    -- it takes no events (the page below keeps working), only frees its texts when it is closed
    if event and event.handler == "onCloseWidget" then self:onCloseWidget() end
    return false
end

function SessionOverlay:onCloseWidget()
    for _i, w in ipairs(self.widgets or {}) do w:free() end
end

-- Refresh of the text areas (not of the whole screen)
function SessionOverlay:refresh()
    for _i, r in ipairs(self.regions) do
        UIManager:setDirty(self, "ui", r)
    end
end

function PageTextInfo:closeSessionOverlay()
    self.session_overlay_token = (self.session_overlay_token or 0) + 1 -- cancels the pending fade steps
    local overlay = self.session_overlay
    self.session_overlay = nil
    if overlay then
        UIManager:close(overlay, "ui", overlay.regions[1])
        for i = 2, #overlay.regions do
            UIManager:setDirty(nil, "ui", overlay.regions[i])
        end
    end
end

-- wpm of the session in progress, the same number the statistics plugin saves: words / counted reading time. It is read
-- from the plugin itself (always current, no 5 minutes limit). 0 when nothing is counted yet.
function PageTextInfo:getSessionWpm()
    local stats = self.ui and self.ui.statistics
    local words = stats and tonumber(stats._total_words) or 0
    local secs = stats and tonumber(stats._total_read_time) or 0
    -- Live part: the page being read now is counted as if it were turned at this moment
    -- (same rules as the statistics plugin: at least min_sec, at most max_sec per page)
    pcall(function()
        local page_data = stats.page_stat[stats.curr_page]
        local tuple = page_data and page_data[#page_data]
        if tuple and tuple[1] and not stats._reading_paused_ts and not stats._skip_first_turn then
            local elapsed = os.time() - tuple[1]
            if elapsed >= stats.settings.min_sec then
                secs = secs + math.min(elapsed, stats.settings.max_sec)
                words = words + (tonumber(stats._last_nbwords) or 0)
            end
        end
    end)
    if words > 0 and secs > 0 then
        return math.floor(words / (secs / 60))
    end
    return 0
end

-- Time read today, in clock time (the same figure as the Today view of the reading stats): the saved sessions of
-- wpm_stat_data clipped to today, plus the session in progress, which is not saved yet (from the start of the session, or
-- from the end of the last saved row of this book inside it, until now).
-- hours (optional): table with 0..23 that receives the seconds read in each hour of today
function PageTextInfo:getTodayClockSeconds(hours)
    local now = os.time()
    local t = os.date("*t", now)
    local day_start = os.time{ year = t.year, month = t.month, day = t.day, hour = 0, min = 0, sec = 0 }
    local total = 0
    local function addToHours(from, to)
        if not hours then return end
        from, to = math.max(from, day_start), math.min(to, now)
        while from < to do
            local h = math.floor((from - day_start) / 3600)
            local stop = math.min(to, day_start + (h + 1) * 3600)
            h = math.min(h, 23) -- the day of a time change has 25 hours
            hours[h] = (hours[h] or 0) + stop - from
            from = stop
        end
    end
    local ok_open, conn = pcall(SQ3.open, DataStorage:getSettingsDir() .. "/statistics.sqlite3", "ro")
    if not (ok_open and conn) then return 0 end
    pcall(function()
        -- (the extra parentheses keep one value: rowexec() returns nothing when the result is NULL)
        total = tonumber((conn:rowexec(string.format([[
            SELECT COALESCE(SUM(CASE WHEN start_time + duration >= %d AND start_time <= %d
                THEN MIN(start_time + duration, %d) - MAX(start_time, %d) ELSE 0 END), 0)
            FROM wpm_stat_data WHERE start_time + duration >= %d;]],
            day_start, now, now, day_start, day_start)))) or 0
        if hours then
            local res = conn:exec(string.format(
                "SELECT start_time, duration FROM wpm_stat_data WHERE start_time + duration >= %d AND start_time <= %d;",
                day_start, now))
            if res then
                for i = 1, #res[1] do
                    local from = tonumber(res[1][i])
                    addToHours(from, from + tonumber(res[2][i]))
                end
            end
        end
        local stats = self.ui and self.ui.statistics
        local topbar = self.view and self.view.topbar
        local live_start = (topbar and topbar.start_session_time) or (stats and tonumber(stats.start_current_period))
        if live_start and live_start > 0 then
            local covered = live_start
            local book = stats and tonumber(stats.id_curr_book)
            if book and book > 0 then
                local last_end = tonumber((conn:rowexec(string.format(
                    "SELECT max(start_time + duration) FROM wpm_stat_data WHERE id_book = %d AND start_time + duration > %d;",
                    book, live_start))))
                if last_end and last_end > covered then covered = last_end end
            end
            if now - covered >= 5 then
                total = total + math.max(0, now - math.max(covered, day_start))
                addToHours(covered, now)
            end
        end
    end)
    conn:close()
    return total
end

-- texts (optional): list of texts to show, one per part of the screen. Without it: clock, session time, wpm.
-- with_today (optional, only without texts): one more text under the clock, with the time read today (clock time).
-- strike_icon (optional): icon at the start of the first text that gets a diagonal line over it.
function PageTextInfo:showSessionOverlay(texts, strike_icon, with_today)
    local cfg = PageTextInfo.session_overlay_cfg
    self:closeSessionOverlay()

    if not texts then
        local topbar = self.view and self.view.topbar
        local stats = self.ui and self.ui.statistics
        local start = (topbar and topbar.start_session_time) or (stats and tonumber(stats.start_current_period))
        local secs = start and (os.time() - start) or 0
        texts = {
            os.date("%H:%M"),
            formatSessionTime(secs),
            string.format("%d wpm", self:getSessionWpm()),
        }
        if with_today then
            -- under the clock
            table.insert(texts, 2, string.format("%s today", formatSessionTime(self:getTodayClockSeconds())))
        end
    end

    -- font of the document: the plugin's own helper if it has one, else the family of the document with "-Regular"
    local candidates = {}
    if self.getFaceName then
        local ok, name = pcall(self.getFaceName, self)
        if ok and name then candidates[#candidates + 1] = name end
    end
    pcall(function()
        local family = self.ui.document._document:getFontFace()
        if family then
            candidates[#candidates + 1] = family:gsub("%s+", "") .. "-Regular"
            candidates[#candidates + 1] = family
        end
    end)

    local color = self:getOverlayColor()
    local fade_colors = self:getOverlayFadeColors(color)
    local overlay = SessionOverlay:new{
        font_candidates = candidates,
        texts = texts,
        strike_icon = strike_icon,
        text_color = color,
        -- UIManager:show() sets Input.disable_double_tap from the shown widget (nil = disabled), so without this the
        -- double tap stayed off while the overlay was on screen. It keeps the reader's current state instead.
        disable_double_tap = self:isDoubleTapDisabled(),
    }
    self.session_overlay = overlay
    local token = self.session_overlay_token
    UIManager:show(overlay, PageTextInfo.session_overlay_kindle and "partial" or "ui", overlay.regions[1])
    for i = 2, #overlay.regions do
        UIManager:setDirty(overlay, PageTextInfo.session_overlay_kindle and "partial" or "ui", overlay.regions[i])
    end

    -- "Fade out big texts" off (menu): no fade steps, the text goes at once after the same total time
    if self.settings:isTrue("no_overlay_fade") or PageTextInfo.session_overlay_kindle then
        -- UIManager:scheduleIn(cfg.hold + #cfg.fade_colors * cfg.fade_interval, function()
        UIManager:scheduleIn(self:getOverlayHold() + #fade_colors * cfg.fade_interval, function()
            if self.session_overlay_token ~= token or self.session_overlay ~= overlay then return end
            self:closeSessionOverlay()
        end)
        return
    end

    local function fadeStep(i)
        if self.session_overlay_token ~= token or self.session_overlay ~= overlay then return end
        -- local grey = cfg.fade_colors[i]
        local grey = fade_colors[i]
        if not grey then
            self:closeSessionOverlay()
            return
        end
        overlay:setColor(grey)
        overlay:refresh()
        UIManager:scheduleIn(cfg.fade_interval, function() fadeStep(i + 1) end)
    end
    UIManager:scheduleIn(self:getOverlayHold(), function() fadeStep(1) end)
end

-- ===== Session banner: the message of the tap in the center =====
-- A panel at the top of the screen, as wide as the screen, drawn in pixels as the reading days panel: clock, time read
-- today, session time and wpm, and under them today hour by hour (a column per hour, a square per 10 minutes). White
-- background and a line under it. It takes no events (the page below keeps working) and goes away after the same time
-- as the big texts (hold + fade steps).
PageTextInfo.banner_cfg = {
    line = 2,           -- px of the line under the banner (also used by the cover card)
    font_size = 60,     -- text of the cover card: biggest size,
    min_font_size = 12, -- smallest one
    height_fill = 0.62, -- and how much of the height of its box it may take
    rows = 6,           -- squares of a full hour in the graph
}

local SessionBanner = WidgetContainer:extend{
    name = "pagetextinfo_session_banner",
    toast = true, -- painted over everything and it does not take the events (the page below keeps working)
}

local function centeredTextY(widget, h)
    local baseline = widget:getBaseline() -- also sets widget.face, so call it first
    local ok, y = pcall(function()
        local glyph = require("ui/rendertext"):getGlyph(widget.face, string.byte("0"))
        return math.floor((h - glyph.bb:getHeight()) / 2 + 0.5) + glyph.t - baseline
    end)
    if ok then return y end
    return math.floor((h - widget:getSize().h) / 2)
end

function SessionBanner:init()
    local cfg = PageTextInfo.banner_cfg
    local plugin = self.plugin
    local sw = Screen:getWidth()
    local px = math.max(2, math.floor(Screen:scaleBySize(3) / 2 + 0.5)) -- dot of the small letters
    local pad = Screen:scaleBySize(6)
    local col_w = math.floor(sw / #self.cells)
    -- one dot size for the big numbers: the biggest at which all of them fit their column
    local big = px * 3
    for _i, cell in ipairs(self.cells) do
        while big > 1 and plugin:getPixelTextWidth(cell.value, big) > col_w - 2 * pad do big = big - 1 end
    end
    local cell_h = math.max(3, px * 3) -- height of a square of the graph
    local gap = math.max(1, math.floor(px / 2))
    local m = { px = px, big = big, pad = pad, col_w = col_w, cell_h = cell_h, gap = gap }
    m.label_y = pad
    m.value_y = m.label_y + 7 * px + pad
    m.graph_y = m.value_y + 7 * big + 2 * pad
    m.axis_y = m.graph_y + cfg.rows * (cell_h + gap)
    m.height = m.axis_y + cfg.line + 2 * gap + 7 * px + pad + cfg.line
    self.m = m
    self.dimen = Geom:new{ x = 0, y = 0, w = sw, h = m.height }
end

function SessionBanner:paintTo(bb, x, y)
    local cfg, m, plugin = PageTextInfo.banner_cfg, self.m, self.plugin
    bb = plugin:pixelCanvas(bb)
    local black, white = Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_WHITE
    local sw = Screen:getWidth()
    bb:paintRect(0, 0, sw, m.height, white)
    bb:paintRect(0, m.height - cfg.line, sw, cfg.line, black)

    -- the four figures, a label over each one, separated by dotted lines
    for i, cell in ipairs(self.cells) do
        local left = (i - 1) * m.col_w
        local function centered(text, dot, top)
            plugin:paintPixelText(bb, left + math.floor((m.col_w - plugin:getPixelTextWidth(text, dot)) / 2), top,
                text, dot)
        end
        centered(cell.label, m.px, m.label_y)
        centered(cell.value, m.big, m.value_y)
        if i > 1 then
            for yy = m.label_y, m.value_y + 7 * m.big - m.px, 3 * m.px do
                bb:paintRect(left, yy, m.px, m.px, black)
            end
        end
    end

    -- today hour by hour
    local hour_w = math.floor((sw - 2 * m.pad) / 24)
    local x0 = math.floor((sw - 24 * hour_w) / 2)
    local square_w = hour_w - 2 * m.gap
    local step = m.cell_h + m.gap
    local dot = math.max(1, math.min(m.px, square_w, m.cell_h))
    for h = 0, 23 do
        local left = x0 + h * hour_w + m.gap
        local minutes = (self.hours[h] or 0) / 60
        local n = 0
        if minutes >= 1 then
            n = math.max(1, math.min(cfg.rows, math.floor(minutes / 60 * cfg.rows + 0.5)))
        end
        for i = 1, cfg.rows do
            local top = m.axis_y - i * step
            if i <= n then
                bb:paintRect(left, top, square_w, m.cell_h, black)
            else
                bb:paintRect(left + math.floor((square_w - dot) / 2),
                    top + math.floor((m.cell_h - dot) / 2), dot, dot, black)
            end
        end
        if h % 6 == 0 or h == 23 then
            local label = tostring(h)
            local lx = left + math.floor((square_w - plugin:getPixelTextWidth(label, m.px)) / 2)
            plugin:paintPixelText(bb, lx, m.axis_y + cfg.line + 2 * m.gap, label, m.px)
        end
    end
    bb:paintRect(x0, m.axis_y, 24 * hour_w, cfg.line, black)
    -- the hour now: a small arrow under the axis (its label gives way to it)
    local cx = x0 + self.hour_now * hour_w + math.floor(hour_w / 2)
    local top = m.axis_y + cfg.line + 2 * m.gap
    if self.hour_now % 6 == 0 or self.hour_now == 23 then top = top + 7 * m.px end
    for i = 0, 2 do
        bb:paintRect(cx - i * m.px - math.floor(m.px / 2), top + i * m.px, (2 * i + 1) * m.px, m.px, black)
    end
end

function SessionBanner:handleEvent(event)
    -- it takes no events (the page below keeps working)
    return false
end

function PageTextInfo:closeSessionBanner()
    self.session_banner_token = (self.session_banner_token or 0) + 1 -- cancels the pending close
    local days_panel = self.session_banner_days_panel
    self.session_banner_days_panel = nil
    if days_panel then UIManager:close(days_panel) end
    local banner = self.session_banner
    self.session_banner = nil
    if banner then
        UIManager:close(banner, PageTextInfo.session_overlay_kindle and "partial" or "ui", banner.dimen)
    end
end

-- Clock, time read today, session time, wpm and today by hour, in a panel at the top of the screen
function PageTextInfo:showSessionBanner()
    local cfg = PageTextInfo.session_overlay_cfg
    self:closeSessionOverlay()
    self:closeSessionBanner()

    local topbar = self.view and self.view.topbar
    local stats = self.ui and self.ui.statistics
    local start = (topbar and topbar.start_session_time) or (stats and tonumber(stats.start_current_period))
    local secs = start and (os.time() - start) or 0
    local function duration(seconds)
        seconds = math.max(0, math.floor(seconds))
        local h, min = math.floor(seconds / 3600), math.floor(seconds % 3600 / 60)
        if h > 0 then return string.format("%dH %02dM", h, min) end
        return string.format("%dM", min)
    end
    local hours = {}
    local today = self:getTodayClockSeconds(hours)

    local banner = SessionBanner:new{
        plugin = self,
        cells = {
            { label = "NOW", value = os.date("%H:%M") },
            { label = "TODAY", value = duration(today) },
            { label = "SESSION", value = duration(secs) },
            { label = "WPM", value = tostring(self:getSessionWpm()) },
        },
        hours = hours,
        hour_now = tonumber(os.date("%H")),
        -- same reason as the big texts: UIManager:show() would switch the double tap off
        disable_double_tap = self:isDoubleTapDisabled(),
    }
    self.session_banner = banner
    local token = self.session_banner_token
    UIManager:show(banner, PageTextInfo.session_overlay_kindle and "partial" or "ui", banner.dimen)

    -- Show both lower reading panels for the lifetime of the banner.
    self:showReadingDaysPanel(true, banner.dimen.h)

    -- gone after the same time as the big texts: seconds fully visible + the fade steps
    local fade_colors = self:getOverlayFadeColors(self:getOverlayColor())
    UIManager:scheduleIn(self:getOverlayHold() + #fade_colors * cfg.fade_interval, function()
        if self.session_banner_token ~= token or self.session_banner ~= banner then return end
        self:closeSessionBanner()
    end)
end

-- Minutes read in each of the last `count` days, today first. Same source and rounding as the daily goal of the top bar:
-- the saved sessions of wpm_stat_data, plus the session in progress for today
function PageTextInfo:getLastDaysMinutes(count)
    local t = os.date("*t")
    local since = os.time{ year = t.year, month = t.month, day = t.day - (count - 1), hour = 0, min = 0, sec = 0 }
    local seconds = {}
    local ok, conn = pcall(SQ3.open, DataStorage:getSettingsDir() .. "/statistics.sqlite3", "ro")
    if ok and conn then
        pcall(function()
            local res = conn:exec(string.format([[
                SELECT date(start_time, 'unixepoch', 'localtime'), sum(duration)
                FROM wpm_stat_data WHERE start_time >= %d GROUP BY 1;]], since))
            if res then
                for i = 1, #res[1] do seconds[res[1][i]] = tonumber(res[2][i]) or 0 end
            end
        end)
        conn:close()
    end
    local minutes = {}
    for i = 1, count do
        local day = os.date("%Y-%m-%d", os.time{ year = t.year, month = t.month, day = t.day - (i - 1), hour = 12 })
        local secs = seconds[day] or 0
        local start = i == 1 and self.view.topbar and self.view.topbar.start_session_time
        if start then secs = secs + os.time() - start end
        minutes[i] = math.ceil(secs / 60)
    end
    return minutes
end

-- 5 x 7 pixel letters of the year graph (only the ones it writes). A field of the plugin, not a local: this file is
-- close to the limit of locals of Lua
PageTextInfo.pixel_font = {
    C = { ".###.", "#...#", "#....", "#....", "#....", "#...#", ".###." },
    Q = { ".###.", "#...#", "#...#", "#...#", "#.#.#", "#..#.", ".##.#" },
    V = { "#...#", "#...#", "#...#", "#...#", "#...#", ".#.#.", "..#.." },
    ["0"] = { ".###.", "#...#", "#..##", "#.#.#", "##..#", "#...#", ".###." },
    ["1"] = { "..#..", ".##..", "..#..", "..#..", "..#..", "..#..", ".###." },
    ["2"] = { ".###.", "#...#", "....#", "...#.", "..#..", ".#...", "#####" },
    ["3"] = { "####.", "....#", "....#", ".###.", "....#", "....#", "####." },
    ["4"] = { "...#.", "..##.", ".#.#.", "#..#.", "#####", "...#.", "...#." },
    ["5"] = { "#####", "#....", "####.", "....#", "....#", "#...#", ".###." },
    ["6"] = { "..##.", ".#...", "#....", "####.", "#...#", "#...#", ".###." },
    ["7"] = { "#####", "....#", "...#.", "..#..", ".#...", ".#...", ".#..." },
    ["8"] = { ".###.", "#...#", "#...#", ".###.", "#...#", "#...#", ".###." },
    ["9"] = { ".###.", "#...#", "#...#", ".####", "....#", "...#.", ".##.." },
    ["+"] = { ".....", "..#..", "..#..", "#####", "..#..", "..#..", "....." },
    ["-"] = { ".....", ".....", ".....", "#####", ".....", ".....", "....." },
    [":"] = { ".....", "..#..", "..#..", ".....", "..#..", "..#..", "....." },
    K = { "#...#", "#..#.", "#.#..", "##...", "#.#..", "#..#.", "#...#" },
    P = { "####.", "#...#", "#...#", "####.", "#....", "#....", "#...." },
    U = { "#...#", "#...#", "#...#", "#...#", "#...#", "#...#", ".###." },
    W = { "#...#", "#...#", "#...#", "#.#.#", "#.#.#", "##.##", "#...#" },
    A = { ".###.", "#...#", "#...#", "#####", "#...#", "#...#", "#...#" },
    B = { "####.", "#...#", "#...#", "####.", "#...#", "#...#", "####." },
    D = { "####.", "#...#", "#...#", "#...#", "#...#", "#...#", "####." },
    E = { "#####", "#....", "#....", "####.", "#....", "#....", "#####" },
    F = { "#####", "#....", "#....", "####.", "#....", "#....", "#...." },
    G = { ".###.", "#...#", "#....", "#.###", "#...#", "#...#", ".###." },
    H = { "#...#", "#...#", "#...#", "#####", "#...#", "#...#", "#...#" },
    I = { ".###.", "..#..", "..#..", "..#..", "..#..", "..#..", ".###." },
    J = { "..###", "...#.", "...#.", "...#.", "...#.", "#..#.", ".##.." },
    L = { "#....", "#....", "#....", "#....", "#....", "#....", "#####" },
    M = { "#...#", "##.##", "#.#.#", "#.#.#", "#...#", "#...#", "#...#" },
    N = { "#...#", "##..#", "##..#", "#.#.#", "#..##", "#..##", "#...#" },
    O = { ".###.", "#...#", "#...#", "#...#", "#...#", "#...#", ".###." },
    R = { "####.", "#...#", "#...#", "####.", "#.#..", "#..#.", "#...#" },
    S = { ".####", "#....", "#....", ".###.", "....#", "....#", "####." },
    T = { "#####", "..#..", "..#..", "..#..", "..#..", "..#..", "..#.." },
    Y = { "#...#", "#...#", ".#.#.", "..#..", "..#..", "..#..", "..#.." },
    ["/"] = { "....#", "....#", "...#.", "..#..", ".#...", "#....", "#...." },
}

-- Buffer for the panels of the center tap: on a color screen, with "In color" (menu "Pixel dashboard"), what they
-- paint in black takes the "accent" tone of the other reading views. Otherwise bb itself
function PageTextInfo:pixelCanvas(bb)
    local ok, Common = pcall(require, "reading_common")
    if not (ok and Common.colorOn() and G_reader_settings:nilOrTrue("pagetextinfo_pixel_color")) then return bb end
    local accent = Common.uiColor("accent")
    return setmetatable({}, {
        __index = function(_t, k)
            if k == "paintRect" then
                return function(_self, x, y, w, h, color)
                    if color == Blitbuffer.COLOR_BLACK then color = accent end
                    return Common.rect(bb, x, y, w, h, color)
                end
            end
            local v = bb[k]
            if type(v) == "function" then
                return function(_self, ...) return v(bb, ...) end
            end
            return v
        end,
    })
end

-- Width in pixels of a text written with paintPixelText (px = side of one dot)
function PageTextInfo:getPixelTextWidth(text, px)
    return math.max(0, #text * 6 - 1) * px
end

function PageTextInfo:paintPixelText(bb, x, y, text, px, color)
    for i = 1, #text do
        local glyph = PageTextInfo.pixel_font[text:sub(i, i)] -- nil for a space
        if glyph then
            for row, bits in ipairs(glyph) do
                for col = 1, #bits do
                    if bits:sub(col, col) == "#" then
                        bb:paintRect(x + (i - 1) * 6 * px + (col - 1) * px, y + (row - 1) * px, px, px,
                            color or Blitbuffer.COLOR_BLACK)
                    end
                end
            end
        end
    end
end

-- Years with saved reading, newest first; this year is always the first one
function PageTextInfo:getReadingYears()
    local current = os.date("*t").year
    local years = { current }
    local ok, conn = pcall(SQ3.open, DataStorage:getSettingsDir() .. "/statistics.sqlite3", "ro")
    if ok and conn then
        pcall(function()
            local res = conn:exec([[
                SELECT DISTINCT strftime('%Y', start_time, 'unixepoch', 'localtime')
                FROM wpm_stat_data WHERE duration > 0 ORDER BY 1 DESC;]])
            if res then
                for i = 1, #res[1] do
                    local year = tonumber(res[1][i])
                    if year and year < current then years[#years + 1] = year end
                end
            end
        end)
        conn:close()
    end
    return years
end

-- Minutes read in each day of a past year, by day of the year (same source and rounding as getLastDaysMinutes)
function PageTextInfo:getPastYearMinutes(year, days)
    local from = os.time{ year = year, month = 1, day = 1, hour = 0 }
    local to = os.time{ year = year + 1, month = 1, day = 1, hour = 0 }
    local seconds = {}
    local ok, conn = pcall(SQ3.open, DataStorage:getSettingsDir() .. "/statistics.sqlite3", "ro")
    if ok and conn then
        pcall(function()
            local res = conn:exec(string.format([[
                SELECT date(start_time, 'unixepoch', 'localtime'), sum(duration)
                FROM wpm_stat_data WHERE start_time >= %d AND start_time < %d GROUP BY 1;]], from, to))
            if res then
                for i = 1, #res[1] do seconds[res[1][i]] = tonumber(res[2][i]) or 0 end
            end
        end)
        conn:close()
    end
    local minutes = {}
    for yday = 1, days do
        local day = os.date("%Y-%m-%d", os.time{ year = year, month = 1, day = yday, hour = 12 })
        minutes[yday] = math.ceil((seconds[day] or 0) / 60)
    end
    return minutes
end

-- Figures of a year for the graph: one entry per week (Monday to Sunday) with the average minutes a day. This year
-- counts up to today, a past year all of its days
function PageTextInfo:getYearReading(goal, year)
    local t = os.date("*t")
    year = year or t.year
    local function noon(month, day) return os.date("*t", os.time{ year = year, month = month, day = day, hour = 12 }) end
    local offset = (noon(1, 1).wday + 5) % 7 -- days of the first week that belong to the year before (Monday = 0)
    local year_days = noon(12, 31).yday
    local days, minutes = year_days, nil
    if year == t.year then
        days = t.yday
        local last = self:getLastDaysMinutes(days) -- today first
        minutes = {}
        for yday = 1, days do minutes[yday] = last[days - yday + 1] end
    else
        minutes = self:getPastYearMinutes(year, days)
    end
    local data = {
        year = year, weeks = {}, months = {}, month_minutes = {}, total = 0, days = days, goal_days = 0,
        n_weeks = math.ceil((offset + year_days) / 7),
    }
    for yday = 1, days do
        local done = minutes[yday]
        local w = math.floor((offset + yday - 1) / 7) + 1
        local week = data.weeks[w] or { sum = 0, days = 0 }
        week.sum, week.days = week.sum + done, week.days + 1
        data.weeks[w] = week
        data.total = data.total + done
        local month = tonumber(os.date("%m", os.time{ year = year, month = 1, day = yday, hour = 12 }))
        data.month_minutes[month] = (data.month_minutes[month] or 0) + done
        if done >= goal then data.goal_days = data.goal_days + 1 end
    end
    for _w, week in pairs(data.weeks) do week.avg = week.sum / week.days end
    for month = 1, 12 do -- week in which each month starts
        data.months[month] = math.floor((offset + noon(month, 1).yday - 1) / 7) + 1
    end
    -- how the year is going: what has been read against the daily goal times the days counted
    data.expected = goal * days
    data.balance = data.total - data.expected
    return data
end

-- The graph of the year inside area: stacks of small squares, one stack per week. Solid squares: the week reached the
-- daily goal on average; hollow squares: it did not. Dashed line: the goal
function PageTextInfo:paintYearGraph(bb, area, data, goal, line)
    bb = self:pixelCanvas(bb)
    local black = Blitbuffer.COLOR_BLACK
    bb:paintRect(area.x, area.y, area.w, area.h, Blitbuffer.COLOR_WHITE)
    bb:paintRect(area.x, area.y, area.w, line, black)
    bb:paintRect(area.x, area.y + area.h - line, area.w, line, black)
    bb:paintRect(area.x + area.w - line, area.y, line, area.h, black)

    local pad = Screen:scaleBySize(8)
    local px = math.max(2, math.floor(Screen:scaleBySize(3) / 2 + 0.5)) -- dot of the small letters

    -- top, first row: the year in big letters and, on the right, how far ahead or behind the daily goal it is
    local year = tostring(data.year)
    local big = px * 2
    self:paintPixelText(bb, area.x + pad, area.y + pad, year, big)
    local diff = math.abs(data.balance)
    local amount = diff < 60 and string.format("%dM", diff) or string.format("%dH", math.floor(diff / 60 + 0.5))
    local balance = data.balance >= 0 and ("+" .. amount .. " AHEAD") or ("-" .. amount .. " BEHIND")
    self:paintPixelText(bb, area.x + area.w - pad - self:getPixelTextWidth(balance, big), area.y + pad, balance, big)

    -- second row: read / goal up to this day, and the days that reached the goal (a third row when they do not fit)
    local read = string.format("%dH READ / %dH GOAL", math.floor(data.total / 60 + 0.5),
        math.floor(data.expected / 60 + 0.5))
    local met = string.format("DAYS %d/%d", data.goal_days, data.days)
    local row_y = area.y + pad + 7 * big + pad
    local header_h = 7 * big + pad + 7 * px
    self:paintPixelText(bb, area.x + pad, row_y, read, px)
    local met_x = area.x + area.w - pad - self:getPixelTextWidth(met, px)
    if met_x < area.x + pad + self:getPixelTextWidth(read, px) + 2 * pad then
        row_y = row_y + 7 * px + pad
        header_h = header_h + 7 * px + pad
        met_x = area.x + pad
    end
    self:paintPixelText(bb, met_x, row_y, met, px)

    -- scale: minutes a day, at least a bit over the goal so that its line is inside
    local max_avg = goal * 1.25
    for _w, week in pairs(data.weeks) do max_avg = math.max(max_avg, week.avg) end
    local tick = 15
    for _i, step in ipairs({ 15, 30, 60, 120, 240, 360 }) do
        tick = step
        if max_avg / step <= 5 then break end
    end
    local top_value = math.ceil(max_avg / tick) * tick

    local label_w = self:getPixelTextWidth(tostring(top_value), px)
    local plot_x = area.x + pad + label_w + pad
    local plot_w = area.x + area.w - pad - plot_x
    local plot_top = area.y + pad + header_h + 2 * pad
    local axis_y = area.y + area.h - pad - 2 * 7 * px - 2 * px - pad -- two rows below: initial and time of the month
    local plot_h = axis_y - plot_top
    local col_w = math.floor(plot_w / data.n_weeks)
    if col_w < 3 or plot_h < 10 * px then return end -- no room
    plot_x = plot_x + math.floor((plot_w - col_w * data.n_weeks) / 2)
    plot_w = col_w * data.n_weeks

    -- marks of the scale: number and a dotted line
    for value = 0, top_value, tick do
        local y = axis_y - math.floor(value * plot_h / top_value + 0.5)
        local text = tostring(value)
        self:paintPixelText(bb, area.x + pad + label_w - self:getPixelTextWidth(text, px), y - math.floor(7 * px / 2),
            text, px)
        if value > 0 then
            for x = plot_x, plot_x + plot_w - px, 6 * px do bb:paintRect(x, y, px, 1, black) end
        end
    end

    -- the stacks of squares
    local gap = math.max(1, math.floor(col_w / 6))
    local side = col_w - gap
    local pitch = side + gap
    local border = math.max(1, math.floor(side / 6))
    local rows = math.floor(plot_h / pitch)
    for w, week in pairs(data.weeks) do
        if week.sum > 0 then
            -- at least one square for a week with something read
            local n = math.max(1, math.floor(week.avg / top_value * plot_h / pitch + 0.5))
            local x = plot_x + (w - 1) * col_w + math.floor(gap / 2)
            for i = 1, math.min(n, rows) do
                local y = axis_y - i * pitch
                bb:paintRect(x, y, side, side, black)
                if week.avg < goal and side > 2 * border then
                    bb:paintRect(x + border, y + border, side - 2 * border, side - 2 * border, Blitbuffer.COLOR_WHITE)
                end
            end
        end
    end

    -- goal: dashed line over the stacks, white around it so that it is seen on the solid ones
    local goal_y = axis_y - math.floor(goal * plot_h / top_value + 0.5)
    for x = plot_x, plot_x + plot_w - 1, 7 * px do
        local len = math.min(4 * px, plot_x + plot_w - x)
        bb:paintRect(x, goal_y - px, len, 3 * px, Blitbuffer.COLOR_WHITE)
        bb:paintRect(x, goal_y, len, px, black)
    end

    -- axis and months (initials)
    bb:paintRect(plot_x, axis_y, plot_w, line, black)
    for month, w in ipairs(data.months) do
        local x = plot_x + (w - 1) * col_w
        local width = ((data.months[month + 1] or data.n_weeks + 1) - w) * col_w
        bb:paintRect(x, axis_y, line, pad, black)
        -- initial and hours read, both centred under the columns of the month. No unit (the header already gives
        -- hours); a month with something read is at least 1; nothing for an empty month or one still to come
        local function centred(text, y)
            local dot = px
            while dot > 1 and self:getPixelTextWidth(text, dot) > width - 2 do dot = dot - 1 end
            self:paintPixelText(bb, x + math.floor((width - self:getPixelTextWidth(text, dot)) / 2), y, text, dot)
        end
        centred(("JFMAMJJASOND"):sub(month, month), axis_y + pad)
        local minutes = data.month_minutes[month]
        if minutes and minutes > 0 then
            centred(tostring(math.max(1, math.floor(minutes / 60 + 0.5))), axis_y + pad + 7 * px + 2 * px)
        end
    end
end

-- Time read in each hour of the day (0-23) along a year, in minutes: every saved page counts in the hour it started
function PageTextInfo:getYearHours(year)
    local from = os.time{ year = year, month = 1, day = 1, hour = 0 }
    local to = os.time{ year = year + 1, month = 1, day = 1, hour = 0 }
    local seconds = {}
    local ok, conn = pcall(SQ3.open, DataStorage:getSettingsDir() .. "/statistics.sqlite3", "ro")
    if ok and conn then
        pcall(function()
            local res = conn:exec(string.format([[
                SELECT CAST(strftime('%%H', start_time, 'unixepoch', 'localtime') AS INTEGER), sum(duration)
                FROM wpm_stat_data WHERE start_time >= %d AND start_time < %d GROUP BY 1;]], from, to))
            if res then
                for i = 1, #res[1] do seconds[tonumber(res[1][i])] = tonumber(res[2][i]) or 0 end
            end
        end)
        conn:close()
    end
    -- the session in progress is not saved yet
    local start = self.view and self.view.topbar and self.view.topbar.start_session_time
    if start and start >= from and start < to then
        local hour = tonumber(os.date("%H", start))
        seconds[hour] = (seconds[hour] or 0) + os.time() - start
    end
    local data = { year = year, hours = {} }
    for hour = 0, 23 do data.hours[hour] = (seconds[hour] or 0) / 60 end
    return data
end

-- The other view of the graph of the year (swipe up): one column per hour of the day, the height being the only
-- measure. Under it, the time read at night (20:00 to 04:59) and by day
function PageTextInfo:paintYearHours(bb, area, data, line)
    bb = self:pixelCanvas(bb)
    local black, white = Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_WHITE
    bb:paintRect(area.x, area.y, area.w, area.h, white)
    bb:paintRect(area.x, area.y, area.w, line, black)
    bb:paintRect(area.x, area.y + area.h - line, area.w, line, black)
    bb:paintRect(area.x + area.w - line, area.y, line, area.h, black)

    local pad = Screen:scaleBySize(8)
    local px = math.max(2, math.floor(Screen:scaleBySize(3) / 2 + 0.5))
    local big = px * 2
    local function isNight(hour) return hour >= 20 or hour < 5 end
    local function amount(minutes)
        if minutes < 60 then return string.format("%dM", math.floor(minutes + 0.5)) end
        return string.format("%dH", math.floor(minutes / 60 + 0.5))
    end
    local function right(text, y, dot)
        self:paintPixelText(bb, area.x + area.w - pad - self:getPixelTextWidth(text, dot), y, text, dot)
    end
    local peak, max, night, day = 0, 0, 0, 0
    for hour = 0, 23 do
        local minutes = data.hours[hour]
        if minutes > max then peak, max = hour, minutes end
        if isNight(hour) then night = night + minutes else day = day + minutes end
    end

    self:paintPixelText(bb, area.x + pad, area.y + pad, tostring(data.year), big)
    local row_y = area.y + pad + 7 * big + pad
    self:paintPixelText(bb, area.x + pad, row_y, "WHEN YOU READ", px)
    if max > 0 then
        right(isNight(peak) and "NIGHT OWL" or peak < 12 and "EARLY BIRD" or "DAY READER", area.y + pad, big)
        right(string.format("TOP %02d:00 / %s", peak, amount(max)), row_y, px)
    end

    -- scale in hours (minutes while no hour of the day reaches one)
    local unit = max >= 60 and 60 or 1
    local top, tick = math.max(1, max / unit), 1
    for _i, step in ipairs({ 1, 2, 5, 10, 20, 25, 50, 100, 200, 500, 1000 }) do
        tick = step
        if top / step <= 7 then break end
    end
    local top_value = math.ceil(top / tick) * tick
    local suffix = unit == 60 and "H" or "M"
    local label_w = self:getPixelTextWidth(top_value .. suffix, px)

    local col = math.floor((area.w - 3 * pad - label_w) / 24)
    local plot_x = area.x + pad + label_w + pad
    local legend_y = area.y + area.h - pad - 7 * px
    local axis_y = legend_y - pad - 7 * px - pad
    local plot_h = axis_y - (row_y + 7 * px + 2 * pad)
    local pitch = math.max(3, math.floor(plot_h / 20))
    local rows = math.floor(plot_h / pitch)
    if col < 3 or rows < 4 then return end -- no room
    local side = pitch - math.max(1, math.floor(pitch / 5))
    local bw = math.max(3, math.floor(col * 0.7))
    local every = self:getPixelTextWidth("00", px) + 4 * px > col and 2 or 1 -- a clear gap between hours
    -- marks of the scale: number and a dotted line
    local full_h = rows * pitch
    for value = 0, top_value, tick do
        local y = axis_y - math.floor(value * full_h / top_value + 0.5)
        local text = value == 0 and "0" or value .. suffix
        self:paintPixelText(bb, area.x + pad + label_w - self:getPixelTextWidth(text, px), y - math.floor(7 * px / 2),
            text, px)
        if value > 0 then
            for x = plot_x, plot_x + 24 * col - px, 6 * px do bb:paintRect(x, y, px, 1, black) end
        end
    end
    for hour = 0, 23 do
        local x = plot_x + hour * col
        local minutes = data.hours[hour]
        if minutes > 0 then
            local bx = x + math.floor((col - bw) / 2)
            for r = 1, math.max(1, math.floor(minutes / unit / top_value * rows + 0.5)) do
                local y = axis_y - r * pitch
                bb:paintRect(bx, y, bw, side, black)
            end
        end
        if hour % every == 0 then
            local label = string.format("%02d", hour)
            self:paintPixelText(bb, x + math.floor((col - self:getPixelTextWidth(label, px)) / 2), axis_y + line + 5 * px + math.floor(pad / 2),
                label, px)
        end
    end
    bb:paintRect(plot_x, axis_y, 24 * col, line, black)

    -- under the graph, the time read at night (left) and by day (right)
    local night_text, day_text = "NIGHT 20-05: " .. amount(night), "DAY 05-20: " .. amount(day)
    self:paintPixelText(bb, area.x + pad, legend_y, night_text, px)
    if area.w - 2 * pad - self:getPixelTextWidth(day_text, px) > self:getPixelTextWidth(night_text, px) + pad then
        right(day_text, legend_y, px)
    end
end

-- Cards shown with the banner, filling the space between it and the days panel: page, pages left in the chapter,
-- and time left of the book and of the chapter. u = side of one dot of the small letters
function PageTextInfo:getReadingCardsUnit()
    return math.max(2, math.floor(Screen:scaleBySize(3) / 2 + 0.5))
end

-- Height they need: two rows of cards and the margins
function PageTextInfo:getReadingCardsMinHeight()
    return 80 * self:getReadingCardsUnit()
end

function PageTextInfo:getReadingCardsInfo()
    local doc, toc = self.ui.document, self.ui.toc
    local page = self.view.state.page
    if not (page and doc and toc) then return end
    local total = doc:getPageCount()
    local chapter_left = toc:getChapterPagesLeft(page) or doc:getTotalPagesLeft(page)
    local book_left = doc:getTotalPagesLeft(page)
    if self.settings.pages_left_includes_current_page then
        chapter_left, book_left = chapter_left + 1, book_left + 1
    end
    local stats = self.ui.statistics
    local avg = stats and stats.settings.is_enabled and stats.avg_time
    if avg and avg ~= avg then avg = nil end -- nan
    -- "12M" or "5:20", and what the figure is
    local function timeLeft(pages)
        if not avg then return "-", "TIME LEFT" end
        local minutes = math.floor(pages * avg / 60 + 0.5)
        if minutes < 60 then return minutes .. "M", "TIME LEFT" end
        return string.format("%d:%02d", math.floor(minutes / 60), minutes % 60), "HOURS LEFT"
    end
    -- The time is worked out with the screen pages (the average is per screen page); what is shown as pages are the
    -- stable ones, when the book has them and they are in use
    local book_time, book_unit = timeLeft(book_left)
    local chapter_time, chapter_unit = timeLeft(chapter_left)
    local shown_page, shown_total, shown_left = page, total, chapter_left
    local pagemap = self.ui.pagemap
    if pagemap and pagemap:wantsPageLabels() then
        local label = pagemap:getCurrentPageLabel(true)
        local last = pagemap:getLastPageLabel(true)
        if tonumber(label) and tonumber(last) then -- the pixel letters can't write roman numbers
            shown_page, shown_total = label, last
            local index = pagemap:getPageLabelProps(label)
            local next_index, starts_new_page = toc:getNextChapterPagemapIndex(page)
            if index and next_index then
                -- in the last chapter next_index is the last label itself
                shown_left = math.max(0, next_index - index - (starts_new_page and 1 or 0))
                if self.settings.pages_left_includes_current_page then
                    shown_left = shown_left + 1
                end
            end
        end
    end
    return {
        { "PAGE", "OF " .. shown_total, tostring(shown_page) },
        { "CHAPTER", "PAGES LEFT", tostring(shown_left) },
        { "BOOK", book_unit, book_time },
        { "CHAPTER", chapter_unit, chapter_time },
    }
end

function PageTextInfo:paintReadingCards(bb, area, cards)
    local black = Blitbuffer.COLOR_BLACK
    bb:paintRect(area.x, area.y, area.w, area.h, Blitbuffer.COLOR_WHITE)
    bb = self:pixelCanvas(bb)
    local u = self:getReadingCardsUnit()
    local function frame(x, y, w, h, b)
        bb:paintRect(x, y, w, b, black)
        bb:paintRect(x, y + h - b, w, b, black)
        bb:paintRect(x, y, b, h, black)
        bb:paintRect(x + w - b, y, b, h, black)
    end
    local margin = 4 * u -- the same around the four cards and between them
    local card_w = math.floor((area.w - 3 * margin) / 2)
    local card_h = math.floor((area.h - 3 * margin) / 2)
    for i, card in ipairs(cards) do
        local x = area.x + margin + ((i - 1) % 2) * (card_w + margin)
        local y = area.y + margin + math.floor((i - 1) / 2) * (card_h + margin)
        frame(x, y, card_w, card_h, u)
        local label_y = y + math.floor((card_h - 18 * u) / 2) -- two lines of 7 dots and 4 between them
        self:paintPixelText(bb, x + 5 * u, label_y, card[1], u)
        self:paintPixelText(bb, x + 5 * u, label_y + 11 * u, card[2], u)
        local label_w = math.max(self:getPixelTextWidth(card[1], u), self:getPixelTextWidth(card[2], u))
        local big = math.max(1, math.min(3 * u, math.floor((card_h - 8 * u) / 7)))
        while big > 1 and self:getPixelTextWidth(card[3], big) > card_w - label_w - 15 * u do big = big - 1 end
        self:paintPixelText(bb, x + card_w - 5 * u - self:getPixelTextWidth(card[3], big),
            y + math.floor((card_h - 7 * big) / 2), card[3], big)
    end
end

-- Thin panel stuck to the left side, above the bottom corner: one box per day, newest on top, as the daily goal box of
-- the top bar (outline: minutes left to the goal; solid "+N": goal reached, N minutes over; angry pixel robot: nothing
-- read that day). A tap on the panel shows / hides the graph of the year on its right (see paintYearGraph); a tap
-- on the graph goes to the year before (after the oldest one, back to this year); a swipe up on it toggles between
-- the weeks and the hours of the day; a tap anywhere else or another swipe closes everything
function PageTextInfo:showReadingDaysPanel(temporary, top_limit)
    local topbar = self.view and self.view.topbar
    local goal = topbar and tonumber(topbar.daily_time_goal)
    if not (goal and topbar.paintNumberBadge) then return false end

    local m = topbar:getNumberBadgeMetrics()
    local pad = Screen:scaleBySize(3)
    local step = m.side + m.gap
    local bottom = Screen:getHeight() - Screen:scaleBySize((topbar.BOTTOM_LINE_UP or 6) + 4) - m.side
    -- with the banner, room is left under it for the cards
    local cards = temporary and self:getReadingCardsInfo()
    local room = bottom - (top_limit or 0) - (cards and self:getReadingCardsMinHeight() or 0)
    local count = math.min(15, math.floor((room - 2 * pad + m.gap) / step))
    if count < 1 then return false end

    local days, width = {}, m.side
    for i, done in ipairs(self:getLastDaysMinutes(count)) do
        local reached = done >= goal
        local text = reached and ("+" .. (done - goal)) or tostring(goal - done)
        days[i] = { text = text, solid = reached, unread = done == 0 }
        local ink = topbar:getBadgeText(m, text)
        width = math.max(width, (topbar:getNumberBadgeSize(m, ink)))
        ink.buf:free()
    end

    local height = count * step - m.gap + 2 * pad
    local area = Geom:new{ x = 0, y = bottom - height, w = width + 2 * pad, h = height }
    local everywhere = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
    local GestureRange = require("ui/gesturerange")
    -- the graph of the year takes the rest of the width, same top and bottom
    local graph_area = Geom:new{ x = area.w, y = area.y, w = Screen:getWidth() - area.w, h = area.h }
    -- read from the database only when the graph is asked for, each year once
    local years, year_data
    local year_index, cache = 1, {}
    local plugin = self
    local function loadYear()
        local year = years[year_index]
        cache[year] = cache[year] or plugin:getYearReading(goal, year)
        year_data = cache[year]
        year_data.hours = year_data.hours or plugin:getYearHours(year).hours
    end
    local panel
    panel = InputContainer:new{
        dimen = everywhere,
        ges_events = {
            TapClose = { GestureRange:new{ ges = "tap", range = everywhere } },
            SwipeClose = { GestureRange:new{ ges = "swipe", range = everywhere } },
        },
        -- UIManager:show() would switch the double tap off (see showSessionOverlay)
        disable_double_tap = self:isDoubleTapDisabled(),
    }
    local cards_area = cards and Geom:new{ x = 0, y = top_limit or 0, w = Screen:getWidth(),
        h = area.y - (top_limit or 0) }
    function panel:paintTo(bb)
        local line = math.max(1, m.t)
        if cards_area then plugin:paintReadingCards(bb, cards_area, cards) end
        if self.show_graph then
            if self.by_hour then
                plugin:paintYearHours(bb, graph_area, year_data, line)
            else
                plugin:paintYearGraph(bb, graph_area, year_data, goal, line)
            end
        end
        local screen_bb = bb
        local bb = plugin:pixelCanvas(screen_bb)
        bb:paintRect(area.x, area.y, area.w, area.h, Blitbuffer.COLOR_WHITE)
        bb:paintRect(area.x, area.y, area.w, line, Blitbuffer.COLOR_BLACK)
        bb:paintRect(area.x, area.y + area.h - line, area.w, line, Blitbuffer.COLOR_BLACK)
        bb:paintRect(area.x + area.w - line, area.y, line, area.h, Blitbuffer.COLOR_BLACK)
        for i, day in ipairs(days) do
            local center_y = area.y + pad + (i - 1) * step + math.floor(m.side / 2)
            if day.unread then
                -- an angry robot telling you off: in the middle of the place of the box
                local robot = {
                    ".....#.....",
                    ".....#.....",
                    ".#########.",
                    "##.......##",
                    "##.#...#.##",   -- frowning brows
                    "##..#.#..##",
                    "##.##.##.##",   -- eyes
                    "##.......##",
                    ".#..###..#.",   -- mouth turned down
                    ".#.#...#.#.",
                    ".#########.",
                }
                -- as tall and wide as the box (the edges of the cells are rounded, so it fills it at any screen size)
                local size = m.side
                local x0 = area.x + pad + math.floor((width - size) / 2)
                local y0 = center_y - math.floor(size / 2)
                local function edge(i) return math.floor(i * size / 11 + 0.5) end
                for row, bits in ipairs(robot) do
                    for col = 1, #bits do
                        if bits:sub(col, col) == "#" then
                            bb:paintRect(x0 + edge(col - 1), y0 + edge(row - 1), edge(col) - edge(col - 1),
                                edge(row) - edge(row - 1), Blitbuffer.COLOR_BLACK)
                        end
                    end
                end
            else
                -- all the boxes as wide as the widest, so that two and three figures line up
                local ink = topbar:getBadgeText(m, day.text)
                local _w, h = topbar:getNumberBadgeSize(m, ink)
                topbar:paintBadgeShape(screen_bb, area.x + pad, center_y - math.floor(h / 2), width, h, 0, m.t, nil,
                    ink, day.solid)
                ink.buf:free()
            end
        end
    end
    function panel:onTapClose(_arg, ges)
        local pos = ges and ges.pos
        if pos and pos.x >= area.x and pos.x < area.x + area.w and pos.y >= area.y and pos.y < area.y + area.h then
            if self.show_graph then
                self.show_graph = false
                UIManager:setDirty("all", "ui", graph_area) -- the page under it is painted again
            else
                years = years or plugin:getReadingYears()
                loadYear()
                self.show_graph = true
                UIManager:setDirty(self, "ui", graph_area)
            end
            return true
        end
        if self.show_graph and pos and pos.x >= graph_area.x and pos.y >= graph_area.y
                and pos.y < graph_area.y + graph_area.h then
            if #years > 1 then
                year_index = year_index % #years + 1
                loadYear()
                UIManager:setDirty(self, "ui", graph_area)
            end
            return true
        end
        UIManager:close(self)
        return true
    end
    -- On the graph: a swipe to the right goes to the year before, to the left to the year after (around at the
    -- ends, like the tap). Any other swipe closes
    function panel:onSwipeClose(_arg, ges)
        local pos, dir = ges and ges.pos, ges and ges.direction
        if self.show_graph and pos and pos.x >= graph_area.x and pos.y >= graph_area.y
                and pos.y < graph_area.y + graph_area.h
                and (dir == "east" or dir == "west" or dir == "north") then
            if dir == "north" then
                self.by_hour = not self.by_hour
                UIManager:setDirty(self, "ui", graph_area)
            elseif #years > 1 then
                year_index = (year_index - 1 + (dir == "east" and 1 or -1)) % #years + 1
                loadYear()
                UIManager:setDirty(self, "ui", graph_area)
            end
            return true
        end
        UIManager:close(self)
        return true
    end
    function panel:onCloseWidget()
        local closed = area
        if self.show_graph then
            closed = Geom:new{ x = 0, y = area.y, w = Screen:getWidth(), h = area.h }
        end
        if cards_area then
            closed = Geom:new{ x = 0, y = cards_area.y, w = Screen:getWidth(), h = bottom - cards_area.y }
        end
        UIManager:setDirty(nil, "ui", closed)
    end
    local shown = area
    -- menu "Open the year graph with the days panel", on by default
    if temporary or self.settings:nilOrTrue("year_graph_always") then
        years = plugin:getReadingYears()
        loadYear()
        panel.show_graph = true
        shown = Geom:new{ x = 0, y = area.y, w = Screen:getWidth(), h = area.h } -- panel and graph
    end
    if temporary then
        -- Like SessionBanner, let gestures reach the reader underneath.
        panel.ges_events = {}
        function panel:onTapClose() return false end
        function panel:onSwipeClose() return false end
        self.session_banner_days_panel = panel
        if cards_area then
            shown = Geom:new{ x = 0, y = cards_area.y, w = Screen:getWidth(), h = bottom - cards_area.y }
        end
    end
    UIManager:show(panel, "ui", shown)
    return true
end

-- Calendar version of the days panel: the last 4 weeks (Monday to Sunday) with the same boxes as the days panel, and
-- under them the graph of the year. Tap on the calendar: graph on / off. On the graph: tap = year before, swipe
-- right / left = year before / after, swipe up = weeks / hours. Swipe right / left on the calendar = 4 weeks
-- before / after. A tap or any other swipe closes it
function PageTextInfo:showReadingCalendarPanel()
    local topbar = self.view and self.view.topbar
    local goal = topbar and tonumber(topbar.daily_time_goal)
    if not goal then return false end

    local screen_w, screen_h = Screen:getWidth(), Screen:getHeight()
    local s = math.min(screen_w / 1072, screen_h / 1448) -- designed on a 1072 x 1448 screen
    local function S(v) return math.floor(v * s + 0.5) end
    local function P(n) return math.max(1, math.floor(n * s + 0.5)) end -- side of one dot of a letter

    local offset = (os.date("*t").wday + 5) % 7 -- Monday = 0
    local plugin = self
    -- page 0 = the 4 weeks ending with this one, 1 = the 4 weeks before them, and so on
    local page, days, total, met, count, title = 0
    local function loadDays()
        count = page == 0 and 22 + offset or 28
        local back = 21 + offset + 28 * page -- days from the first box to today
        local last = plugin:getLastDaysMinutes(back + 1) -- today first
        local t = os.date("*t")
        local function date(i)
            return os.date("*t", os.time{ year = t.year, month = t.month, day = t.day - back + i - 1, hour = 12 })
        end
        days, total, met = {}, 0, 0
        for i = 1, count do
            local minutes = last[back - i + 2] or 0
            days[i] = { minutes = minutes, day = date(i).day }
            total = total + minutes
            if minutes >= goal then met = met + 1 end
        end
        if page == 0 then
            title = "LAST 4 WEEKS"
        else
            local from, to = date(1), date(28)
            title = string.format("%d/%d - %d/%d", from.day, from.month, to.day, to.month)
            if to.year ~= t.year then title = title .. "/" .. to.year % 100 end
        end
    end
    loadDays()

    local cal_h, graph_h = S(514), S(494)
    local full = Geom:new{ x = 0, y = screen_h - cal_h - graph_h, w = screen_w, h = cal_h + graph_h }
    local everywhere = Geom:new{ x = 0, y = 0, w = screen_w, h = screen_h }
    local GestureRange = require("ui/gesturerange")
    local years, year_data
    local year_index, cache = 1, {}
    local function loadYear()
        local year = years[year_index]
        cache[year] = cache[year] or plugin:getYearReading(goal, year)
        year_data = cache[year]
        year_data.hours = year_data.hours or plugin:getYearHours(year).hours
    end

    local panel = InputContainer:new{
        dimen = everywhere,
        ges_events = {
            TapClose = { GestureRange:new{ ges = "tap", range = everywhere } },
            SwipeClose = { GestureRange:new{ ges = "swipe", range = everywhere } },
        },
        disable_double_tap = self:isDoubleTapDisabled(),
    }
    local function top()
        return panel.show_graph and full.y or screen_h - cal_h
    end

    function panel:paintTo(screen_bb)
        local bb = plugin:pixelCanvas(screen_bb)
        local black, white = Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_WHITE
        local y_top = top()
        local function write(x, y, text, px, color)
            plugin:paintPixelText(bb, x, y, text, px, color)
        end
        local function width(text, px) return plugin:getPixelTextWidth(text, px) end
        local function box(x, y, w, h, b)
            bb:paintRect(x, y, w, b, black)
            bb:paintRect(x, y + h - b, w, b, black)
            bb:paintRect(x, y, b, h, black)
            bb:paintRect(x + w - b, y, b, h, black)
        end
        local function amount(minutes)
            return string.format("%dH%02d", math.floor(minutes / 60), minutes % 60)
        end

        bb:paintRect(0, y_top, screen_w, cal_h, white)
        bb:paintRect(0, y_top, screen_w, P(4), black)

        local margin = S(22)
        write(margin, y_top + S(24), title, P(6))
        local balance = total - goal * count
        local text = (balance >= 0 and "+" or "-") .. amount(math.abs(balance))
        write(screen_w - margin - width(text, P(6)), y_top + S(24), text, P(6))
        write(margin, y_top + S(80), "GOAL " .. goal .. "M", P(3))
        text = string.format("%d/%d DAYS DONE", met, count)
        write(screen_w - margin - width(text, P(3)), y_top + S(80), text, P(3))

        local col_w, row_h = math.floor((screen_w - 2 * S(24)) / 8), S(86)
        local left = math.floor((screen_w - 8 * col_w) / 2)
        local y0 = y_top + S(116)
        for c = 1, 7 do
            local name = ("MTWTFSS"):sub(c, c)
            write(left + (c - 1) * col_w + math.floor((col_w - width(name, P(4))) / 2), y0, name, P(4))
        end
        write(left + 7 * col_w + math.floor((col_w - width("WEEK", P(3))) / 2), y0 + S(4), "WEEK", P(3))
        y0 = y0 + S(40)

        local robot = {
            ".....#.....", ".....#.....", ".#########.", "##.......##", "##.#...#.##", "##..#.#..##",
            "##.##.##.##", "##.......##", ".#..###..#.", ".#.#...#.#.", ".#########.",
        }
        local week_total = { 0, 0, 0, 0 }
        for i = 1, 28 do
            local week = math.floor((i - 1) / 7) + 1
            local x = left + ((i - 1) % 7) * col_w + S(5)
            local y = y0 + (week - 1) * row_h + S(5)
            local w, h = col_w - S(10), row_h - S(10)
            local day = days[i]
            if not day then
                -- still to come in this week: dotted box
                for dx = 0, w - P(3), P(3) * 3 do
                    bb:paintRect(x + dx, y, P(3), P(2), black)
                    bb:paintRect(x + dx, y + h - P(2), P(3), P(2), black)
                end
                for dy = 0, h - P(3), P(3) * 3 do
                    bb:paintRect(x, y + dy, P(2), P(3), black)
                    bb:paintRect(x + w - P(2), y + dy, P(2), P(3), black)
                end
            else
                week_total[week] = week_total[week] + day.minutes
                local reached = day.minutes >= goal
                local ink = reached and white or black
                if reached then bb:paintRect(x, y, w, h, black) else box(x, y, w, h, P(3)) end
                write(x + S(8), y + S(8), tostring(day.day), P(2), ink)
                if day.minutes == 0 then
                    local size = S(55)
                    local x0 = x + math.floor((w - size) / 2) + S(8)
                    local ry = y + math.floor((h - size) / 2) + S(4)
                    local function edge(n) return math.floor(n * size / 11 + 0.5) end
                    for row, bits in ipairs(robot) do
                        for col = 1, #bits do
                            if bits:sub(col, col) == "#" then
                                bb:paintRect(x0 + edge(col - 1), ry + edge(row - 1), edge(col) - edge(col - 1),
                                    edge(row) - edge(row - 1), black)
                            end
                        end
                    end
                else
                    local value = reached and ("+" .. (day.minutes - goal)) or tostring(goal - day.minutes)
                    local px = P(5)
                    while px > 1 and width(value, px) > w - S(6) do px = px - 1 end
                    write(x + math.floor((w - width(value, px)) / 2), y + S(31), value, px, ink)
                end
                if page == 0 and i == count then box(x - S(5), y - S(5), w + S(10), h + S(10), P(4)) end
            end
        end
        for week = 1, 4 do
            local text = amount(week_total[week])
            write(left + 7 * col_w + math.floor((col_w - width(text, P(3))) / 2), y0 + (week - 1) * row_h + S(32),
                text, P(3))
        end

        if self.show_graph then
            local area = Geom:new{ x = 0, y = y_top + cal_h, w = screen_w, h = graph_h }
            local line = P(3)
            if self.by_hour then
                plugin:paintYearHours(screen_bb, area, year_data, line)
            else
                plugin:paintYearGraph(screen_bb, area, year_data, goal, line)
            end
        end
    end

    local function onGraph(pos)
        return panel.show_graph and pos and pos.y >= full.y + cal_h
    end
    function panel:onTapClose(_arg, ges)
        local pos = ges and ges.pos
        if onGraph(pos) then
            if #years > 1 then
                year_index = year_index % #years + 1
                loadYear()
                UIManager:setDirty(self, "ui", full)
            end
            return true
        end
        if pos and pos.y >= top() then
            if not self.show_graph then
                years = years or plugin:getReadingYears()
                loadYear()
            end
            self.show_graph = not self.show_graph
            UIManager:setDirty("all", "ui", full) -- the page under it is painted again
            return true
        end
        UIManager:close(self)
        return true
    end
    function panel:onSwipeClose(_arg, ges)
        local pos, dir = ges and ges.pos, ges and ges.direction
        if onGraph(pos) and (dir == "east" or dir == "west" or dir == "north") then
            if dir == "north" then
                self.by_hour = not self.by_hour
            elseif #years > 1 then
                year_index = (year_index - 1 + (dir == "east" and 1 or -1)) % #years + 1
                loadYear()
            end
            UIManager:setDirty(self, "ui", full)
            return true
        end
        if pos and pos.y >= top() and pos.y < full.y + cal_h and (dir == "east" or dir == "west") then
            -- not further back than the oldest year with reading
            years = years or plugin:getReadingYears()
            local now = os.date("*t")
            local oldest = math.min(now.year, years[#years] or now.year)
            local new_page = math.max(0, page + (dir == "east" and 1 or -1))
            local newest = os.date("*t", os.time{ year = now.year, month = now.month,
                day = now.day - offset - 28 * new_page + 6, hour = 12 })
            if new_page ~= page and newest.year >= oldest then
                page = new_page
                loadDays()
                UIManager:setDirty(self, "ui", full)
            end
            return true
        end
        UIManager:close(self)
        return true
    end
    function panel:onCloseWidget()
        UIManager:setDirty(nil, "ui", full)
    end

    if self.settings:nilOrTrue("year_graph_always") then
        years = self:getReadingYears()
        loadYear()
        panel.show_graph = true
    end
    UIManager:show(panel, "ui", full)
    return true
end

-- Taps in the bottom corners. Left: session map (session_book_map.lua), first view: Reading History Popup Table Plus.
-- Right: split in two like the left one: right half (next to the corner) opens the top reading sessions, left half
-- turns the vertical justification on / off (toggleVerticalJustify).
function PageTextInfo:onBottomTap(side, ges)
    if not self.initialized then return false end
    if side == "left" then
        -- the corner is split in two: left half the session map, right half the reading of the last days
        local half = Screen:getWidth() * PageTextInfo.bottom_tap_zone.ratio_w / 2
        if ges and ges.pos and ges.pos.x >= half and self:showReadingCalendarPanel() then return true end
        self:onShowSessionBookMap(nil, true)
        return true
    end
    -- side == "right": the corner is split in two: right half (next to the corner) the top reading sessions, left half
    -- the vertical justification on / off
    local half_x = Screen:getWidth() * (1 - PageTextInfo.bottom_tap_zone.ratio_w / 2)
    if ges and ges.pos and ges.pos.x < half_x then
        -- return self:toggleFrontlight()
        return self:toggleVerticalJustify()
    end
    UIManager:broadcastEvent(Event:new("ShowLongestSessions"))
    return true
end


-- Vertical justification, done by crengine itself (it needs the patched libkoreader-cre)
function PageTextInfo:applyVerticalJustify()
    local doc = self.ui.document
    if not (self.ui.rolling and doc) then return end
    doc._document:setIntProperty("crengine.page.vertical.justify", G_reader_settings:isTrue("vertical_justify") and 1 or 0)
    if doc.buffer then doc.buffer:free() doc.buffer = nil end
    doc:resetCallCache()
    self.view:resetHighlightBoxesCache()
    UIManager:setDirty(self.view.dialog, "ui")
end

function PageTextInfo:toggleVerticalJustify()
    if not self.ui.rolling then return true end
    G_reader_settings:flipNilOrFalse("vertical_justify")
    self:applyVerticalJustify()
    self:showSessionOverlay({ G_reader_settings:isTrue("vertical_justify") and _("Justify on") or _("Justify off") })
    return true
end

-- Toggles the double tap detection (from vocabulary mode: double tap ON, vocabulary off). Tap above the bottom right or left corner.
function PageTextInfo:toggleDoubleTapDetection()
    if not self.initialized then return false end
    -- In vocabulary mode the double tap is already on: the tap leaves the vocabulary and keeps the double tap ON
    if self.settings:readSetting("highlight_all_words_vocabulary_builder_and_notes") then
        self.ui.disable_double_tap = false
        Device.input.disable_double_tap = false
        if self.ui.gestures then self.ui.gestures:onIgnoreHoldCorners(false) end
        self:toggleHighlightAllWordsVocabulary(false) -- highlight off and top bar refreshed
        -- UIManager:show(Notification:new{ text = _("Double tap on") })
        -- big over the page, same style and fade as the frontlight "Off" (showSessionOverlay)
        self:showSessionOverlay({ _("Double tap on") })
        return true
    end
    local disable = not self:isDoubleTapDisabled()
    self:setDoubleTapDisabled(disable)
    -- UIManager:show(Notification:new{
    --     text = disable and _("Double tap off") or _("Double tap on"),
    -- })
    -- big over the page, same style and fade as the frontlight "Off" (showSessionOverlay)
    self:showSessionOverlay({ disable and _("Double tap off") or _("Double tap on") })
    return true
end

-- Tap two zones above the bottom right corner: double tap detection on / off (what two fingers down used to do; two fingers
-- down now goes through to the gesture of KOReader, see onTwoFingerSwipe)
function PageTextInfo:onAboveBottomRightTap()
    if not self.initialized then return false end
    return self:toggleDoubleTapDetection()
end

function PageTextInfo:onOnThisDayTap()
    if not self.initialized then return false end
    return require("reading_review").showOnThisDay(self)
end

-- Tap two zones above the bottom left corner: next page (inverted page turn)
function PageTextInfo:onAboveBottomLeftTap()
    if not self.initialized then return false end
    self.ui:handleEvent(Event:new("GotoViewRel", 1))
    return true
end

-- Tap in the middle strip of the screen. What it shows is chosen in the menu (Page text info > Tap in the center
-- strip): the top reading sessions (top_reading_sessions.lua), which close by themselves like the banner, or the
-- banner with clock, time read today, session time and wpm.
PageTextInfo.center_tap_default_seconds = 5  -- time the reading sessions stay on screen

function PageTextInfo:getCenterTapAction()
    return self.settings:readSetting("center_tap_action") or "sessions"
end

-- Seconds before the reading sessions close by themselves; 0 = only with a tap; "banner" = as long as the banner
function PageTextInfo:getCenterTapSeconds()
    local value = self.settings:readSetting("center_tap_seconds") or PageTextInfo.center_tap_default_seconds
    if value == "banner" then
        local fade_colors = self:getOverlayFadeColors(self:getOverlayColor())
        return self:getOverlayHold() + #fade_colors * PageTextInfo.session_overlay_cfg.fade_interval
    end
    return tonumber(value) or PageTextInfo.center_tap_default_seconds
end

function PageTextInfo:showSessionsForAWhile()
    self:closeSessionOverlay()
    self:closeSessionBanner()
    self:onShowLongestSessions()
    local window = UIManager:getTopmostVisibleWidget()
    if not window or window.name ~= "show_longest_sessions_window" then return end
    local seconds = self:getCenterTapSeconds()
    if seconds <= 0 then return end
    UIManager:scheduleIn(seconds, function()
        -- only if it is still the window on top: after a swipe to another view, a hold or a tap it is left alone
        if UIManager:getTopmostVisibleWidget() == window then window:onClose() end
    end)
end

function PageTextInfo:onCenterTap()
    if not self.initialized then return false end
    if self:getCenterTapAction() == "sessions" and self.onShowLongestSessions then
        self:showSessionsForAWhile()
    else
        self:showSessionBanner()
    end
    return true
end

-- Menu entry "Tap in the center strip"
function PageTextInfo:getCenterTapMenuItem()
    local function choice(text, key, value, current, separator)
        return {
            text = text,
            radio = true,
            separator = separator,
            checked_func = function() return current() == value end,
            callback = function()
                self.settings:saveSetting(key, value)
                self.settings:flush()
            end,
        }
    end
    local function action() return self:getCenterTapAction() end
    local function duration()
        return self.settings:readSetting("center_tap_seconds") or PageTextInfo.center_tap_default_seconds
    end
    return {
        text = _("Tap in the center strip"),
        sub_item_table = {
            choice(_("Top reading sessions"), "center_tap_action", "sessions", action),
            choice(_("Banner: clock, today, session, wpm"), "center_tap_action", "banner", action, true),
            {
                text = _("Reading sessions close after"),
                enabled_func = function() return action() == "sessions" end,
                sub_item_table = {
                    choice(_("Same time as the banner"), "center_tap_seconds", "banner", duration),
                    choice(_("1 seconds"), "center_tap_seconds", 1, duration),
                    choice(_("2 seconds"), "center_tap_seconds", 2, duration),
                    choice(_("5 seconds"), "center_tap_seconds", 5, duration),
                    choice(_("Only with a tap"), "center_tap_seconds", 0, duration),
                },
            },
        },
    }
end

-- The topbar only reads footer_visible in its init (my readerfooter told it directly), so when the
-- status bar is shown/hidden, keep its status_bar in sync and refresh its texts.
function PageTextInfo:syncTopBarWithFooter()
    local topbar = self.view and self.view.topbar
    if not topbar or topbar.status_bar == self.view.footer_visible then return end
    topbar.status_bar = self.view.footer_visible
    local ok, err = pcall(topbar.toggleBar, topbar)
    if not ok then logger.warn("PageTextInfo: topbar:toggleBar failed:", err) end
end

-- Toggles done by KOReader itself (status bar cycle actions, tap on the footer...): the stock
-- ReaderFooter sends this when the visibility changes. Not consumed: ReaderView also needs it.
function PageTextInfo:onReaderFooterVisibilityChange()
    self:syncTopBarWithFooter()
    UIManager:setDirty(self.view.dialog, "ui")
end

-- "Toggle status bar on/off" (registered above) was handled by my readerfooter. With the stock
-- one, do it here (same as the gesture without bookends). If the footer has its own handler, leave it to it.
function PageTextInfo:onToggleStatusBarOnOff()
    local footer = self.view and self.view.footer
    if not footer or footer.onToggleStatusBarOnOff then return end
    return self:toggleStockStatusBar()
end

-- Double tap in the bottom corners. Left: ruled lines on / off. Right: background (the configured picture) on / off.
-- Each one toggles only its own thing: bookends, the topbar and the other custombg part are left as they are.
function PageTextInfo:onBottomDoubleTap(side, ges)
    if not self.initialized then return false end
    if self.view.footer_visible then return false end
    local custombg = self.ui and self.ui.custombg
    if not custombg then return false end
    if side == "left" then
        local on = custombg.fs_enabled and true or false
        if custombg.setLinesEnabled then
            custombg:setLinesEnabled(not on)
        else
            custombg.fs_enabled = not on
            custombg:saveDocSetting("fs_lines_enabled", not on)
        end
    else
        local on = custombg:isPictureOn()
        -- applyBackground() repaints by itself; mute it so there is one repaint (the one below)
        local own_repaint = rawget(custombg, "toggleRepaint")
        custombg.toggleRepaint = function() end
        local ok, err = pcall(custombg.setPictureEnabled, custombg, not on)
        custombg.toggleRepaint = own_repaint
        if not ok then error(err, 0) end
    end
    if custombg.toggleRepaint then
        custombg:toggleRepaint(self.view.dialog)
    else
        UIManager:setDirty(self.view.dialog, "ui")
    end
    return true
end

-- True only when custombg says its picture is switched off (isPictureOn() == false). Switched off,
-- getCurrentDocBg() and getBottomMode() may still return the chosen background / mode, so they alone
-- do not tell whether a picture is showing. Without isPictureOn (older custombg): false.
function PageTextInfo:isCustomBgPictureOff(custombg)
    custombg = custombg or (self.ui and self.ui.custombg)
    if not (custombg and custombg.isPictureOn) then return false end
    local ok, on = pcall(custombg.isPictureOn, custombg)
    return ok and on == false
end

-- Cycles the custombg picture on each tap in the bottom center:
--   off -> image (background) -> book title (cover text) -> bookshelf hero -> cover frame -> off ...
-- "cover frame" is drawn by this plugin (paintCoverFrame), with the custombg picture switched off.
-- A type that cannot be made for this book (no cover, no hero, no images) is skipped.
-- The settings of the background are not a step of the cycle: hold in the bottom center opens them (onBottomCenterHold).
-- If the picture is changed in another way (menu, double tap), the cycle goes on from what is showing.
function PageTextInfo:cycleCustomBgPicture()
    local custombg = self.ui and self.ui.custombg
    if not (custombg and custombg.setBottomMode and custombg.applyBackground) then return false end
    local mode = custombg:getBottomMode()                    -- "cover" / "hero" / nil
    local current = mode or (custombg:getCurrentDocBg() and "image") or nil
    local picture_off = self:isCustomBgPictureOff(custombg)
    if picture_off then current = nil end
    if picture_off and self.settings:isTrue("cover_frame") then current = "frame" end
    self.settings:saveSetting("cover_frame", false) -- set again below if the frame is the next step

    -- applyBackground / setBottomMode repaint by themselves; mute it so there is one repaint at the end
    local own_repaint = rawget(custombg, "toggleRepaint")
    custombg.toggleRepaint = function() end

    local function showImage()
        if custombg:getGlobalDefaultBg() then
            custombg:applyBackground(nil)
        else
            local names = {}
            for name in pairs(custombg:getCurrentImageCache()) do names[#names + 1] = name end
            custombg:applyBackground(#names > 0 and names[math.random(#names)] or nil)
        end
        return custombg:getCurrentDocBg() ~= nil and custombg:getBottomMode() == nil
    end
    local function showBottom(m)
        custombg:setBottomMode(m)
        return custombg:getBottomMode() == m
    end
    local function showFrame()
        if not self:canShowCoverFrame() then return false end
        custombg:setPictureEnabled(false)
        self.settings:saveSetting("cover_frame", true)
        return true
    end
    local function turnOn()
        -- no setPictureEnabled(true) first: it rebuilt the last hero only for the image to replace it right after
        if not showImage() and not showBottom("cover") and not showBottom("hero") then showFrame() end
    end
    local function turnOff()
        -- older custombg without setPictureEnabled: back to the image
        if custombg.setPictureEnabled then
            custombg:setPictureEnabled(false)
        else
            turnOn()
        end
    end

    local ok, err = pcall(function()
        if not current then
            turnOn()                                          -- off -> image
        elseif current == "image" then
            if not showBottom("cover") and not showBottom("hero") and not showFrame() then turnOff() end
        elseif current == "cover" then
            if not showBottom("hero") and not showFrame() then turnOff() end
        elseif current == "hero" then
            if not showFrame() then turnOff() end
        else -- "frame"
            turnOff()
        end
    end)
    custombg.toggleRepaint = own_repaint
    self._bg_cycle_stage = nil
    require("ui/uimanager"):nextTick(function() self.settings:flush() end) -- the disk write, after the switch
    if not ok then error(err, 0) end

    if custombg.toggleRepaint then
        custombg:toggleRepaint(self.view.dialog)
    else
        UIManager:setDirty(self.view.dialog, "ui")
    end
    self:syncCoverFrameRefresh()
    return true
end

-- Runs fn() timing the listed methods while it runs (only on these instances, put back after). Returns the result of
-- fn and a text with the steps of 2 ms or more. The times of nested steps are inside each other
local function timeSteps(targets, fn)
    local time = require("ui/time")
    local spent, order, undo = {}, {}, {}
    for _i, t in ipairs(targets) do
        local obj, name = t[1], t[2]
        local orig = obj and obj[name]
        if orig then
            local own = rawget(obj, name)
            undo[#undo + 1] = function() rawset(obj, name, own) end
            rawset(obj, name, function(...)
                local t0 = time.now()
                local a, b = orig(...)
                if not spent[name] then order[#order + 1] = name end
                spent[name] = (spent[name] or 0) + time.to_ms(time.since(t0))
                return a, b
            end)
        end
    end
    local ok, res = pcall(fn)
    for _i, u in ipairs(undo) do u() end
    if not ok then error(res, 0) end
    local parts = {}
    for _i, name in ipairs(order) do
        if spent[name] >= 2 then parts[#parts + 1] = string.format("%s %d", name, spent[name]) end
    end
    return res, table.concat(parts, ", ")
end

-- Total cost of loading each background of the cycle (image, cover text, hero, cover frame, off)
local cycleCustomBgPictureUntimed = PageTextInfo.cycleCustomBgPicture
function PageTextInfo:cycleCustomBgPicture()
    local t0 = require("ui/time").now()
    local cb = self.ui and self.ui.custombg
    local done, steps = timeSteps({
        { cb, "applyBackground" }, { cb, "setBottomMode" }, { cb, "setPictureEnabled" }, { cb, "refreshBottomImage" },
        { cb, "_clearBottomMode" }, { cb, "getCurrentDocBg" }, { cb, "getCurrentImageCache" }, { cb, "setLastUsed" },
        { cb, "markImageSeen" }, { self, "buildBottomHero" }, { self, "canShowCoverFrame" },
        { self, "getCoverFrameImage" }, { self, "syncCoverFrameRefresh" },
    }, function() return cycleCustomBgPictureUntimed(self) end)
    local ms = require("ui/time").to_ms(require("ui/time").since(t0))
    local custombg = self.ui and self.ui.custombg
    if done and custombg then
        local name = self.settings:isTrue("cover_frame") and "cover frame"
            or (custombg.getBottomMode and custombg:getBottomMode())
            or (custombg.getCurrentDocBg and custombg:getCurrentDocBg()) or "off"
        timeLog("switch to " .. tostring(name), string.format("%d ms", ms))
        if steps ~= "" then timeLog("switch steps (ms)", steps) end
    end
    return done
end

-- ===== Cover frame: the cover of the book as background, cut out as a frame around the text =====
-- The cover is stretched to the whole screen (so its real edges are the ones shown) and only the part that falls on
-- the page margins is painted, so the text is never covered: wider margins = wider frame. Painted only with the top
-- bar "hidden", together with the page (see installCoverFramePaint).
PageTextInfo.cover_frame_gap = 3 -- white space between the frame and the text (dp)

-- Same test as custombg for its pictures: a gray screen, or a color one with "Color rendering" off.
-- false when it cannot be known
local function isGrayscaleScreen()
    local ok, color = pcall(function()
        if type(Screen.isColorEnabled) == "function" then return Screen:isColorEnabled() end
        if type(Screen.isColorScreen) == "function" then return Screen:isColorScreen() end
        if type(Device.hasColorScreen) == "function" then return Device:hasColorScreen() end
    end)
    return ok and color == false
end

-- The cover already stretched to the screen size (in gray on a black and white screen), or nil.
-- Kept until the book, the screen size, the color rendering or the contrast changes
function PageTextInfo:getCoverFrameImage()
    local doc = self.ui and self.ui.document
    if not doc then return nil end
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    local gray = isGrayscaleScreen()
    local custombg = self.ui.custombg
    local contrast = custombg and custombg.getContrast and custombg:getContrast() or 0
    local key = tostring(doc.file) .. "|" .. sw .. "x" .. sh .. (gray and "|gray" or "") .. "|" .. contrast
    local c = self._cover_frame
    if c and c.key == key then return c.bb and c or nil end
    self:freeCoverFrame()
    local t0 = require("ui/time").now()
    c = { key = key }
    self._cover_frame = c
    local ok, err = pcall(function()
        local cover = require("apps/filemanager/filemanagerbookinfo"):getCoverImage(doc)
        if not cover then return end
        c.bb = require("ui/renderimage"):scaleBlitBuffer(cover, sw, sh, true)
        if gray and c.bb then
            local g = Blitbuffer.new(sw, sh, Blitbuffer.TYPE_BB8)
            g:fill(Blitbuffer.COLOR_WHITE) -- transparent parts of the cover stay white
            g:blitFrom(c.bb, 0, 0, 0, 0, sw, sh)
            c.bb:free()
            c.bb = g
        end
        -- "Picture contrast" of the custombg menu, like the other pictures
        if contrast ~= 0 and c.bb then custombg:adjustContrast(c.bb) end
    end)
    if not ok then logger.warn("pagetextinfo: cover frame image failed:", err) end
    timeLog("cover frame image", string.format("%d ms", require("ui/time").to_ms(require("ui/time").since(t0))))
    return c.bb and c or nil
end

function PageTextInfo:freeCoverFrame()
    local c = self._cover_frame
    if c and c.bb then c.bb:free() end
    self._cover_frame = nil
end

-- Only reflowable books (they have page margins) with a cover
function PageTextInfo:canShowCoverFrame()
    if not (self.ui and self.ui.rolling) then return false end
    local custombg = self.ui.custombg
    if custombg and not (custombg.isPictureOn and custombg.setPictureEnabled) then return false end
    return self:getCoverFrameImage() ~= nil
end

PageTextInfo.cover_frame_halo = 2 -- white outline around the light / margins symbols (dp)

-- White outline that follows the shape of the top bar indicator (any style), so it can be read on the cover without
-- a white box. The indicator is drawn off screen and every dark pixel of it becomes a small white square; the
-- indicator itself is painted on top afterwards, as always
function PageTextInfo:paintIndicatorHalo(topbar, bb, x, y)
    if not (topbar.paintLightAndMarginIndicator and topbar.getIndicatorWidth) then return end
    local tmp
    local ok, err = pcall(function()
        local left = Device:isAndroid() and topbar.INDICATOR_LEFT_ANDROID or topbar.INDICATOR_LEFT
        local w = math.ceil(Screen:scaleBySize(left or 6) + topbar:getIndicatorWidth() + Screen:scaleBySize(8))
        local h = math.ceil(Screen:scaleBySize(50))
        tmp = Blitbuffer.new(w, h, Blitbuffer.TYPE_BB8)
        tmp:fill(Blitbuffer.COLOR_WHITE)
        topbar:paintLightAndMarginIndicator(tmp, 0, 0)
        local r = math.max(1, math.floor(Screen:scaleBySize(self.cover_frame_halo)))
        for j = 0, h - 1 do
            for i = 0, w - 1 do
                if tmp:getPixel(i, j):getColor8().a < 0xC0 then
                    bb:paintRect(x + i - r, y + j - r, 2 * r + 1, 2 * r + 1, Blitbuffer.COLOR_WHITE)
                end
            end
        end
    end)
    if tmp then tmp:free() end
    if not ok then logger.warn("pagetextinfo: indicator outline failed:", err) end
end

function PageTextInfo:isCoverFrameShowing()
    local ui = self.ui
    if not (ui and ui.document and ui.rolling and self.settings:isTrue("cover_frame")) then return false end
    if ui.bookends and ui.bookends.enabled then return false end
    if ui.custombg and not self:isCustomBgPictureOff(ui.custombg) then return false end
    return self:getTopBarMode() == "hidden"
end

-- Same refresh as with a custombg background: while the frame is showing, custombg also turns the page turn refresh
-- into a non flashing one (its "No-flash page turns" option; the periodic full refresh is kept). Without this the
-- cover flickered on every page, as custombg only does it for its own pictures. Wrapped on this custombg instance only
function PageTextInfo:syncCoverFrameRefresh()
    local custombg = self.ui and self.ui.custombg
    if not (custombg and custombg._wantsNoFlash and custombg._syncNoFlash and custombg.isNoFlashEnabled) then return end
    if not rawget(custombg, "_pti_cover_noflash") then
        custombg._pti_cover_noflash = true
        local orig = custombg._wantsNoFlash
        local pti = self
        custombg._wantsNoFlash = function(cb, ...)
            if orig(cb, ...) then return true end
            return cb:isNoFlashEnabled() and pti:isCoverFrameShowing()
        end
    end
    local ok, err = pcall(custombg._syncNoFlash, custombg)
    if not ok then logger.warn("pagetextinfo: cover frame refresh setup failed:", err) end
end

-- The cover card (east swipe, sleep screen) leaves the page visible through the empty middle of its frame; the dogear and
-- the marks of the corner (and the white halo around them) belong to that page and showed next to the card. While the
-- widget of the card is on screen they are not painted. The widget is looked for in the stack of UIManager, so nothing has
-- to be undone when it closes (any way of closing it)
function PageTextInfo:isCardShowing()
    local w = self._card_widget
    if not w then return false end
    for _i, entry in ipairs(UIManager._window_stack or {}) do
        if entry.widget == w then return true end
    end
    self._card_widget = nil
    return false
end

-- widget: the popup / sleep screen widget that shows the card. The page is painted again (without the marks)
function PageTextInfo:setCardWidget(widget)
    self._card_widget = widget
    if self.ui then pcall(UIManager.setDirty, UIManager, self.ui) end
end

-- The frame is painted as part of the page, like a background: right after the text of the page is drawn and before
-- everything else (highlights, dogear, footer, top bar marks). Wrapped on this ReaderView instance only
function PageTextInfo:installCoverFramePaint()
    local view = self.view
    if not view or rawget(view, "_pti_cover_frame") then return end
    view._pti_cover_frame = true
    local pti = self
    for __, name in ipairs({ "drawPageView", "drawScrollView" }) do
        local orig = view[name]
        if orig then
            view[name] = function(v, bb, x, y, ...)
                orig(v, bb, x, y, ...)
                pti._cover_framed = false
                if pti:getTopBarMode() ~= "hidden" then return end
                local ok, framed = pcall(pti.paintCoverFrame, pti, bb, x, y)
                if ok then
                    pti._cover_framed = framed
                else
                    logger.warn("pagetextinfo: cover frame failed:", framed)
                end
            end
        end
    end
    -- Devices with hardware dithering (Kobo): the dithering is a hint of the refresh, and ReaderView only asks for it
    -- when the page has images. Ask for it while the cover frame is painted (it is set at the end of paintTo)
    local orig_paintTo = view.paintTo
    if orig_paintTo then
        view.paintTo = function(v, ...)
            -- the dogear is not painted while the cover card is on screen (see isCardShowing)
            local hide_dogear = v.dogear_visible and pti:isCardShowing()
            if hide_dogear then v.dogear_visible = false end
            -- protected: the dogear is shown again even if the painting fails half way (the error goes on as it was)
            local paint_ok, paint_err = pcall(orig_paintTo, v, ...)
            if hide_dogear then v.dogear_visible = true end
            if not paint_ok then error(paint_err, 0) end
            if pti._cover_framed and Screen.hw_dithering and v.dialog then
                v.dialog.dithered = true
                ditherLog("reader cover frame (hint)", hintPath())
            end
        end
    end
end

-- Returns true if something was painted
function PageTextInfo:paintCoverFrame(bb, x, y)
    if not (self.ui and self.ui.rolling and self.settings:isTrue("cover_frame")) then return false end
    local custombg = self.ui.custombg
    if custombg and not self:isCustomBgPictureOff(custombg) then
        -- the custombg picture was switched on in another way (menu, gesture): it replaces the frame
        self.settings:saveSetting("cover_frame", false)
        return false
    end
    if self.ui.bookends and self.ui.bookends.enabled then return false end
    local conf = self.ui.document.configurable
    if not (conf and conf.h_page_margins) then return false end
    local img = self:getCoverFrameImage()
    if not img then return false end

    local sw, sh = Screen:getWidth(), Screen:getHeight()
    local gap = Screen:scaleBySize(self.cover_frame_gap)
    local function thick(margin) return math.max(0, math.floor(Screen:scaleBySize(margin or 0) - gap)) end
    local left, right = thick(conf.h_page_margins[1]), thick(conf.h_page_margins[2])
    local top, bottom = thick(conf.t_page_margin), thick(conf.b_page_margin)
    -- scroll mode: the text goes up to the top and bottom edges, only the sides are free
    if self.view.view_mode == "scroll" then top, bottom = 0, 0 end
    local footer_h = (self.view.footer_visible and self.view.footer:getHeight()) or 0
    local end_y = sh - footer_h

    local function piece(px, py, w, h)
        if w <= 0 or h <= 0 then return end
        -- Night mode: nothing to do, the screen shows its negative, like the text and the custombg pictures
        -- Devices with software dithering (Kindle PW12): the cover is a gray picture, drawn with the same dithering as
        -- the images of the book (a plain blit leaves it flat)
        if Screen.sw_dithering and bb.ditherblitFrom then
            ditherLog("reader cover frame", "software: ditherblitFrom")
            bb:ditherblitFrom(img.bb, x + px, y + py, px, py, w, h)
        else
            ditherLog("reader cover frame", Screen.hw_dithering and "no dithering in the code (hardware hint decides)" or "none: plain blit")
            bb:blitFrom(img.bb, x + px, y + py, px, py, w, h)
        end
    end
    piece(0, 0, sw, top)
    piece(0, end_y - bottom, sw, bottom)
    piece(0, top, left, end_y - bottom - top)
    piece(sw - right, top, right, end_y - bottom - top)
    return true
end

-- Tap in the bottom center (the zone bookends uses for its "tap on the bottom bar" action):
--   bookends on                 -> next bookends preset
--   top bar "hidden" (or none)  -> custombg picture:
--                                  off -> image -> book title (cover text) -> hero -> cover frame -> off ...
--   top bar "on" or "minimal"   -> nothing
-- The tap is always consumed, so bookends does not act on its own.
function PageTextInfo:onBottomCenterTap(ges)
    if not self.initialized then return false end
    local bookends = self.ui and self.ui.bookends
    if bookends and bookends.enabled then
        if bookends.onCycleBookendsPreset then bookends:onCycleBookendsPreset() end
        return true
    end
    local topbar = self.view and self.view.topbar
    if topbar and self:getTopBarMode() ~= "hidden" then return true end
    if self.ui and self.ui.custombg then
        self:cycleCustomBgPicture()
    elseif self:canShowCoverFrame() then
        -- no custombg plugin: the tap just switches the cover frame on / off
        self.settings:saveSetting("cover_frame", not self.settings:isTrue("cover_frame"))
        self.settings:flush()
        UIManager:setDirty(self.view.dialog, "ui")
    end
    return true
end

-- Hold in the bottom center: while a background image is showing (not the hero nor the cover text), it opens the
-- settings of that background (Custom reading background). In any other case it does nothing (returns false), so the
-- holds of KOReader work as always. Same conditions as the tap: no bookends, top bar "hidden".
function PageTextInfo:onBottomCenterHold(ges)
    if not self.initialized then return false end
    local custombg = self.ui and self.ui.custombg
    if not (custombg and custombg.getBottomMode and custombg.getCurrentDocBg) then return false end
    local bookends = self.ui and self.ui.bookends
    if bookends and bookends.enabled then return false end
    local topbar = self.view and self.view.topbar
    if topbar and self:getTopBarMode() ~= "hidden" then return false end
    if custombg:getBottomMode() ~= nil or custombg:getCurrentDocBg() == nil then return false end
    if self:isCustomBgPictureOff(custombg) then return false end
    self:showCustomBgSubMenu("background")
    return true
end

-- Bookends registers its own bottom center tap zone ("bookends_footer_tap") that toggles / cycles by itself.
-- The override in initGesListener should already put our zone first, but to be sure, the handler of the
-- bookends zone is replaced by ours, so that tap always goes through onBottomCenterTap.
-- (_ordered_touch_zones keeps the same zone tables as _zones, so changing the handler here is enough.)
function PageTextInfo:takeOverBookendsFooterTap()
    local zones = self.ui and self.ui._zones
    local zone = zones and zones["bookends_footer_tap"]
    if zone and not zone._pagetextinfo then
        zone.handler = function(ges) return self:onBottomCenterTap(ges) end
        zone._pagetextinfo = true
    end
end

-- Top bar display modes, cycled with the one-finger swipe north (when bookends is off):
--   "on"      -> full top bar                      (topbar.is_enabled = true)
--   "minimal" -> top bar disabled as before: page number bottom center + time left
--   "hidden"  -> top bar disabled and nothing of it painted
-- The hidden state is kept in this plugin's settings ("topbar_hidden"), so it survives restarts.
function PageTextInfo:getTopBarMode()
    local topbar = self.view and self.view.topbar
    if topbar and topbar.is_enabled then return "on" end
    if self.settings:isTrue("topbar_hidden") then return "hidden" end
    return "minimal"
end

-- With the top bar disabled, ReaderView paints it with TopBar:paintToDisabled (page number bottom center,
-- daily time left bottom left, chapter pages left and the corner mark). In the hidden mode that function
-- paints only the corner mark (vocabulary highlight / double tap off). Wrapped on this topbar instance only, so topbar.lua is not changed.
function PageTextInfo:installTopBarHiddenPaint()
    self:installCoverFramePaint()
    self:syncCoverFrameRefresh()
    local topbar = self.view and self.view.topbar
    if not topbar or topbar._pagetextinfo_hidden_paint then return end
    local pti = self
    local function isHidden(tb)
        return not tb.is_enabled and pti.settings:isTrue("topbar_hidden")
    end
    -- In the hidden mode only the corner mark is painted (striped triangle: vocabulary highlight, solid triangle:
    -- double tap off, nothing: normal), at the same place as the first block of TopBar:paintToDisabled.
    local function paintCornerMark(tb, bb, x, y)
        if pti:isCardShowing() then return end -- nothing in the corner next to the cover card
        local framed = pti._cover_framed -- set when the page was drawn (installCoverFramePaint)
        if framed then pti:paintIndicatorHalo(tb, bb, x, y) end
        local c = tb.ignore_corners_widget_container
        if not (c and c[1]) then return end
        local ok, err = pcall(function()
            c[1]:setText(tb.ignore_corners or "")
            local right = Screen:scaleBySize(Device:isAndroid() and 20 or 2)
            local py
            if (tb.status_bar and tb.status_bar == true and tb.view.footer.settings.bar_top) or tb.view.dogear_visible then
                py = Screen:getHeight() - (tb.MARGIN_BOTTOM or 0)
            else
                py = y + Screen:scaleBySize(6)
            end
            -- white behind the corner mark
            local size = c[1]:getSize().w
            if framed and size > 0 then
                local s = size + Screen:scaleBySize(4)
                for i = 0, s - 1 do
                    local row = py < Screen:getHeight() / 2 and i or Screen:getHeight() - 1 - i
                    bb:paintRect(x + Screen:getWidth() - (s - i), row, s - i, 1, Blitbuffer.COLOR_WHITE)
                end
            end
            c:paintTo(bb, x + Screen:getWidth() - c[1]:getSize().w - right, py)
        end)
        if not ok then logger.warn("pagetextinfo: corner mark in hidden top bar failed:", err) end
        -- The light (☼) and margins (● / ○) indicator is shown in the hidden mode too
        if tb.paintLightAndMarginIndicator then
            local ok_ind, err_ind = pcall(tb.paintLightAndMarginIndicator, tb, bb, x, y)
            if not ok_ind then logger.warn("pagetextinfo: light/margins indicator in hidden top bar failed:", err_ind) end
        end
    end
    topbar._pagetextinfo_hidden_paint = true
    -- With bookends on the top bar does not compute its texts on page turns, so when it comes back (whatever switched
    -- bookends off: a gesture of this plugin or of bookends itself) they are computed again before painting them:
    -- otherwise the reading goal figures are the old ones
    local function bookendsOn()
        return pti.ui.bookends and pti.ui.bookends.enabled and true or false
    end
    local bookends_was_on = bookendsOn()
    local function refreshAfterBookends(tb)
        local on = bookendsOn()
        if bookends_was_on and not on then pti:refreshTopBarIndicators(tb) end
        bookends_was_on = on
    end
    local orig_paintToDisabled = topbar.paintToDisabled
    if orig_paintToDisabled then
        topbar.paintToDisabled = function(tb, bb, x, y)
            refreshAfterBookends(tb)
            if isHidden(tb) then return paintCornerMark(tb, bb, x, y) end
            return orig_paintToDisabled(tb, bb, x, y)
        end
    end
    local orig_paintTo = topbar.paintTo
    if orig_paintTo then
        topbar.paintTo = function(tb, bb, x, y)
            refreshAfterBookends(tb)
            if isHidden(tb) then return paintCornerMark(tb, bb, x, y) end
            return orig_paintTo(tb, bb, x, y)
        end
    end
end

-- The custombg picture only goes with the "hidden" top bar: leaving "hidden" hides it, coming back to "hidden"
-- puts it back if it was on ("picture_before_topbar" setting). Returns true if the picture changed.
function PageTextInfo:topBarModeChanged(old_mode, new_mode)
    if old_mode == new_mode then return false end
    self:syncCoverFrameRefresh()
    if old_mode == "hidden" then return self:hidePictureFor("picture_before_topbar") end
    if new_mode == "hidden" then return self:restorePictureFor("picture_before_topbar") end
    return false
end

function PageTextInfo:setTopBarMode(mode)
    local topbar = self.view and self.view.topbar
    if not topbar then return false end
    self:installTopBarHiddenPaint()
    local old_mode = self:getTopBarMode()
    self.settings:saveSetting("topbar_hidden", mode == "hidden")
    self.settings:flush()
    local want_on = (mode == "on")
    -- Only switch the bar itself when on/off changes (minimal <-> hidden is just a repaint)
    if (topbar.is_enabled and true or false) ~= want_on then
        topbar:quickToggleOnOff(want_on)
    end
    -- self:repaintAfterPictureChange(self:topBarModeChanged(old_mode, self:getTopBarMode()))
    -- Same as cycleTopBarMode(): indicators computed again with the new mode before the repaint
    local picture_changed = self:topBarModeChanged(old_mode, self:getTopBarMode())
    self:refreshTopBarIndicators(topbar)
    self:repaintAfterPictureChange(picture_changed)
    return true
end

-- North swipe: minimal (page + time left) <-> hidden (nothing). The full top bar is never turned on here;
-- if it is on (turned on some other way), the swipe goes to minimal.
-- ROLLBACK to on -> minimal -> hidden -> on: delete the "TWO MODES" block and remove the --[==[ and ]==]
-- lines around the "THREE MODES" block.
-- The hidden step is only a flag + repaint on top of "disabled".
-- The custombg picture is hidden when leaving "hidden" and put back when coming back to it (topBarModeChanged).
function PageTextInfo:cycleTopBarMode()
    local topbar = self.view and self.view.topbar
    if not topbar then return false end
    pcall(self.installTopBarHiddenPaint, self)
    local old_mode = self:getTopBarMode()
    local hidden = self.settings:isTrue("topbar_hidden")

    -- TWO MODES (current)
    if old_mode == "on" then
        self.settings:saveSetting("topbar_hidden", false)
        self.settings:flush()
        topbar:quickToggleOnOff(false)
    else
        self.settings:saveSetting("topbar_hidden", not hidden)
        self.settings:flush()
    end

    --[==[ THREE MODES (original, kept for rollback)
    if topbar.is_enabled == nil or topbar.is_enabled == false then
        if not hidden then
            -- minimal -> hidden: bar stays disabled, just stop painting it
            self.settings:saveSetting("topbar_hidden", true)
            self.settings:flush()
        else
            -- hidden -> on (original enable)
            self.settings:saveSetting("topbar_hidden", false)
            self.settings:flush()
            topbar:quickToggleOnOff(true)
        end
    else
        -- on -> minimal (original disable)
        self.settings:saveSetting("topbar_hidden", false)
        self.settings:flush()
        topbar:quickToggleOnOff(false)
    end
    ]==]

    -- minimal -> hidden does not go through quickToggleOnOff, so the top bar texts (light and margins
    -- indicator) were not computed again. The expected margins also depend on the mode (preset 4 with
    -- "hidden": 15/15), so the indicator is computed again with the new mode before the repaint
    -- After topBarModeChanged(): the custombg picture (shown or hidden there) changes the expected bottom margin
    local picture_changed = self:topBarModeChanged(old_mode, self:getTopBarMode())
    self:refreshTopBarIndicators(topbar)
    self:repaintAfterPictureChange(picture_changed)
    return true
end

-- Every repaint of custombg (picture changed with the bottom center tap, settings, on / off...) also computes the
-- top bar indicators again. The picture changes the bottom margin the preset expects (getPictureBottomMargin) and
-- custombg repaints the reader by itself, so without this the indicators kept the old state (or were not painted)
-- until the next page turn / reload.
-- toggleRepaint is wrapped on this custombg instance only. The places that mute it for a moment
-- (rawget + no-op + restore) get the wrapper back with rawget, so they keep working.
-- After the repaint, on the next tick, they are computed once more and the top of the screen is repainted: custombg
-- can still be changing the margins at that point.
function PageTextInfo:installCustomBgIndicatorRefresh()
    local custombg = self.ui and self.ui.custombg
    if not custombg or rawget(custombg, "_pti_indicator_refresh") then return end
    local orig = custombg.toggleRepaint
    if type(orig) ~= "function" then return end
    custombg._pti_indicator_refresh = true
    local pti = self
    custombg.toggleRepaint = function(cb, ...)
        pti:refreshTopBarIndicators()
        UIManager:nextTick(function()
            if not (pti.ui and pti.ui.document and pti.view) then return end
            pti:refreshTopBarIndicators()
            local topbar = pti.view.topbar
            local h = Screen:scaleBySize(40)
            if topbar and topbar.getHeight then
                local ok, th = pcall(topbar.getHeight, topbar)
                if ok and type(th) == "number" and th > h then h = th end
            end
            UIManager:setDirty(pti.view.dialog, "ui", Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = h })
        end)
        return orig(cb, ...)
    end
end

-- Computes the top bar texts again (light and margins indicator included) for the current mode
function PageTextInfo:refreshTopBarIndicators(topbar)
    topbar = topbar or (self.view and self.view.topbar)
    if not (topbar and topbar.toggleBar) then return end
    local ok, err = pcall(topbar.toggleBar, topbar)
    if not ok then logger.warn("pagetextinfo: refreshing the top bar indicators failed:", err) end
end

-- Shows one submenu of the custombg plugin ("lines": Ruled lines, "background": Custom reading background)
-- on its own, as a TouchMenu, without going through the main menu.
-- The items are taken from custombg:addToMainMenu(), so they are always the current ones of the plugin.
function PageTextInfo:showCustomBgSubMenu(which)
    local custombg = self.ui and self.ui.custombg
    if not custombg or not custombg.addToMainMenu then return false end
    local menu_items = {}
    local ok = pcall(custombg.addToMainMenu, custombg, menu_items)
    local root = ok and menu_items.custombg and menu_items.custombg.sub_item_table
    if not root then return false end
    -- Look for the entry by its text, falling back to its position in the menu
    local wanted = which == "lines" and _("Ruled lines (horizontal/vertical)") or _("Custom reading background")
    local entry
    for _i, item in ipairs(root) do
        if item.text == wanted then entry = item break end
    end
    entry = entry or root[which == "lines" and 2 or 3]
    if not entry then return false end
    local items = entry.sub_item_table
    if not items and entry.sub_item_table_func then
        local ok_f, res = pcall(entry.sub_item_table_func)
        items = ok_f and res or nil
    end
    if not items then return false end

    local TouchMenu = require("ui/widget/touchmenu")
    local tab = { icon = "appbar.settings" }
    for i, item in ipairs(items) do tab[i] = item end
    local menu_container = CenterContainer:new{
        covers_header = true,
        ignore = "height",
        dimen = Screen:getSize(),
    }
    local touch_menu = TouchMenu:new{
        width = Screen:getWidth(),
        tab_item_table = { tab },
        show_parent = menu_container,
    }
    touch_menu.close_callback = function()
        UIManager:close(menu_container)
    end
    menu_container[1] = touch_menu
    UIManager:show(menu_container)
    return true
end

function PageTextInfo:onTwoFingerSwipe(arg, ges)
    if not self.initialized then return false end
    local direction = ges and ges.direction
    if direction == "north" then
        -- Two fingers up: cycle the frontlight through the levels of the device (see frontlight_cycle_by_device)
        self:cycleFrontlight()
        return true
    end
    if direction == "south" then
        -- Two fingers down: opens Glimpse, the same action as its gesture "Open Glimpse" (the Glimpse plugin checks
        -- itself that it is enabled). It was the "C" (see isLeftArcDown, not connected now)
        self.ui:handleEvent(Event:new("GlimpseShow"))
        return true
    end
    if direction == "west" then
        -- Two fingers left: the bookmarks screen
        return self:onShowBookmarksScreen()
    end
    -- The other directions are not ours: false, so the gesture goes on to the next zone (the action
    -- set in KOReader's gestures for them)
    return false
end

-- Bookmarks of the book as cards (bookmarks-screen.lua)
function PageTextInfo:onShowBookmarksScreen()
    if self.ui and self.ui.document and self.ui.bookmark then
        local BookmarksScreen = require("bookmarks-screen")
        UIManager:show(BookmarksScreen:new{ ui = self.ui })
    end
    return true
end

function PageTextInfo:toggleHighlightAllWordsVocabulary(toggle)
    self.settings:saveSetting("highlight_all_words_vocabulary_builder_and_notes", toggle)
    self.settings:flush()
    if toggle then
        self:updateWordsVocabulary()
        self:updateNotes()
    end
    local tb = self.view and self.view.topbar
    if tb then tb:toggleBar() end
    UIManager:setDirty(self.view.dialog, "ui")
    return true
end

local RulerOverlay = InputContainer:extend{
    name = "RulerOverlay",
}

function RulerOverlay:init()
    local GestureRange = require("ui/gesturerange")
    local ImageWidget = require("ui/widget/imagewidget")
    local widget_settings = {
        width = Screen:getWidth(),
        height = Screen:getHeight(),
        alpha = true,
        file_do_cache = false,
    }

    self.ges_events = {
        TapRuler = {
            GestureRange:new{
                ges = "tap",
                range = self.dimen,
            },
        },
        SwipeRuler = {
            GestureRange:new{
                ges = "swipe",
                range = self.dimen,
            },
        },
    }
    -- widget_settings.image_disposable = true
    if Device.model == "Kobo_spaBW" or Device.model == "Kobo_goldfinch" or Device.model == "Kobo_spaColour" then
        widget_settings.file = "resources/rulerKoboClaraBW.png"
    elseif Device.model == "KindlePaperWhite6" then
        widget_settings.file = "resources/rulerKindlePW6.png"
    else
        widget_settings.file = "resources/rulerEmulator.png"
    end


    -- widget_settings.file_do_cache = false
    widget_settings.alpha = true


    self.ruler_widget = ImageWidget:new(widget_settings)
    self.pos_x = 0
    self.pos_y = 0
    self.last_pos_x = -1
end

-- Fraction of the line box height, measured from its top, where the top of
-- a lowercase letter (x-height) sits. Roughly 0.25-0.35 for most fonts.
-- Tune it until the 0 mark touches the top of an "x".
local X_HEIGHT_TOP_RATIO = 0.30

-- Row of the 0 mark inside the ruler PNG (the script draws it at y = 2).
local ZERO_MARK_Y = 2

-- Returns the screen box (x, y, w, h) of the word under the tap, or nil.
function RulerOverlay:wordBox(pos)
    local ui = require("apps/reader/readerui").instance
    local doc = ui and ui.document
    if not (doc and doc.getWordFromPosition) then return nil end
    local ok, word = pcall(doc.getWordFromPosition, doc, pos)
    if ok and word and word.sbox then
        return word.sbox
    end
end

-- Removes any temporary selection that the reader left on the tapped word.
local function clearWordHighlight()
    local ui = require("apps/reader/readerui").instance
    if ui and ui.highlight and ui.highlight.clear then
        ui.highlight:clear()
    end
end

function RulerOverlay:onTapRuler(arg, ges_ev)
    if self.tapped then return true end
    local x, y = ges_ev.pos.x, ges_ev.pos.y
    local box = self:wordBox(ges_ev.pos)
    if box then
        -- Center the ruler on the word and put the 0 mark at the
        -- estimated top of the lowercase letters.
        x = box.x + math.floor(box.w / 2)
        y = box.y + math.floor(box.h * X_HEIGHT_TOP_RATIO)
    end
    -- No highlight clearing here: the word stays highlighted while the
    -- ruler is shown.
    self.tapped = true
    self.pos_x, self.pos_y = x, y
    local ruler = self.ruler_widget
    UIManager:setDirty(require("apps/reader/readerui").instance.view.dialog, "ui")
    UIManager:scheduleIn(0.5, function()
        ruler:paintTo(Screen.bb, x - Screen:getWidth() / 2, y - ZERO_MARK_Y)
        UIManager:setDirty(nil, "ui")
        self.tapped = false
    end)
    return true
end

function RulerOverlay:onSwipeRuler(arg, ges_ev)
    -- Toggle off: remove the highlight and repaint the page so the ruler
    -- (drawn straight into the screen buffer) disappears too.
    clearWordHighlight()
    self.ruler_widget:free()
    UIManager:close(self)
    UIManager:setDirty(require("apps/reader/readerui").instance.view.dialog, "ui")
    return true
end

function RulerOverlay:onSuspend()
    --UIManager:close(self.ruler_widget)
    --UIManager:close(self)
    return true
end

function RulerOverlay:onResume()
    UIManager:scheduleIn(1, function()
        if self.pos_x > 0 and self.pos_x ~= self.last_pos_x then self.pos_x = self.pos_x - Screen:getWidth() / 2 end
        self.last_pos_x = self.pos_x
        self.ruler_widget:paintTo(Screen.bb, self.pos_x, self.pos_y)
        UIManager:setDirty(nil, "ui")
    end)
    return true
end

-- "Go back" bubble of the reading-location patch. Returns true if it was showing (it is closed now), false if not.
-- go_to_page = true: also jump to the page it points to (same as tapping it); false: only close it.
function PageTextInfo:_closeLocationBubble(go_to_page)
    local rlt = self.ui and self.ui._rlt_overlay
    if not (rlt and rlt.visible) then return false end
    local target = go_to_page and self.ui._rlt_anchor or nil
    local region = rlt.box_dimen
    rlt.visible = false
    if not target then
        -- Only closing: accept the current page as the new reference, like the "X" of the bubble does. If the
        -- anchor is left where it was, the bubble shows up again on the next page turn.
        if self.ui._rlt_current_page then
            self.ui._rlt_anchor = self.ui._rlt_current_page
            self.ui._rlt_anchor_ref = self.ui._rlt_current_ref
        end
    end
    if target then
        -- the jump repaints the whole page, already without the bubble
        self.ui:handleEvent(Event:new("GotoPage", target))
    elseif region then
        region = Geom:new{ x = region.x, y = region.y, w = region.w, h = region.h + Screen:scaleBySize(2) }
        UIManager:setDirty(self.ui.dialog or self.ui, function() return "flashui", region end)
    else
        UIManager:setDirty(self.view.dialog, "ui")
    end
    return true
end

function PageTextInfo:onSwipe(arg, ges)
    if not self.initialized then return end
    local direction = BD.flipDirectionIfMirroredUILayout(ges.direction)
    if direction == "west" then
        -- Toggle between two states: double tap OFF  <->  vocabulary mode (double tap on + vocabulary highlighted).
        -- From vocabulary mode it goes to double tap off silently; from the plain double tap on (the tap in the bottom
        -- left corner) it goes to double tap off and says so; from double tap off it goes to vocabulary mode.
        local in_vocabulary = self.settings:readSetting("highlight_all_words_vocabulary_builder_and_notes")
        if self:isDoubleTapDisabled() and not in_vocabulary then
            self:enterVocabularyMode()
        else
            self:setDoubleTapDisabled(true)
            -- leaving the vocabulary mode is silent (the top bar mark changes); only the plain double tap on says it
            if not in_vocabulary then
                self:showSessionOverlay({ _("Double tap off") })
            end
        end
        return true
    elseif direction == "north" then
        -- The "go back" bubble is showing: this swipe only closes it (it does NOT go to the page).
        -- Without the bubble the swipe does what it did before.
        if self:_closeLocationBubble(false) then return true end
        if self.ui and self.ui.bookends and self.ui.bookends.enabled then
            -- local statistics = self.ui and self.ui.statistics
            -- if statistics and statistics.isEnabled and statistics:isEnabled() then
            --     pcall(statistics.insertDB, statistics)
            -- end
            -- local ok, Screen = pcall(require, "book_rewind/ui/screen")
            -- if not ok then
            --     require("logger").warn("Book Rewind: require failed", Screen)
            --     return true
            -- end
            -- local ok2, screen = pcall(Screen.new, Screen, {})
            -- if not ok2 then
            --     require("logger").warn("Book Rewind: could not open", screen)
            --     return true
            -- end
            -- -- Solo si hay tarjetas (si no hay datos, el modo es "empty" y cards es nil)
            -- if screen.mode == "cards" and screen.cards and #screen.cards > 0 then
            --     screen.index = math.min(8, #screen.cards)
            -- end
            -- UIManager:show(screen)
            -- return true
            return UIManager:sendEvent(Event:new("OpenPresetManager"))
        end
        -- With KOReader's status bar visible the top bar modes are not cycled: the swipe goes on
        if self.view.footer_visible then return false end
        -- Toggle minimal (page + time left) <-> hidden (nothing), see cycleTopBarMode
        -- The swipe is consumed (it used to go on to the next handlers, which could undo or override it)
        return self:cycleTopBarMode()
    elseif direction == "south" then

        if self.settings:isTrue("enable_ruler") and
            (Device:isEmulator() or Device.model == "Kobo_spaBW" or Device.model == "Kobo_goldfinch" or Device.model == "Kobo_spaColour" or Device.model == "KindlePaperWhite6") then
            local ruler_overlay = RulerOverlay:new()
            -- UIManager:show(ruler_overlay.ruler_widget)
            ruler_overlay.ruler_widget:paintTo(Screen.bb, 0, 0)
            UIManager:show(ruler_overlay)
        else
            -- UIManager:broadcastEvent(Event:new("ShowReadingInsightsPopup"))
            -- UIManager:broadcastEvent(Event:new("ShowReadingHistoryPopupTablePlusV1"))
            UIManager:broadcastEvent(Event:new("ShowReadingHoursDaily"))
        end
    elseif direction == "east" then
        -- The "go back" bubble of the reading-location patch is showing: this swipe closes it and takes you to the page
        -- it points to (what tapping the bubble does). Nothing else happens.
        -- Without the bubble the swipe does what it did before.
        if self:_closeLocationBubble(true) then return true end
        -- local doc_settings = DocSettings:open(doc_path)
        -- local reference_page = self.ui.doc_settings:readSetting("reference_page_xpointer")
        -- if not reference_page then
            -- local xp = self.ui.document:getXPointer()
            -- self.ui.doc_settings:saveSetting("reference_page_xpointer", xp)
            -- self.ui.doc_settings:flush()
        -- else
            --[[local pageno = self.ui.document:getPageFromXPointer(reference_page)
            local pageno_label = self.ui.pagemap:getXPointerPageLabel(reference_page)
            local toc_title = self.ui.toc:getTocTitleByPage(pageno)
            local _ = require("gettext")
            local MultiConfirmBox = require("ui/widget/multiconfirmbox")
            UIManager:show(MultiConfirmBox:new{
                text = _("Already set inside chapter " .. toc_title .. ", do you want to reset it to this page?"),
                choice1_text = _("Yes"),
                choice1_callback = function()
                    local xp = self.ui.document:getXPointer()
                    self.ui.doc_settings:saveSetting("reference_page_xpointer", xp)
                    self.ui.doc_settings:flush()
                    return true
                end,
                choice2_text = _("Take me"),
                choice2_callback = function()
                    self.ui.pagemap.ui.link:addCurrentLocationToStack()
                    self.ui.rolling:onGotoXPointer(reference_page)
                    return true
                end,
            })]]
        -- end
        -- UIManager:broadcastEvent(Event:new("BookshelfOpenMicroModules"))
        -- UIManager:broadcastEvent(Event:new("BookshelfOpenStartMenu"))
        -- Cover in a centered card (the session map stays on the tap bottom left, see onBottomTap)
        self:showCoverCardPopup()
        return true
    end
    return false
end

-- "Picture" below = the configured one of the custombg list: a background, the bookshelf hero or the cover text
-- (custombg:isPictureOn / setPictureEnabled).
-- Same as the menu item "Enable / disable full-screen ruled lines" of the custombg plugin.
-- custombg keeps ALL its settings (lines and background) in its own file, settings/custombg.lua. They are global,
-- not per book: this toggle affects every book and nothing is written to the book sidecar.
function PageTextInfo:toggleFullScreenRuledLines()
    local util = require("util")
    local is_pdf = self.document and util.getFileNameSuffix(self.document.file) == "pdf"
    if is_pdf then return end
    if self.view.footer_visible then return end
    local tb = self.view.topbar
    if self.ui.bookends and ((tb and tb.settings:isTrue("show_top_bar")) or self.ui.bookends.enabled) then
        if tb then tb:quickToggleOnOff(true) end
        -- local footer = self.ui.view.footer
        -- footer:applyFooterMode(footer.mode_list.off)
        -- self.ui.bookends.stock_bar_disabled = true
        -- self.ui.bookends.settings:saveSetting("stock_bar_disabled", true)
        -- self.view.footer_visible = false
        self.ui.bookends.enabled = not self.ui.bookends.enabled
        self.ui.bookends.settings:saveSetting("enabled", self.ui.bookends.enabled)
    else
        local custombg = self.ui and self.ui.custombg
        if not custombg then return false end
        -- With the custombg setting "Lines gesture also toggles the background" ON (default):
        --   cycle: lines only -> background only -> lines + background -> nothing -> lines only ...
        --   (from "nothing on" it goes to lines only)
        -- With it OFF: only the ruled lines are toggled, the background is left as it is.
        local lines_on = custombg.fs_enabled and true or false
        local bg_on = custombg:isPictureOn()
        local with_bg = (custombg.isToggleWithBackground == nil) or custombg:isToggleWithBackground()
        local want_lines, want_bg
        if not with_bg then
            want_lines, want_bg = not lines_on, bg_on          -- lines only, background untouched
        elseif lines_on and not bg_on then
            want_lines, want_bg = false, true      -- background only
        elseif bg_on and not lines_on then
            want_lines, want_bg = true, true       -- lines + picture
        elseif lines_on and bg_on then
            want_lines, want_bg = false, false     -- nothing
        else
            want_lines, want_bg = true, false      -- lines only
        end
        if want_lines ~= lines_on then
            if custombg.setLinesEnabled then
                custombg:setLinesEnabled(want_lines)
            else
                -- older custombg without setLinesEnabled()
                custombg.fs_enabled = want_lines
                custombg:saveDocSetting("fs_lines_enabled", want_lines)
            end
        end
        if want_bg ~= bg_on then
            local function applyBg()
                custombg:setPictureEnabled(want_bg)   -- the configured one: background, hero or cover text
            end
            -- applyBackground() repaints by itself (loadBackgroundByName -> toggleRepaint("all"))
            -- and the repaint of the reader below follows right after it: two repaints of the whole screen for ONE
            -- toggle, the first one with the background half applied. The inner one is muted here and the one below
            -- does the job for both.
            -- The override is an instance field that hides the class method; putting back what rawget returned
            -- (nil if there was none) restores the original lookup.
            local own_repaint = rawget(custombg, "toggleRepaint")
            custombg.toggleRepaint = function() end
            local ok, err = pcall(applyBg)
            custombg.toggleRepaint = own_repaint
            if not ok then error(err, 0) end
        end
        -- Repaint the reader itself so custombg:paintTo() runs again with the new value.
        -- setDirty(nil, ...) would only refresh the screen buffer as it is (the old state)
        if custombg.toggleRepaint then
            custombg:toggleRepaint(self.view.dialog)
            return
        end
        UIManager:setDirty(self.view.dialog, "ui")
    end
    return UIManager:setDirty(self.view.dialog, "ui")
end

-- Switches the custombg picture (background image, hero or cover text) on or off, without repainting
-- (the caller repaints once). Returns true if it changed.
function PageTextInfo:switchCustomBgPicture(on)
    local custombg = self.ui and self.ui.custombg
    if not (custombg and custombg.setPictureEnabled) then return false end
    if (not self:isCustomBgPictureOff(custombg)) == on then return false end
    -- setPictureEnabled repaints by itself; muted here
    local own_repaint = rawget(custombg, "toggleRepaint")
    custombg.toggleRepaint = function() end
    local ok, err = pcall(custombg.setPictureEnabled, custombg, on)
    custombg.toggleRepaint = own_repaint
    self._bg_cycle_stage = nil
    if not ok then
        logger.warn("pagetextinfo: switching the picture on / off failed:", err)
        return false
    end
    return true
end

-- Hides the custombg picture while something else uses the screen (bookends, the top bar out of "hidden"),
-- remembering in this plugin's settings (key) whether it was on, so it survives closing the book or KOReader.
-- Returns true if the picture changed.
function PageTextInfo:hidePictureFor(key)
    local custombg = self.ui and self.ui.custombg
    if not (custombg and custombg.setPictureEnabled) then return false end
    local was_on = not self:isCustomBgPictureOff(custombg)
    self.settings:saveSetting(key, was_on)
    self.settings:flush()
    return was_on and self:switchCustomBgPicture(false) or false
end

-- Puts the picture back if it was on when hidePictureFor(key) hid it. Returns true if the picture changed.
function PageTextInfo:restorePictureFor(key)
    if self.settings:readSetting(key) == nil then return false end
    local was_on = self.settings:isTrue(key)
    self.settings:delSetting(key)
    self.settings:flush()
    return was_on and self:switchCustomBgPicture(true) or false
end

-- One repaint: custombg's own (so its paintTo runs again) when the picture changed, a plain one otherwise.
function PageTextInfo:repaintAfterPictureChange(changed)
    local custombg = self.ui and self.ui.custombg
    if changed and custombg and custombg.toggleRepaint then
        custombg:toggleRepaint(self.view.dialog)
    else
        UIManager:setDirty(self.view.dialog, "ui")
    end
end

-- Bookends on / off. Turning bookends on also hides the custombg picture (background image, hero or cover text);
-- turning them off puts it back if it was on before ("picture_before_bookends" setting).
-- The ruled lines are not touched (double tap bottom left). The topbar is left as it is.
-- KOReader's status bar on / off. Remembers the mode it had, so turning it on again brings back the same one.
-- Saved as KOReader's own footer mode, so it stays that way in the next books.
function PageTextInfo:toggleStockStatusBar()
    local footer = self.view and self.view.footer
    if not (footer and footer.mode_list and footer.applyFooterMode) then return false end
    if self.view.footer_visible then
        self.settings:saveSetting("last_footer_mode", footer.mode)
        self.settings:flush()
        footer:applyFooterMode(footer.mode_list.off)
    else
        local mode = self.settings:readSetting("last_footer_mode")
        if not mode or mode == footer.mode_list.off then mode = footer.mode_list.page_progress or 1 end
        footer:applyFooterMode(mode)
    end
    G_reader_settings:saveSetting("reader_footer_mode", footer.mode)
    -- applyFooterMode only switches the text generator: regenerate the text now (as the stock
    -- ReaderFooter:onToggleFooterMode does), or the bar shows up empty until the next page turn
    footer:onUpdateFooter(true)
    if footer.rescheduleFooterAutoRefreshIfNeeded then footer:rescheduleFooterAutoRefreshIfNeeded() end
    self:syncTopBarWithFooter()
    UIManager:setDirty(self.view.dialog, "ui")
    return true
end

function PageTextInfo:toggleFullScreenRuledLinesNoTopbar()
    local util = require("util")
    local is_pdf = self.document and util.getFileNameSuffix(self.document.file) == "pdf"
    if is_pdf then return end

    local bookends = self.ui and self.ui.bookends
    -- Without the bookends plugin this gesture turns KOReader's status bar on / off
    if not bookends then return self:toggleStockStatusBar() end
    if self.view.footer_visible then return end
    bookends.enabled = not bookends.enabled
    if bookends.settings then bookends.settings:saveSetting("enabled", bookends.enabled) end

    local changed
    if bookends.enabled then
        changed = self:hidePictureFor("picture_before_bookends")
    else
        changed = self:restorePictureFor("picture_before_bookends")
    end
    self:repaintAfterPictureChange(changed)
    return true
end

-- Cycles between the "paperdots" plugin, the "custombg" background and the bookends bars:
--   bookends on: dots only -> background only -> dots + background
--   -> bookends OFF (dots and background stay as they are)
--   -> bookends ON again with dots and background OFF -> dots only -> ...
-- Without the bookends plugin the bookends steps are skipped: dots + background -> nothing -> dots only.
-- Works with the paperdots plugin as it is: the state is read from settings/paperdots.lua and changed with the plugin's own
-- "PaperDotsToggle" event. That event asks for a flashing full refresh, so setDirty is muted while it runs; the reader is
-- repainted once at the end of this function instead.
function PageTextInfo:toggleDotsAndBackground()
    local util = require("util")
    local is_pdf = self.document and util.getFileNameSuffix(self.document.file) == "pdf"
    local dots = self.ui and self.ui.paperdots
    local custombg = (not is_pdf) and self.ui and self.ui.custombg or nil
    local bookends = self.ui and self.ui.bookends
    if not dots and not custombg then return false end

    local function bookendsOn()
        return bookends ~= nil and bookends.enabled and true or false
    end
    local function setBookends(on)
        if not bookends or (bookends.enabled and true or false) == on then return end
        bookends.enabled = on
        if bookends.settings then bookends.settings:saveSetting("enabled", on) end
        -- The topbar is left as it is (active): only bookends is switched
    end

    local function dotsOn()
        if not dots then return false end
        if dots.isEnabled then return dots:isEnabled() end
        local DataStorage = require("datastorage")
        local LuaSettings = require("luasettings")
        local v = LuaSettings:open(DataStorage:getSettingsDir() .. "/paperdots.lua"):readSetting("enabled")
        return v ~= false
    end
    local function setDots(on)
        if not dots or dotsOn() == on then return end
        if dots.setEnabled then
            dots:setEnabled(on)
        else
            local Event = require("ui/event")
            local real_setDirty = UIManager.setDirty
            UIManager.setDirty = function() end
            local ok, err = pcall(self.ui.handleEvent, self.ui, Event:new("PaperDotsToggle"))
            UIManager.setDirty = real_setDirty
            if not ok then error(err, 0) end
        end
    end

    local dots_on = dotsOn()
    local bg_on = custombg ~= nil and custombg:isPictureOn()
    local bk_on = bookendsOn()
    local want_dots, want_bg, want_bk = dots_on, bg_on, bk_on
    if bookends and not bk_on then
        want_dots, want_bg, want_bk = false, false, true   -- bookends back ON, dots and background OFF
    elseif dots_on and not bg_on then
        want_dots, want_bg = false, true       -- background only
    elseif bg_on and not dots_on then
        want_dots, want_bg = true, true        -- dots + background
    elseif dots_on and bg_on then
        if bookends then
            want_bk = false                    -- bookends OFF, dots and background stay
        else
            want_dots, want_bg = false, false  -- nothing
        end
    else
        want_dots, want_bg = true, false       -- dots only
    end
    -- without custombg (or in a PDF) only the dots can change: just flip them
    if not custombg then want_dots, want_bg = not dots_on, false end
    -- without the dots plugin only the background can change
    if not dots then want_dots, want_bg = false, not bg_on end

    setDots(want_dots)
    setBookends(want_bk)

    if custombg and want_bg ~= bg_on then
        local function applyBg()
                custombg:setPictureEnabled(want_bg)   -- the configured one: background, hero or cover text
        end
        -- applyBackground() repaints by itself; mute it so there is ONE repaint for the whole toggle (see below)
        local own_repaint = rawget(custombg, "toggleRepaint")
        custombg.toggleRepaint = function() end
        local ok, err = pcall(applyBg)
        custombg.toggleRepaint = own_repaint
        if not ok then error(err, 0) end
    end

    -- Repaint the reader itself so the page is drawn again with the new state (the dots are added on refresh)
    if custombg and custombg.toggleRepaint then
        custombg:toggleRepaint(self.view.dialog)
        return true
    end
    UIManager:setDirty(self.view.dialog, "ui")
    return true
end

-- Paper dots on / off, nothing else (the plugin's own "PaperDotsToggle" event, as toggleDotsAndBackground does it).
-- The event asks for a flashing full refresh, so setDirty is muted while it runs and the reader is repainted once at the end.
-- The new state is shown big over the page, same style and fade as the other overlays (showSessionOverlay).
function PageTextInfo:togglePaperDots()
    local dots = self.ui and self.ui.paperdots
    if not dots then return false end
    local function dotsOn()
        if dots.isEnabled then return dots:isEnabled() end
        local DataStorage = require("datastorage")
        local LuaSettings = require("luasettings")
        local v = LuaSettings:open(DataStorage:getSettingsDir() .. "/paperdots.lua"):readSetting("enabled")
        return v ~= false
    end
    local want = not dotsOn()
    if dots.setEnabled then
        dots:setEnabled(want)
    else
        local Event = require("ui/event")
        local real_setDirty = UIManager.setDirty
        UIManager.setDirty = function() end
        local ok, err = pcall(self.ui.handleEvent, self.ui, Event:new("PaperDotsToggle"))
        UIManager.setDirty = real_setDirty
        if not ok then error(err, 0) end
    end
    local view = self.ui and self.ui.view
    if view then UIManager:setDirty(view.dialog, "ui") end
    self:showSessionOverlay({ want and _("Dots on") or _("Dots off") })
    return true
end

-- Gesture action: "Toggle dots / background" (Gestures -> General)
function PageTextInfo:onToggleDotsAndBackground()
    self:toggleDotsAndBackground()
    return true
end

-- Handle multiswipes: the ones below are ours, everything else is ignored
-- Page turn time box on / off (setting "show_page_turn_time", the same one as the menu entry
-- "Show page turn time"). The new state is shown big over the page, same style and fade as the
-- double tap on / off (showSessionOverlay)
function PageTextInfo:toggleShowPageTurnTime()
    local show = not G_reader_settings:isTrue("show_page_turn_time")
    if show then
        G_reader_settings:saveSetting("show_page_turn_time", true)
        G_reader_settings:flush()
    else
        -- switched off: the box goes away now (same as its "×")
        self:closePageTurnTimeBox()
    end
    self:showSessionOverlay({ show and _("Page turn time on") or _("Page turn time off") })
end

-- Closes the page turn time box drawn by ReaderView (readerview.lua). closeTimingBox() saves
-- "show_page_turn_time" = false, forgets the box and repaints what was under it. Without it (another
-- readerview.lua), the flag is switched off and the page is repainted so the box is not drawn again
function PageTextInfo:closePageTurnTimeBox()
    local view = self.ui and self.ui.view
    if view and view.closeTimingBox then
        view:closeTimingBox()
    else
        G_reader_settings:saveSetting("show_page_turn_time", false)
        G_reader_settings:flush()
        if view then UIManager:setDirty(view.dialog, "ui") end
    end
end

-- The "C" (not connected now, Glimpse is opened by two fingers down): a half circle that bulges to the left, drawn from the TOP to the bottom. It goes first to
-- the left and then to the right (west south east, southwest southeast, west southwest south east...) and ends below
-- where it started. Only the shape counts, not where on the screen it is drawn.
local C_DIRECTIONS = {
    north = { 0, -1 }, south = { 0, 1 }, east = { 1, 0 }, west = { -1, 0 },
    northeast = { 1, -1 }, northwest = { -1, -1 }, southeast = { 1, 1 }, southwest = { -1, 1 },
}
function PageTextInfo:isLeftArcDown(ges)
    local result = false
    if ges and ges.multiswipe_directions and ges.pos and ges.end_pos then
        local down, went_left, then_right, segments, known = false, false, false, 0, true
        for word in ges.multiswipe_directions:gmatch("%S+") do
            local d = C_DIRECTIONS[word]
            if not d then known = false break end
            segments = segments + 1
            if d[2] > 0 then down = true end
            if d[1] < 0 then went_left = true end
            if d[1] > 0 and went_left then then_right = true end
        end
        result = known and segments >= 2 and down and went_left and then_right
            and ges.end_pos.y > ges.pos.y + Screen:scaleBySize(10) or false
        logger.dbg("[glimpse C]", ges.multiswipe_directions, result and "= C from the top" or "= not a C from the top")
    end
    return result
end

function PageTextInfo:onMultiSwipe(arg, ges)
    if ges and ges.multiswipe_directions == "north east" then
        -- Open the fonts menu (change this to whatever action you want)
        self:onShowFonts()
        return true
    end
    if ges and ges.multiswipe_directions == "south east" then
        -- Open the fonts menu (change this to whatever action you want)
        self:onShowSettingsMenu()
        return true
    end
    if ges and ges.multiswipe_directions == "east south" then
        -- Toggle the full-screen ruled lines of the custombg plugin
        self:toggleFullScreenRuledLinesNoTopbar()
        return true
    end
    if ges and ges.multiswipe_directions == "west north" then
        -- Bottom margin, the same as the margin adjustment gives (picture, preset, narrow preset "hidden");
        -- with preset 4 also the top margin, which depends on the top bar mode
        self:onAdjustBottomMargin()
        return true
    end
    if ges and ges.multiswipe_directions == "north south north" then
        -- Paper dots (the paperdots plugin) on / off. Before, this gesture opened the "grid" view of the session map
        -- (session_book_map.lua, titled "Session map"): self:onShowSessionBookMap("grid")
        -- toggleShowPageTurnTime() is kept, but this gesture does not call it
        if self:togglePaperDots() then return true end
        return false
    end
    if ges and ges.multiswipe_directions == "south north south" then
        -- Session map, opened directly on its progress view
        self:onShowSessionBookMap("progress")
        return true
    end
    if ges and ges.multiswipe_directions == "north south" then
        -- Ruled lines of custombg on / off, the same as the double tap bottom left, but it does not need the
        -- double tap detection to be on
        -- The new state is shown big over the page (showSessionOverlay), as the other toggles do
        if self:onBottomDoubleTap("left", ges) then
            local custombg = self.ui and self.ui.custombg
            if custombg then
                self:showSessionOverlay({ custombg.fs_enabled and _("Lines on") or _("Lines off") })
            end
        end
        return true
    end
    if ges and ges.multiswipe_directions == "east west" then
        -- Session map, opened directly on its chapters view
        self:onShowSessionBookMap("chapters")
        return true
    end
    if ges and ges.multiswipe_directions == "west east" then
        -- Top reading sessions, directly on the Today view (top_reading_sessions.lua)
        self:onShowTodayReading()
        return true
    end
    if ges and ges.multiswipe_directions == "west east west" then
        -- Top reading sessions, directly on the calendar of the month (Reading Days)
        self:onShowReadingCalendar()
        return true
    end
    if self.isLeftArcUp and self:isLeftArcUp(ges) then
        -- Half circle on the left of the screen, from the bottom to the top: the page is read big, line by line,
        -- with a timer (paragraph_line_reader.lua)
        return self:onReadParagraphLines(ges)
    end
    -- Not connected now: Glimpse is opened by two fingers down (onTwoFingerSwipe). To have the "C" back:
    -- if self.isLeftArcDown and self:isLeftArcDown(ges) then
    --     self.ui:handleEvent(Event:new("GlimpseShow"))
    --     return true
    -- end
    -- Not our gesture: let other handlers deal with it
    return false
end

-- In order for double tap events to arrive we need to configure the gestures plugin:
-- Menu gear icon - Taps and gestures - Gesture manager - Double tap and we set Left side and Right side to Pass through clearing the default actions

-- Originally, the OnDoubleTap() event handler function was readerrolling but it was not working because I was using a dispatcher action (defined now in this plugin)
-- configured for the left and right side double taps events of the gesture plugin

-- Original comment:
-- This won't work but I leave it as it is because I set the double tap gesture ready in this source in case we want to do something else with this or other gestures in the future
-- Instead, we are using a SearchDictionary event defined in the source dispatcher.lua with a corresponding action named Search dictionary
-- This Search dictionary action is assigned to double tap in both Left side and Right side in the Taps and gestures configuration instead of Turn pages with a value of 10 which is the default
-- The event is captured in the source readerui.lua and it is exactly the same as this, we turn 10 or -10 pages if we double tap on the right or left sides, or we call the dictionary if we double tap any other place
-- If we want to use this handler for the gesture, we have to set Pass through for both Left side and Right side in the Taps and gestures configuration
-- For the hold action press modification, I modified the readerhighlight.lua source which is capturing the hold event
function PageTextInfo:onDoubleTap(_, ges)
    if not self.initialized then return end
    if util.getFileNameSuffix(self.ui.document.file) ~= "epub"  then return end
    local res = self.ui.document._document:getTextFromPositions(ges.pos.x, ges.pos.y,
                ges.pos.x, ges.pos.y, false, false)
    if ges.pos.x < Screen:scaleBySize(40) and not G_reader_settings:isTrue("ignore_hold_corners") then
        self.ui.rolling:onGotoViewRel(-10)
    elseif ges.pos.x > Screen:getWidth() - Screen:scaleBySize(40) and not G_reader_settings:isTrue("ignore_hold_corners") then
        self.ui.rolling:onGotoViewRel(10)
    else
        if res and res.text then
            local words = splitToWords2(res.text)
            if #words == 1 then
                local boxes = self.ui.document:getScreenBoxesFromPositions(res.pos0, res.pos1, true)
                if boxes ~= nil then
                    self.ui.dictionary:onLookupWord(util.cleanupSelectedText(res.text), false, boxes, nil, nil, function()
                        if self.settings:isTrue("enable_extra_refreshes") then
                            UIManager:setDirty(nil, "full")
                        end
                    end)
                    -- self:handleEvent(Event:new("LookupWord", util.cleanupSelectedText(res.text)))
                end

            end
        end
    end
    return true
end

local function inside_box(pos, box)
    if pos then
        local x, y = pos.x, pos.y
        if box.x <= x and box.y <= y
            and box.x + box.w >= x
            and box.y + box.h >= y then
            return true
        end
    end
end

-- If highlight all notes is not activated
-- or there is not any annotation associated to the word
-- The event will be passed returning false

-- To be able to perform just our tap action when tapping a word with annotation
-- avoiding the tap action of the highlight modules to be fired
-- we need to set readerhighlight_tap_select_mode
-- in the overrides property of the tap touch zone definition
-- but, we still can invoke the highlight tap event returning false

-- In any case, when highlight all notes is activated
-- this plugin will manage what to do when tapping a notes
-- which basically is to show all the notes associated to a word having one or more note
function PageTextInfo:onTap(_, ges)
    if not self.initialized then return end
    if util.getFileNameSuffix(self.ui.document.file) ~= "epub"  then return false end
    local res = self.ui.document._document:getTextFromPositions(ges.pos.x, ges.pos.y,
                ges.pos.x, ges.pos.y, false, false)
    if self.settings:isTrue("highlight_all_notes_and_allow_to_edit_them_on_tap") then
        if ges and ges.pos then
            local pos = self.view:screenToPageTransform(ges.pos)
            if self.pages_notes[self.view.state.page] then
                for _, item in ipairs(self.pages_notes[self.view.state.page]) do
                    local boxes = self.ui.document:getScreenBoxesFromPositions(item.start, item["end"], true)
                    if boxes then
                        for _, box in ipairs(boxes) do
                            if inside_box(pos, box) then
                                -- local UIManager = require("ui/uimanager")
                                -- local Notification = require("ui/widget/notification")
                                -- UIManager:show(Notification:new{
                                -- text =("searching"),
                                -- })
                                -- local dump = require("dump")
                                -- print(dump(item))
                                local word = self.document:getWordFromPosition(box, true)
                                return self:showNote(word.word)
                            end
                        end
                    end
                end
            end
        end
    end
    return false -- Pass the event
end

function PageTextInfo:init()
    local _time = require("ui/time")
    local _t_init = _time.now()
    ExitTiming.setEnabled(G_reader_settings:isTrue("exittiming_enabled"))
    -- UIManager:scheduleIn(2, function()
    --     FileManager.instance:setupLayout()
    -- end)
    if not self.settings then self:readSettingsFile() end
    -- Always keep KOReader's "Disable double tap" unchecked: this plugin turns the double tap off
    -- itself when a book opens, and sets the corner mark while doing it
    if G_reader_settings:nilOrTrue("disable_double_tap") then
        G_reader_settings:saveSetting("disable_double_tap", false)
        -- the reader has already read the old value when KOReader starts straight into a book
        if self.ui.document then self.ui.disable_double_tap = false end
    end
    -- Start with "Ignore long-press on corners" off: this plugin turns it on when a book opens, and it
    -- may have stayed on if KOReader did not close the last one cleanly
    G_reader_settings:saveSetting("ignore_hold_corners", false)
    if self.ui.gestures then self.ui.gestures.ignore_hold_corners = false end
    self.is_enabled = self.settings:isTrue("is_enabled")
    self.translations = {}
    -- if PageTextInfo.preserved_hightlight_all_notes then
    --     self.settings:saveSetting("highlight_all_notes", PageTextInfo.preserved_hightlight_all_notes)
    --     PageTextInfo.preserved_hightlight_all_notes = nil
    --     self.settings:flush()
    -- end

    -- if PageTextInfo.preserved_highlight_all_words_vocabulary then
    --     self.settings:saveSetting("highlight_all_words_vocabulary",  PageTextInfo.preserved_highlight_all_words_vocabulary)
    --     PageTextInfo.preserved_highlight_all_words_vocabulary = nil
    --     self.settings:flush()
    -- end




    -- if not self.is_enabled then
    --     return
    -- end
    self:onDispatcherRegisterActions()
    self:initGesListener()

    -- We call the function registerToMainMenu() here if we want the menu entry to be shown both for the fm and the reader top menus
    -- If we want the menu entry to be shown just for the reader like in this plugin, better to call it in the onReaderReady() event handler function
    -- In both cases we need to define the function PageTextInfo:addToMainMenu() with the custom menu items
    -- and configure them in a proper menu section adding the name given to the menu items (menu_items.pagetextinfo)
    -- in the filemanager_menu_order.lua source for the fm or in the reader_menu_order.lua source for the reader
    self.ui.menu:registerToMainMenu(self)

    -- Not needed since it is automatically available
    -- self.ui.pagetextinfo = self

    self.pages_notes = {}
    self.initialized = false
    -- self.ui:registerPostInitCallback(function()
    --     self:_postInit()
    -- end)
    self.server = self.settings:readSetting("server", "192.168.50.252")
    self.port = self.settings:readSetting("server_port","5000")
    if self.ui.highlight then
        self.ui.highlight._highlight_buttons["14_get_mood"] = function(this)
            return {
                text = _("Get mood"),
                enabled = this.hold_pos ~= nil and this.selected_text ~= nil and this.selected_text.text ~= "",
                is_quickmenu_button = true, -- To make it flash
                callback = function()
                    UIManager:scheduleIn(0, function()
                        self.ui.pagetextinfo:sendHighlightToServerForMood()
                    end)
                end,
            }
        end
        self.ui.highlight._highlight_buttons["15_get_heatmap"] = function(this)
            return {
                text = _("Get heatmap"),
                enabled = this.hold_pos ~= nil and this.selected_text ~= nil and this.selected_text.text ~= "",
                is_quickmenu_button = true, -- To make it flash
                callback = function()
                    UIManager:scheduleIn(0, function()
                        self.ui.pagetextinfo:sendHighlightToServerForHeatmap()
                    end)
                end,
            }
        end
    end
    CrashLog.setEnabled(G_reader_settings:isTrue("crashlog_enabled"))
    MemoryOverlay.setEnabled(G_reader_settings:isTrue("memoryoverlay_enabled"))
    WidgetTimeOverlay.setEnabled(G_reader_settings:isTrue("widgettimeoverlay_enabled"))
    RefreshOverlay.setEnabled(G_reader_settings:isTrue("refreshoverlay_enabled"))
    -- The "×" of an overlay switches its flag off by itself: close KOReader's top menu
    -- if it is open (it would still show the old flag) and redraw the actions menu
    local function onOverlayClosed()
        pcall(function()
            self.ui:handleEvent(Event:new("CloseReaderMenu"))       -- reader
            self.ui:handleEvent(Event:new("CloseFileManagerMenu"))  -- file manager
        end)
        pcall(function()
            if self.actions_dialog and self.actions_dialog.updateActive then
                self.actions_dialog:updateActive()
            end
        end)
    end
    CrashLog.setOnClose(onOverlayClosed)
    MemoryOverlay.setOnClose(onOverlayClosed)
    WidgetTimeOverlay.setOnClose(onOverlayClosed)
    RefreshOverlay.setOnClose(onOverlayClosed)
    ExitTiming.setOnClose(onOverlayClosed)
    ExitTiming.record("PageTextInfo.init", _time.to_ms(_time.since(_t_init)))
end

-- function PageTextInfo:_postInit()
--     self.initialized = true
-- end

function PageTextInfo:isScaleByXHeight()
    -- default off (matches the committed behaviour); use nilOrTrue for default on
    return G_reader_settings:isTrue("pagetextinfo_scale_by_xheight")
end
function PageTextInfo:isCompensateRem()
    return G_reader_settings:isTrue("pagetextinfo_compensate_rem")
end

function PageTextInfo:readSettingsFile()
    self.settings = LuaSettings:open(DataStorage:getSettingsDir() .. "/pagetextinfo.lua")
end

function PageTextInfo:onReaderReady()
    if G_reader_settings:isTrue("vertical_justify") then self:applyVerticalJustify() end
    -- frame of the genre cover card (east swipe, sleep screen) ready now, while the book opens: from the cache in the
    -- data dir (a few ms) or, the very first time of this picture and screen size, prepared here and saved
    pcall(self.getGenreFrameWidget, self, Screen:getWidth(), Screen:getHeight(), true)
    -- the cover frame too (cover scaled to the screen), so that switching it on only has to paint it
    if self.ui.rolling then
        pcall(self.getCoverFrameImage, self)
    end
    -- the cover text and the hero too. Called directly (no nextTick): done before the first page is painted
    for _i, mode in ipairs({ "cover", "hero" }) do
        local t0 = require("ui/time").now()
        pcall(self.buildBottomHero, self, mode, { prepare = true })
        timeLog(mode .. " prepared", string.format("%d ms", require("ui/time").to_ms(require("ui/time").since(t0))))
    end
    -- and the whole card once, in this same call (cover of the book, genre, fonts, picture on the cover): it is thrown
    -- away, so that the first east swipe finds everything already loaded
    local card_time = require("ui/time")
    local card_t0 = card_time.now()
    local card_ok, card_err = pcall(function()
        local content = self:buildCoverCardContent(false, true, nil,
            G_reader_settings:isTrue("genre_cover_cover_as_frame"))
        if content and content.free then content:free() end
    end)
    if not card_ok then logger.warn("pagetextinfo: could not prepare the cover card:", card_err) end
    timeLog("cover card prepared", string.format("%d ms", card_time.to_ms(card_time.since(card_t0))))
    PageTextInfo.closeReadingMotive()
    local _time = require("ui/time")
    local _t_ready = _time.now()
    if self.warmUpOnReady then self:warmUpOnReady() end
    ExitTiming.record("PageTextInfo.warmUpOnReady", _time.to_ms(_time.since(_t_ready)))
    ExitTiming.readerReady()
    -- self.ui.menu:registerToMainMenu(self)
    self.view:registerViewModule("pagetextinfo", self)
    self.initialized = true
    -- The size synced from another device is in pt: bring it back to the x-height (mm) saved with the book
    if self.restoreXHeight then
        require("ui/uimanager"):nextTick(function() pcall(self.restoreXHeight, self) end)
    end
    -- The bottom picture chosen in custombg (hero or cover text) is made now, before the first page is painted
    do
        local custombg = self.ui and self.ui.custombg
        local mode = custombg and custombg.getBottomMode and custombg:getBottomMode()
        if mode then pcall(self.buildBottomHero, self, mode) end
    end
    -- The bottom center tap is ours, also when bookends' own zone would be reached first
    self:takeOverBookendsFooterTap()
    self.ui.view:registerViewModule("memory_readout", { paintTo = function(_, bb)
        if PageTextInfo.show_memory then self:paintMemory(bb) end
    end })
    if PageTextInfo.show_memory then self:startMemoryTick() end
    local rolling = self.ui.rolling
    if rolling then
        local orig = rolling.onUpdatePos
        rolling.onUpdatePos = function(r, force)
            local show = r.batched_update_count == 0 and not self.ui.postReaderReadyCallback
                and self.ui.document and not self.ui.document:isPartialRerenderingEnabled()
            local cover = false
            if show then
                local ok, res = pcall(function() return self.ui.showBookLoadCover and self.ui:showBookLoadCover() end)
                cover = ok and res
                if not ok then require("logger").warn("COVER error", res) end
                if not cover then self:onShowReadingMotive(true) end
            end
            local ret = orig(r, force)
            if cover then self.ui.closeBookLoadCover() elseif show then PageTextInfo.closeReadingMotive() end
            return ret
        end
    end
    -- Lets the top bar be fully hidden (third mode of cycleTopBarMode)
    pcall(self.installTopBarHiddenPaint, self)
    -- Top bar indicators computed again every time custombg repaints (picture changed with the tap, etc.)
    pcall(self.installCustomBgIndicatorRefresh, self)


    -- This is just for Android devices, at least the Boox Palma
    -- We have self.ui.gestures.ignore_hold_corners == true
    -- We exit from KOReader and for some reason KOReader is stopped or we stop it
    -- When we come back to KOReader and we open a document, the top bar lock icon is on
    -- because self.ui.gestures.ignore_hold_corners is still true so we set it always to be false when opening the document
    if Device:isAndroid() then
        self.ui.gestures:onIgnoreHoldCorners(false)
    end
    -- Every document opens with the double tap detection disabled (fast page turns).
    -- onCloseDocument() leaves it enabled again, so this is the only place that sets the default.
    self:setDoubleTapDisabled(true)
    -- self.insertSession = function()
    --     if self.ui.statistics then
    --         if self.ui.statistics:insertSession() and self.view.topbar.is_enabled then
    --             self.view.topbar:resetSession()
    --             self.view.topbar:toggleBar()
    --             UIManager:setDirty(self.view.dialog, "ui")
    --         end
    --     end
    --     UIManager:scheduleIn(600, self.insertSession)
    -- end
    -- UIManager:unschedule(self.insertSession)
    -- UIManager:scheduleIn(600, self.insertSession)
end

-- Margin adjustment (moved here from ReaderUI:onAdjustMarginsTopbar and TopBar:onAdjustMarginsTopbar)

-- Presets cycled through by the margin adjustment (tap top left), whatever bars are on.
-- Format: { left, top, right, bottom } in configurable units (unscaled).
-- The presets only set the margins: the font size is never changed (it used to be set to a target x-height).
--   1 = minimal margins, 15 everywhere
--   2 = normal margins (35/50)
--   3 = a little bit wider margins, keeping the ~sqrt(2) proportion (60/42 = 1.43, same as 50/35)
--   4 = big side margins (100) to get a narrow text column, top/bottom as preset 2 (50/50).
--       hidden_top_bottom: top and bottom used instead when the top bar is in the "hidden" mode.
-- With a custombg picture at the bottom (image, hero, cover text) the bottom margin is the picture one.
-- The left and right margins are different in every preset: they are what tells which preset is on
-- (margins not matching any preset: the next tap goes to preset 1).
PageTextInfo.margin_presets = {
    { 15, 15, 15, 15 },
    { 35, 50, 35, 50 },
    { 42, 60, 42, 60 },
    { 100, 50, 100, 50, hidden_top_bottom = 15 },
}

-- Bottom margin while custombg shows a picture (configurable units, unscaled):
--   hero / cover text: the real height of the picture + picture_bottom_air, so the text ends just above it
--   background image: picture_bottom_margin
PageTextInfo.picture_bottom_margin = 60
PageTextInfo.picture_bottom_air = 4

-- Smallest bottom margin (unscaled units) whose text area ends at least px pixels above the screen bottom.
-- ReaderTypeset:onSetPageMargins uses Screen:scaleBySize(margin) (rounded up).
-- The footer is not taken into account: the margin depends only on the picture.
-- Before, the footer height was subtracted when the footer did not overlap the text ("Overlap status bar" off):
-- local footer = self.view and self.view.footer
-- if footer and not footer.reclaim_height and footer.getHeight then
--     px = px - (footer:getHeight() or 0)
-- end
function PageTextInfo:pxToBottomMargin(px)
    if px <= 0 then return 0 end
    local per100 = Screen:scaleBySize(100)
    local u = math.max(0, math.floor(px * 100 / per100) - 2)
    while Screen:scaleBySize(u) < px do u = u + 1 end
    while u > 0 and Screen:scaleBySize(u - 1) >= px do u = u - 1 end
    return u
end

-- Bottom margin to use with the current custombg picture, or nil when there is no picture.
function PageTextInfo:getPictureBottomMargin()
    local custombg = self.ui and self.ui.custombg
    if not custombg then return nil end
    if self:isCustomBgPictureOff(custombg) then return nil end   -- switched off: nothing at the bottom
    if custombg.getBottomMode then
        local ok, mode = pcall(custombg.getBottomMode, custombg)
        if ok and mode ~= nil then
            -- The hero is built here only once per mode: if it cannot be built for this book (no cover, no
            -- hero), it is not tried again on every call (the top bar indicator asks on every page turn, and a
            -- failed build each time made the page turn slower). onPageUpdate keeps trying with its own calls,
            -- and when one works bottom_picture_px is set and this is not needed any more
            if not self.bottom_picture_px and self._bottom_hero_failed_mode ~= mode then
                local ok_build, built = pcall(self.buildBottomHero, self, mode)
                if not (ok_build and built) then
                    self._bottom_hero_failed_mode = mode
                end
            end
            if self.bottom_picture_px then
                return self:pxToBottomMargin(self.bottom_picture_px) + PageTextInfo.picture_bottom_air
            end
            return PageTextInfo.picture_bottom_margin
        end
    end
    if custombg.getCurrentDocBg then
        local ok, bg = pcall(custombg.getCurrentDocBg, custombg)
        if ok and bg ~= nil then
            -- Strip background: the margin is measured from the real height of the strip (like the hero), so the text ends
            -- just above it on any screen. Backgrounds that are not a bottom strip keep the fixed margin.
            if custombg.getBackgroundBottomPx then
                local ok_px, px = pcall(custombg.getBackgroundBottomPx, custombg)
                if ok_px and px and px > 0 then
                    return self:pxToBottomMargin(px) + PageTextInfo.picture_bottom_air
                end
            end
            return PageTextInfo.picture_bottom_margin
        end
    end
    return nil
end

function PageTextInfo:keepBottomMargin()
    return self:getPictureBottomMargin() ~= nil
end

-- Index of the preset matching the current margins, or nil if none does.
-- Only left and right are compared (they are different in every preset): top and bottom can change
-- (custombg picture, "hidden" top bar, west-north multiswipe) and the preset must still be recognized.
function PageTextInfo:getCurrentPresetIndex()
    local cfg = self.ui.document.configurable
    local h = cfg.h_page_margins
    if not h then return nil end
    for i, p in ipairs(PageTextInfo.margin_presets) do
        if h[1] == p[1] and h[2] == p[3] then
            return i
        end
    end
end

-- All four margins in ONE event: horizontal and top/bottom sent apart made KOReader lay out the book twice
function PageTextInfo:setAllMargins(left, top, right, bottom)
    local typeset = self.ui.typeset
    if top ~= bottom then
        -- as ReaderTypeset:onSetPageTopAndBottomMargin does, "Sync T/B margins" goes off when they differ
        typeset.sync_t_b_page_margins = false
        typeset.configurable.sync_t_b_page_margins = 0
    end
    typeset.unscaled_margins = { left, top, right, bottom }
    local t0 = require("ui/time").now()
    UIManager:sendEvent(Event:new("SetPageMargins", typeset.unscaled_margins))
    timeLog("margins + layout", string.format("%d ms", require("ui/time").to_ms(require("ui/time").since(t0))))
end

-- Applies { left, top, right, bottom }. Returns true if anything changed.
-- With a custombg picture the bottom margin is getPictureBottomMargin(), whatever t says.
function PageTextInfo:applyMargins(t)
    local cfg = self.ui.document.configurable
    local left, top, right, bottom = t[1], t[2], t[3], t[4]
    local picture_bottom = self:getPictureBottomMargin()
    if picture_bottom then bottom = picture_bottom end
    local h = cfg.h_page_margins
    if cfg.t_page_margin == top and cfg.b_page_margin == bottom
        and h and h[1] == left and h[2] == right then
        return false
    end
    local side_margins = { left, right }
    cfg.t_page_margin = top
    cfg.b_page_margin = bottom
    cfg.h_page_margins = side_margins
    self:setAllMargins(left, top, right, bottom)
    return true
end

-- Same event name as before, so gestures/dispatcher actions keep working.
-- Tap top left: always the next preset (1 -> 2 -> 3 -> 4 -> 1), only its margins (the font size is not changed);
-- its number is shown big over the page for a moment. Top bar and footer are not looked at. Preset 4 (narrow column) with the top bar
-- "hidden": top and bottom 15. A custombg picture at the bottom sets the
-- bottom margin (applyMargins).
function PageTextInfo:onAdjustMarginsTopbar()
    if not self.ui.rolling then return end
    local presets = PageTextInfo.margin_presets
    local idx = self:getCurrentPresetIndex()
    local next_idx = idx and (idx % #presets) + 1 or 1
    local p = presets[next_idx]
    local t = { p[1], p[2], p[3], p[4] }
    if p.hidden_top_bottom and self.view and self.view.topbar and self:getTopBarMode() == "hidden" then
        t[2], t[4] = p.hidden_top_bottom, p.hidden_top_bottom
    end
    self:applyMargins(t)
    -- the number of the preset big over the page, same style and fade as the frontlight "Off" (showSessionOverlay)
    self:showSessionOverlay({ tostring(next_idx) })
    return true
end

-- West-north multiswipe: the bottom margin, the same one the margin adjustment (tap top left) gives:
--   custombg picture on (image, hero, cover text) -> margin for the picture
--   top bar "hidden" and a preset with hidden_top_bottom (preset 4, narrow column) -> that value
--   otherwise -> bottom of the current preset
-- The top margin is changed only for a preset with hidden_top_bottom (preset 4): its top depends on the top bar
-- mode (hidden -> hidden_top_bottom, otherwise the top of the preset), so after switching the bar on or off the
-- gesture puts the right one. With the other presets the top stays as it is.
-- Left and right stay as they are; the preset and the font are not changed.
function PageTextInfo:onAdjustBottomMargin()
    local ui = self.ui
    if not ui.rolling then return true end
    local cfg = ui.document.configurable
    -- A frame background: the four margins follow the frame (measured by custombg). A strip, or no picture: as below.
    local custombg = self.ui and self.ui.custombg
    if custombg and custombg.getBackgroundInsets and not self:isCustomBgPictureOff(custombg) then
        local ok_f, ins = pcall(custombg.getBackgroundInsets, custombg)
        if ok_f and ins and ins.kind == "frame" then
            local air = PageTextInfo.picture_bottom_air
            local left = self:pxToBottomMargin(ins.left) + air
            local right = self:pxToBottomMargin(ins.right) + air
            local top = self:pxToBottomMargin(ins.top) + air
            local bottom = self:pxToBottomMargin(ins.bottom) + air
            local h = cfg.h_page_margins
            if cfg.t_page_margin == top and cfg.b_page_margin == bottom and h and h[1] == left and h[2] == right then
                return true
            end
            local side_margins = { left, right }
            cfg.t_page_margin = top
            cfg.b_page_margin = bottom
            cfg.h_page_margins = side_margins
            self:setAllMargins(left, top, right, bottom)
            return true
        end
    end
    -- the preset is recognized by its left and right margins
    local p = PageTextInfo.margin_presets[self:getCurrentPresetIndex() or 1]
    local hidden = p.hidden_top_bottom and self.view and self.view.topbar and self:getTopBarMode() == "hidden"

    local bottom = self:getPictureBottomMargin()
    if not bottom then
        bottom = hidden and p.hidden_top_bottom or p[4]
    end
    local top = cfg.t_page_margin
    if p.hidden_top_bottom then
        top = hidden and p.hidden_top_bottom or p[2]
    end

    if cfg.b_page_margin == bottom and cfg.t_page_margin == top then return true end
    cfg.t_page_margin = top
    cfg.b_page_margin = bottom
    -- top and bottom together: sent alone, "Sync T/B margins" would also change the other one
    local typeset = ui.typeset
    if typeset and typeset.onSetPageTopAndBottomMargin and top ~= nil then
        UIManager:sendEvent(Event:new("SetPageTopAndBottomMargin", { top, bottom }))
    else
        if top ~= nil then UIManager:sendEvent(Event:new("SetPageTopMargin", top)) end
        UIManager:sendEvent(Event:new("SetPageBottomMargin", bottom))
    end
    return true
end

-- Switch the widget time overlay on/off from the menu entry (same flag the "×" of the overlay switches off)

-- ===== Legibility grade =====
-- The top bar owns everything about legibility through its object topbar.legi (typography.lua, which uses legibility.lua):
-- measuring the page, the tracker, the line spacing lF, the x-height checked against the page and the averages of the
-- reading session. These are only doors to it, with the names the rest of the plugin (word counter banner, settings
-- menu, big message) and the statistics plugin use. Shown big over the page like "Off" / "Double tap on": on demand
-- with the swipe down and, with "Legibility after typesetting changes" on, after every typesetting change.
local function topbarOf(self)
    local tb = self.view and self.view.topbar
    local legi = tb and tb.legi
    if legi and legi.measureLegibility then return legi end
end

-- Measures the current page (through the top bar). Returns the tracker, also kept in self.legibility
function PageTextInfo:measureLegibility()
    local tb = topbarOf(self)
    if not tb then return nil end
    local t = tb:measureLegibility()
    self.legibility = tb.legibility
    return t
end

function PageTextInfo:getMeasuredLeading()
    local tb = topbarOf(self)
    return tb and tb:getMeasuredLeading() or nil
end

function PageTextInfo:getVerifiedXHeightMm()
    local tb = topbarOf(self)
    if not tb then return nil end
    return tb:getVerifiedXHeightMm()
end

function PageTextInfo:getSessionTypography(start_time)
    local tb = topbarOf(self)
    return tb and tb:getSessionTypography(start_time) or nil
end

function PageTextInfo:refreshTopBarLeading()
    local tb = topbarOf(self)
    if tb then tb:refreshLegibilityFigures() end
end

-- Measures and shows the grade big over the page. on_demand: "No data" is said too (after a typesetting change
-- nothing is shown when the page cannot be measured)
function PageTextInfo:showLegibility(on_demand)
    if self._legibility_check then
        UIManager:unschedule(self._legibility_check)
        self._legibility_check = nil
    end
    local ok, tracker = pcall(self.measureLegibility, self)
    if not ok then
        require("logger").warn("PageTextInfo legibility:", tracker)
        tracker = nil
    end
    if tracker and tracker.metrics then self:refreshTopBarLeading() end
    local texts
    if tracker and tracker.result then
        texts = tracker:overlayTexts()
    elseif on_demand then
        texts = { _("No data") }
    else
        return
    end
    -- and the figures of the word counter banner (wordcount_overlay.lua): lines and words of the page, characters
    -- of the first and the longest line with its rating, and the session
    local okw, info = pcall(function() return require("wordcount_overlay").pageInfo(self) end)
    if okw and info then
        texts[#texts + 1] = info.page
        if info.chars then texts[#texts + 1] = info.chars end
        if info.session then texts[#texts + 1] = info.session end
    elseif not okw then
        require("logger").warn("PageTextInfo legibility, word counts:", info)
    end
    self:showSessionOverlay(texts)
end

-- Sent by ReaderRolling when the book has been rendered again with other settings. The page is measured a moment
-- later, when it is already painted; several changes in a row (tapping + + +) show only the last one
function PageTextInfo:onDocumentRerendered()
    if not self.initialized or not self.settings:nilOrTrue("legibility_on_typesetting") then return end
    if self._legibility_check then UIManager:unschedule(self._legibility_check) end
    self._legibility_check = function()
        self._legibility_check = nil
        self:showLegibility(false)
    end
    UIManager:scheduleIn(1, self._legibility_check)
end
-- With partial rerendering (KOReader's default) a setting change does not send "DocumentRerendered" but this one
PageTextInfo.onDocumentPartiallyRerendered = PageTextInfo.onDocumentRerendered

function PageTextInfo:onPageUpdate(pageno)
    -- Avoid double execution when loading document
    if not self.initialized then return end

    -- the bottom picture (if chosen in custombg) is built again so its progress and time left advance with the page
    local custombg = self.ui and self.ui.custombg
    local bottom_mode = custombg and custombg.getBottomMode and custombg:getBottomMode()
    if bottom_mode then
        self:buildBottomHero(bottom_mode, { page_turn = true })
    end

    if self.settings:isTrue("highlight_all_words_vocabulary_builder_and_notes") and not self.ui.searching and util.getFileNameSuffix(self.ui.document.file) == "epub" then
        self:updateWordsVocabulary()
    end
    if (self.settings:isTrue("highlight_all_notes_and_allow_to_edit_them_on_tap") or self.settings:isTrue("highlight_all_words_vocabulary_builder_and_notes")) and not self.ui.searching and util.getFileNameSuffix(self.ui.document.file) == "epub" then
        self:updateNotes()
    end
end


-- function PageTextInfo:addToMainMenu(menu_items)
--     menu_items.hello_world = {
--         text = _("Hello World"),
--         -- in which menu this should be appended
--         sorting_hint = "more_tools",
--         -- a callback when tapping
--         callback = function()
--             UIManager:show(InfoMessage:new{
--                 text = _("Hello, plugin world"),
--             })
--         end,
--     }
-- end
-- MONKEY PATCHES -----------------------------------------------------------------------------
-- A function is "original" when it is defined in the file where KOReader defines it. If it is
-- defined anywhere else (a plugin, a user patch, a wrapper made at run time...) somebody replaced
-- it. The chain of wrappers is followed through the upvalues they keep to call the previous one
-- (orig, orig_show, raw, old...). Patches made inside the original file itself cannot be seen.
local function wrappedFunction(f)
    local i = 1
    while true do
        local name, value = debug.getupvalue(f, i)
        if not name then return nil end
        if type(value) == "function" then
            local n = name:lower()
            if n:find("orig", 1, true) or n:find("^raw") or n:find("^old") or n:find("^prev") then
                return value
            end
        end
        i = i + 1
    end
end

local function shortSource(info)
    if info.what == "C" then return "C function" end
    local src = info.short_src or "?"
    src = src:match("([^/]+/[^/]+)$") or src
    return src .. ":" .. (info.linedefined or 0)
end

local function isExpected(info, expected)
    if expected == "C" then return info.what == "C" end
    if info.what == "C" then return false end
    local src = info.short_src or ""
    if type(expected) == "string" then expected = { expected } end
    for _, e in ipairs(expected) do
        if src:find(e, 1, true) then return true end
    end
    return false
end

-- Returns the list of wrappers found over the original (empty = not patched) and
-- whether the original was reached at the end of the chain
local function inspectFunction(f, expected)
    local chain, seen, cur = {}, {}, f
    for _ = 1, 8 do
        if type(cur) ~= "function" or seen[cur] then break end
        seen[cur] = true
        local info = debug.getinfo(cur, "S")
        if not info then break end
        if isExpected(info, expected) then return chain, true end
        chain[#chain + 1] = shortSource(info)
        if info.what == "C" then break end
        cur = wrappedFunction(cur)
    end
    return chain, false
end

function PageTextInfo:showMonkeyPatches()
    local targets = {}
    local function add(label, getter, expected)
        targets[#targets + 1] = { label = label, getter = getter, expected = expected }
    end
    local function loaded(modname, name)
        return function()
            local m = package.loaded[modname]
            return type(m) == "table" and m[name] or nil
        end
    end

    for _, name in ipairs({ "show", "close", "setDirty", "_repaint", "_refresh", "sendEvent",
                            "broadcastEvent", "nextTick", "tickAfterNext", "scheduleIn", "unschedule",
                            "getTopmostVisibleWidget", "_checkTasks", "handleInput" }) do
        add("UIManager:" .. name, function() return UIManager[name] end, "ui/uimanager.lua")
    end
    add("Widget:new", loaded("ui/widget/widget", "new"), "ui/widget/")
    add("Notification:notify", function() return Notification.notify end, "ui/widget/notification.lua")
    add("FileManager:setupLayout", function() return FileManager.setupLayout end, "apps/filemanager/filemanager.lua")
    add("FileManager:updateTitleBarPath", function() return FileManager.updateTitleBarPath end, "apps/filemanager/filemanager.lua")
    add("FileChooser:init", function() return FileChooser.init end, "ui/widget/filechooser.lua")
    add("Menu:init", loaded("ui/widget/menu", "init"), "ui/widget/menu.lua")
    add("ReaderUI:init", loaded("apps/reader/readerui", "init"), "apps/reader/readerui.lua")
    add("ReaderView:paintTo", loaded("apps/reader/modules/readerview", "paintTo"), "apps/reader/modules/readerview.lua")
    for _, name in ipairs({ "refresh", "refreshFullImp", "refreshPartialImp", "refreshUIImp", "refreshFlashUIImp",
                            "refreshFlashPartialImp", "refreshFastImp", "refreshA2Imp" }) do
        add("Screen:" .. name, function() return Screen[name] end, { "framebuffer", "device/screen" })
    end
    add("require", function() return require end, "C")
    add("dofile", function() return dofile end, "C")
    add("io.popen", function() return io.popen end, "C")
    add("os.execute", function() return os.execute end, "C")

    local patched, clean, missing = {}, {}, 0
    for __, t in ipairs(targets) do
        local ok, f = pcall(t.getter)
        if not ok or type(f) ~= "function" then
            missing = missing + 1
        else
            local chain, reached = inspectFunction(f, t.expected)
            if #chain == 0 then
                clean[#clean + 1] = t.label
            else
                -- from the outermost wrapper down to the original (or "?" if the chain was lost)
                patched[#patched + 1] = "• " .. t.label .. "\n    " .. table.concat(chain, "\n    → ")
                    .. "\n    → " .. (reached and _("original") or "?")
            end
        end
    end

    local lines = {
        T(_("%1 of %2 functions patched"), #patched, #patched + #clean),
        "",
    }
    if #patched > 0 then
        table.insert(lines, table.concat(patched, "\n"))
        table.insert(lines, "")
    end
    table.insert(lines, T(_("Not patched (%1): %2"), #clean, table.concat(clean, ", ")))
    if missing > 0 then
        table.insert(lines, "")
        table.insert(lines, T(_("Not found or not loaded: %1"), missing))
    end
    UIManager:show(TextViewer:new{
        title = _("Monkey patches"),
        text = table.concat(lines, "\n"),
        justified = false,
    })
end

-- ===== Note mark icon picker =====
-- Icon drawn by this plugin over words that have a note (drawXPointerSavedHighlightNotes).
-- Stored in G_reader_settings "highlight_note_mark_text" / "highlight_note_mark_size".
-- nil or "@stock" = the plugin's own default icon.
function PageTextInfo:getNoteMarkMenu()
    local DEFAULT_SIZE = 14
    local signs = {
        { "\u{F040}", _("Pencil") },
        { "\u{F02E}", _("Bookmark") },
        { "\u{F075}", _("Speech bubble") },
        { "\u{F005}", _("Star") },
        { "✎", "✎" }, { "✍", "✍" }, { "※", "※" }, { "¶", "¶" },
        { "†", "†" }, { "★", "★" }, { "◆", "◆" }, { "•", "•" }, { "*", "*" },
    }

    local function current()
        return G_reader_settings:readSetting("highlight_note_mark_text")
    end
    local function currentSize()
        return G_reader_settings:readSetting("highlight_note_mark_size") or DEFAULT_SIZE
    end
    -- Repaint the page so the change shows at once.
    local function refresh(touchmenu_instance)
        G_reader_settings:flush()
        if touchmenu_instance then touchmenu_instance:updateItems() end
        UIManager:setDirty("all", "ui")
    end
    local function choose(value, touchmenu_instance)
        G_reader_settings:saveSetting("highlight_note_mark_text", value)
        refresh(touchmenu_instance)
    end

    local items = {
        {
            text = _("Default icon"),
            checked_func = function() local sel = current(); return sel == nil or sel == "@stock" end,
            keep_menu_open = true,
            separator = true,
            callback = function(touchmenu_instance) choose("@stock", touchmenu_instance) end,
        },
    }
    local known = {}
    for __, s in ipairs(signs) do
        local sign, label = s[1], s[2]
        known[sign] = true
        table.insert(items, {
            text = sign == label and sign or (sign .. "  " .. label),
            checked_func = function()
                local sel = current()
                return sel == sign
            end,
            keep_menu_open = true,
            callback = function(touchmenu_instance) choose(sign, touchmenu_instance) end,
        })
    end
    table.insert(items, {
        text_func = function()
            local sel = current()
            if sel and sel ~= "@stock" and not known[sel] then
                return T(_("Custom: %1"), sel)
            end
            return _("Custom…")
        end,
        checked_func = function()
            local sel = current()
            return sel ~= nil and sel ~= "@stock" and not known[sel]
        end,
        keep_menu_open = true,
        separator = true,
        callback = function(touchmenu_instance)
            local InputDialog = require("ui/widget/inputdialog")
            local dialog
            dialog = InputDialog:new{
                title = _("Note mark: any character or short text"),
                input = (current() ~= "@stock" and current()) or "",
                buttons = {{
                    {
                        text = _("Cancel"),
                        id = "close",
                        callback = function() UIManager:close(dialog) end,
                    },
                    {
                        text = _("Save"),
                        is_enter_default = true,
                        callback = function()
                            local value = dialog:getInputText()
                            UIManager:close(dialog)
                            if value and value:match("%S") then
                                choose(value, touchmenu_instance)
                            end
                        end,
                    },
                }},
            }
            UIManager:show(dialog)
            dialog:onShowKeyboard()
        end,
    })
    local size_items = {}
    for __, size in ipairs({ 10, 12, 14, 16, 18, 20, 24, 28 }) do
        table.insert(size_items, {
            text = size == DEFAULT_SIZE and T(_("%1 (default)"), size) or tostring(size),
            checked_func = function() return currentSize() == size end,
            keep_menu_open = true,
            callback = function(touchmenu_instance)
                G_reader_settings:saveSetting("highlight_note_mark_size", size)
                refresh(touchmenu_instance)
            end,
        })
    end
    table.insert(items, {
        text_func = function() return T(_("Size: %1"), currentSize()) end,
        sub_item_table = size_items,
    })
    return items
end

-- BookLoadCover Plus (bookloadcover-plus.lua, a patch) exposes its menu as package.loaded["bookloadcover_menu"].
-- Its settings are offered here too, in both the file manager and the reader menus. nil if the patch is not loaded.
local function getBookLoadCoverMenuItem()
    local BookLoadCoverMenu = package.loaded["bookloadcover_menu"]
    if type(BookLoadCoverMenu) ~= "table" or not BookLoadCoverMenu.addToMainMenu then
        return nil
    end
    return {
        text = _("BookLoadCover Plus"),
        sub_item_table_func = function()
            local holder = {}
            BookLoadCoverMenu:addToMainMenu(holder)
            return holder.bookloadcover and holder.bookloadcover.sub_item_table or {}
        end,
    }
end

-- Menu entry "Pixel dashboard": its three panels (session_book_map.lua) and, for the color, those of the center tap.
-- Global settings, both on by default. The tone is the "Interface color" of the other views.
function PageTextInfo:pixelMenuItem(which)
    -- off_by_default: unchecked until the user turns it on
    local function toggle(text, key, enabled_func, off_by_default)
        return {
            text = text,
            enabled_func = enabled_func,
            checked_func = function()
                if off_by_default then return G_reader_settings:isTrue(key) end
                return G_reader_settings:nilOrTrue(key)
            end,
            callback = function()
                if off_by_default then
                    G_reader_settings:flipNilOrFalse(key)
                else
                    G_reader_settings:flipNilOrTrue(key)
                end
                G_reader_settings:flush()
                -- repaint the page and what is on it (topbar indicators, panels) with or without color
                local Common = package.loaded["reading_common"]
                if Common then Common.colorOn() end -- the shared colors follow the setting first
                UIManager:setDirty("all", "ui")
            end,
        }
    end
    if which == "color" then
        return toggle(_("Color in reading views"), "pagetextinfo_pixel_color",
            function() return PageTextInfo.screenHasColor() end)
    end
    return toggle(_("Pixel version of the book panel"), "pagetextinfo_pixel_dashboard", nil, true)
end

function PageTextInfo:addToMainMenu(menu_items)
    -- In books the double tap is disabled by this plugin at every open: grey out KOReader's own setting
    local double_tap = menu_items.screen_disable_double_tap
    if double_tap and self.ui.document then
        double_tap.enabled_func = function() return false end
    end
    -- If we don't want this being called for the filemanager, better to call self.ui.menu:registerToMainMenu(self) in the onReaderReady() event handler function
    -- Although we can set in the init() function and skip it like this:
    local FileManager = require("apps/filemanager/filemanager")
    local plugin = self
    if FileManager.instance then
        menu_items.pagetextinfo = {
            text = _("Page text info"),
            sorting_hint = "tools",
            sub_item_table ={
                {
                    text = _("Change bar menu"),
                    checked_func = function() return self.settings:isTrue("enable_change_bar_menu") end,
                    callback = function(touchmenu_instance)
                        local enable_change_bar_menu = not self.settings:isTrue("enable_change_bar_menu")
                        self.settings:saveSetting("enable_change_bar_menu", enable_change_bar_menu)
                        FileManager.hooked_fmSetupLayout = enable_change_bar_menu
                        FileManager.setupLayout = PageTextInfo.setupLayout
                        FileManager.updateTitleBarPath = PageTextInfo.updateTitleBarPath
                        if enable_change_bar_menu then
                            FileManager.setupLayout = FileManager.setupLayout
                            FileManager.updateTitleBarPath = FileManager.updateTitleBarPath
                        else
                            FileManager.setupLayout = _FileManager_setupLayout_orig
                            FileManager.updateTitleBarPath = _FileManager_updateTitleBarPath_orig
                        end
                        if self.settings:isTrue("enable_no_bar_menu") then
                            _original_setupLayout = nil
                            _original_filechooser_init = nil
                            plugin:_hookSetupLayout()
                        end
                        -- local ok, err = pcall(dofile, "plugins/pagetextinfo.koplugin/patch.lua")
                        --FileManager.instance:setupLayout()
                        --FileManager.instance:updateTitleBarTitle(true)
                        self.settings:flush()
                        --FileManager:onClose() -- No need to close. The instance will be closed whe calling the showFiles() function
                        local path = FileManager.instance.file_chooser.path
                        if path:match("✪ Collections") then
                            path = G_reader_settings:readSetting("home_dir")
                        end
                        touchmenu_instance:closeMenu()
                        --self.ui.menu:onCloseFileManagerMenu()
                        local cur_page = FileManager.instance.file_chooser.page
                        FileManager:showFiles(path)
                        FileManager.instance.file_chooser:onGotoPage(cur_page)
                        --self.ui.menu:exitOrRestart(nil, true)
                        --UIManager:restartKOReader()
                        --FileManager:onRefresh()
                        return true
                    end,
                },
                {
                  text = _("No bar menu"),
                    checked_func = function() return self.settings:isTrue("enable_no_bar_menu") end,
                    enabled_func = function()
                        local tb = G_reader_settings:readSetting("shortcutstoolbar_fb")
                        return tb == nil or tb.enabled == true
                    end,
                    callback = function(touchmenu_instance)
                        local enable_no_bar_menu = not self.settings:isTrue("enable_no_bar_menu")
                        self.settings:saveSetting("enable_no_bar_menu", enable_no_bar_menu)
                        self.settings:flush()
                        if enable_no_bar_menu then
                            plugin:_hookSetupLayout()
                        else
                            plugin:_unhookSetupLayout()
                        end
                        local path = FileManager.instance.file_chooser.path
                        if path:match("✪ Collections") then
                            path = G_reader_settings:readSetting("home_dir")
                        end
                        touchmenu_instance:closeMenu()
                        local cur_page = FileManager.instance.file_chooser.page
                        FileManager:showFiles(path)  -- esto llama setupLayout ya sin hook
                        FileManager.instance.file_chooser:onGotoPage(cur_page)
                        return true
                    end,
                },
                {
                  text = _("No pager"),
                    checked_func = function() return self.settings:isTrue("enable_no_pager") end,
                    callback = function(touchmenu_instance)
                        local enable_no_pager = not self.settings:isTrue("enable_no_pager")
                        self.settings:saveSetting("enable_no_pager", enable_no_pager)
                        self.settings:flush()
                        local path = FileManager.instance.file_chooser.path
                        if path:match("✪ Collections") then
                            path = G_reader_settings:readSetting("home_dir")
                        end
                        touchmenu_instance:closeMenu()
                        local cur_page = FileManager.instance.file_chooser.page
                        FileManager:showFiles(path)  -- esto llama setupLayout ya sin hook
                        FileManager.instance.file_chooser:onGotoPage(cur_page)
                        return true
                    end,
                },
                self:overlayColorMenuItem(),
                self:uiColorMenuItem(),
                self:pixelMenuItem("color"),
                self:pixelMenuItem(),
                {
                    text_func = function()
                        return T(_("Big texts duration: %1 s"), self:getOverlayHold())
                    end,
                    help_text = _([[Seconds the big texts over the page (frontlight "Off", profiles / margin preset, double tap on/off, clock / session time / wpm) stay fully visible before the fade out starts (or before they go away, if the fade out is unchecked).]]),
                    sub_item_table_func = function()
                        local items = {}
                        for _i, h in ipairs(PageTextInfo.session_overlay_holds) do
                            items[#items + 1] = {
                                text = T(_("%1 s"), h) .. (h == PageTextInfo.session_overlay_cfg.hold and " (" .. _("default") .. ")" or ""),
                                radio = true,
                                checked_func = function() return self:getOverlayHold() == h end,
                                callback = function()
                                    self.settings:saveSetting("overlay_hold", h)
                                    self.settings:flush()
                                    self:showSessionOverlay({ T(_("%1 s"), h) }) -- preview
                                end,
                            }
                        end
                        return items
                    end,
                },
                {
                    text = _("Diagnostic timing"),
                    checked_func = function() return G_reader_settings:isTrue("diagtiming_enabled") end,
                    help_text = _([[Log (as warnings) any require(), scheduled callback, event dispatch or screen refresh slower than 15 ms.]]),
                    callback = function()
                        local enable = not G_reader_settings:isTrue("diagtiming_enabled")
                        G_reader_settings:saveSetting("diagtiming_enabled", enable)
                        G_reader_settings:flush()
                        local Event = require("ui/event")
                        UIManager:broadcastEvent(Event:new("DiagTimingToggled", enable))
                        return true
                    end,
                },
                {
                    text = _("Crash log overlay"),
                    checked_func = function() return G_reader_settings:isTrue("crashlog_enabled") end,
                    help_text = _([[Show the last lines of crash.log, updated live, on every screen.]]),
                    callback = function()
                        local enable = not G_reader_settings:isTrue("crashlog_enabled")
                        G_reader_settings:saveSetting("crashlog_enabled", enable)
                        G_reader_settings:flush()
                        local Event = require("ui/event")
                        UIManager:broadcastEvent(Event:new("CrashLogToggled", enable))
                        return true
                    end,
                },
                -- Menu entry
                {
                    text = _("Memory overlay"),
                    checked_func = function() return G_reader_settings:isTrue("memoryoverlay_enabled") end,
                    help_text = _([[Show the memory of KOReader (Lua heap, resident memory, free memory), updated live, on every screen.]]),
                    callback = function()
                        local enable = not G_reader_settings:isTrue("memoryoverlay_enabled")
                        G_reader_settings:saveSetting("memoryoverlay_enabled", enable)
                        G_reader_settings:flush()
                        local Event = require("ui/event")
                        UIManager:broadcastEvent(Event:new("MemoryOverlayToggled", enable))
                        return true
                    end,
                },
                {
                    text = _("Widget time overlay"),
                    checked_func = function() return G_reader_settings:isTrue("widgettimeoverlay_enabled") end,
                    help_text = _([[Show how long each widget takes to be created (name and ms), live, in a scrollable window on every screen. Nothing is measured while it is off.]]),
                    callback = function()
                        local enable = not G_reader_settings:isTrue("widgettimeoverlay_enabled")
                        G_reader_settings:saveSetting("widgettimeoverlay_enabled", enable)
                        G_reader_settings:flush()
                        local Event = require("ui/event")
                        UIManager:broadcastEvent(Event:new("WidgetTimeOverlayToggled", enable))
                        return true
                    end,
                },
                {
                    text = _("Refresh overlay"),
                    checked_func = function() return G_reader_settings:isTrue("refreshoverlay_enabled") end,
                    help_text = _([[Show the screen refreshes of UIManager (setDirty calls and the refreshes really sent, with mode, region and caller), live, in a scrollable window on every screen. Needs the refresh_logger hook in uimanager.lua. Nothing is hooked while it is off.]]),
                    callback = function()
                        local enable = not G_reader_settings:isTrue("refreshoverlay_enabled")
                        G_reader_settings:saveSetting("refreshoverlay_enabled", enable)
                        G_reader_settings:flush()
                        local Event = require("ui/event")
                        UIManager:broadcastEvent(Event:new("RefreshOverlayToggled", enable))
                        return true
                    end,
                },
                {
                    text = _("Exit timing"),
                    checked_func = function() return G_reader_settings:isTrue("exittiming_enabled") end,
                    help_text = _([[Print (stdout) where the time goes when a book is opened or closed and the file manager is built again: plugin init, reader close and file manager creation. Nothing is hooked while it is off.]]),
                    callback = function()
                        local enable = not G_reader_settings:isTrue("exittiming_enabled")
                        G_reader_settings:saveSetting("exittiming_enabled", enable)
                        G_reader_settings:flush()
                        local Event = require("ui/event")
                        UIManager:broadcastEvent(Event:new("ExitTimingToggled", enable))
                        return true
                    end,
                },
                self:getGestureTimesMenuItem(),
                {
                    text = _("Monkey patches"),
                    help_text = _([[Check the most important functions (UIManager, Widget, FileManager, Screen refreshes, require...) and show which ones have been replaced by something other than the original KOReader source, with the file and line of every wrapper.]]),
                    callback = function(touchmenu_instance)
                        if touchmenu_instance and touchmenu_instance.closeMenu then touchmenu_instance:closeMenu() end
                        self:showMonkeyPatches()
                        return true
                    end,
                },
                {
                    text = _("Enable devices flashes tweaks"),
                    checked_func = function() return self.settings:isTrue("enable_devices_flashes_tweaks") end,
                    help_text = _([[Some tweaks to fix the different issues for the different devices when flashing elements in the UI.

This is to be active only if the option flash buttons and menu items or the option allow to flash some elements are checked.]]),
                    callback = function()
                        local enable_devices_flashes_tweaks = not self.settings:isTrue("enable_devices_flashes_tweaks")
                        self.settings:saveSetting("enable_devices_flashes_tweaks", enable_devices_flashes_tweaks)
                        self.settings:flush()
                        return true
                    end,
                },
                {
                    text = _("Enable extra refreshes"),
                    checked_func = function() return self.settings:isTrue("enable_extra_refreshes") end,
                    help_text = _([[Allow extra refreshes which will work as an alternative or in addition to the option avoid mandatory black flashes in UI if it is enabled.]]),
                    callback = function()
                        local enable_extra_refreshes = not self.settings:isTrue("enable_extra_refreshes")
                        self.settings:saveSetting("enable_extra_refreshes", enable_extra_refreshes)
                        self.settings:flush()
                        return true
                    end,
                },
                {
                    text = _("Compact menu style"),
                    help_text = _([[Shorter menu rows, the Tools tab in groups and a thinner tab bar. Takes effect after a restart.]]),
                    checked_func = function() return G_reader_settings:isTrue("pagetextinfo_menu_style") end,
                    callback = function()
                        G_reader_settings:flipNilOrFalse("pagetextinfo_menu_style")
                        UIManager:askForRestart()
                    end,
                },
                {
                    text = _("Enable minimum flashes"),
                    checked_func = function() return self.settings:isTrue("enable_minimum_flashes") end,
                    help_text = _([[Allow to flash some elements like quick menu buttons even though the option flash buttons and menu items is not checked.]]),
                    callback = function()
                        local enable_minimum_flashes = not self.settings:isTrue("enable_minimum_flashes")
                        self.settings:saveSetting("enable_minimum_flashes", enable_minimum_flashes)
                        self.settings:flush()
                        return true
                    end,
                },
                {
                    text = _("Enable extra tweaks"),
                    checked_func = function() return self.settings:isTrue("enable_extra_tweaks") end,
                    help_text = _([[Extra tweaks to have them all gathered under a setting.]]),
                    callback = function(touchmenu_instance)
                        local enable_extra_tweaks = not self.settings:isTrue("enable_extra_tweaks")
                        self.settings:saveSetting("enable_extra_tweaks", enable_extra_tweaks)
                        self.settings:flush()

                        local path = FileManager.instance.file_chooser.path
                        if path:match("✪ Collections") then
                            path = G_reader_settings:readSetting("home_dir")
                        end
                        touchmenu_instance:closeMenu()
                        --self.ui.menu:onCloseFileManagerMenu()
                        local cur_page = FileManager.instance.file_chooser.page
                        FileManager:showFiles(path)
                        FileManager.instance.file_chooser:onGotoPage(cur_page)
                        return true
                    end,
                },
                {
                    text = _("Enable extra tweaks list menu view"),
                    checked_func = function() return self.settings:isTrue("enable_extra_tweaks_list_menu_view") end,
                    help_text = _([[Extra tweaks list menu view.]]),
                    callback = function(touchmenu_instance)
                        local enable_extra_tweaks_list_menu_view = not self.settings:isTrue("enable_extra_tweaks_list_menu_view")
                        self.settings:saveSetting("enable_extra_tweaks_list_menu_view", enable_extra_tweaks_list_menu_view)
                        self.settings:flush()

                        local path = FileManager.instance.file_chooser.path
                        if path:match("✪ Collections") then
                            path = G_reader_settings:readSetting("home_dir")
                        end
                        touchmenu_instance:closeMenu()
                        --self.ui.menu:onCloseFileManagerMenu()
                        local cur_page = FileManager.instance.file_chooser.page
                        FileManager:showFiles(path)
                        FileManager.instance.file_chooser:onGotoPage(cur_page)
                        return true
                    end,
                },
                {
                    text = _("Enable extra tweaks mosaic view"),
                    checked_func = function() return self.settings:isTrue("enable_extra_tweaks_mosaic_view") end,
                    help_text = _([[Extra tweaks mosaic view.]]),
                    callback = function()
                        local enable_extra_tweaks_mosaic_view = not self.settings:isTrue("enable_extra_tweaks_mosaic_view")
                        self.settings:saveSetting("enable_extra_tweaks_mosaic_view", enable_extra_tweaks_mosaic_view)
                        self.settings:flush()

                        local FileManager = require("apps/filemanager/filemanager").instance
                        if FileManager then
                            --FileManager:onRefresh()
                            local path = FileManager.instance.file_chooser.path
                            --FileManager:setupLayout()
                            FileManager.instance.file_chooser:changeToPath(path)
                        end
                        return true
                    end,
                },
                {
                    text = _("Enable rounded corners mosaic view"),
                    checked_func = function() return self.settings:isTrue("enable_rounded_corners") end,
                    help_text = _([[Rounded corners in mosaic view.]]),
                    callback = function()
                        local enable_rounded_corners = not self.settings:isTrue("enable_rounded_corners")
                        self.settings:saveSetting("enable_rounded_corners", enable_rounded_corners)
                        self.settings:flush()

                        local FileManager = require("apps/filemanager/filemanager").instance
                        if FileManager then
                            --FileManager:onRefresh()
                            local path = FileManager.instance.file_chooser.path
                            --FileManager:setupLayout()
                            FileManager.instance.file_chooser:changeToPath(path)
                        end
                        return true
                    end,
                },
                {
                    text = _("Covers in folders"),
                    checked_func = function() return self.settings:isTrue("covers_in_folders") end,
                    help_text = _([[Covers in folders.]]),
                    callback = function()
                        local covers_in_folders = not self.settings:isTrue("covers_in_folders")
                        self.settings:saveSetting("covers_in_folders", covers_in_folders)
                        self.settings:flush()

                        local FileManager = require("apps/filemanager/filemanager").instance
                        if FileManager then
                            --FileManager:onRefresh()
                            local path = FileManager.instance.file_chooser.path
                            --FileManager:setupLayout()
                            FileManager.instance.file_chooser:changeToPath(path)
                        end
                        return true
                    end,
                },
                {
                    text = _("Covers in grid mode"),
                    checked_func = function() return self.settings:isTrue("covers_grid_mode") end,
                    help_text = _([[Covers in grid mode.]]),
                    callback = function()
                        local covers_grid_mode = not self.settings:isTrue("covers_grid_mode")
                        self.settings:saveSetting("covers_grid_mode", covers_grid_mode)
                        self.settings:flush()

                        local FileManager = require("apps/filemanager/filemanager").instance
                        if FileManager then
                            --FileManager:onRefresh()
                            local path = FileManager.instance.file_chooser.path
                            --FileManager:setupLayout()
                            FileManager.instance.file_chooser:changeToPath(path)
                        end
                        return true
                    end,
                },
                {
                    text = _("Draw borders on mosaic cover overlays"),
                    checked_func = function() return self.settings:isTrue("draw_borders_mosaic_overlays") end,
                    help_text = _([[Draw borders on mosaic cover overlays.]]),
                    callback = function()
                        local draw_borders_mosaic_overlays = not self.settings:isTrue("draw_borders_mosaic_overlays")
                        self.settings:saveSetting("draw_borders_mosaic_overlays", draw_borders_mosaic_overlays)
                        self.settings:flush()

                        local FileManager = require("apps/filemanager/filemanager").instance
                        if FileManager then
                            --FileManager:onRefresh()
                            local path = FileManager.instance.file_chooser.path
                            --FileManager:setupLayout()
                            FileManager.instance.file_chooser:changeToPath(path)
                        end
                        return true
                    end,
                },
                {
                    text = _("Invert covers stack"),
                    checked_func = function() return self.settings:isTrue("invert_covers_stack") end,
                    help_text = _([[Invert covers stack.]]),
                    callback = function()
                        local invert_covers_stack = not self.settings:isTrue("invert_covers_stack")
                        self.settings:saveSetting("invert_covers_stack", invert_covers_stack)
                        self.settings:flush()

                        local FileManager = require("apps/filemanager/filemanager").instance
                        if FileManager then
                            --FileManager:onRefresh()
                            local path = FileManager.instance.file_chooser.path
                            --FileManager:setupLayout()
                            FileManager.instance.file_chooser:changeToPath(path)
                        end
                        return true
                    end,
                },
                {
                    text = _("Custom covers for collections"),
                    checked_func = function() return self.settings:isTrue("custom_covers_collections") end,
                    help_text = _([[Custom covers for collections.]]),
                    callback = function()
                        local custom_covers_collections = not self.settings:isTrue("custom_covers_collections")
                        self.settings:saveSetting("custom_covers_collections", custom_covers_collections)
                        self.settings:flush()

                        local FileManager = require("apps/filemanager/filemanager").instance
                        if FileManager then
                            --FileManager:onRefresh()
                            local path = FileManager.instance.file_chooser.path
                            --FileManager:setupLayout()
                            FileManager.instance.file_chooser:changeToPath(path)
                        end
                        return true
                    end,
                },
            },
        }
    else
        menu_items.pagetextinfo = {
            text = _("Page text info"),
            sorting_hint = "tools",
            sub_item_table ={
                {
                    text = _("Enable"),
                    checked_func = function() return self.is_enabled end,
                    callback = function()
                        self.is_enabled = not self.is_enabled
                        self.settings:saveSetting("is_enabled", self.is_enabled)
                        self.settings:flush()
                        UIManager:setDirty("all", "ui")
                        return true
                    end,
                },
                self:getDogearIconMenuItem(), -- icon picker, in dogear-custom.lua
                {
                    -- 100 % = the size the custom dogear patch uses by default (4x the stock dogear).
                    -- Stored in G_reader_settings "custom_dogear_size_pct", read by the custom dogear patch.
                    text_func = function()
                        return _("Dogear size") .. ": " .. (G_reader_settings:readSetting("custom_dogear_size_pct") or 100) .. "%"
                    end,
                    keep_menu_open = true,
                    callback = function(touchmenu_instance)
                        local SpinWidget = require("ui/widget/spinwidget")
                        UIManager:show(SpinWidget:new{
                            title_text = _("Dogear size (% of the default size)"),
                            value = G_reader_settings:readSetting("custom_dogear_size_pct") or 100,
                            value_min = 20,
                            value_max = 300,
                            value_step = 5,
                            value_hold_step = 25,
                            default_value = 100,
                            unit = "%",
                            callback = function(spin)
                                G_reader_settings:saveSetting("custom_dogear_size_pct", spin.value)
                                G_reader_settings:flush()
                                local dogear = self.ui and self.ui.view and self.ui.view.dogear
                                if dogear and dogear.reloadCustomIcon then
                                    pcall(dogear.reloadCustomIcon, dogear)
                                end
                                if touchmenu_instance then touchmenu_instance:updateItems() end
                                UIManager:setDirty("all", "ui")
                            end,
                        })
                    end,
                },
                {
                    text = _("Enable show footer separator"),
                    checked_func = function()
                        return self.settings:isTrue("show_footer_separator")
                    end,
                    callback = function()
                        local show_footer_separator = not self.settings:isTrue("show_footer_separator")
                        self.settings:saveSetting("show_footer_separator", show_footer_separator)
                        self.settings:flush()
                        UIManager:setDirty("all", "ui")
                        return true
                    end,
                },
                {
                    text = _("Enable devices flashes tweaks"),
                    checked_func = function() return self.settings:isTrue("enable_devices_flashes_tweaks") end,
                    help_text = _([[Some tweaks to fix the different issues for the different devices when flashing elements in the UI.

This is to be active only if the option flash buttons and menu items or the option allow to flash some elements are checked.]]),
                    callback = function()
                        local enable_devices_flashes_tweaks = not self.settings:isTrue("enable_devices_flashes_tweaks")
                        self.settings:saveSetting("enable_devices_flashes_tweaks", enable_devices_flashes_tweaks)
                        self.settings:flush()
                        return true
                    end,
                },
                {
                    text = _("Enable extra refreshes"),
                    checked_func = function() return self.settings:isTrue("enable_extra_refreshes") end,
                    help_text = _([[Allow extra refreshes which will work as an alternative or in addition to the option avoid mandatory black flashes in UI if it is enabled.]]),
                    callback = function()
                        local enable_extra_refreshes = not self.settings:isTrue("enable_extra_refreshes")
                        self.settings:saveSetting("enable_extra_refreshes", enable_extra_refreshes)
                        self.settings:flush()
                        return true
                    end,
                },
                {
                    text = _("Compact menu style"),
                    help_text = _([[Shorter menu rows, the Tools tab in groups and a thinner tab bar. Takes effect after a restart.]]),
                    checked_func = function() return G_reader_settings:isTrue("pagetextinfo_menu_style") end,
                    callback = function()
                        G_reader_settings:flipNilOrFalse("pagetextinfo_menu_style")
                        UIManager:askForRestart()
                    end,
                },
                {
                    text = _("Enable minimum flashes"),
                    checked_func = function() return self.settings:isTrue("enable_minimum_flashes") end,
                    help_text = _([[Allow to flash some elements like quick menu buttons even though the option flash buttons and menu items is not checked.]]),
                    callback = function()
                        local enable_minimum_flashes = not self.settings:isTrue("enable_minimum_flashes")
                        self.settings:saveSetting("enable_minimum_flashes", enable_minimum_flashes)
                        self.settings:flush()
                        return true
                    end,
                },
                {
                    text = _("Enable extra tweaks"),
                    checked_func = function() return self.settings:isTrue("enable_extra_tweaks") end,
                    help_text = _([[Extra tweaks to have them all gathered under a setting.]]),
                    callback = function()
                        local enable_extra_tweaks = not self.settings:isTrue("enable_extra_tweaks")
                        self.settings:saveSetting("enable_extra_tweaks", enable_extra_tweaks)
                        self.settings:flush()
                        return true
                    end,
                },
                -- {
                --     text = _("Scale font by x-height"),
                --     checked_func = function() return self:isScaleByXHeight() end,
                --     help_text = _([[Keep the same x-height (mm) when changing font face, and show mm-based font presets. When off, presets are fixed point sizes.]]),
                --     callback = function()
                --         -- Remember the active font preset in the current mode (before the change)
                --         local preset = self:getActivePreset()
                --         G_reader_settings:saveSetting("pagetextinfo_scale_by_xheight", not self:isScaleByXHeight())
                --         G_reader_settings:flush()
                --         -- Re-select the same preset in the new mode
                --         self:applyPreset(preset)
                --         return true
                --     end,
                -- },
                -- {
                --     text = _("Compensate book rem/em"),
                --     checked_func = function()
                --         return self:hasRemStyles() and (self:isScaleByXHeight() or self:isCompensateRem())
                --     end,
                --     help_text = _([[Divide the small and big font presets by the book's font-size factor (rem/em/%) so the effective size matches. Always on when "Scale font by x-height" is on. Disabled when the book has no rem/em styles.]]),
                --     enabled_func = function()
                --         return not self:isScaleByXHeight() and self:hasRemStyles()
                --     end,
                --     callback = function()
                --         G_reader_settings:saveSetting("pagetextinfo_compensate_rem", not self:isCompensateRem())
                --         G_reader_settings:flush()
                --         -- Re-apply the current effective size so the new mode takes effect
                --         -- immediately (re-renders without losing the reading position).
                --         self:reapplyFontCompensation(self:isCompensateRem())
                --         return true
                --     end,
                -- },
                {
                    text = _("Legibility after typesetting changes"),
                    checked_func = function() return self.settings:nilOrTrue("legibility_on_typesetting") end,
                    help_text = _([[Every time a typesetting change renders the book again (font, size, margins, line or word spacing, hyphenation, weight...), the legibility grade of the page on screen is shown big over the page: A (best) to E and 0-100, and the main problem when there is one. Nothing is shown when the page cannot be measured (images, too little text, 2 pages, scroll mode).]]),
                    callback = function()
                        self.settings:saveSetting("legibility_on_typesetting", not self.settings:nilOrTrue("legibility_on_typesetting"))
                        self.settings:flush()
                        return true
                    end,
                },
                self:overlayColorMenuItem(),
                self:uiColorMenuItem(),
                self:pixelMenuItem("color"),
                self:pixelMenuItem(),
                {
                    text_func = function()
                        return T(_("Big texts duration: %1 s"), self:getOverlayHold())
                    end,
                    help_text = _([[Seconds the big texts over the page (frontlight "Off", profiles / margin preset, double tap on/off, clock / session time / wpm) stay fully visible before the fade out starts (or before they go away, if the fade out is unchecked).]]),
                    sub_item_table_func = function()
                        local items = {}
                        for _i, h in ipairs(PageTextInfo.session_overlay_holds) do
                            items[#items + 1] = {
                                text = T(_("%1 s"), h) .. (h == PageTextInfo.session_overlay_cfg.hold and " (" .. _("default") .. ")" or ""),
                                radio = true,
                                checked_func = function() return self:getOverlayHold() == h end,
                                callback = function()
                                    self.settings:saveSetting("overlay_hold", h)
                                    self.settings:flush()
                                    self:showSessionOverlay({ T(_("%1 s"), h) }) -- preview
                                end,
                            }
                        end
                        return items
                    end,
                },
                {
                    text = _("Fade out big texts"),
                    checked_func = function() return not self.settings:isTrue("no_overlay_fade") end,
                    help_text = _([[The big texts over the page (frontlight "Off", the number of the margin preset and the clock / session time / wpm of the bottom right tap) fade out in some steps. Each step is a refresh of the screen. Unchecked, they go away at once.]]),
                    callback = function()
                        self.settings:saveSetting("no_overlay_fade", not self.settings:isTrue("no_overlay_fade"))
                        self.settings:flush()
                        return true
                    end,
                },
                {
                    text = _("Open the year graph with the days panel"),
                    checked_func = function() return self.settings:nilOrTrue("year_graph_always") end,
                    help_text = _([[Reading days panel (tap in the bottom left corner). Checked: the graph of the year opens together with it. Unchecked: only with a tap on the panel. In both cases that tap hides / shows the graph.]]),
                    callback = function()
                        self.settings:saveSetting("year_graph_always", not self.settings:nilOrTrue("year_graph_always"))
                        self.settings:flush()
                        return true
                    end,
                },
                {
                    text = _("Enable ruler"),
                    checked_func = function() return self.settings:isTrue("enable_ruler") end,
                    help_text = _([[Enable measuring ruler to be shown when a north to south swipe is performed. Just for emulator and some devices.]]),
                    callback = function()
                        local enable_ruler = not self.settings:isTrue("enable_ruler")
                        self.settings:saveSetting("enable_ruler", enable_ruler)
                        self.settings:flush()

                        return true
                    end,
                },
                {
                    text = _("Translation panel as dictionary"),
                    checked_func = function() return G_reader_settings:isTrue("translation_panel_dictionary") end,
                    help_text = _([[Show dictionary lookups in the translation panel (swipe left / right to change dictionary) instead of KOReader's standard dictionary window.]]),
                    callback = function()
                        local show = not G_reader_settings:isTrue("translation_panel_dictionary")
                        G_reader_settings:saveSetting("translation_panel_dictionary", show)
                        G_reader_settings:flush()

                        return true
                    end,
                },
                {
                    text = _("Show bookshelf hero as reload motive"),
                    checked_func = function() return G_reader_settings:isTrue("reading_motive_bookshelf_hero") end,
                    help_text = _([[On a document reload, show the bookshelf "currently reading" card as the motive instead of the image. Off: the image is shown.]]),
                    callback = function()
                        local show = not G_reader_settings:isTrue("reading_motive_bookshelf_hero")
                        G_reader_settings:saveSetting("reading_motive_bookshelf_hero", show)
                        G_reader_settings:flush()

                        return true
                    end,
                },
                {
                    text = _("Show page turn time"),
                    checked_func = function() return G_reader_settings:isTrue("show_page_turn_time") end,
                    help_text = _([[Show a notification with the time (in ms) it took to turn the page. The time is also always written to the log.]]),
                    callback = function()
                        local show = not G_reader_settings:isTrue("show_page_turn_time")
                        if show then
                            G_reader_settings:saveSetting("show_page_turn_time", true)
                            G_reader_settings:flush()
                        else
                            self:closePageTurnTimeBox()
                        end

                        return true
                    end,
                },
                {
                    text = _("Diagnostic timing"),
                    checked_func = function() return G_reader_settings:isTrue("diagtiming_enabled") end,
                    help_text = _([[Log (as warnings) any require(), scheduled callback, event dispatch or screen refresh slower than 15 ms.]]),
                    callback = function()
                        local enable = not G_reader_settings:isTrue("diagtiming_enabled")
                        G_reader_settings:saveSetting("diagtiming_enabled", enable)
                        G_reader_settings:flush()
                        local Event = require("ui/event")
                        UIManager:broadcastEvent(Event:new("DiagTimingToggled", enable))
                        return true
                    end,
                },
                {
                    text = _("Crash log overlay"),
                    checked_func = function() return G_reader_settings:isTrue("crashlog_enabled") end,
                    help_text = _([[Show the last lines of crash.log, updated live, on every screen.]]),
                    callback = function()
                        local enable = not G_reader_settings:isTrue("crashlog_enabled")
                        G_reader_settings:saveSetting("crashlog_enabled", enable)
                        G_reader_settings:flush()
                        local Event = require("ui/event")
                        UIManager:broadcastEvent(Event:new("CrashLogToggled", enable))
                        return true
                    end,
                },
                -- Menu entry
                {
                    text = _("Memory overlay"),
                    checked_func = function() return G_reader_settings:isTrue("memoryoverlay_enabled") end,
                    help_text = _([[Show the memory of KOReader (Lua heap, resident memory, free memory), updated live, on every screen.]]),
                    callback = function()
                        local enable = not G_reader_settings:isTrue("memoryoverlay_enabled")
                        G_reader_settings:saveSetting("memoryoverlay_enabled", enable)
                        G_reader_settings:flush()
                        local Event = require("ui/event")
                        UIManager:broadcastEvent(Event:new("MemoryOverlayToggled", enable))
                        return true
                    end,
                },
                {
                    text = _("Widget time overlay"),
                    checked_func = function() return G_reader_settings:isTrue("widgettimeoverlay_enabled") end,
                    help_text = _([[Show how long each widget takes to be created (name and ms), live, in a scrollable window on every screen. Nothing is measured while it is off.]]),
                    callback = function()
                        local enable = not G_reader_settings:isTrue("widgettimeoverlay_enabled")
                        G_reader_settings:saveSetting("widgettimeoverlay_enabled", enable)
                        G_reader_settings:flush()
                        local Event = require("ui/event")
                        UIManager:broadcastEvent(Event:new("WidgetTimeOverlayToggled", enable))
                        return true
                    end,
                },
                {
                    text = _("Refresh overlay"),
                    checked_func = function() return G_reader_settings:isTrue("refreshoverlay_enabled") end,
                    help_text = _([[Show the screen refreshes of UIManager (setDirty calls and the refreshes really sent, with mode, region and caller), live, in a scrollable window on every screen. Needs the refresh_logger hook in uimanager.lua. Nothing is hooked while it is off.]]),
                    callback = function()
                        local enable = not G_reader_settings:isTrue("refreshoverlay_enabled")
                        G_reader_settings:saveSetting("refreshoverlay_enabled", enable)
                        G_reader_settings:flush()
                        local Event = require("ui/event")
                        UIManager:broadcastEvent(Event:new("RefreshOverlayToggled", enable))
                        return true
                    end,
                },
                {
                    text = _("Exit timing"),
                    checked_func = function() return G_reader_settings:isTrue("exittiming_enabled") end,
                    help_text = _([[Print (stdout) where the time goes when a book is opened or closed and the file manager is built again: plugin init, reader close and file manager creation. Nothing is hooked while it is off.]]),
                    callback = function()
                        local enable = not G_reader_settings:isTrue("exittiming_enabled")
                        G_reader_settings:saveSetting("exittiming_enabled", enable)
                        G_reader_settings:flush()
                        local Event = require("ui/event")
                        UIManager:broadcastEvent(Event:new("ExitTimingToggled", enable))
                        return true
                    end,
                },
                self:getGestureTimesMenuItem(),
                {
                    text = _("Monkey patches"),
                    help_text = _([[Check the most important functions (UIManager, Widget, FileManager, Screen refreshes, require...) and show which ones have been replaced by something other than the original KOReader source, with the file and line of every wrapper.]]),
                    callback = function(touchmenu_instance)
                        if touchmenu_instance and touchmenu_instance.closeMenu then touchmenu_instance:closeMenu() end
                        self:showMonkeyPatches()
                        return true
                    end,
                },
                {
                    text = _("Python server configuration"),
                    sub_item_table = {
                        {
                            text_func = function()
                                return T(_("Server: %1"), self.server)
                            end,
                            keep_menu_open = true,
                            callback = function(touchmenu_instance)
                                local InputDialog = require("ui/widget/inputdialog")
                                local server_dialog
                                server_dialog = InputDialog:new{
                                    title = _("Set server"),
                                    input = self.server,
                                    input_type = "string",
                                    input_hint = _("Server (default is 192.168.50.252)"),
                                    buttons =  {
                                        {
                                            {
                                                text = _("Cancel"),
                                                id = "close",
                                                callback = function()
                                                    UIManager:close(server_dialog)
                                                end,
                                            },
                                            {
                                                text = _("OK"),
                                                -- keep_menu_open = true,
                                                callback = function()
                                                    local server = server_dialog:getInputValue()
                                                    if server == "" then
                                                        server = "192.168.50.252"
                                                    end
                                                    self.server = server
                                                    self.settings:saveSetting("server", server)

                                                    UIManager:close(server_dialog)
                                                    touchmenu_instance:updateItems()
                                                end,
                                            },
                                        },
                                    },
                                }
                                UIManager:show(server_dialog)
                                server_dialog:onShowKeyboard()
                            end,
                        },
                        {
                            text_func = function()
                                return T(_("Port: %1"), self.port)
                            end,
                            keep_menu_open = true,
                            callback = function(touchmenu_instance)
                                local InputDialog = require("ui/widget/inputdialog")
                                local port_dialog
                                port_dialog = InputDialog:new{
                                    title = _("Set custom port"),
                                    input = self.port,
                                    input_type = "number",
                                    input_hint = _("Port number (default is 5000)"),
                                    buttons =  {
                                        {
                                            {
                                                text = _("Cancel"),
                                                id = "close",
                                                callback = function()
                                                    UIManager:close(port_dialog)
                                                end,
                                            },
                                            {
                                                text = _("OK"),
                                                -- keep_menu_open = true,
                                                callback = function()
                                                    local port = port_dialog:getInputValue()
                                                    logger.warn("port", port)
                                                    if port and port >= 1 and port <= 65535 then
                                                        port = port
                                                    end
                                                    if not port then
                                                        port = "5000"
                                                    end
                                                    self.port = port
                                                    self.settings:saveSetting("server_port", port)
                                                    UIManager:close(port_dialog)
                                                    touchmenu_instance:updateItems()
                                                end,
                                            },
                                        },
                                    },
                                }
                                UIManager:show(port_dialog)
                                port_dialog:onShowKeyboard()
                            end,
                        }
                    },
                },
                {
                    text = _("Highlight"),
                    sub_item_table ={
                        {
                            text = _("Highlight all notes and allow to edit them on tap"),
                            checked_func = function() return self.settings:isTrue("highlight_all_notes_and_allow_to_edit_them_on_tap") end,
                            callback = function()
                                local highlight_all_notes_and_allow_to_edit_them_on_tap = self.settings:isTrue("highlight_all_notes_and_allow_to_edit_them_on_tap")
                                self.settings:saveSetting("highlight_all_notes_and_allow_to_edit_them_on_tap", not highlight_all_notes_and_allow_to_edit_them_on_tap)
                                -- self.ui:reloadDocument(nil, true) -- seamless reload (no infomsg, no flash)
                                self:updateNotes()
                                UIManager:setDirty("all", "full")
                                self.settings:flush()
                                return true
                            end,
                        },
                        {
                            text = _("Highlight all words vocabulary builder and notes"),
                            checked_func = function() return self.settings:isTrue("highlight_all_words_vocabulary_builder_and_notes") end,
                            -- enabled_func = function()
                            --     return false
                            -- end,
                            callback = function()
                                local highlight_all_words_vocabulary_builder_and_notes = self.settings:isTrue("highlight_all_words_vocabulary_builder_and_notes")
                                self.settings:saveSetting("highlight_all_words_vocabulary_builder_and_notes", not highlight_all_words_vocabulary_builder_and_notes)
                                -- self.ui:reloadDocument(nil, true) -- seamless reload (no infomsg, no flash)

                                self:updateWordsVocabulary()
                                self.ui.gestures:onIgnoreHoldCorners(not highlight_all_words_vocabulary_builder_and_notes)
                                if self.ui.view.topbar then
                                    self.ui.view.topbar:toggleBar()
                                end
                                UIManager:setDirty("all", "full")
                                self.settings:flush()
                                return true
                            end,
                        },
                        {
                            text = _("Note mark icon"),
                            sub_item_table_func = function() return self:getNoteMarkMenu() end,
                        },
                        {
                            text = _("Show definitions"),
                            checked_func = function() return self.settings:isTrue("show_definitions") end,
                            -- enabled_func = function()
                            --     return false
                            -- end,
                            callback = function()
                                local show_definitions = self.settings:isTrue("show_definitions")
                                self.settings:saveSetting("show_definitions", not show_definitions)
                                -- self.ui:reloadDocument(nil, true) -- seamless reload (no infomsg, no flash)
                                self:updateWordsVocabulary()
                                UIManager:setDirty("all", "full")
                                self.settings:flush()
                                return true
                            end,
                        },
                        self:getVocabularyStyleMenuItem(),
                        {
                            text = _("Dictionaries"),
                            sub_item_table_func = function() return self:getDictionariesMenu() end,
                        },
                    },
                }
            },
        }
    end
    local blc_item = getBookLoadCoverMenuItem()
    if blc_item and menu_items.pagetextinfo and menu_items.pagetextinfo.sub_item_table then
        table.insert(menu_items.pagetextinfo.sub_item_table, blc_item)
    end
    if menu_items.pagetextinfo and menu_items.pagetextinfo.sub_item_table then
        table.insert(menu_items.pagetextinfo.sub_item_table, self:getCenterTapMenuItem())
        table.insert(menu_items.pagetextinfo.sub_item_table, self:getMemoryZoneMenuItem())
    end
    if menu_items.pagetextinfo and menu_items.pagetextinfo.sub_item_table and self.getLineReaderMenuItem then
        table.insert(menu_items.pagetextinfo.sub_item_table, self:getLineReaderMenuItem())
    end
end

-- function PageTextInfo:updateNotes()
--     -- self.search:fullTextSearch("Citra")
--     self.pages_notes = {}
--     self.notes = {}
--     local annotations = self.ui.annotation.annotations
--     for i, item in ipairs(annotations) do
--         if item.note and not item.text:find("%s+") then
--             item.words = self.document:findAllText(item.text, true, 5, 5000, 0, false)
--             table.insert(self.notes, item)
--             for i, word in ipairs(item.words) do
--                 word.note = item.note
--                 local page = self.document:getPageFromXPointer(word.start)
--                 if not self.pages_notes[page] then
--                     self.pages_notes[page]={}
--                 end
--                 table.insert(self.pages_notes[page], word)
--                 local page2 = self.document:getPageFromXPointer(word["end"])
--                 if not self.pages_notes[page2] then
--                     self.pages_notes[page2]={}
--                 end
--                 table.insert(self.pages_notes[page2], word)
--             end
--         end
--     end

--     --self.words = self.document:findAllText("Citra", true, 5, 5000, 0, false)
--     --local dump = require("dump")
--     --print(dump(self.notes))
-- end


function PageTextInfo:onCloseDocument()
    self:saveCardSnapshot()
    self:freeCoverFrame()
    self:freeBottomHeroes()
    self:freeHollowFrame()
    self:freeCoverBand()
    -- legibility: pending checks of this book
    if self._legibility_check then
        UIManager:unschedule(self._legibility_check)
        self._legibility_check = nil
    end
    if self._leading_measure then
        UIManager:unschedule(self._leading_measure)
        self._leading_measure = nil
    end
    local _time = require("ui/time")
    local _t_close = _time.now()
    -- UIManager:unschedule(self.insertSession)
    self.ui.gestures:onIgnoreHoldCorners(false)
    self.ui.disable_double_tap = false
    -- Every document starts with the detection disabled, so give it back when leaving (file manager, other books)
    Device.input.disable_double_tap = false
    self.settings:saveSetting("highlight_all_notes_and_allow_to_edit_them_on_tap", false)
    self.settings:saveSetting("highlight_all_words_vocabulary_builder_and_notes", false)
    self.settings:flush()
    ExitTiming.record("PageTextInfo.onCloseDocument", _time.to_ms(_time.since(_t_close)))
end

-- function PageTextInfo:onPreserveCurrentSession()
--     PageTextInfo.preserved_hightlight_all_notes = self.settings:readSetting("highlight_all_notes")
--     PageTextInfo.preserved_highlight_all_words_vocabulary = self.settings:readSetting("highlight_all_words_vocabulary")
-- end

function PageTextInfo:paintTo(bb, x, y)
    flushTimes()

    if util.getFileNameSuffix(self.ui.document.file) ~= "epub" then return end
    -- Vocabulary first, notes after: the note icon goes on top of the dictionary gloss
    if self.words and self.settings:isTrue("highlight_all_words_vocabulary_builder_and_notes") then
        self:drawXPointerVocabulary(bb, x, y)
    end

    if self.settings:isTrue("highlight_all_notes_and_allow_to_edit_them_on_tap") or self.settings:isTrue("highlight_all_words_vocabulary_builder_and_notes") then
        self:drawXPointerSavedHighlightNotes(bb, x, y)
    end

    local total_words = 0
    if self.settings:isTrue("show_footer_separator") then
        LineWidget = require("ui/widget/linewidget")
        -- getHeight2 only exists in my readerfooter
        local footer = self.ui.view.footer
        local footer_height = footer.getHeight2 and footer:getHeight2() or footer:getHeight()
        local separator_line = LineWidget:new{
            dimen = Geom:new{
                w = Screen:getWidth(),
                h = Size.line.thick,
            }
        }
        if self.ui.view.footer.settings.bar_top then
            separator_line:paintTo(bb, x, y + footer_height)
        else
            separator_line:paintTo(bb, x, y + Screen:getHeight() - footer_height)
        end
    end
    if self.is_enabled then
        local WordCount = require("wordcount_overlay")
        WordCount.paint(self, bb, x, y)
    end
end

-- Moved from readerui.lua. It won't be used since I handle double taps events in this plugin
-- function ReaderUI:onSearchDictionary()
--     if util.getFileNameSuffix(self.document.file) ~= "epub"  then return end
--     if self.lastevent  then
--         local res = self.document._document:getTextFromPositions(self.lastevent.gesture.pos.x, self.lastevent.gesture.pos.y,
--                     self.lastevent.gesture.pos.x, self.lastevent.gesture.pos.y, false, false)

--         if self.lastevent.gesture.pos.x < math.max(Screen:scaleBySize(40), Screen:scaleBySize(self.document.configurable.h_page_margins[1])) then
--             if not G_reader_settings:isTrue("ignore_hold_corners") then
--                 self.rolling:onGotoViewRel(-10)
--             end
--         elseif self.lastevent.gesture.pos.x > Screen:getWidth() - math.max(Screen:scaleBySize(40), Screen:scaleBySize(self.document.configurable.h_page_margins[1])) then
--             if not G_reader_settings:isTrue("ignore_hold_corners") then
--                 self.rolling:onGotoViewRel(10)
--             end
--         else
--             if res and res.text then
--                 local words = splitToWords2(res.text)
--                 if #words == 1 then
--                     local boxes = self.document:getScreenBoxesFromPositions(res.pos0, res.pos1, true)
--                     local word_boxes
--                     if boxes ~= nil then
--                         word_boxes = {}
--                         for i, box in ipairs(boxes) do
--                             word_boxes[i] = self.view:pageToScreenTransform(res.pos0.page, box)
--                         end
--                     end
--                     self.dictionary:onLookupWord(util.cleanupSelectedText(res.text), false, boxes)
--                     -- self:handleEvent(Event:new("LookupWord", util.cleanupSelectedText(res.text)))
--                 end
--             end
--         end
--     end
-- end

-- function ReaderUI:onOpenRandomFav()
--     self:switchDocument(self.menu:getRandomFav())
-- end

function PageTextInfo:onPrintChapterLeftFbink()
    if util.getFileNameSuffix(self.ui.document.file) ~= "epub" then return end
    local clock ="⌚ " ..  datetime.secondsToHour(os.time(), G_reader_settings:isTrue("twelve_hour_clock"))
    local left_chapter = self.ui.toc:getChapterPagesLeft(self.view.state.page) or self.ui.document:getTotalPagesLeft(self.view.state.page)
    if self.settings.pages_left_includes_current_page then
        left_chapter = left_chapter + 1
    end

    local InfoMessage = require("ui/widget/infomessage")
    local rv
    local output = ""
    if not Device:isAndroid() and not Device:isEmulator() then
        UIManager:scheduleIn(0.5, function()
            UIManager:setDirty("all", "full")
        end)
        local execute = nil
        if Device:isKobo() then
            execute = io.popen("/mnt/onboard/.adds/koreader/fbink -f -t regular=/mnt/onboard/fonts/Capita-Regular.otf,size=14,top=10,bottom=500,left=25,right=50,format \"" .. left_chapter .. "\"")
        elseif Device:isKindle() then
            execute = io.popen("/mnt/us/koreader/fbink -f -t regular=/mnt/us/fonts/Capita-Regular.otf,size=14,top=10,bottom=500,left=25,right=50,format \"" .. left_chapter .. "\"")
        else --PocketBook
            execute = io.popen("/mnt/ext1/applications/koreader/fbink -f -t regular=/mnt/ext1/applications/koreader/fonts/fonts/Capita-Regular.otf,size=14,top=10,bottom=500,left=25,right=50,format \"" .. left_chapter .. "\"")
        end
        output = execute:read('*a')
        execute:close()
        -- if Device:isKobo() then
        --     execute = io.popen("/mnt/onboard/.adds/koreader/fbink -t regular=/mnt/onboard/fonts/PoorRichard-Regular.ttf,size=14,top=10,bottom=500,left=1150,right=50,format " .. duration)
        -- else --Kindle
        --     execute = io.popen("/mnt/us/koreader/fbink -t regular=/mnt/us/fonts/PoorRichard-Regular.ttf,size=14,top=10,bottom=500,left=1100,right=50,format " .. duration)
        -- end
        -- output = execute:read('*a')
        -- UIManager:show(InfoMessage:new{
        --     text = T(_(output)),
        --     face = (Font:getFace("myfont", 16) or Font:getFace("DroidSansMono.ttf", 16)),
        -- })
    else
        local text = left_chapter
        UIManager:show(Notification:new{
            text = _(tostring(text)),
        })
    end
end

function PageTextInfo:onPrintSessionDurationFbink()
    if util.getFileNameSuffix(self.ui.document.file) ~= "epub" then return end
    local percentage_session, pages_read_session, duration = getSessionStats(self.ui.view.footer)


    local InfoMessage = require("ui/widget/infomessage")
    local rv
    local output = ""
    if not Device:isAndroid() and not Device:isEmulator() then
        UIManager:scheduleIn(0.5, function()
            UIManager:setDirty("all", "full")
        end)
        local execute = nil
        if Device:isKobo() then
            execute = io.popen("/mnt/onboard/.adds/koreader/fbink -f -t regular=/mnt/onboard/fonts/Capita-Regular.otf,size=14,top=10,bottom=500,left=25,right=50,format \"" .. duration .. "\"")
        elseif Device:isKindle() then
            execute = io.popen("/mnt/us/koreader/fbink -f -t regular=/mnt/us/fonts/Capita-Regular.otf,size=14,top=10,bottom=500,left=25,right=50,format  \"" .. duration .. "\"")
        else --PocketBook
            execute = io.popen("/mnt/ext1/applications/koreader/fbink -f -t regular=/mnt/ext1/applications/koreader/fonts/fonts/Capita-Regular.otf,size=14,top=10,bottom=500,left=25,right=50,format \"" .. duration .. "\"")
        end
        output = execute:read('*a')
        execute:close()
        -- if Device:isKobo() then
        --     execute = io.popen("/mnt/onboard/.adds/koreader/fbink -t regular=/mnt/onboard/fonts/PoorRichard-Regular.ttf,size=14,top=10,bottom=500,left=1150,right=50,format " .. duration)
        -- else --Kindle
        --     execute = io.popen("/mnt/us/koreader/fbink -t regular=/mnt/us/fonts/PoorRichard-Regular.ttf,size=14,top=10,bottom=500,left=1100,right=50,format " .. duration)
        -- end
        -- output = execute:read('*a')
        -- UIManager:show(InfoMessage:new{
        --     text = T(_(output)),
        --     face = (Font:getFace("myfont", 16) or Font:getFace("DroidSansMono.ttf", 16)),
        -- })
    else
        local text = duration
        UIManager:show(Notification:new{
            text = _(text),
        })
    end
end

function PageTextInfo:onPrintProgressBookFbink()
    if util.getFileNameSuffix(self.ui.document.file) ~= "epub" then return end
    local string_percentage  = "%0.f%%"
    local percentage = string_percentage:format(self.view.footer.progress_bar.percentage * 100)

    local InfoMessage = require("ui/widget/infomessage")
    local rv
    local output = ""
    if not Device:isAndroid() and not Device:isEmulator() then
        UIManager:scheduleIn(0.5, function()
            UIManager:setDirty("all", "full")
        end)
        local execute = nil
        if Device:isKobo() then
            execute = io.popen("/mnt/onboard/.adds/koreader/fbink -f -t regular=/mnt/onboard/fonts/Capita-Regular.otf,size=14,top=10,bottom=500,left=25,right=50,format \"" .. percentage .. "\"")
        elseif Device:isKindle() then
            execute = io.popen("/mnt/us/koreader/fbink -f -t regular=/mnt/us/fonts/Capita-Regular.otf,size=14,top=10,bottom=500,left=25,right=50,format \"" .. percentage .. "\"")
        else --PocketBook
            execute = io.popen("/mnt/ext1/applications/koreader/fbink -f -t regular=/mnt/ext1/applications/koreader/fonts/fonts/Capita-Regular.otf,size=14,top=10,bottom=500,left=25,right=50,format \"" .. percentage .. "\"")
        end
        output = execute:read('*a')
        execute:close()
        -- if Device:isKobo() then
        --     execute = io.popen("/mnt/onboard/.adds/koreader/fbink -t regular=/mnt/onboard/fonts/PoorRichard-Regular.ttf,size=14,top=10,bottom=500,left=1150,right=50,format " .. duration)
        -- else --Kindle
        --     execute = io.popen("/mnt/us/koreader/fbink -t regular=/mnt/us/fonts/PoorRichard-Regular.ttf,size=14,top=10,bottom=500,left=1100,right=50,format " .. duration)
        -- end
        -- output = execute:read('*a')
        -- UIManager:show(InfoMessage:new{
        --     text = T(_(output)),
        --     face = (Font:getFace("myfont", 16) or Font:getFace("DroidSansMono.ttf", 16)),
        -- })
    else
        local text = percentage
        UIManager:show(Notification:new{
            text = _(text),
        })
    end
end

function PageTextInfo:onPrintClockFbink()
    if util.getFileNameSuffix(self.ui.document.file) ~= "epub" then return end
    local clock =  datetime.secondsToHour(os.time(), G_reader_settings:isTrue("twelve_hour_clock"))

    local InfoMessage = require("ui/widget/infomessage")
    local rv
    local output = ""
    if not Device:isAndroid() and not Device:isEmulator() then
        UIManager:scheduleIn(0.5, function()
            UIManager:setDirty("all", "full")
        end)
        local execute = nil
        if Device:isKobo() then
            execute = io.popen("/mnt/onboard/.adds/koreader/fbink -f -t regular=/mnt/onboard/fonts/Capita-Regular.otf,size=14,top=10,bottom=500,left=25,right=50,format \"" .. clock .. "\"")
        elseif Device:isKindle() then
            execute = io.popen("/mnt/us/koreader/fbink -f -t regular=/mnt/us/fonts/Capita-Regular.otf,size=14,top=10,bottom=500,left=25,right=50,format \""  .. clock .. "\"")
        else --PocketBook
            execute = io.popen("/mnt/ext1/applications/koreader/fbink -f -t regular=/mnt/ext1/applications/koreader/fonts/fonts/Capita-Regular.otf,size=14,top=10,bottom=500,left=25,right=50,format \"" .. clock .. "\"")
        end

        output = execute:read('*a')
        execute:close()
        -- if Device:isKobo() then
        --     execute = io.popen("/mnt/onboard/.adds/koreader/fbink -t regular=/mnt/onboard/fonts/PoorRichard-Regular.ttf,size=14,top=10,bottom=500,left=1150,right=50,format " .. duration)
        -- else --Kindle
        --     execute = io.popen("/mnt/us/koreader/fbink -t regular=/mnt/us/fonts/PoorRichard-Regular.ttf,size=14,top=10,bottom=500,left=1100,right=50,format " .. duration)
        -- end
        -- output = execute:read('*a')
        -- UIManager:show(InfoMessage:new{
        --     text = T(_(output)),
        --     face = (Font:getFace("myfont", 16) or Font:getFace("DroidSansMono.ttf", 16)),
        -- })
    else
        local text = clock
        UIManager:show(Notification:new{
            text = _(text),
        })
    end
end

function PageTextInfo:onPrintDurationChapterFbink()
    if util.getFileNameSuffix(self.ui.document.file) ~= "epub" then return end
    if not self.ui.toc then
        return "n/a"
    end

    local left = self.ui.toc:getChapterPagesLeft(self.view.state.page) or self.ui.document:getTotalPagesLeft(self.view.state.page)
    left = (self.ui.statistics and "Cur: " .. self.ui.statistics:getTimeForPages(left) or _("N/A"))

    local InfoMessage = require("ui/widget/infomessage")
    local rv
    local output = ""
    if not Device:isAndroid() and not Device:isEmulator() then
        UIManager:scheduleIn(0.5, function()
            UIManager:setDirty("all", "full")
        end)

        local execute = nil
        if Device:isKobo() then
            execute = io.popen("/mnt/onboard/.adds/koreader/fbink -f -t regular=/mnt/onboard/fonts/Capita-Regular.otf,size=14,top=10,bottom=500,left=25,right=50,format \"" .. left .. "\"")
        elseif Device:isKindle() then
            execute = io.popen("/mnt/us/koreader/fbink -f -t regular=/mnt/us/fonts/Capita-Regular.otf,size=14,top=10,bottom=500,left=25,right=50,format \"" .. left .. "\"")
        else --PocketBook
            execute = io.popen("/mnt/ext1/applications/koreader/fbink -f -t regular=/mnt/ext1/applications/koreader/fonts/fonts/Capita-Regular.otf,size=14,top=10,bottom=500,left=25,right=50,format \"" .. left .. "\"")
        end


        output = execute:read('*a')
        execute:close()
        -- if Device:isKobo() then
        --     execute = io.popen("/mnt/onboard/.adds/koreader/fbink -t regular=/mnt/onboard/fonts/PoorRichard-Regular.ttf,size=14,top=10,bottom=500,left=1150,right=50,format " .. duration)
        -- else --Kindle
        --     execute = io.popen("/mnt/us/koreader/fbink -t regular=/mnt/us/fonts/PoorRichard-Regular.ttf,size=14,top=10,bottom=500,left=1100,right=50,format " .. duration)
        -- end
        -- output = execute:read('*a')
        -- UIManager:show(InfoMessage:new{
        --     text = T(_(output)),
        --     face = (Font:getFace("myfont", 16) or Font:getFace("DroidSansMono.ttf", 16)),
        -- })
    else
        local text = left
        UIManager:show(Notification:new{
            text = _(text),
        })
    end
end

function PageTextInfo:onPrintDurationNextChapterFbink()
    if util.getFileNameSuffix(self.ui.document.file) ~= "epub" then return end
    if not self.ui.toc then
        return "n/a"
    end

    local sigcap = self.ui.toc:getNextChapter(self.view.state.page, self.toc_level)
    if sigcap == nil then
    return "n/a"
    end
    local sigcap2 = self.ui.toc:getNextChapter(sigcap + 1, self.toc_level)
    if sigcap2 == nil then
        return "n/a"
    end
    sigcap2 = (self.ui.statistics and "Sig: " .. self.ui.statistics:getTimeForPages(sigcap2 - sigcap) or _("N/A"))
    local InfoMessage = require("ui/widget/infomessage")
    local rv
    local output = ""
    if not Device:isAndroid() and not Device:isEmulator() then
        UIManager:scheduleIn(0.5, function()
            UIManager:setDirty("all", "full")
        end)
        local execute = nil
        if Device:isKobo() then
            execute = io.popen("/mnt/onboard/.adds/koreader/fbink -f -t regular=/mnt/onboard/fonts/Capita-Regular.otf,size=14,top=10,bottom=500,left=25,right=50,format \"" .. sigcap2 .. "\"")
        elseif Device:isKindle() then
            execute = io.popen("/mnt/us/koreader/fbink -f -t regular=/mnt/us/fonts/Capita-Regular.otf,size=14,top=10,bottom=500,left=25,right=50,format \"" .. sigcap2 .. "\"")
        else --PocketBook
            execute = io.popen("/mnt/ext1/applications/koreader/fbink -f -t regular=/mnt/ext1/applications/koreader/fonts/fonts/Capita-Regular.otf,size=14,top=10,bottom=500,left=25,right=50,format \"" .. sigcap2 .. "\"")
        end

        output = execute:read('*a')
        execute:close()
        -- if Device:isKobo() then
        --     execute = io.popen("/mnt/onboard/.adds/koreader/fbink -t regular=/mnt/onboard/fonts/PoorRichard-Regular.ttf,size=14,top=10,bottom=500,left=1150,right=50,format " .. duration)
        -- else --Kindle
        --     execute = io.popen("/mnt/us/koreader/fbink -t regular=/mnt/us/fonts/PoorRichard-Regular.ttf,size=14,top=10,bottom=500,left=1100,right=50,format " .. duration)
        -- end
        -- output = execute:read('*a')
        -- UIManager:show(InfoMessage:new{
        --     text = T(_(output)),
        --     face = (Font:getFace("myfont", 16) or Font:getFace("DroidSansMono.ttf", 16)),
        -- })
    else
        local text = sigcap2
        UIManager:show(Notification:new{
            text = _(text),
        })
    end
end

function PageTextInfo:onPrintWpmSessionFbink()
    if util.getFileNameSuffix(self.ui.document.file) ~= "epub" then return end
    if not self.ui.statistics then return end
    local duration_raw =  math.floor(((os.time() - self.ui.statistics.start_current_period)/60)* 100) / 100
    local wpm_session,_words_session = duration_raw
    -- _total_words only exists in my statistics plugin
    if duration_raw == 0 or not self.ui.statistics._total_words then
        wpm_session = 0
        words_session = 0
    else
        wpm_session = math.floor(self.ui.statistics._total_words/duration_raw)
        words_session = self.ui.statistics._total_words
    end

    wpm_session  = wpm_session .. "wpm"
    local InfoMessage = require("ui/widget/infomessage")
    local rv
    local output = ""
    if not Device:isAndroid() and not Device:isEmulator() then
        UIManager:scheduleIn(0.5, function()
            UIManager:setDirty("all", "full")
        end)
        local execute = nil
        if Device:isKobo() then
            execute = io.popen("/mnt/onboard/.adds/koreader/fbink -f -t regular=/mnt/onboard/fonts/Capita-Regular.otf,size=14,top=10,bottom=500,left=25,right=50,format \"" .. wpm_session .. "\"")
        elseif Device:isKindle() then
            execute = io.popen("/mnt/us/koreader/fbink -f -t regular=/mnt/us/fonts/Capita-Regular.otf,size=14,top=10,bottom=500,left=25,right=50,format \"" .. wpm_session .. "\"")
        else --PocketBook
            execute = io.popen("/mnt/ext1/applications/koreader/fbink -f -t regular=/mnt/ext1/applications/koreader/fonts/fonts/Capita-Regular.otf,size=14,top=10,bottom=500,left=25,right=50,format \"" .. wpm_session .. "\"")
        end
        output = execute:read('*a')
        execute:close()
    else
        local text = wpm_session
        UIManager:show(Notification:new{
            text = _(text),
        })
    end
end

-- The desktop publishing point (DTP point) or PostScript point is defined as 1/72 or 0.0138 of the international inch
-- In the United States and Great Britain, the point is approximately one-seventy-second of an inch (.351 mm), or one-twelfth of a pica and is called a pica point
-- In Europe, the point is a little bigger (.376 mm) and is called a Didot point
--  1pt = 0.93575 Didot point

-- The official size is 1 Didot point = 0.3759mm.
-- Convierte a  mm y multiplica por 0.3759mm (1000/2660) para pasar a Didot points

local function convertSizeTo(px, format)
    local format_factor = 1 -- we are defaulting on mm
    -- If we remove (2660 / 1000) the result are in mm
    if format == "pt" then
        format_factor =  format_factor * (2660 / 1000) -- see https://www.wikiwand.com/en/Metric_typographic_units
    elseif format == "in" then
        format_factor = 1 / 25.4
    end

    --  Screen:scaleBySize(px) returns real pixels from the number used in KOReader after scalating it taking into account device resolution and software dpi if set
    local display_dpi = Device:getDeviceScreenDPI() or Screen:getDPI() -- use device hardcoded dpi if available
    return Screen:scaleBySize(px) / display_dpi * 25.4 * format_factor

end

local WPP = 240

getSessionsInfo = function(footer)
    local DataStorage = require("datastorage")
    local db_location = DataStorage:getSettingsDir() .. "/statistics.sqlite3"
    if not footer.ui.statistics then
        return "n/a"
    end
    local session_started = footer.ui.statistics.start_current_period
    local user_duration_format = G_reader_settings:readSetting("duration_format", "classic")
    -- best to e it to letters, to get '2m' ?
    user_duration_format = "letters"

    -- No necesitamos el id del libro para poder traer las páginas en la sesión actual
    local id_book = footer.ui.statistics.id_curr_book
    if id_book == nil then
        id_book = 0
    end

    local conn = SQ3.open(db_location)
    local sql_stmt ="SELECT count(id_book) AS sessions FROM wpm_stat_data"
    local sessions = conn:rowexec(sql_stmt)
    local sql_stmt ="SELECT avg(wpm) FROM wpm_stat_data where wpm > 0"
    local avg_wpm = conn:rowexec(sql_stmt)

    sql_stmt = [[SELECT SUM(sum_duration)
        FROM   (
                    SELECT sum(duration)    AS sum_duration
                    FROM   wpm_stat_data
                WHERE DATE(start_time,'unixepoch','localtime') > DATE(DATE('now', '-7 day','localtime'),'localtime')
                GROUP BY DATE(start_time,'unixepoch','localtime'));"
                );
    ]]
    local avg_last_seven_days = conn:rowexec(sql_stmt)

    sql_stmt = [[SELECT SUM(sum_duration)
    FROM   (
                SELECT sum(duration)    AS sum_duration
                FROM   wpm_stat_data
            WHERE DATE(start_time,'unixepoch','localtime') > DATE(DATE('now', '-30 day','localtime'),'localtime')
            GROUP BY DATE(start_time,'unixepoch','localtime'));"
            );
    ]]
    local avg_last_thirty_days = conn:rowexec(sql_stmt)


    sql_stmt = [[SELECT SUM(sum_duration)
    FROM   (
                SELECT sum(duration)    AS sum_duration
                FROM   wpm_stat_data
            WHERE DATE(start_time,'unixepoch','localtime') > DATE(DATE('now', '-60 day','localtime'),'localtime')
            GROUP BY DATE(start_time,'unixepoch','localtime'));"
            );
    ]]
    local avg_last_sixty_days = conn:rowexec(sql_stmt)

    sql_stmt = [[SELECT SUM(sum_duration)
    FROM   (
                SELECT sum(duration)    AS sum_duration
                FROM   wpm_stat_data
            WHERE DATE(start_time,'unixepoch','localtime') > DATE(DATE('now', '-90 day','localtime'),'localtime')
            GROUP BY DATE(start_time,'unixepoch','localtime'));"
            );
    ]]
    local avg_last_ninety_days = conn:rowexec(sql_stmt)

    sql_stmt = [[SELECT SUM(sum_duration)
    FROM   (
                SELECT sum(duration)    AS sum_duration
                FROM   wpm_stat_data
            WHERE DATE(start_time,'unixepoch','localtime') > DATE(DATE('now', '-180 day','localtime'),'localtime')
            GROUP BY DATE(start_time,'unixepoch','localtime'));"
            );
    ]]
    local avg_last_hundred_and_eighty_days = conn:rowexec(sql_stmt)

    conn:close()
    if sessions == nil then
        sessions = 0
    end
    sessions = tonumber(sessions)

    if avg_wpm == nil then
        avg_wpm = 0
    end

    avg_wpm = tonumber(avg_wpm)
    if avg_last_seven_days == nil then
        avg_last_seven_days = 0
    end

    if avg_last_thirty_days == nil then
        avg_last_thirty_days = 0
    end

    if avg_last_sixty_days == nil then
        avg_last_sixty_days = 0
    end

    if avg_last_ninety_days == nil then
        avg_last_ninety_days = 0
    end

    if avg_last_hundred_and_eighty_days == nil then
        avg_last_hundred_and_eighty_days = 0
    end

    avg_last_seven_days = math.floor(tonumber(avg_last_seven_days)/7/60/60 * 100)/100
    avg_last_thirty_days = math.floor(tonumber(avg_last_thirty_days)/30/60/60 * 100)/100
    avg_last_sixty_days = math.floor(tonumber(avg_last_sixty_days)/60/60/60 * 100)/100
    avg_last_ninety_days = math.floor(tonumber(avg_last_ninety_days)/90/60/60 * 100)/100
    avg_last_hundred_and_eighty_days = math.floor(tonumber(avg_last_hundred_and_eighty_days)/180/60/60 * 100)/100

    return sessions, avg_wpm, avg_last_seven_days, avg_last_thirty_days, avg_last_sixty_days, avg_last_ninety_days, avg_last_hundred_and_eighty_days
end

getSessionStats = function(footer)
        local DataStorage = require("datastorage")
        local db_location = DataStorage:getSettingsDir() .. "/statistics.sqlite3"
        if not footer.ui.statistics then
            return "n/a"
        end



        local session_started = footer.ui.statistics.start_current_period
        local user_duration_format = G_reader_settings:readSetting("duration_format", "classic")
        -- best to e it to letters, to get '2m' ?
        -- user_duration_format = "letters"

        -- No necesitamos el id del libro para poder traer las páginas en la sesión actual
        local id_book = footer.ui.statistics.id_curr_book
        if id_book == nil then
            id_book = 0
        end

        local conn = SQ3.open(db_location)
        local sql_stmt = [[
            SELECT count(*)
            FROM   (
                        SELECT sum(duration)    AS sum_duration
                        FROM   page_stat
                        WHERE  start_time >= %d
                        GROUP  BY id_book, page
                   );
        ]]
        local pages_read_session = conn:rowexec(string.format(sql_stmt, session_started))


        local sql_stmt = [[
                SELECT pages
                FROM   book
                WHERE  id = %d;
        ]]


        local total_pages = conn:rowexec(string.format(sql_stmt, id_book))


        local sql_stmt = [[
            SELECT sum(sum_duration)
            FROM    (
                         SELECT sum(duration)    AS sum_duration
                         FROM   page_stat
                         WHERE  start_time >= %d
                         GROUP  BY id_book, page
                    );
        ]]

        local now_stamp = os.time()
        local now_t = os.date("*t")
        local from_begin_day = now_t.hour * 3600 + now_t.min * 60 + now_t.sec
        local start_today_time = now_stamp - from_begin_day

        local read_today = conn:rowexec(string.format(sql_stmt,start_today_time))

        local flow = footer.ui.document:getPageFlow(footer.pageno)

        conn:close()
        if pages_read_session == nil then
            pages_read_session = 0
        end
        pages_read_session = tonumber(pages_read_session)

        if total_pages == nil then
            total_pages = 0
        end
        total_pages = tonumber(total_pages)
        --local percentage_session = footer.pageno/total_pages

        if read_today == nil then
            read_today = 0
        end
        read_today = tonumber(read_today)

        local percentage_session = pages_read_session/total_pages
        local wpm_session = 0

        -- local title_pages = footer.ui.document._document:getDocumentProps().title
        -- local title_words = 0
        -- if (title_pages:find("([0-9,]+w)") ~= nil) then
        --     title_words = title_pages:match("([0-9,]+w)"):gsub("w",""):gsub(",","")
        -- end
        -- -- Just to calculate the sesssion wpm I will assume the WPP to be calculated with the books number of words/syntetic pages for the configuration
        -- -- Not accurate since pages we turn quick are counted when they should not
        -- WPP_SESSION = math.floor((title_words/footer.pages * 100) / 100)
        if pages_read_session > 0 then
            wpm_session = math.floor(((pages_read_session * WPP)/((os.time() - session_started)/60))* 100) / 100
        end

        local words_session = pages_read_session * WPP
        -- logger.warn(pages_read_session)
        -- logger.warn(percentage_session)

        percentage_session = math.floor(percentage_session*1000)/10
        local duration = datetime.secondsToClockDuration(user_duration_format, os.time() - session_started, false)


        local duration_raw =  math.floor(((os.time() - session_started)/60)* 100) / 100
        if duration_raw == nil then
            duration_raw = 0
        end
        return percentage_session, pages_read_session, duration, wpm_session, words_session, duration_raw, read_today
    end

getTodayBookStats = function()
    local now_stamp = os.time()
    local now_t = os.date("*t")
    local from_begin_day = now_t.hour * 3600 + now_t.min * 60 + now_t.sec
    local start_today_time = now_stamp - from_begin_day
    local DataStorage = require("datastorage")
    local db_location = DataStorage:getSettingsDir() .. "/statistics.sqlite3"
    local conn = SQ3.open(db_location)
    local sql_stmt = [[
        SELECT sum(duration), SUM(total_pages)
        FROM   wpm_stat_data
        WHERE  start_time >= %d
    ]]
    local today_duration, today_pages =  conn:rowexec(string.format(sql_stmt, start_today_time))
    conn:close()
    if today_pages == nil then
        today_pages = 0
    end
    if today_duration == nil then
        today_duration = 0
    end
    today_duration = tonumber(today_duration)
    today_pages = tonumber(today_pages)
    local wpm_today = 0
    if today_pages > 0 then
        wpm_today = math.floor(((today_pages * WPP)/((today_duration)/60))* 100) / 100
    end

    local words_today = today_pages * WPP
    return today_duration, today_pages, wpm_today, words_today
end

getThisWeekBookStats = function()
    local now_stamp = os.time()
    local now_t = os.date("*t")
    local DataStorage = require("datastorage")
    local db_location = DataStorage:getSettingsDir() .. "/statistics.sqlite3"
    local from_begin_day = now_t.hour * 3600 + now_t.min * 60 + now_t.sec
    local start_today_time = now_stamp - from_begin_day
    local conn = SQ3.open(db_location)
    local sql_stmt = [[
        SELECT sum(duration), SUM(total_pages)
        FROM   wpm_stat_data
        WHERE  start_time >= strftime('%s', DATE('now', 'weekday 0','-6 day'))
    ]]
   local week_duration, week_pages = conn:rowexec(sql_stmt)
    conn:close()
    if week_pages == nil then
        week_pages = 0
    end
    if week_duration == nil then
        week_duration = 0
    end
    week_duration = tonumber(week_duration)
    week_pages = tonumber(week_pages)

    local wpm_week = 0
    if week_pages > 0 then
        wpm_week = math.floor(((week_pages * WPP)/((week_duration)/60))* 100) / 100
    end

    local words_week = week_pages * WPP

    return week_duration, week_pages, wpm_week, words_week
end

getThisMonthBookStats = function()
    local now_stamp = os.time()
    local now_t = os.date("*t")
    local DataStorage = require("datastorage")
    local db_location = DataStorage:getSettingsDir() .. "/statistics.sqlite3"
    local from_begin_day = now_t.hour * 3600 + now_t.min * 60 + now_t.sec
    local start_today_time = now_stamp - from_begin_day
    local conn = SQ3.open(db_location)
    local sql_stmt = [[
        SELECT sum(duration), SUM(total_pages)
        FROM   wpm_stat_data
        WHERE DATE(start_time, 'unixepoch', 'localtime') >= DATE('now', 'localtime', 'start of month')
    ]]
   local month_duration, month_pages = conn:rowexec(sql_stmt)
    conn:close()
    if month_pages == nil then
        month_pages = 0
    end
    if month_duration == nil then
        month_duration = 0
    end
    month_duration = tonumber(month_duration)
    month_pages = tonumber(month_pages)

    local wpm_month = 0
    if month_pages > 0 then
        wpm_month = math.floor(((month_pages * WPP)/((month_duration)/60))* 100) / 100
    end

    local words_week = month_pages * WPP

    return month_duration, month_pages, wpm_month, words_week
end

getReadThisBook = function(footer)
    local now_stamp = os.time()
    local now_t = os.date("*t")
    local DataStorage = require("datastorage")
    local db_location = DataStorage:getSettingsDir() .. "/statistics.sqlite3"
    local from_begin_day = now_t.hour * 3600 + now_t.min * 60 + now_t.sec
    local start_today_time = now_stamp - from_begin_day
    local conn = SQ3.open(db_location)
    local title = footer.ui.document._document:getDocumentProps().title
    if title:match("'") then title = title:gsub("'", "''") end
    local sql_stmt = "SELECT id FROM book where title like 'titles' order by id desc LIMIT 1;"
    local id_book = conn:rowexec(sql_stmt:gsub("titles", title))

    if id_book == nil then
        id_book = 0
    end
    id_book = tonumber(id_book)

    sql_stmt ="SELECT SUM(duration) FROM wpm_stat_data where id_book = ibp"


    local total_time_book = conn:rowexec(sql_stmt:gsub("ibp", id_book))

    if total_time_book == nil then
        total_time_book = 0
    end

    conn:close()

    return total_time_book

end

function PageTextInfo:getGenreBook()
    if not self.ui then return end
    local file_type = string.lower(string.match(self.ui.document.file, ".+%.([^.]+)") or "")
    if file_type == "epub" then
        local css_text = self.ui.document:getDocumentFileContent("OPS/styles/stylesheet.css")
        if css_text == nil then
            css_text = self.ui.document:getDocumentFileContent("stylesheet.css")
        end
        if css_text == nil then
            css_text = self.ui.document:getDocumentFileContent("OEBPS/css/style.css")
        end

        -- $ bsdtar tf arthur-conan-doyle_the-hound-of-the-baskervilles.epub | grep -i css
        -- epub/css/
        -- epub/css/core.css
        -- epub/css/se.css
        -- epub/css/local.css
        if css_text == nil then
            css_text = self.ui.document:getDocumentFileContent("epub/css/core.css")
        end

        local opf_text = self.ui.document:getDocumentFileContent("OPS/Miscellaneous/content.opf")
        if opf_text == nil then
            opf_text = self.ui.document:getDocumentFileContent("content.opf")
        end

        if opf_text == nil then
            opf_text = self.ui.document:getDocumentFileContent("OPS/volume.opf")
        end
        if opf_text == nil then
            opf_text = self.ui.document:getDocumentFileContent("volume.opf")
        end

        if opf_text == nil then
            opf_text = self.ui.document:getDocumentFileContent("OEBPS/volume.opf")
        end

        if opf_text == nil then
            opf_text = self.ui.document:getDocumentFileContent("OEBPS/Miscellaneous/content.opf")
        end
        if opf_text == nil then
            opf_text = self.ui.document:getDocumentFileContent("OEBPS/content.opf")
        end
        if opf_text == nil then
            opf_text = self.ui.document:getDocumentFileContent("content.opf")
        end

        -- $ bsdtar tf arthur-conan-doyle_the-hound-of-the-baskervilles.epub | grep -i content
        -- epub/content.opf
        if opf_text == nil then
            opf_text = self.ui.document:getDocumentFileContent("epub/content.opf")
        end

        local origin = string.match(opf_text, "<opf:meta property=\"calibre:user_metadata\">(.-)</opf:meta>")
        if origin ~= nil then
            origin = string.match(origin, "\"#genre\": {(.-)}")
            if origin ~= nil then
                origin = string.match(origin, " \"#value#\": \".-\"")
                if origin ~= nil then
                    origin = string.match(origin, ": .*")
                    origin = origin:sub(4,origin:len() - 1)
                end
            end
        end
        return origin
    end
end

-- ===== Hero de bookshelf =====
-- The code shared with the sleep screen banner (current book, cover size, card with hidden regions, progress row)
-- lives in bookshelf_hero_core.lua; what is specific to this hero (cache, side column, chapter bar...) stays here.
local HERO_SETT = {
    width_pct = 85,     -- ancho del hero (% de pantalla)
    height_pct = 30,    -- alto de la tarjeta (% de pantalla)
    bottom_height_pct = 9,   -- alto de la tarjeta cuando va abajo de la pagina (% de pantalla): achatado
    bottom_padding = 6,      -- aire alrededor del hero cuando va abajo (px sin escalar)
    hide_regions = { "status", "rating", "metadata", "description", "tags" },
    show_progress = true,
    cover_text_height_pct = 7,  -- alto (% de pantalla) del recorte de la portada cuando va abajo
    cover_text_width_pct = 100, -- ancho (% de pantalla) del recorte de la portada: 100 = todo el ancho
    cover_text_stretch = true,  -- true: el recorte rellena justo ese ancho y alto (se estira); false: mantiene su proporcion
    cover_bands_paths = { "/media/partition/cover_title_bands.lua" }, -- donde busca el resultado de cover_title_bands.py (ademas de la carpeta de ajustes)
    cover_text_candidates = 5,  -- cuantas franjas de la portada se pueden ir probando (menu: next cover text)
    title_crop_pct = 24,     -- alto de la franja de la portada que se recorta como titulo en el hero de abajo (% del alto de la portada)
    background = Blitbuffer.COLOR_WHITE,  -- fondo detrás del hero: Blitbuffer.COLOR_WHITE, Blitbuffer.COLOR_GRAY_E (gris claro) o Blitbuffer.COLOR_LIGHT_GRAY
    padding = 12,        -- aire alrededor del hero (px sin escalar)
    border = 2,          -- grosor del borde (0 = sin borde)
    outer_border = 2,    -- marco exterior hueco (0 = sin marco hueco)
    outer_gap = 6,       -- separación entre el recuadro y el marco hueco
    -- adorno del hero de abajo en lugar del recuadro:
    --   "rule"    = filete encima que se aclara hacia los lados, con un rombo en el centro (separador de libro)
    --   "corners" = solo las cuatro esquinas, como un marco de foto
    --   "box"     = el recuadro de antes (borde + padding)
    frame_style = "rule",
    rule_height = 14,            -- alto de la franja del filete (px sin escalar)
    rule_diamond = 4,            -- medio lado del rombo central (px sin escalar)
    rule_gap = 6,                -- hueco a cada lado del rombo (px sin escalar)
    rule_dark = 0x22,            -- gris del filete en el centro (0x00 negro)
    rule_light = 0xDD,           -- gris del filete en los extremos (casi blanco = se desvanece)
    corner_length = 16,          -- largo de cada brazo de las esquinas (px sin escalar)
    chapter_bar_scale = 0.8,     -- barra del capitulo encima de la del libro: fraccion de su ancho y alto
    chapter_bar_gap = 4,         -- hueco entre la barra del capitulo y la del libro (px sin escalar)
}

local function buildHeroProgressRow(width, pct, book, device_state, progress_cfg)
    return require("bookshelf_hero_core").progressRow(width, pct, book, device_state, progress_cfg)
end

-- settings/calibre.lua: { ["Book file name.epub"] = { pages=, words=, pubdate=, grrating=, grvotes=, ...,
-- ... } }. Also used for the metadata line of the bottom hero.
-- Read once per session. Returns the entry of a book file name, or nil.
local calibre_lua_cache
local function heroCalibreEntry(name)
    if calibre_lua_cache == nil then
        calibre_lua_cache = false
        pcall(function()
            local DataStorage = require("datastorage")
            local chunk = loadfile(DataStorage:getSettingsDir() .. "/calibre.lua")
            local t = chunk and chunk()
            if type(t) == "table" then calibre_lua_cache = t end
        end)
    end
    return calibre_lua_cache and name and calibre_lua_cache[name] or nil
end

-- cover_title_bands.lua, written by cover_title_bands.py: { ["Book file name.epub"] = {top, bottom} or false }, the
-- position of the title on the cover as fractions of its height. It is looked for in HERO_SETT.cover_bands_paths.
local cover_bands_cache
local function heroCoverBand(name)
    if cover_bands_cache == nil then
        cover_bands_cache = false
        pcall(function()
            local DataStorage = require("datastorage")
            local paths = { DataStorage:getSettingsDir() .. "/cover_title_bands.lua" }
            for _, p in ipairs(HERO_SETT.cover_bands_paths or {}) do table.insert(paths, p) end
            for _, path in ipairs(paths) do
                local chunk = loadfile(path)
                local t = chunk and chunk()
                if type(t) == "table" then cover_bands_cache = t return end
            end
        end)
    end
    local b = cover_bands_cache and name and cover_bands_cache[name]
    if type(b) == "table" and tonumber(b[1]) and tonumber(b[2]) then return tonumber(b[1]), tonumber(b[2]) end
end

-- Metadata line "1984 - 275kw - 4.1★ (1234) - 71" (publication year, kilowords, Goodreads rating and votes, prose complexity score). Same data as the
-- file dialog title; it lives in the calibre_data table of the file manager's file chooser, keyed by file name.
-- Returns "" when there is nothing for the open book.
local function heroMetadataText(book, ui)
    local text, extra = "", nil
    pcall(function()
        local rui = ui or require("apps/reader/readerui").instance
        local file = (rui and rui.document and rui.document.file) or (book and book.file) or (book and book.path)
        if not file then return end
        local name = tostring(file):match("([^/]+)$")
        local data
        local FM = package.loaded["apps/filemanager/filemanager"]
        local fc = FM and FM.instance and FM.instance.file_chooser
        if fc and type(fc.calibre_data) == "table" then
            data = fc.calibre_data[name] or fc.calibre_data[(name:gsub("%.[^.]+$", ""))]
        end
        data = data or heroCalibreEntry(name)
        -- each field comes from the calibre data first and from the bookshelf book if it is missing there
        local function field(...)
            for _, src in ipairs({ data or {}, book or {} }) do
                for _, key in ipairs({ ... }) do
                    local v = src[key]
                    if v ~= nil and v ~= "" then return v end
                end
            end
        end
        local parts = {}
        local pub = field("pubdate", "pub_date", "publication_date", "published", "pubyear", "pub_year", "year", "date")
        local year = pub and tostring(pub):match("(%d%d%d%d)")
        if year then table.insert(parts, year) end
        local words = tonumber(field("words"))
        if words then table.insert(parts, math.floor(words / 1000) .. "kw") end
        local rating, votes = field("grrating"), field("grvotes")
        if rating then
            table.insert(parts, tostring(rating) .. "★" .. (votes and (" (" .. tostring(votes) .. ")") or ""))
        end
        -- prose complexity score of the text (bookComplexity.py, through calibre.lua): "71", only the number, added by the caller if it fits
        local score = tonumber(field("complexity_score"))
        if score then
            extra = { full = tostring(math.floor(score + 0.5)) }
        end
        text = table.concat(parts, " - ")
    end)
    return text, extra
end

-- The text taken from the cover itself (only used by the "Bottom: cover text" option of custombg): the band of the cover with the most text-like detail (many light/dark changes
-- in a row) is cut out of the picture and scaled to fit max_w x max_h. A dark band is inverted so it is dark on light.
-- Returns an ImageWidget, or nil when the book has no cover.
-- ui: the reader (self.ui). ReaderUI.instance is not set yet while the book is opening, which made this give nothing
-- (and the hero card appear instead of the cover text) when the picture was made at ReaderReady.
local function heroTitleFromCover(max_w, max_h, ui)
    local ok, widget = pcall(function()
        local rui = ui or require("apps/reader/readerui").instance
        if not (rui and rui.document and rui.document.getCoverPageImage) then return nil end
        local cover = rui.document:getCoverPageImage()
        if not cover then return nil end
        local ImageWidget = require("ui/widget/imagewidget")
        local RenderImage = require("ui/renderimage")
        local W, H = cover:getWidth(), cover:getHeight()
        local frac = math.max(5, math.min(60, HERO_SETT.title_crop_pct or 24)) / 100
        -- small gray copy to measure detail per row
        local sw = 64
        local sh = math.max(8, math.floor(H * sw / W))
        local small = RenderImage:scaleBlitBuffer(cover, sw, sh, false)
        local lum = {}
        for y = 0, sh - 1 do
            local row = {}
            for x = 0, sw - 1 do row[x] = small:getPixel(x, y):getColor8().a end
            lum[y] = row
        end
        local detail, mean = {}, {}
        for y = 0, sh - 1 do
            local d, m = 0, 0
            for x = 0, sw - 1 do
                local v = lum[y][x]
                m = m + v
                if x > 0 then d = d + math.abs(v - lum[y][x - 1]) end
                if y > 0 then d = d + math.abs(v - lum[y - 1][x]) end
            end
            detail[y], mean[y] = d, m / sw
        end
        pcall(function() small:free() end)
        local best_y, band
        -- exact position found beforehand by cover_title_bands.py (OCR against the real title)
        local jb
        local file_name = rui.document.file:match("([^/]+)$")
        local entry = heroCalibreEntry(file_name) -- cover_y0 / cover_y1, put there when calibre.lua is generated
        if type(entry) == "table" and tonumber(entry.cover_y0) and tonumber(entry.cover_y1) then
            jb = { y0 = tonumber(entry.cover_y0), y1 = tonumber(entry.cover_y1) }
        else
            local top, bottom = heroCoverBand(file_name)
            if top then jb = { y0 = top, y1 = bottom } end
        end
        if jb and (jb.y1 - jb.y0 > 0.6 or jb.y1 <= jb.y0) then jb = nil end -- too big to be a title: use the detail search
        if jb then
            best_y = math.max(0, math.min(sh - 2, math.floor(jb.y0 * sh)))
            band = math.max(2, math.min(sh - best_y, math.ceil((jb.y1 - jb.y0) * sh)))
        else
            -- candidates: the best band, then the best one that does not overlap it, and so on.
            -- Which one is the title cannot be known without reading the text, so the chosen rank is saved per book.
            band = math.max(2, math.floor(sh * frac))
            local taken = {}
            local candidates = {}
            for _ = 1, HERO_SETT.cover_text_candidates do
                local best_y, best = nil, -1
                for y0 = 0, sh - band do
                    local free = true
                    for y = y0, y0 + band - 1 do if taken[y] then free = false break end end
                    if free then
                        local sum = 0
                        for y = y0, y0 + band - 1 do sum = sum + detail[y] end
                        if sum > best then best, best_y = sum, y0 end
                    end
                end
                if not best_y then break end
                table.insert(candidates, best_y)
                for y = best_y, best_y + band - 1 do taken[y] = true end
            end
            if #candidates == 0 then return nil end
            local rank = 1
            if rui.doc_settings then rank = tonumber(rui.doc_settings:readSetting("cover_text_rank")) or 1 end
            rank = ((rank - 1) % #candidates) + 1
            best_y = candidates[rank]
        end
        local avg = 0
        for y = best_y, best_y + band - 1 do avg = avg + mean[y] end
        avg = avg / band
        local y0 = math.floor(best_y * H / sh)
        local ch = math.min(H - y0, math.floor(band * H / sh))
        if jb then
            -- exact rows from the saved position (the small copy used above is rounded to about 15 rows of the cover)
            y0 = math.max(0, math.floor(jb.y0 * H))
            ch = math.max(2, math.min(H - y0, math.ceil((jb.y1 - jb.y0) * H)))
        end
        local crop = Blitbuffer.new(W, ch, cover:getType())
        crop:blitFrom(cover, 0, 0, 0, y0, W, ch)
        pcall(function() cover:free() end)
        if avg < 128 then crop:invert() end
        if HERO_SETT.cover_text_stretch then
            -- fills the whole width x height asked for (the band is stretched sideways)
            local stretched = RenderImage:scaleBlitBuffer(crop, max_w, max_h, true)
            return ImageWidget:new{ image = stretched, image_disposable = true }
        end
        return ImageWidget:new{
            image = crop,
            image_disposable = true,
            width = max_w,
            height = max_h,
            scale_factor = 0,
        }
    end)
    return ok and widget or nil
end

-- Progress inside the current chapter (0..1), counting the page on screen as read like the book bar.
-- nil when the book has no table of contents.
local function heroChapterPct(ui)
    local ok, v = pcall(function()
        local rui = ui or require("apps/reader/readerui").instance
        if not (rui and rui.toc and rui.document) then return nil end
        local page = (rui.view and rui.view.state and rui.view.state.page) or rui.document:getCurrentPage()
        if not page then return nil end
        local done = rui.toc:getChapterPagesDone(page)
        local left = rui.toc:getChapterPagesLeft(page)
        if not done or not left then return nil end
        local total = done + left + 1
        if total <= 0 then return nil end
        return math.max(0, math.min(1, (done + 1) / total))
    end)
    return ok and v or nil
end

-- Right side of the narrow hero at the bottom of the page: the metadata line and a long progress bar, centered
-- vertically next to the card. No percentage and no time left.
local function buildHeroProgressSide(width, pct, book, device_state, progress_cfg, ui)
    local Bb = require("ffi/blitbuffer")
    local Font = require("ui/font")
    local VerticalGroup = require("ui/widget/verticalgroup")
    local VerticalSpan = require("ui/widget/verticalspan")
    local CenterContainer = require("ui/widget/container/centercontainer")
    local TextWidget = require("ui/widget/textwidget")
    local HeroBar = require("lib/bookshelf_hero_bar")

    local col = VerticalGroup:new{ align = "center" }
    local meta, extra = heroMetadataText(book, ui)
    if meta ~= "" then
        -- the complexity score goes at the end only if the whole line fits, so it never cuts the year, the words or the rating
        local face = Font:getFace("cfont", 15)
        local candidates = {}
        if extra then
            table.insert(candidates, meta .. " - " .. extra.full)
        end
        table.insert(candidates, meta)
        local tw
        for i, text in ipairs(candidates) do
            if tw then tw:free() end
            local last = (i == #candidates)
            -- the last one (without the complexity) is cut only if it does not fit by itself
            tw = TextWidget:new{ text = text, face = face, padding = 0, fgcolor = Bb.COLOR_BLACK,
                                 max_width = last and width or nil }
            if last or tw:getSize().w <= width then break end
        end
        table.insert(col, CenterContainer:new{ dimen = Geom:new{ w = width, h = tw:getSize().h }, tw })
        table.insert(col, VerticalSpan:new{ width = Screen:scaleBySize(6) })
    end
    local bar_colors
    if progress_cfg.bar_style ~= "pacman" then
        local ok_cp, CP = pcall(require, "lib/bookshelf_cover_progress")
        if ok_cp and CP and CP.pickedBarColors then bar_colors = CP.pickedBarColors() end
    end
    -- chapter bar above the book bar, at chapter_bar_scale of its size (width and height), centered
    local ch_pct = heroChapterPct(ui)
    if ch_pct then
        local k = HERO_SETT.chapter_bar_scale or 0.8
        local ch_w = math.max(40, math.floor(width * k))
        -- at least 10 px high: the drawn styles of 2-bookshelf-bar-styles.lua need w >= 40 and h >= 10,
        -- below that they fall back to "rounded"
        local ch_h = math.max(10, math.floor(Screen:scaleBySize(8) * k + 0.5))
        table.insert(col, CenterContainer:new{
            dimen = Geom:new{ w = width, h = ch_h },
            HeroBar:new{
                width = ch_w,
                height = ch_h,
                percentage = ch_pct,
                style = progress_cfg.bar_style or "bordered",
                colors = bar_colors,
            },
        })
        table.insert(col, VerticalSpan:new{ width = Screen:scaleBySize(HERO_SETT.chapter_bar_gap or 4) })
    end
    table.insert(col, HeroBar:new{
        width = width,
        height = Screen:scaleBySize(8),
        percentage = pct,
        style = progress_cfg.bar_style or "bordered",
        colors = bar_colors,
    })
    return col
end

-- Book progress (0..1) read live from the reader, without going to disk.
local function heroCurrentPct(rui, book)
    local pct
    if rui and rui.document then
        local ok, v = pcall(function()
            local page = (rui.view and rui.view.state and rui.view.state.page) or rui.document:getCurrentPage()
            return page / rui.document:getPageCount()
        end)
        if ok and type(v) == "number" and v == v then pct = math.max(0, math.min(1, v)) end
    end
    pct = pct or tonumber(book and book.book_pct)
    if not pct and rui and rui.doc_settings then
        pct = tonumber(rui.doc_settings:readSetting("percent_finished"))
    end
    return pct
end

-- Cache of the card of the bottom hero (cover + regions): it does not change from one page to the next, so it is
-- made once per book and size, and only the progress column on its right is made again at each page turn.
-- { key, card, book, device_state, progress_cfg }
local hero_card_cache = nil

local function freeHeroCardCache()
    if hero_card_cache and hero_card_cache.card then
        pcall(function() hero_card_cache.card:free() end)
    end
    hero_card_cache = nil
end

-- Devuelve el widget del hero, o nil si bookshelf no está instalado / falla algo.
-- With opts.side the progress goes to the right of the card (centered vertically) instead of under it.
-- With opts.side the card is kept in hero_card_cache, and two more values are returned: true (the card is cached:
-- do not free it) and the progress column (the only part that may be freed).
-- With opts.page_turn and a cached card for this book and size, nothing is saved or read from disk: the cached card
-- is reused and only the progress column is made, with the progress read live from the reader.
local function buildBookshelfHero(width, height, opts)
    local side = opts and opts.side
    local side_w = side and math.floor(width * 0.40) or 0
    local side_gap = side and Screen:scaleBySize(8) or 0
    local full_width = width
    width = width - side_w - side_gap
    local logger = require("logger")
    local VerticalGroup = require("ui/widget/verticalgroup")
    local VerticalSpan = require("ui/widget/verticalspan")

    -- fast path: page turn with the card already made
    if side and opts.page_turn and hero_card_cache then
        local rui = opts.ui or require("apps/reader/readerui").instance
        local file = rui and rui.document and rui.document.file
        local key = table.concat({ tostring(file), width, height }, "|")
        if file and hero_card_cache.key == key then
            local ok_fast, hero, side_col = pcall(function()
                local c = hero_card_cache
                local pct = heroCurrentPct(rui, c.book) or 0
                local col = buildHeroProgressSide(side_w, pct, c.book, c.device_state, c.progress_cfg, rui)
                return HorizontalGroup:new{
                    align = "center",
                    c.card,
                    HorizontalSpan:new{ width = side_gap },
                    col,
                }, col
            end)
            if ok_fast and hero then return hero, true, side_col end
            logger.warn("[reading-motive] hero rápido falló, se reconstruye entero:", hero)
        end
    end

    local cached_side_col = nil
    local ok, card = pcall(function()
        local Hero = require("bookshelf_hero_core")
        local rui = (opts and opts.ui) or require("apps/reader/readerui").instance
        local book, device_state = Hero.prepareBook(rui)
        if not book then return nil end

        local cover_w, cover_h, pad = Hero.coverSize(width, height)
        local card_or_err, progress_cfg = Hero.newCard{
            book = book,
            device_state = device_state,
            has_wallpaper = true,   -- tarjeta sin fondo propio (transparente)
            width = width,
            height = height,
            cover_w = cover_w,
            cover_h = cover_h,
            pad = pad,
            hide_regions = HERO_SETT.hide_regions,
            hide_progress = HERO_SETT.show_progress,
        }
        if not HERO_SETT.show_progress then return card_or_err end

        local pct = Hero.currentPct(book, rui)
        if side then
            -- keep the card for the next page turns (the previous one, of another book or size, is freed)
            freeHeroCardCache()
            local file = rui and rui.document and rui.document.file
            if file then
                hero_card_cache = {
                    key = table.concat({ tostring(file), width, height }, "|"),
                    card = card_or_err,
                    book = book,
                    device_state = device_state,
                    progress_cfg = progress_cfg,
                }
            end
            local col = buildHeroProgressSide(side_w, pct or 0, book, device_state, progress_cfg, rui)
            if hero_card_cache then cached_side_col = col end
            return Hero.dayModePaint(HorizontalGroup:new{
                align = "center",
                card_or_err,
                HorizontalSpan:new{ width = side_gap },
                col,
            })
        end
        local row = buildHeroProgressRow(width, pct or 0, book, device_state, progress_cfg)
        return Hero.dayModePaint(VerticalGroup:new{
            align = "left",
            card_or_err,
            VerticalSpan:new{ width = Screen:scaleBySize(6) },
            row,
        })
    end)
    if not ok then
        logger.warn("[reading-motive] no se pudo construir el hero de bookshelf:", card)
        return nil
    end
    if cached_side_col then return card, true, cached_side_col end
    return card
end

-- What the bottom picture shows that can change from one page to the next: if it is the same as the last one painted,
-- the page turn does not make the picture again. For the hero: the pixel the book bar and the chapter bar reach.
-- For the cover text: nothing (only the book and the screen size).
local function bottomHeroSignature(ui, mode, plain)
    if not (ui and ui.document) then return nil end
    local screen_w, screen_h = Screen:getWidth(), Screen:getHeight()
    local file = tostring(ui.document.file)
    local color = tostring(PageTextInfo.screenHasColor())   -- color rendering switched: the picture is made again
    if plain then return table.concat({ mode, "plain", file, screen_w, screen_h, color }, "|") end
    local width = math.floor(screen_w * HERO_SETT.width_pct / 100)
    local side_w = math.floor(width * 0.40)
    local ch_w = math.max(40, math.floor(side_w * (HERO_SETT.chapter_bar_scale or 0.8)))
    local pct = heroCurrentPct(ui) or 0
    local ch = heroChapterPct(ui)
    return table.concat({
        mode, file, screen_w, screen_h, color,
        math.floor(pct * side_w),
        ch and math.floor(ch * ch_w) or -1,
    }, "|")
end

-- The bottom picture is chosen in the custombg menu ("Bottom: bookshelf hero" / "Bottom: cover text", never both and
-- never together with the background or the ruled lines). custombg paints it (custombg:setBottomImage) and calls
-- buildBottomHero(mode) to make it; it is made again at every page turn (see onPageUpdate) so its progress advances.

-- Cover text: the next band of the cover, for books that have no title position saved by cover_title_bands.py
function PageTextInfo:nextCoverText()
    local ds = self.ui and self.ui.doc_settings
    if not ds then return false end
    local max_rank = HERO_SETT.cover_text_candidates
    local rank = (tonumber(ds:readSetting("cover_text_rank")) or 1) + 1
    if rank > max_rank then rank = 1 end
    ds:saveSetting("cover_text_rank", rank)
    self:buildBottomHero("cover")
    UIManager:show(Notification:new{ text = string.format("%d / %d", rank, max_rank) })
    return true
end

-- Ornament of the bottom hero, "rule" style: a thin line across the width that fades out towards the ends
-- (rule_dark in the middle, rule_light at the ends) with a small diamond in the middle, like the separators
-- between sections in printed books. Painted in the band of height band_h at the top of bb.
local function paintHeroRule(bb, w, band_h)
    local Bb = Blitbuffer
    local cy = math.floor(band_h / 2)
    local cx = math.floor(w / 2)
    local r = Screen:scaleBySize(HERO_SETT.rule_diamond)
    local hole = r + Screen:scaleBySize(HERO_SETT.rule_gap)
    local th = math.max(1, Screen:scaleBySize(1))
    local dark, light = HERO_SETT.rule_dark, HERO_SETT.rule_light
    local step = math.max(2, Screen:scaleBySize(3))
    local half = math.max(1, cx - hole)
    -- the line, in short segments, lighter the farther from the middle
    for x = 0, w - 1, step do
        local d = math.abs(x + step / 2 - cx)
        if d > hole then
            local t = math.min(1, (d - hole) / half)
            local grey = math.floor(dark + (light - dark) * t ^ 0.6)
            bb:paintRect(x, cy - math.floor(th / 2), math.min(step, w - x), th, Bb.Color8(grey))
        end
    end
    -- the diamond
    for dy = -r, r do
        local hw = r - math.abs(dy)
        bb:paintRect(cx - hw, cy + dy, 2 * hw + 1, 1, Bb.Color8(dark))
    end
end

-- Ornament of the bottom hero, "corners" style: only the four corners of the frame, like photo corners.
local function paintHeroCorners(bb, w, h)
    local Bb = Blitbuffer
    local len = math.min(Screen:scaleBySize(HERO_SETT.corner_length), math.floor(w / 3), math.floor(h / 3))
    local th = math.max(1, Screen:scaleBySize(HERO_SETT.border))
    local c = Bb.COLOR_BLACK
    -- top left, top right, bottom left, bottom right: one horizontal and one vertical arm each
    bb:paintRect(0, 0, len, th, c)              bb:paintRect(0, 0, th, len, c)
    bb:paintRect(w - len, 0, len, th, c)        bb:paintRect(w - th, 0, th, len, c)
    bb:paintRect(0, h - th, len, th, c)         bb:paintRect(0, h - len, th, len, c)
    bb:paintRect(w - len, h - th, len, th, c)   bb:paintRect(w - th, h - len, th, len, c)
end

-- Color of the bottom picture (hero / cover text): like the other pictures, in color only on a color screen with
-- color rendering on.
-- Needs a custombg that paints the colors: it must set custombg.supportsBottomColor = true and use the 4th argument
-- of setBottomImage (the RGB32 copy). With an older custombg this is false and nothing changes.
function PageTextInfo:wantBottomColor(custombg)
    return custombg and custombg.supportsBottomColor and PageTextInfo.screenHasColor() or false
end

-- Builds the hero picture with the current progress and hands it to the custombg plugin
-- opts.page_turn (from onPageUpdate): nothing is made when the picture would look the same as the one on screen,
-- the cached hero card is reused, and no repaint is asked for (the page turn already repaints the reader).
-- On a color screen (see wantBottomColor) the same picture is also painted in an RGB32 buffer, opaque on white. The
-- gray one stays the mask (shape / transparency, as always) and the RGB32 one gives the colors that fill it.
-- The picture is always made as in day mode: the widgets that build it (the cover ImageWidget) pre-invert their image
-- while Screen.night_mode is on, so that it looks normal once the screen is inverted. Here the picture is shown
-- inverted on purpose (like the text of the page in night mode: cover and hero in negative), and custombg's painter
-- already inverts it with the night mode, so it is built without that pre-inversion. Restored always.
-- The hero / cover text already built, one of each, so switching back to it does not build it again. The key is what
-- can change it: book, screen, colors, progress bars, page, contrast and cover text band
function PageTextInfo:bottomHeroKey(mode)
    local ok, key = pcall(function()
        local custombg = self.ui.custombg
        local ds = self.ui.doc_settings
        return table.concat({
            bottomHeroSignature(self.ui, mode, false),
            tostring(self.view.state.page),
            tostring(custombg.getContrast and custombg:getContrast() or 0),
            tostring(ds and ds:readSetting("cover_text_rank") or 1),
            tostring(self:wantBottomColor(custombg)),
        }, "|")
    end)
    return ok and key or nil
end

-- custombg gets copies: it frees its buffers and changes their contrast
function PageTextInfo:showBottomHero(c, page_turn)
    self.bottom_picture_px = c.px
    self.ui.custombg:setBottomImage(c.bb:copy(), c.gap, true, c.bbc and c.bbc:copy())
    self._bottom_hero_plain = c.plain
    self._bottom_hero_sig = c.sig
    if not page_turn then
        UIManager:setDirty(self.view.dialog, "ui")
    end
end

local function freeBottomHero(c)
    if not c then return end
    c.bb:free()
    if c.bbc then c.bbc:free() end
end

function PageTextInfo:freeBottomHeroes()
    for _k, c in pairs(self._hero_mem or {}) do freeBottomHero(c) end
    self._hero_mem = nil
end

function PageTextInfo:buildBottomHero(mode, opts)
    local was_night = Screen.night_mode
    Screen.night_mode = false
    local ok, res = pcall(self._buildBottomHero, self, mode, opts)
    Screen.night_mode = was_night
    if not ok then error(res, 0) end
    return res
end

function PageTextInfo:_buildBottomHero(mode, opts)
    local custombg = self.ui and self.ui.custombg
    if not (custombg and custombg.setBottomImage) or not mode then return false end
    local page_turn = opts and opts.page_turn
    if page_turn and self._bottom_hero_sig and self.bottom_picture_px then
        local ok_sig, sig = pcall(bottomHeroSignature, self.ui, mode, self._bottom_hero_plain)
        if ok_sig and sig and sig == self._bottom_hero_sig then return true end
    end
    local prepare = opts and opts.prepare -- only build and keep it, nothing on screen changes
    local key = self:bottomHeroKey(mode)
    local kept = self._hero_mem and self._hero_mem[mode]
    if key and kept and kept.key == key then
        if not prepare then self:showBottomHero(kept, page_turn) end
        return true
    end
    do
        local screen_w, screen_h = Screen:getWidth(), Screen:getHeight()
        local hero, keep_card, side_part
        local plain = false  -- the cover text goes without the box (border and padding) around it
        if mode == "cover" then
            -- the text cut out of the cover, as a plain rectangle (no hero)
            hero = heroTitleFromCover(
                math.floor(screen_w * HERO_SETT.cover_text_width_pct / 100),
                math.floor(screen_h * HERO_SETT.cover_text_height_pct / 100),
                self.ui
            )
            plain = hero ~= nil
        end
        if not hero then
            hero, keep_card, side_part = buildBookshelfHero(
                math.floor(screen_w * HERO_SETT.width_pct / 100),
                math.floor(screen_h * HERO_SETT.bottom_height_pct / 100),
                { side = true, ui = self.ui, page_turn = page_turn }
            )
        end
        if not hero then return false end
        local style = plain and "plain" or (HERO_SETT.frame_style or "rule")
        -- square corners: the picture is a buffer, so rounded ones would show white wedges over the text
        local frame = FrameContainer:new{
            background = HERO_SETT.background,
            color = Blitbuffer.COLOR_BLACK,
            bordersize = style == "box" and Screen:scaleBySize(HERO_SETT.border) or 0,
            radius = 0,
            margin = 0,
            padding = style == "plain" and 0 or Screen:scaleBySize(HERO_SETT.bottom_padding),
            hero,
        }
        local fsize = frame:getSize()
        local hero_h = hero:getSize().h
        -- "rule": a band above the hero for the ornament
        local top = style == "rule" and Screen:scaleBySize(HERO_SETT.rule_height) or 0
        local size = { w = fsize.w, h = fsize.h + top }
        -- drawn in grays on white, then turned into a mask (dark = opaque, white = nothing): transparent hero
        local bb = Blitbuffer.new(size.w, size.h, Blitbuffer.TYPE_BB8)
        bb:fill(Blitbuffer.COLOR_WHITE)
        frame:paintTo(bb, 0, top)
        -- color copy: same widget, painted again before it is freed
        local bbc
        if self:wantBottomColor(custombg) then
            local ok_c, c = pcall(Blitbuffer.new, size.w, size.h, Blitbuffer.TYPE_BBRGB32)
            if ok_c and c then
                bbc = c
                bbc:fill(Blitbuffer.COLOR_WHITE)
                frame:paintTo(bbc, 0, top)
            end
        end
        if not plain then
            -- Bottom edge of the hero: the card paints things below its own size (the shadow of the cover, its
            -- soft lower edge), and they land in the bottom padding of the frame, where in the mask they show as a
            -- noisy line. Everything from the end of the card down to the bottom border is cleared to white
            -- (transparent), and the bottom border is painted again, solid. Except on Android: there the text of the
            -- card also reaches below the card size, so only the part under the cover is cleared.
            local border = style == "box" and Screen:scaleBySize(HERO_SETT.border) or 0
            local pad = Screen:scaleBySize(HERO_SETT.bottom_padding)
            local clear_from = top + border + pad + hero_h
            local clear_h = size.h - border - clear_from
            local clear_w = size.w - 2 * border
            if Device:isAndroid() then
                -- width of the cover column: the same card size that buildBookshelfHero uses (width minus side column)
                clear_w = 0
                pcall(function()
                    local width = math.floor(screen_w * HERO_SETT.width_pct / 100)
                    local card_w = width - math.floor(width * 0.40) - Screen:scaleBySize(8)
                    local cover_w, _h, card_pad = require("bookshelf_hero_core").coverSize(card_w,
                        math.floor(screen_h * HERO_SETT.bottom_height_pct / 100))
                    clear_w = math.min(size.w - 2 * border, pad + (card_pad or 0) + cover_w)
                end)
            end
            for _b, buf in ipairs(bbc and { bb, bbc } or { bb }) do
                if clear_h > 0 and clear_w > 0 then
                    buf:paintRect(border, clear_from, clear_w, clear_h, Blitbuffer.COLOR_WHITE)
                end
                if border > 0 then
                    buf:paintRect(0, size.h - border, size.w, border, Blitbuffer.COLOR_BLACK)
                end
            end
        end
        if keep_card then
            -- the card stays in the cache for the next page: only the progress column is freed
            if side_part then pcall(function() side_part:free() end) end
        else
            pcall(function() frame:free() end)
        end
        for _b, buf in ipairs(bbc and { bb, bbc } or { bb }) do
            if style == "rule" then
                paintHeroRule(buf, size.w, top)
            elseif style == "corners" then
                paintHeroCorners(buf, size.w, size.h)
            end
        end
        -- Gray screen (or color rendering off): the RGB copy is the gray picture itself (r = g = b). custombg paints it with
        -- the same direct painter as the colors, which works in night mode too (the mask does not show on the inverted
        -- buffer of the night mode). Made before the mask is inverted.
        if not bbc and custombg.supportsBottomColor then
            local ok_g, g = pcall(Blitbuffer.new, size.w, size.h, Blitbuffer.TYPE_BBRGB32)
            if ok_g and g then
                g:fill(Blitbuffer.COLOR_WHITE)
                g:blitFrom(bb, 0, 0, 0, 0, size.w, size.h)
                bbc = g
            end
        end
        bb:invert()   -- only the gray one: it is the mask. The RGB copy is left as painted
        -- the cover text banner sits flush with the bottom edge of the screen; the hero keeps a small gap
        local gap = plain and 0 or Screen:scaleBySize(HERO_SETT.outer_gap)
        -- height taken at the bottom of the screen (picture + gap), used for the bottom margin
        local ok_sig, sig = pcall(bottomHeroSignature, self.ui, mode, plain)
        local c = { key = key, bb = bb, bbc = bbc, gap = gap, plain = plain, px = size.h + gap,
            sig = ok_sig and sig or nil }   -- bbc: nil on a gray screen
        self._hero_mem = self._hero_mem or {}
        freeBottomHero(self._hero_mem[mode])
        self._hero_mem[mode] = c
        if not prepare then self:showBottomHero(c, page_turn) end
    end
    return true
end

-- The reading motive on screen (nil when there is none). It is closed in onReaderReady of the new reader, in the
-- same step where the reload icon goes away (a timer would close it later than the icon).
local reading_motive_widget = nil

function PageTextInfo.closeReadingMotive()
    local widget = reading_motive_widget
    if not widget then return end
    reading_motive_widget = nil
    pcall(UIManager.close, UIManager, widget)
end


-- Part of the open book read today (0..1), as the ΔPROG of today in the sessions window: the saved sessions of
-- today (stable pages when they have them, else pct_*) plus the session in progress.
function PageTextInfo:getTodayProgress()
    local stats = self.ui and self.ui.statistics
    if not stats then return 0 end
    local total = 0
    if stats.id_curr_book then
        local conn
        pcall(function()
            conn = SQ3.open(DataStorage:getSettingsDir() .. "/statistics.sqlite3")
            -- rowexec() returns no value at all for a NULL sum, hence the parentheses
            local sum = (conn:rowexec(string.format([[
                SELECT sum(CASE
                    WHEN ref_start IS NOT NULL AND ref_end IS NOT NULL AND ref_total > 0
                        THEN (ref_end - ref_start) * 1.0 / ref_total
                    WHEN pct_start IS NOT NULL AND pct_end IS NOT NULL
                        THEN (pct_end - pct_start) / 100.0
                END)
                FROM wpm_stat_data
                WHERE id_book = %d
                  AND date(start_time, 'unixepoch', 'localtime') = date('now', 'localtime');
            ]], stats.id_curr_book)))
            total = tonumber(sum) or 0
        end)
        if conn then pcall(conn.close, conn) end
    end
    -- the session in progress is not saved yet
    pcall(function()
        local start_ref = tonumber(stats._session_start_ref or stats._pending_start_ref)
        local cur_ref = start_ref and tonumber((stats:getCurrentRefPage()))
        local ref_total = start_ref and self.ui.pagemap and tonumber((self.ui.pagemap:getLastPageLabel(true)))
        if cur_ref and ref_total and ref_total > 0 then
            total = total + (cur_ref - start_ref) / ref_total
        else
            local start_pct = tonumber(stats._session_start_pct or stats._pending_start_pct)
            local cur_pct = tonumber((stats:getCurrentProgress()))
            if start_pct and cur_pct then total = total + (cur_pct - start_pct) / 100 end
        end
    end)
    return total
end

-- Picture frame of the main genre of the book (the genre read by getGenreBook, the same one the book info popup shows):
-- the file of settings/custombg named after the genre (Horror.png, 'Science Fiction.png'...). Names are compared
-- without case, spaces or punctuation, and the genre may be a list (Horror, Fantasy: the first one with a picture
-- wins) or a known alias (SciFi, Sci-Fi = Science Fiction). The exact name wins; else a picture whose name contains the
-- genre or the other way round (Horror_frame.png). nil when the book has no genre or there is no picture
PageTextInfo.genre_frame_aliases = {
    scifi = "sciencefiction", sf = "sciencefiction", cienciaficcion = "sciencefiction", cienciaficcin = "sciencefiction",
    terror = "horror", fantasia = "fantasy", misterio = "mystery", romance = "romance",
}

function PageTextInfo:getGenreFrameFile(genre)
    -- a fixed frame chosen in the menu (Sleep screen > Wallpaper > Genre frame): the genre of the book is not used
    local fixed = G_reader_settings:readSetting("genre_cover_fixed_frame")
    if type(fixed) == "string" and fixed ~= "" then
        local path = DataStorage:getSettingsDir() .. "/custombg/" .. fixed
        if lfs.attributes(path, "mode") == "file" then
            return path
        end
        -- the picture is gone: back to the genre of the book
    end
    -- genre given: the book is not open (file manager), it comes from the saved card (getCardSnapshot)
    if genre == false then return nil end
    if genre == nil then
        -- the genre is read from the OPF of the book (several files of the epub tried, a big text searched): once per book
        local doc_file = self.ui and self.ui.document and self.ui.document.file
        local cached = self._genre_cache
        if cached and cached.file == doc_file then
            genre = cached.genre
        else
            genre = self.getGenreBook and self:getGenreBook()
            self._genre_cache = { file = doc_file, genre = genre }
        end
    end
    if type(genre) ~= "string" or genre == "" then return nil end
    local function norm(text) return (text:lower():gsub("[^%w]", "")) end
    -- the pictures of the folder, by normalized name
    local dir = DataStorage:getSettingsDir() .. "/custombg"
    local files = {}
    pcall(function()
        for name in lfs.dir(dir) do
            local base, ext = name:match("^(.+)%.(%w+)$")
            ext = ext and ext:lower()
            if base and (ext == "png" or ext == "jpg" or ext == "jpeg") then
                files[#files + 1] = { name = name, n = norm(base) }
            end
        end
    end)
    -- names to try. First the most specific name of each part of the genre ("Fiction.Fantasy" -> "Fantasy"), with its
    -- alias; then, if no picture matches, the rest of the names of each part, from the most to the least specific
    -- ("Fiction.Fantasy.Epic" -> "Epic", "Fantasy", "Fiction"), and the whole part.
    local wanted, seen = {}, {}
    local function add(n)
        if n ~= "" and not seen[n] then
            seen[n] = true
            wanted[#wanted + 1] = n
            local alias = PageTextInfo.genre_frame_aliases[n]
            if alias and not seen[alias] then
                seen[alias] = true
                wanted[#wanted + 1] = alias
            end
        end
    end
    local parts = {}
    for part in (genre .. ","):gmatch("([^,;/&|]+)[,;/&|]") do
        local segments = {}
        for seg in part:gmatch("[^%.]+") do
            local n = norm(seg)
            if n ~= "" then segments[#segments + 1] = n end
        end
        if #segments > 0 then
            parts[#parts + 1] = segments
            add(segments[#segments])
        end
    end
    local n_primary = #wanted -- the partial matches below are only for these
    for _i, segments in ipairs(parts) do
        for i = #segments - 1, 1, -1 do add(segments[i]) end
        if #segments > 1 then add(table.concat(segments)) end
    end
    local found
    for _i, want in ipairs(wanted) do
        for _j, f in ipairs(files) do
            if f.n == want then found = f.name break end
        end
        if found then break end
    end
    if not found then
        for i = 1, n_primary do
            local want = wanted[i]
            for _j, f in ipairs(files) do
                if f.n:find(want, 1, true) or (#f.n >= 4 and want:find(f.n, 1, true)) then
                    found = f.name
                    break
                end
            end
            if found then break end
        end
    end
    logger.dbg("pagetextinfo: genre frame, genre", genre, "file", found)
    return found and (dir .. "/" .. found) or nil
end

-- The empty areas of the frame picture (its white middle) as runs per row, so the frame can be painted with native
-- blits that skip them (see HollowFrame). No pixel by pixel work on the whole picture: the regions of near white are
-- found on a grid of 1 sample every 4 pixels (a flood fill; only the big regions count, so white parts of the drawing
-- itself stay) and the ends of each run are then fitted to the real pixels of their row.
-- rgb: the picture as an RGB32 buffer. Returns runs[row] = { from1, to1, from2, to2, ... } (0 based, to included)
local function hollowRuns(rgb)
    local ffi = require("ffi")
    local w, h = rgb:getWidth(), rgb:getHeight()
    local data = ffi.cast("uint8_t*", rgb.data)
    local stride = rgb.stride
    local STEP = 4
    local function white(x, y)
        local q = y * stride + x * 4
        return data[q] >= 235 and data[q + 1] >= 235 and data[q + 2] >= 235
    end

    local cw, ch = math.ceil(w / STEP), math.ceil(h / STEP)
    local cwhite = ffi.new("uint8_t[?]", cw * ch)
    for cy = 0, ch - 1 do
        local y = math.min(h - 1, cy * STEP + math.floor(STEP / 2))
        for cx = 0, cw - 1 do
            if white(math.min(w - 1, cx * STEP + math.floor(STEP / 2)), y) then cwhite[cy * cw + cx] = 1 end
        end
    end

    local visited = ffi.new("uint8_t[?]", cw * ch)
    local mask = ffi.new("uint8_t[?]", cw * ch)
    local min_area = math.floor(cw * ch * 0.005)
    local function fill(sx, sy)
        local spans, count = {}, 0
        local stack, n = { sx, sy }, 2
        while n > 0 do
            local y, x = stack[n], stack[n - 1]
            n = n - 2
            local row = y * cw
            if visited[row + x] == 0 and cwhite[row + x] == 1 then
                local l, r = x, x
                while l > 0 and visited[row + l - 1] == 0 and cwhite[row + l - 1] == 1 do l = l - 1 end
                while r < cw - 1 and visited[row + r + 1] == 0 and cwhite[row + r + 1] == 1 do r = r + 1 end
                for i = l, r do visited[row + i] = 1 end
                count = count + (r - l + 1)
                spans[#spans + 1] = { y, l, r }
                for _, yy in ipairs({ y - 1, y + 1 }) do
                    if yy >= 0 and yy < ch then
                        local inrun = false
                        for i = l, r do
                            local free = visited[yy * cw + i] == 0 and cwhite[yy * cw + i] == 1
                            if free and not inrun then
                                n = n + 2
                                stack[n - 1], stack[n] = i, yy
                                inrun = true
                            elseif not free then
                                inrun = false
                            end
                        end
                    end
                end
            end
        end
        return spans, count
    end
    for cy = 0, ch - 1 do
        for cx = 0, cw - 1 do
            local i = cy * cw + cx
            if visited[i] == 0 and cwhite[i] == 1 then
                local spans, count = fill(cx, cy)
                if count >= min_area then
                    for _, sp in ipairs(spans) do
                        for k = sp[2], sp[3] do mask[sp[1] * cw + k] = 1 end
                    end
                end
            end
        end
    end

    -- runs of every row: the cells of the grid, with their ends fitted to the pixels of the row
    local runs = {}
    for y = 0, h - 1 do
        local row = math.floor(y / STEP) * cw
        local list
        local cx = 0
        while cx < cw do
            if mask[row + cx] ~= 0 then
                local c1 = cx
                while c1 + 1 < cw and mask[row + c1 + 1] ~= 0 do c1 = c1 + 1 end
                local l, r = cx * STEP, math.min(w - 1, (c1 + 1) * STEP - 1)
                local k = 0
                if white(l, y) then
                    while l > 0 and k < STEP + 2 and white(l - 1, y) do l = l - 1; k = k + 1 end
                else
                    while l < r and k < STEP + 2 and not white(l, y) do l = l + 1; k = k + 1 end
                end
                k = 0
                if white(r, y) then
                    while r < w - 1 and k < STEP + 2 and white(r + 1, y) do r = r + 1; k = k + 1 end
                else
                    while r > l and k < STEP + 2 and not white(r, y) do r = r - 1; k = k + 1 end
                end
                if r >= l then
                    list = list or {}
                    list[#list + 1], list[#list + 2] = l, r
                end
                cx = c1 + 1
            else
                cx = cx + 1
            end
        end
        runs[y] = list
    end
    return runs
end

-- The picture of the frame painted with native blits that skip its empty areas, so what is under the widget (the page)
-- shows through them. Nothing is converted pixel by pixel: in night mode the picture is painted as it is and the
-- screen inverts it, like the page and the cover (negative); gray screens get a gray copy of the picture (see
-- getGenreFrameWidget). The picture belongs to the cache, free() does not free it
local loadFrameCache, saveFrameCache
-- The frame already scaled (RGB32, raw) and its empty areas are saved in <data dir>/cache/genreframe, so the next
-- times (and after a restart) the big picture is not decoded, scaled and analysed again. A file per picture and
-- screen size; the date and size of the picture are in the name, so changing the picture makes a new one.
local function frameCachePath(file, w, h)
    local attr = lfs.attributes(file)
    if not attr then return nil end
    local name = file:match("([^/]+)$"):gsub("[^%w]", "_")
    local dir = DataStorage:getDataDir() .. "/cache/genreframe"
    return dir, string.format("%s/%s_%d_%d_%dx%d", dir, name, attr.modification or 0, attr.size or 0, w, h)
end

loadFrameCache = function(file, w, h)
    local ok, rgb, runs = pcall(function()
        local _dir, base = frameCachePath(file, w, h)
        if not base then return nil end
        local f = io.open(base .. ".runs", "rb")
        if not f then return nil end
        local text = f:read("*a")
        f:close()
        local chunk = loadstring("return " .. text)
        local runs = chunk and chunk()
        if type(runs) ~= "table" then return nil end
        local raw_f = io.open(base .. ".raw", "rb")
        if not raw_f then return nil end
        local raw = raw_f:read("*a")
        raw_f:close()
        local bb = Blitbuffer.new(w, h, Blitbuffer.TYPE_BBRGB32)
        if #raw ~= bb.stride * h then bb:free() return nil end
        require("ffi").copy(bb.data, raw, #raw)
        return bb, runs
    end)
    if ok and rgb then return rgb, runs end
    return nil
end

saveFrameCache = function(file, w, h, rgb, runs)
    pcall(function()
        local dir, base = frameCachePath(file, w, h)
        if not base then return end
        require("util").makePath(dir)
        -- the .runs file is written last: it is what says the picture is complete
        local f = io.open(base .. ".raw", "wb")
        if not f then return end
        f:write(require("ffi").string(rgb.data, rgb.stride * h))
        f:close()
        local f2 = io.open(base .. ".runs", "wb")
        if not f2 then return end
        f2:write(require("dump")(runs))
        f2:close()
    end)
end

local HollowFrame = require("ui/widget/widget"):extend{
    bb = nil,
    runs = nil,
    w = 0,
    h = 0,
}

function HollowFrame:getSize()
    return Geom:new{ w = self.w, h = self.h }
end

function HollowFrame:paintTo(bb, x, y)
    self.dimen = Geom:new{ x = x, y = y, w = self.w, h = self.h }
    local src, runs, w = self.bb, self.runs, self.w
    -- Devices with software dithering (Kindle PW12): the frame is a gray picture here, drawn with the same dithering as
    -- the cover of the card (a plain blit leaves it flat). Not on a color screen: the picture is RGB32 there
    local dither = Screen.sw_dithering and bb.ditherblitFrom and src:getType() == Blitbuffer.TYPE_BB8
    ditherLog("genre frame", dither and "software: ditherblitFrom"
        or (Screen.hw_dithering and "no dithering in the code (hardware hint decides)"
        or (Screen.sw_dithering and "none: the picture is not gray (RGB32)" or "none: plain blit")))
    local function put(dx, dy, sx, sy, pw, ph)
        if dither then
            bb:ditherblitFrom(src, dx, dy, sx, sy, pw, ph)
        else
            bb:blitFrom(src, dx, dy, sx, sy, pw, ph)
        end
    end
    local block_from -- first row of the rows without empty areas that wait to be painted together
    local function flushBlock(upto)
        if block_from then
            put(x, y + block_from, 0, block_from, w, upto - block_from)
            block_from = nil
        end
    end
    for row = 0, self.h - 1 do
        local list = runs[row]
        if not list then
            block_from = block_from or row
        else
            flushBlock(row)
            local pos = 0
            for i = 1, #list, 2 do
                local l, r = list[i], list[i + 1]
                if l > pos then put(x + pos, y + row, pos, row, l - pos, 1) end
                pos = r + 1
            end
            if pos < w then put(x + pos, y + row, pos, row, w - pos, 1) end
        end
    end
    flushBlock(self.h)
end

function HollowFrame:free() end

function PageTextInfo:freeHollowFrame()
    local c = rawget(self, "_hollow_frame")
    if c and c.bb then c.bb:free() end
    self._hollow_frame = nil
end

-- The cover of the book as the frame of the cover card (option of the sleep screen patch): the cover is stretched to the
-- whole screen and only a band along the four edges is painted, the middle stays transparent (the page shows through it)
-- like the middle of a genre frame. Same dithering as the cover frame of the reader (paintCoverFrame).
PageTextInfo.cover_band_pad = 0 -- white gap between the card and the cover that frames it (dp); 0 = the frame touches the card
PageTextInfo.cover_band_card_percent = 0.40 -- size of the card inside it (genre frame: 0.62 at most)

local CoverBandFrame = require("ui/widget/widget"):extend{
    bb = nil,
    w = 0,
    h = 0,
    -- the hole in the middle, where the card goes (set by buildCoverCardContent once the size of the card is known)
    hole_x = 0,
    hole_y = 0,
    hole_w = 0,
    hole_h = 0,
}

function CoverBandFrame:getSize()
    return Geom:new{ w = self.w, h = self.h }
end

function CoverBandFrame:paintTo(bb, x, y)
    self.dimen = Geom:new{ x = x, y = y, w = self.w, h = self.h }
    local src = self.bb
    local hx, hy, hw, hh = self.hole_x, self.hole_y, self.hole_w, self.hole_h
    local function piece(px, py, w, h)
        if w <= 0 or h <= 0 then return end
        if Screen.sw_dithering and bb.ditherblitFrom then
            ditherLog("cover as frame", "software: ditherblitFrom")
            bb:ditherblitFrom(src, x + px, y + py, px, py, w, h)
        else
            ditherLog("cover as frame", Screen.hw_dithering and "no dithering in the code (hardware hint decides)" or "none: plain blit")
            bb:blitFrom(src, x + px, y + py, px, py, w, h)
        end
    end
    -- the four pieces end exactly where the hole begins and begin exactly where it ends (even when the sizes are odd)
    piece(0, 0, self.w, hy)
    piece(0, hy + hh, self.w, self.h - hy - hh)
    piece(0, hy, hx, hh)
    piece(hx + hw, hy, self.w - hx - hw, hh)
end

function CoverBandFrame:free() end

function PageTextInfo:freeCoverBand()
    local c = rawget(self, "_cover_band")
    if c and c.bb then c.bb:free() end
    self._cover_band = nil
end

-- cover_bb is only read here (the card still uses it): it is not freed. Returns the widget or nil
function PageTextInfo:getCoverBandFrameWidget(cover_bb, file, w, h)
    local ok, widget = pcall(function()
        local gray = isGrayscaleScreen()
        local key = tostring(file) .. "|" .. w .. "x" .. h .. (gray and "|g" or "")
        -- rawget: an instance must not use (and later free) the cache that is kept in the class
        local c = rawget(self, "_cover_band")
        if not (c and c.key == key and c.bb) then
            self:freeCoverBand()
            local scaled = require("ui/renderimage"):scaleBlitBuffer(cover_bb, w, h, false)
            local src
            if gray then
                src = Blitbuffer.new(w, h, Blitbuffer.TYPE_BB8)
                src:fill(Blitbuffer.COLOR_WHITE) -- transparent parts of the cover stay white
                src:blitFrom(scaled, 0, 0, 0, 0, w, h)
                if scaled ~= cover_bb then scaled:free() end
            else
                -- the cover already had this size: scaleBlitBuffer gave the same buffer, which the card owns
                src = (scaled == cover_bb) and cover_bb:copy() or scaled
            end
            c = { key = key, bb = src }
            self._cover_band = c
        end
        return CoverBandFrame:new{
            bb = c.bb,
            w = w,
            h = h,
            -- hole_x / hole_y / hole_w / hole_h: set by buildCoverCardContent when the size of the card is known
        }
    end)
    if not ok then
        logger.warn("pagetextinfo: cover as frame failed:", widget)
        return nil
    end
    return widget
end

-- The frame of the genre stretched to w x h as a widget, or nil. hollow: the empty middle of the picture is
-- transparent (what is under the widget shows through it); that picture is kept for the next time
-- What the cover card needs of the open book, as plain data (it can be saved): so the card can also be built when
-- no book is open (file manager, sleep screen with the last book read). Saved when the book is closed.
function PageTextInfo:getCardSnapshot()
    local candidates = {}
    if self.getFaceName then
        local ok_name, name = pcall(self.getFaceName, self)
        if ok_name and name then candidates[#candidates + 1] = name end
    end
    pcall(function()
        local family = self.ui.document._document:getFontFace()
        if family then
            candidates[#candidates + 1] = family:gsub("%s+", "") .. "-Regular"
            candidates[#candidates + 1] = family
        end
    end)
    -- stable pages when the reader uses them, else screen pages; the percentage always from the screen pages
    local page, page_count = self.view.state.page, self.ui.document:getPageCount()
    local page_label, last_label = page, page_count
    pcall(function()
        if self.ui.pagemap and self.ui.pagemap:wantsPageLabels() then
            local cur = self.ui.pagemap:getCurrentPageLabel(true)
            local last = self.ui.pagemap:getLastPageLabel(true)
            if cur and last then page_label, last_label = cur, last end
        end
    end)
    local genre = self._genre_cache and self._genre_cache.file == self.ui.document.file and self._genre_cache.genre
    if genre == nil or genre == false then
        local ok_g, g = pcall(function() return self.getGenreBook and self:getGenreBook() end)
        genre = ok_g and g or nil
    end
    return {
        file = self.ui.document.file,
        genre = type(genre) == "string" and genre or false,
        fonts = candidates,
        overlay = self:getOverlayColor(),
        page_text = string.format("Page %s of %s  ·  %d%% read  ·  %.1f%% today",
            tostring(page_label), tostring(last_label), math.floor(page / page_count * 100),
            self:getTodayProgress() * 100),
    }
end

function PageTextInfo:saveCardSnapshot()
    local ok, snap = pcall(self.getCardSnapshot, self)
    if ok and snap then
        G_reader_settings:saveSetting("genre_cover_last_card", snap)
    end
end

function PageTextInfo:getGenreFrameWidget(w, h, hollow, genre)
    local time = require("ui/time")
    local t0 = time.now()
    local file = self:getGenreFrameFile(genre)
    if not file then return nil end
    local t_file = time.to_ms(time.since(t0))
    local ok, widget = pcall(function()
        local RenderImage = require("ui/renderimage")
        local ImageWidget = require("ui/widget/imagewidget")
        local gray = isGrayscaleScreen()
        local key = file .. "|" .. w .. "x" .. h .. "|" .. (gray and "g" or "")
        if hollow then
            -- rawget: an instance must not use (and later free) the cache that is kept in the class
            local c = rawget(self, "_hollow_frame")
            if not (c and c.key == key and c.bb) then
                self:freeHollowFrame()
                -- DEBUG (remove): blocks 10 s right where the frame picture is taken, to see what waits for it
                -- logger.warn("pagetextinfo: genre frame DEBUG sleep 10 s START", debug.traceback("", 2))
                -- require("ffi/util").sleep(10)
                -- logger.warn("pagetextinfo: genre frame DEBUG sleep END")
                local rgb, runs = loadFrameCache(file, w, h)
                if not rgb then
                    local t1 = time.now()
                    local bb = RenderImage:renderImageFile(file, false)
                    if not bb then return nil end
                    local t_load = time.to_ms(time.since(t1))
                    t1 = time.now()
                    local scaled = RenderImage:scaleBlitBuffer(bb, w, h, true)
                    local t_scale = time.to_ms(time.since(t1))
                    t1 = time.now()
                    -- read as RGB32 (native blit), painted from there (or from a gray copy on a screen without color)
                    rgb = Blitbuffer.new(w, h, Blitbuffer.TYPE_BBRGB32)
                    rgb:blitFrom(scaled, 0, 0, 0, 0, w, h)
                    scaled:free()
                    local t_blit = time.to_ms(time.since(t1))
                    t1 = time.now()
                    runs = hollowRuns(rgb)
                    timeLog("genre frame", string.format("file %d, load %d, scale %d, RGB32 %d, runs %d ms",
                        t_file, t_load, t_scale, t_blit, time.to_ms(time.since(t1))))
                    saveFrameCache(file, w, h, rgb, runs)
                else
                    timeLog("genre frame from disk cache", string.format("%d ms", time.to_ms(time.since(t0))))
                end
                local src = rgb
                if gray then
                    src = Blitbuffer.new(w, h, Blitbuffer.TYPE_BB8)
                    src:blitFrom(rgb, 0, 0, 0, 0, w, h)
                    rgb:free()
                end
                c = { key = key, bb = src, runs = runs }
                self._hollow_frame = c
            end
            return HollowFrame:new{ bb = c.bb, runs = c.runs, w = w, h = h }
        end
        local bb = RenderImage:renderImageFile(file, false)
        if not bb then return nil end
        local scaled = RenderImage:scaleBlitBuffer(bb, w, h, true)
        return ImageWidget:new{ image = scaled, image_disposable = true }
    end)
    if not ok then
        logger.warn("pagetextinfo: genre frame failed:", widget)
        return nil
    end
    return widget
end

-- Optional picture on top of the cover of the card (a dogear, a ribbon, anything): chosen in the sleep screen menu
-- (patches/2-genre-cover-sleepscreen.lua), from settings/custombg/sleep or settings/dogears. It goes on the top right
-- corner of the cover (the bottom right one for a photo cut at its bottom), its width being a percentage of the width of the cover. Without picture (or if it fails): the cover
function PageTextInfo:addCoverCardOverlay(cover_widget, cover_w, cover_h)
    local name = G_reader_settings:readSetting("genre_cover_overlay")
    if type(name) ~= "string" or name == "" then return cover_widget end
    local path = DataStorage:getSettingsDir() .. "/" .. name
    if lfs.attributes(path, "mode") ~= "file" then return cover_widget end
    local ok, overlay = pcall(function()
        local ImageWidget = require("ui/widget/imagewidget")
        local percent = tonumber(G_reader_settings:readSetting("genre_cover_overlay_size")) or 50
        -- it never goes out of the cover
        local max_w = math.floor(cover_w * math.max(10, math.min(100, percent)) / 100)
        local widget, at_bottom, mid, mid_y
        if path:lower():match("%.svg$") then
            local side = math.min(max_w, cover_h)
            widget = ImageWidget:new{ file = path, width = side, height = side, scale_factor = 0, alpha = true }
        else
            -- decoded and scaled only once: kept (in the class, for every book) until the picture or the size change
            local key = table.concat({ path, lfs.attributes(path, "modification") or 0, max_w, cover_h }, "|")
            local c = PageTextInfo._overlay_cache
            if not (c and c.key == key) then
                local RenderImage = require("ui/renderimage")
                local bb = RenderImage:renderImageFile(path, false)
                if not bb then return nil end
                local scale = math.min(max_w / bb:getWidth(), cover_h / bb:getHeight())
                local w = math.max(1, math.floor(bb:getWidth() * scale))
                local h = math.max(1, math.floor(bb:getHeight() * scale))
                local scaled = RenderImage:scaleBlitBuffer(bb, w, h, true)
                -- a picture cut at its bottom (a photo) has that edge painted; a ribbon or a corner does not
                local sw, sh, painted = scaled:getWidth(), scaled:getHeight(), 0
                for x = 0, sw - 1 do
                    if scaled:getPixel(x, sh - 1):getColorRGB32().alpha > 127 then painted = painted + 1 end
                end
                -- where the painted part is: a ribbon or a photo only fills a part of its transparent picture
                local function isPainted(x, y) return scaled:getPixel(x, y):getColorRGB32().alpha > 20 end
                local left, right, top, bottom = sw, -1, sh, -1
                for x = 0, sw - 1 do
                    for y = 0, sh - 1 do
                        if isPainted(x, y) then
                            left, right, top = math.min(left, x), x, math.min(top, y)
                            for y2 = sh - 1, y, -1 do
                                if isPainted(x, y2) then bottom = math.max(bottom, y2) break end
                            end
                            break
                        end
                    end
                end
                if right < 0 then left, right, top, bottom = 0, sw - 1, 0, sh - 1 end
                c = { key = key, bb = scaled, at_bottom = painted > sw * 0.25,
                    mid = (left + right + 1) / 2, mid_y = (top + bottom + 1) / 2 }
                PageTextInfo._overlay_cache = c
            end
            -- the picture belongs to the cache: the widget does not free it
            widget = ImageWidget:new{ image = c.bb, image_disposable = false, alpha = true }
            at_bottom, mid, mid_y = c.at_bottom, c.mid, c.mid_y
        end
        local size = widget:getSize()
        local x, y = cover_w - size.w, at_bottom and cover_h - size.h or 0
        -- "center": what is painted goes to the middle from left to right (top or bottom as before);
        -- "middle": to the middle of the cover in both directions
        local position = G_reader_settings:readSetting("genre_cover_overlay_position")
        if position == "center" or position == "middle" then
            x = math.floor(cover_w / 2 - (mid or size.w / 2))
        end
        if position == "middle" then
            y = math.floor(cover_h / 2 - (mid_y or size.h / 2))
        end
        widget.overlap_offset = { x, y }
        return widget
    end)
    if not (ok and overlay) then
        logger.warn("pagetextinfo: cover card overlay failed:", path, overlay)
        return cover_widget
    end
    return OverlapGroup:new{
        dimen = Geom:new{ w = cover_w, h = cover_h },
        allow_mirroring = false,
        cover_widget,
        overlay,
    }
end

-- East swipe: the cover of the open book centered, without frame, and under it (not over it) the page, the part of
-- the book read and the part read today. Size: the "Centered card" one of BookLoadCover Plus
-- (patches/2-bookloadcover.lua). Any tap, swipe or key closes it.
-- Builds the cover card: the cover with the page / read / today line under it, inside the picture frame of the genre of
-- the book when there is one (see getGenreFrameFile). Returns content (a full screen widget), getRefreshDimen (function
-- giving the region to refresh: the whole screen with a frame, the card alone without it), has_frame, or nil, reason.
-- opaque: white background behind everything. hollow: the empty middle of the frame is transparent, so the page that is
-- under it shows through (the sleep screen). Used by the
-- east swipe (showCoverCardPopup) and by the sleep screen patch (patches/2-genre-cover-sleepscreen.lua)
function PageTextInfo:buildCoverCardContent(opaque, hollow, snap, cover_as_frame)
    -- snap: the card of the last book read, when no book is open (see getCardSnapshot); else the open book
    local doc = not snap and self.ui and self.ui.document or nil
    if not snap then
        if not doc then return nil, "no book open" end
        snap = self:getCardSnapshot()
    end
    local ok, cover_bb = pcall(function()
        return require("apps/filemanager/filemanagerbookinfo"):getCoverImage(doc, snap.file)
    end)
    if not (ok and cover_bb) then
        return nil, "no cover"
    end

    -- Almost white of a gray cover goes to pure white, so the dithering leaves no dots (a stain) on the white parts
    -- pcall(function()
    --     if cover_bb:getType() ~= Blitbuffer.TYPE_BB8 then return end
    --     local WHITE_FROM = 225 -- gray level from which a pixel becomes white (lower: cleaner, less detail)
    --     local ptr = require("ffi").cast("uint8_t*", cover_bb.data)
    --     local w, h, stride = cover_bb:getWidth(), cover_bb:getHeight(), cover_bb.stride
    --     for y = 0, h - 1 do
    --         local row = y * stride
    --         for x = 0, w - 1 do
    --             if ptr[row + x] >= WHITE_FROM then ptr[row + x] = 255 end
    --         end
    --     end
    -- end)

    local ImageWidget = require("ui/widget/imagewidget")
    local screen_w, screen_h = Screen:getWidth(), Screen:getHeight()
    local full = Geom:new{ x = 0, y = 0, w = screen_w, h = screen_h }

    local percent = tonumber(G_reader_settings:readSetting("bookloadcover_card_size_percent")) or 70
    percent = math.max(30, math.min(95, math.floor(percent))) / 100
    -- Frame of the genre of the book (settings/custombg): the cover and the box go in the empty middle of it
    -- cover_as_frame (sleep screen option): the cover of the book itself, stretched, as the frame instead of the genre one
    local frame_widget
    if cover_as_frame then
        frame_widget = self:getCoverBandFrameWidget(cover_bb, snap.file, screen_w, screen_h)
    end
    local band_frame = frame_widget ~= nil
    frame_widget = frame_widget or self:getGenreFrameWidget(screen_w, screen_h, hollow, snap.genre or false)
    if band_frame then
        percent = math.min(percent, self.cover_band_card_percent) -- smaller: wider side margins around the card
    elseif frame_widget then
        percent = math.min(percent, 0.62)
    end
    local cfg = PageTextInfo.banner_cfg
    local line_h = math.floor(screen_h * 0.07) -- height of the text under the cover
    local box_h = line_h + 2 * cfg.line
    local max_cover_w = math.floor(screen_w * percent)
    -- cover and box under it must fit the screen together
    local max_cover_h = math.min(math.floor(screen_h * percent), screen_h - box_h - 2 * Screen:scaleBySize(8))
    local image = ImageWidget:new{
        image = cover_bb,
        image_disposable = true, -- the cover is ours: freed with the popup
        scale_factor = math.min(max_cover_w / cover_bb:getWidth(), max_cover_h / cover_bb:getHeight()),
        alpha = true,
    }
    local img = image:getSize()
    local img_w, img_h = img.w, img.h

    -- same font and color as the banner of the tap in the center
    local face_source = { font_candidates = snap.fonts }
    local color = PageTextInfo.overlayToColor(snap.overlay)
    local page_text = snap.page_text

    local box_w = img_w - 2 * cfg.line -- inside the border of the box
    local max_text_w = math.floor(box_w * 0.95)
    local max_text_h = math.floor(line_h * cfg.height_fill)
    -- the biggest size at which the line fits the width of the cover and the height of the box
    local size = cfg.font_size
    local function fits()
        local w = TextWidget:new{ text = page_text, face = SessionOverlay.getFace(face_source, size), padding = 0 }
        local sz = w:getSize()
        w:free()
        return sz.w <= max_text_w and sz.h <= max_text_h
    end
    while size > cfg.min_font_size and not fits() do size = size - 1 end
    -- still too long (it would be cut with "..."): shorter text, "102/559  ·  18%  ·  2.1% today", and smaller if needed
    if not fits() then
        page_text = page_text:gsub("^Page (.-) of (.-)  ·  (%d+%%) read", "%1/%2  ·  %3")
        while size > 8 and not fits() do size = size - 1 end
    end

    local line_widget = TextWidget:new{
        text = page_text,
        face = SessionOverlay.getFace(face_source, size),
        fgcolor = color,
        padding = 0,
        max_width = max_text_w,
    }
    line_widget.overlap_offset = {
        math.floor((box_w - line_widget:getSize().w) / 2),
        centeredTextY(line_widget, line_h),
    }

    local box = FrameContainer:new{
        background = Blitbuffer.COLOR_WHITE,
        color = Blitbuffer.COLOR_BLACK,
        bordersize = cfg.line,
        margin = 0,
        padding = 0,
        OverlapGroup:new{
            dimen = Geom:new{ w = box_w, h = line_h },
            allow_mirroring = false, -- the offset above already centres it
            line_widget,
        },
    }

    -- no frame around the cover: this container only keeps the place of the whole on the screen (card.dimen),
    -- for the refresh
    local card = FrameContainer:new{
        bordersize = 0,
        margin = 0,
        padding = 0,
        VerticalGroup:new{
            align = "center",
            self:addCoverCardOverlay(image, img_w, img_h),
            box,
        },
    }
    -- cover as frame: the hole of the frame is just the size of the card (plus a small gap), the cover fills the rest
    if band_frame then
        local cs = card:getSize()
        local pad = Screen:scaleBySize(self.cover_band_pad)
        -- CenterContainer puts the card at floor((screen - card) / 2): the hole starts at the same place, and ends where the
        -- card ends (the right / bottom band is one pixel wider when the difference is odd, no white line is left there)
        local x0 = math.max(0, math.floor((screen_w - cs.w) / 2) - pad)
        local y0 = math.max(0, math.floor((screen_h - cs.h) / 2) - pad)
        local w0 = math.min(screen_w - x0, cs.w + 2 * pad)
        local h0 = math.min(screen_h - y0, cs.h + 2 * pad)
        -- Without a gap, the frame is painted 2 pixels under the edges of the card (the card is opaque and is painted
        -- after it): what the card reports and what it really paints can differ by a pixel, which left a white line
        local ov = pad == 0 and 2 or 0
        frame_widget.hole_x = x0 + ov
        frame_widget.hole_y = y0 + ov
        frame_widget.hole_w = math.max(0, w0 - 2 * ov)
        frame_widget.hole_h = math.max(0, h0 - 2 * ov)
    end
    -- Night mode (negative, like the page) and black and white (gray when color rendering is off): see
    -- bookshelf_hero_core.dayModePaint. card itself stays the container that keeps the dimen for the refresh.
    local shown = card
    local ok_core, core = pcall(require, "bookshelf_hero_core")
    if ok_core and core and core.dayModePaint then shown = core.dayModePaint(card) end
    local content = CenterContainer:new{
        dimen = full:copy(),
        shown,
    }
    if frame_widget then
        local frame_shown = frame_widget
        if not hollow and ok_core and core and core.dayModePaint then
            local ok_paint, painted = pcall(core.dayModePaint, frame_widget)
            if ok_paint and painted then frame_shown = painted end
        end
        content = OverlapGroup:new{
            dimen = full:copy(),
            frame_shown,
            content,
        }
    end
    if opaque then
        content = FrameContainer:new{
            background = Blitbuffer.COLOR_WHITE,
            bordersize = 0,
            margin = 0,
            padding = 0,
            content,
        }
    end
    -- evaluated when the refresh happens: card.dimen only exists once the card has been painted
    local function getRefreshDimen()
        return frame_widget and full or card.dimen
    end
    return content, getRefreshDimen, frame_widget ~= nil
end

-- East swipe: the cover card over the page. Any tap, swipe or key closes it.
function PageTextInfo:showCoverCardPopup()
    -- hollow: with a genre frame its empty middle is transparent, so the page stays visible in it
    -- the option "Cover of the book as frame" of the sleep screen menu also applies here
    local content, getRefreshDimen = self:buildCoverCardContent(false, true, nil,
        G_reader_settings:isTrue("genre_cover_cover_as_frame"))
    if not content then
        UIManager:show(Notification:new{ text = _("No cover for this book") })
        return
    end
    local GestureRange = require("ui/gesturerange")
    local screen_w, screen_h = Screen:getWidth(), Screen:getHeight()
    local full = Geom:new{ x = 0, y = 0, w = screen_w, h = screen_h }
    local popup = InputContainer:new{
        dimen = full,
        content,
    }
    -- the cover is a gray image: dithered, and a flashing refresh of the card only (the whole screen when it has a
    -- frame), so nothing of the page stays in it
    popup.dithered = true
    ditherLog("east swipe card", hintPath())
    popup.ges_events = {
        TapClose = { GestureRange:new{ ges = "tap", range = full } },
        SwipeClose = { GestureRange:new{ ges = "swipe", range = full } },
    }
    if Device:hasKeys() then
        popup.key_events = { AnyKeyPressed = { { Device.input.group.Any } } }
    end
    -- We pass "full" on closing to prevent ghosting if the image is dithered, it is not disturbing
    -- To avoid ghosting we can also uncomment the piece of code in buildCoverCardContent() function
    -- which changes some grays to white
    local function close()
        UIManager:close(popup, "full", getRefreshDimen())
        return true
    end
    popup.onTapClose = close
    popup.onSwipeClose = close
    popup.onAnyKeyPressed = close
    UIManager:show(popup, function()
        return "flashui", getRefreshDimen(), true
    end)
    -- the page below is painted again without the dogear and the corner marks
    self:setCardWidget(popup)
end

-- ===== Función principal =====
function PageTextInfo:onShowReadingMotive(force)
    -- BookLoadCover Plus (patches/2-bookloadcover.lua) already shows its own cover on internal
    -- reloads when "Show cover on internal reload/document switch" is on and the opening mode
    -- shows a cover: in that case this popup is not shown.
    if not force and G_reader_settings:isTrue("bookloadcover_close_on_teardown") then
        local open_mode = G_reader_settings:readSetting("bookloadcover_open_mode", "cover_only")
        if open_mode == "cover_only" or open_mode == "cover_with_widgets" then
            return
        end
    end
    local ScreenSaverWidget = require("ui/widget/screensaverwidget")
    local OverlapGroup = require("ui/widget/overlapgroup")
    local CenterContainer = require("ui/widget/container/centercontainer")
    local ImageWidget = require("ui/widget/imagewidget")
    local Geom = require("ui/geometry")

    local screen_w, screen_h = Screen:getWidth(), Screen:getHeight()

    -- Closes what is on top of the reader (the "reloading" notices and their icon), as BookLoadCover does before
    -- and after its cover: the widgets above the reader / file manager / bookshelf, except `keep`.
    local function closeOverlays(keep)
        local stack = UIManager._window_stack
        if not stack then return end
        local widgets = {}
        for i = #stack, 1, -1 do
            local w = stack[i] and stack[i].widget
            if w then widgets[#widgets + 1] = w end
        end
        for _i, w in ipairs(widgets) do
            if w ~= keep then
                local name = type(w.name) == "string" and w.name:lower() or nil
                if name == "readerui" or name == "filemanager" or name == "bookshelf" then break end
                pcall(UIManager.close, UIManager, w)
            end
        end
    end
    closeOverlays(nil)

    -- hero de bookshelf (nil si no hay bookshelf o falla)
    -- menu setting (Show bookshelf hero as reload motive), off by default: then the image is shown
    local hero = G_reader_settings:isTrue("reading_motive_bookshelf_hero") and buildBookshelfHero(
        math.floor(screen_w * HERO_SETT.width_pct / 100),
        math.floor(screen_h * HERO_SETT.height_pct / 100)
    ) or nil

    local content
    local transparent = false
    if hero then
        -- hero centrado, sin fondo: el resto de la pantalla queda transparente
        transparent = true
        content = CenterContainer:new{
            dimen = Geom:new{ w = screen_w, h = screen_h },
            -- same box as the Kobo style sleep screen banner: white, thin black border, padding 15
            FrameContainer:new{
                background = Blitbuffer.COLOR_WHITE,
                color = Blitbuffer.COLOR_BLACK,
                bordersize = Screen:scaleBySize(1),
                margin = 0,
                padding = Screen:scaleBySize(15),
                hero,
            },
        }
    else
        -- sin bookshelf: la imagen de siempre
        content = ImageWidget:new{
            width = screen_w,
            height = screen_h,
            scale_factor = G_reader_settings:isFalse("screensaver_stretch_images") and 0 or nil,
            stretch_limit_percentage = G_reader_settings:readSetting("screensaver_stretch_limit_percentage"),
            image_disposable = true,
            file = "resources/books.jpg",
            file_do_cache = false,
            alpha = true,
        }
    end

    local group = OverlapGroup:new{
        dimen = { w = screen_w, h = screen_h },
        content,
        nil,
    }
    local screensaver_widget = ScreenSaverWidget:new{
        widget = group,
        background = (not transparent) and Blitbuffer.COLOR_WHITE or nil,
        covers_fullscreen = not transparent,
    }
    screensaver_widget.modal = true
    screensaver_widget.dithered = not transparent
    ditherLog("reading motive screensaver", transparent and "none: transparent, the page below is shown" or hintPath())
    screensaver_widget.name = "ReadingMotive"
    screensaver_widget.onCloseWidget = function() end
    -- ScreenSaverWidget:onShow() requests its own "full" refresh whatever UIManager:show() is
    -- given, which is what flashed. Neutralise it so the "ui" refresh below is the only one.
    screensaver_widget.onShow = function() return true end
    -- "ui" instead of "full": no full-screen flash when the popup appears
    UIManager:show(screensaver_widget, "ui")
    -- reloadDocument() blocks right after this event, so paint now or the popup is never seen
    UIManager:forceRePaint()

    -- The popup goes away in onReaderReady of the new reader. If that never happens (the reload failed) it is
    -- closed after 10 s.
    reading_motive_widget = screensaver_widget
    UIManager:scheduleIn(10, function()
        if reading_motive_widget == screensaver_widget then PageTextInfo.closeReadingMotive() end
    end)
end

function PageTextInfo:onTurnOnWifiKindle()
    local InfoMessage = require("ui/widget/infomessage")
    local rv
    local output = ""
    local NetworkMgr = require("ui/network/manager")
    local execute = io.popen("/mnt/us/scripts/connectNetwork.sh && echo $? || echo $?" )
    output = execute:read('*a')
    execute:close()
    UIManager:show(InfoMessage:new{
        text = T(_(output)),
        face = (Font:getFace("myfont", 16) or Font:getFace("DroidSansMono.ttf", 16)),
    })
end

function PageTextInfo:sendJsonToServer(endpoint, payload, callback)
    local JSON = require("json")
    local logger = require("logger")
    local UIManager = require("ui/uimanager")
    local NetworkMgr = require("ui/network/manager")

    local ok, json_payload = pcall(JSON.encode, payload)
    if not ok then
        logger.err("sendJsonToServer: Failed to encode payload")
        UIManager:show(InfoMessage:new{
            title = _("Encoding error"),
            text = _("Could not prepare request."),
            timeout = 4,
        })
        return
    end

    if not NetworkMgr:isConnected() then
        logger.info("sendJsonToServer: No network connection.")
        NetworkMgr:promptWifiOn(function()
            self:sendJsonToServer(endpoint, payload, callback)
        end, _("Connect to Wi-Fi to send data?"))
        return
    end

    local server_urls = {
        "http://192.168.50.250:5000" .. endpoint,
        "http://" .. (self and self.server or "192.168.43.1") .. ":" .. (self and self.port or "5000") .. endpoint,
    }

    local tmpfile = "/tmp/koreader_generic_response.json"
    local curl_ok = false
    local selected_url = nil
    local curl_path = "curl"
    if Device and Device:isKobo() then
        curl_path = "/mnt/onboard/.niluje/usbnet/bin/curl"
    end

    for _, url in ipairs(server_urls) do
        local cmd = string.format(
            curl_path .. [[ --connect-timeout 2 -s -X POST %s -H "Content-Type: application/json" -d '%s' -o %s]],
            url,
            json_payload:gsub("'", "'\\''"),
            tmpfile
        )
        logger.info("sendJsonToServer: Trying server: " .. url)
        local result = os.execute(cmd)
        if result == 0 then
            curl_ok = true
            selected_url = url
            break
        else
            logger.warn("sendJsonToServer: Failed to contact " .. url)
        end
    end

    if not curl_ok then
        logger.err("sendJsonToServer: All server attempts failed.")
        UIManager:show(InfoMessage:new{
            title = _("Send failed"),
            text = _("Could not contact any server."),
            timeout = 6,
        })
        return
    end

    local f = io.open(tmpfile, "r")
    if not f then
        logger.err("sendJsonToServer: Cannot read result file.")
        return
    end
    local content = f:read("*a")
    f:close()

    local success, response = pcall(function()
        return JSON.decode(content)
    end)

    if not success or not response then
        logger.err("sendJsonToServer: Invalid server response.")
        UIManager:show(InfoMessage:new{
            title = _("Error"),
            text = _("Invalid response from server."),
            timeout = 5,
        })
        return
    end

    -- Call user-defined handler
    callback(response)
end

function PageTextInfo:sendHighlightToServerForMood()
    logger.info("--- Sending highlight to /analyze via generic handler ---")

    if not self.ui.highlight.selected_text or not self.ui.highlight.selected_text.text or self.ui.highlight.selected_text.text == "" then
        logger.warn("No text selected.")
        UIManager:show(Notification:new{ text = _("No text selected.") })
        return
    end

    local util = require("util")
    local text = util.cleanupSelectedText(self.ui.highlight.selected_text.text)
    local book_id = self.ui.doc_props and self.ui.doc_props.title or self.ui.document:getFileName()

    local payload = {
        book_id = book_id,
        visible_text = text,
    }

    self:sendJsonToServer("/analyze", payload, function(response)
        if not response.words then
            logger.err("Analyze: Missing words in response.")
            UIManager:show(InfoMessage:new{
                title = _("Error"),
                text = _("Invalid response from analyze endpoint."),
                timeout = 5,
            })
            return
        end

        local lines = {}
        for _, entry in ipairs(response.words) do
            table.insert(lines, string.format("• %s (%s)", entry.word, entry.level or "?"))
        end

        if response.interpretation then
            table.insert(lines, "")
            table.insert(lines, "Mood: " .. (response.mood or "?"))
            table.insert(lines, response.interpretation)
        end

        UIManager:show(InfoMessage:new{
            title = _("Highlight analyzed"),
            text = table.concat(lines, "\n"),
            timeout = 10,
        })

        logger.info("--- Highlight analyzed successfully via /analyze ---")
    end)
end

function PageTextInfo:sendHighlightToServerForHeatmap()
    local text = util.cleanupSelectedText(self.ui.highlight.selected_text.text)
    local title = self.ui.document.file:match("([^/]+)$"):gsub("^'", ""):gsub("'$", "")
    local string_percentage  = "%0.1f"
    local percentage = string_percentage:format(self.view.footer.progress_bar.percentage * 100)


    local payload = {
        book_name = title,
        word = text,
        percent_limit = percentage,
    }

    self:sendJsonToServer("/heatmap", payload, function(response)
        local lines = {
            string.format("Word: %s", response.word or "?"),
            string.format("Progress: %s", response.progress or "?"),
            "",
            response.heatmap or "(no heatmap)"
        }

        if response.legend then
            table.insert(lines, "")
            table.insert(lines, "Legend:")
            for k, v in pairs(response.legend) do
                table.insert(lines, string.format(" %s = %s", k, v))
            end
        end

        UIManager:show(InfoMessage:new{
            title = _("Heatmap analyzed"),
            text = table.concat(lines, "\n"),
            face = Font:getFace("Consolas-Regular.ttf", 14),
            timeout = 10,
        })
    end)
end

function PageTextInfo:onShowNotebookFileRender()
    local FileManagerBookInfo = require("apps/filemanager/filemanagerbookinfo")
    local notebook_file = FileManagerBookInfo:getNotebookFile(self.ui.doc_settings)
    local file, err = io.open(notebook_file, "r")
    if not file then
        local UIManager = require("ui/uimanager")
        local Notification = require("ui/widget/notification")
        UIManager:show(Notification:new{
            text = _("No file"),
        })
        return
    end
    local content = file:read("*a")
    file:close()
    local VIEWER_CSS = [[
    @page {
        margin: 20;
        font-family: 'Noto Sans CJK TC', 'Noto Sans Arabic', 'Noto Sans Devanagari UI', 'Noto Sans Bengali UI', 'FreeSans', 'Noto Sans', sans-serif;
    }

    body {
        margin: 20;
        line-height: 1.25;
        padding: 0;
    }

    blockquote, dd, pre {
        margin: 0 1em;
    }

    ol, ul, menu {
        margin: 0;
        padding-left: 1.5em;
    }

    ul {
        list-style-type: circle;
    }

    ul ul {
        list-style-type: square;
    }

    ul ul ul {
        list-style-type: disc;
    }

    ul li a {
        display: inline-block;
    }

    table {
        margin: 0;
        padding: 0;
        border-collapse: collapse;
        border-spacing: 0;
        font-size: 0.8em;
    }

    table td, table th {
        border: 1px solid black;
        padding: 0;
    }
    ]]
    local parser_path = "plugins/assistant.koplugin/assistant_mdparser.lua"
    local MD = dofile(parser_path)
    local html_body, err = MD(content)
    local ScrollHtmlWidget = require("ui/widget/scrollhtmlwidget")

    self.scroll_text_w = ScrollHtmlWidget:new {
        html_body = html_body,
        css = VIEWER_CSS,
        default_font_size = Screen:scaleBySize(20),
        width = Screen:getWidth(),
        height = Screen:getHeight(),
        scroll_bar_width = 20,
        text_scroll_span = 0,
        dialog = self.view.dialog,
        close_when_multiswipe = true,
        -- onTapScrollText = function()
        --     UIManager:close(self.scroll_text_w)
        -- end
    }

    local w = Screen:getWidth()
    local h = Screen:getHeight()

    local framed = FrameContainer:new{
        padding = 0,
        margin = 0,
        background = Blitbuffer.COLOR_WHITE,
        self.scroll_text_w,
    }
    local centered = CenterContainer:new{
        dimen = Geom:new{
            w = w,
            h = h,
        },
        framed,
    }

    local movable = MovableContainer:new{
        centered,
    }

    local widget = WidgetContainer:new{
        dimen = Geom:new{
            w = w,
            h = h,
        },
        movable,
    }

    local fc = InputContainer:new{
        width = w,
        height = h,
        widget,
    }

    self.scroll_text_w.dialog = fc

    -- fc:registerTouchZones({
    --     {
    --         id = "close_multiswipe",
    --         ges = "multi_swipe",
    --         handler = function(ges)
    --             UIManager:close(fc, "full")
    --             return true
    --         end,
    --         screen_zone = { ratio_x = 0, ratio_y = 0, ratio_w = 1, ratio_h = 1 },
    --     }
    -- })

    UIManager:show(fc)
end

function PageTextInfo:getCovers(filepath, max_w, max_h)
    local ReadCollection = require("readcollection")
    local BookInfoManager = require("bookinfomanager")
    -- Query database for books in this folder with covers
    local SQ3 = require("lua-ljsqlite3/init")
    local DataStorage = require("datastorage")


    local res
    local special_cover = nil
    if not filepath:match("✪ Collections") and not filepath:match(" Metadata") then
            local db_conn = SQ3.open(DataStorage:getSettingsDir() .. "/bookinfo_cache.sqlite3")
            db_conn:set_busy_timeout(5000)
            local query = string.format([[
                SELECT directory, filename FROM bookinfo
                WHERE directory = '%s/' AND has_cover = 'Y'
                ORDER BY filename ASC LIMIT 40;
        ]], filepath:gsub("'", "''"))
        res = db_conn:exec(query)
        db_conn:close()
    else
        local candidates = {}
        local DataStorage = require("datastorage")
        local last = filepath
        if filepath:match("✪ Collections$") then
            last = filepath:gsub("✪ Collections",("Collections"))
        end
        last = last:gsub("/+$", ""):gsub(" ", ""):match("([^/]+)$")
        local image = "resources/icons/folder." .. last .. ".png"

        local fake_cover ={}
        -- local android = require("android")
        -- android.LOGW("paso " .. image)
        if util.fileExists(image) and self.settings:isTrue("custom_covers_collections") then
            local RenderImage = require("ui/renderimage")
            local bb = RenderImage:renderImageFile(image, false, nil, nil)
            if bb then
                fake_cover.cover_bb = bb
                fake_cover.cover_w  = bb.w
                fake_cover.cover_h  = bb.h
                fake_cover.has_cover = true

                return fake_cover, true
            end
        else
            if filepath then
                local coll = ReadCollection.coll[filepath:match("([^/]+)$")]
                if filepath:match("✪ Collections$") then
                    coll = ReadCollection.coll["favorites"]
                end
                if coll then
                    for _, book in pairs(coll) do
                        if book.file then table.insert(candidates, book.file) end
                    end
                end
            else
                for _, coll in pairs(ReadCollection.coll) do
                    for _, book in pairs(coll) do
                        if book.file then table.insert(candidates, book.file) end
                    end
                end
            end
        end
        local covers = {}
        local dirs = {}
        local files = {}
        while #dirs < 4 and #candidates > 0 do
            local rand_idx = math.random(1, #candidates)
            local fullpath = candidates[rand_idx]
            table.remove(candidates, rand_idx)

            if fullpath and util.fileExists(fullpath) then
                local bookinfo = BookInfoManager:getBookInfo(fullpath, true)
                if bookinfo then
                    table.insert(dirs, fullpath:match("(.*/)"))
                    table.insert(files, fullpath:match("([^/]+)$"))
                end
            end
        end
        res = {
            dirs,
            files,
        }
    end
    return res
end

function PageTextInfo:get_empty_folder_cover(max_w, max_h)
        return nil
    end
--     if self.settings:isTrue("covers_grid_mode") and require("ui/widget/filechooser").display_mode_type == "list" then
--         local w, h = 450, 680
--         local new_h = max_h
--         local new_w = math.floor(w * (new_h / h))
--         local stock_image = "./plugins/pagetextinfo.koplugin/resources/folder.svg"

--         local subfolder_cover_image = ImageWidget:new {
--             file = stock_image,
--             alpha = true,
--             scale_factor = nil,
--             width = new_w,
--             height = new_h,
--         }
--         local cover_size = subfolder_cover_image:getSize()
--         local widget = FrameContainer:new {
--             width = cover_size.w + border_total,
--             height = cover_size.h + border_total,
--             -- radius = Size.radius.default,
--             margin = 0,
--             padding = 0,
--             bordersize = border_size,
--             color = Blitbuffer.COLOR_BLACK,
--             subfolder_cover_image,
--         }
--         local width = math.floor(cover_size.w * 1.5 + border_total)
--         return CenterContainer:new {
--             dimen = Geom:new { w = width, h = max_h },
--             widget,
--         }
--     else
--         return CenterContainer:new {
--             dimen = Geom:new { w = frame_width - border_adjustment, h = max_h },
--             wide = max_w,
--             widget,
--         }
--     end

--     -- return CenterContainer:new {
--     --     dimen = Geom:new { w = max_w, h = max_h },
--     --     wide = math.floor(450 * (max_h / 680)),
--     --     subfolder_cover_image,
--     -- }
-- end

-- Function in VeeBui's KOReader-folder-stacks-series-author patch
function PageTextInfo:getSubfolderCoverStack(filepath, max_w, max_h, factor_x, factor_y, offset_x, offset_y, blanks, mosaic, width, height)
    local ImageWidget = require("ui/widget/imagewidget")
    local BookInfoManager = require("bookinfomanager")
    local res, fake_cover = self:getCovers(filepath, max_w, max_h)
    local border_total = 2*Size.border.thin
    if (res and res[1] and res[2] and res[1][1]) or fake_cover then
        local covers = {}
        if fake_cover then
            table.insert(covers, res)
        else
            local dir_ending = string.sub(res[1][1],-2,-2)
            local num_books = #res[1]
            -- Save all covers
            for i = 1, num_books do
                if #covers >= 4 then break end
                local fullpath = res[1][i] .. res[2][i]

                if util.fileExists(fullpath) then
                    local bookinfo = BookInfoManager:getBookInfo(fullpath, true)
                    if bookinfo and bookinfo.cover_bb and bookinfo.has_cover then
                        table.insert(covers, bookinfo)
                    end
                end
            end
        end
        local available_w = max_w - (#covers-1)*offset_x
        local available_h = max_h - (#covers-1)*offset_y
        -- Make sure this isn't an empty folder
        if #covers > 0 then
            -- Now make the Individual cover widgets
            local cover_widgets = {}
            local cover_max_w = max_w
            local cover_max_h = max_h

            local num_covers = #covers
            -- if num_covers > 1 then
            --     cover_max_h = math.ceil(max_h * (1 - (math.abs(factor_y) * (num_covers - 1))))
            -- end

            -- if self.blanks then
            --     cover_max_h = math.ceil(max_h * (1 - (math.abs(factor_y) * 3)))
            -- end

            for i, bookinfo in ipairs(covers) do
                -- figure out scale factor
                local scale_factor
                if blanks then
                    available_w = max_w - 3*offset_x
                    available_h = max_h - 3*offset_y
                    __, __, scale_factor = BookInfoManager.getCachedCoverSize(
                        bookinfo.cover_w, bookinfo.cover_h,
                        available_w, available_h
                    )
                else
                    __, __, scale_factor = BookInfoManager.getCachedCoverSize(
                        bookinfo.cover_w, bookinfo.cover_h,
                        available_w, available_h
                    )
                end
                -- if #covers == 1 and self.settings:isTrue("enable_extra_tweaks_list_menu_view") then
                --     local w, h = bookinfo.cover_w, bookinfo.cover_h
                --     local new_h = cover_max_w
                --     local new_w = math.ceil(w * (new_h / h))
                --     cover_widget = ImageWidget:new{
                --         image = bookinfo.cover_bb,
                --         width = new_w,
                --         height = new_h,
                --     }
                -- end

                local cover_widget = ImageWidget:new {
                    image = bookinfo.cover_bb,
                    scale_factor = scale_factor,
                }

                if mosaic and self.settings:isTrue("enable_extra_tweaks_mosaic_view") then
                    local n = math.min(#covers, 4)
                    local w = width - offset_x * (n - 1)
                    local h = height - offset_y * (n - 1)

                    cover_widget = ImageWidget:new {
                        image = bookinfo.cover_bb,
                        scale_factor = nil,
                        width = w,
                        height = h,
                    }
                end
                if not mosaic and self.settings:isTrue("enable_extra_tweaks_list_menu_view") then
                    local n = math.min(#covers, 4)

                    -- altura fina, exacta
                    local new_h = height - offset_y * (n - 1)

                    -- mantener aspecto: ancho proporcional a la nueva altura
                    local orig_w = bookinfo.cover_w
                    local orig_h = bookinfo.cover_h
                    local new_w  = math.floor(orig_w * (new_h / orig_h))

                    cover_widget = ImageWidget:new {
                        image = bookinfo.cover_bb,
                        scale_factor = nil,  -- MUY importante para no ignorar width/height
                        width  = new_w,
                        height = new_h,
                    }
                end
                local cover_size = cover_widget:getSize()
                table.insert(cover_widgets, {
                    widget = FrameContainer:new {
                        width = cover_size.w + border_total,
                        height = cover_size.h + border_total,
                        -- radius = Size.radius.default,
                        margin = 0,
                        padding = 0,
                        bordersize = Size.border.thin,
                        color = Blitbuffer.COLOR_BLACK,
                        cover_widget,
                    },
                    size = cover_size
                })
            end

            local num_covers = #covers
            local blanks_no = 0
            if num_covers == 3 then
                blanks_no = 1
            elseif num_covers == 2 then
                blanks_no = 2
            elseif num_covers == 1 then
                blanks_no = 3
            end

            -- blank covers
            if blanks then
                for i = 1, blanks_no do
                    local cover_size = cover_widgets[num_covers].size
                    table.insert(cover_widgets, 1, { -- To insert blank covers at the beginning
                        widget = FrameContainer:new {
                            width = cover_size.w + border_total,
                            height = cover_size.h + border_total,
                            radius = Size.radius.default,
                            margin = 0,
                            padding = 0,
                            bordersize = Size.border.thin, -- Always border for blank covers
                            color = Blitbuffer.COLOR_BLACK,
                            background = Blitbuffer.COLOR_LIGHT_GRAY,
                            HorizontalSpan:new { width = cover_size.w, height = cover_size.h },
                        },
                        size = cover_size
                    })
                end
                -- -- Reverse order
                -- for i = 1, blanks_no do
                --     local cover_size = cover_widgets[num_covers].size
                --     table.insert(cover_widgets, 1, {
                --         widget = FrameContainer:new {
                --             width = cover_size.w + border_total,
                --             height = cover_size.h + border_total,
                --             radius = Size.radius.default,
                --             margin = 0,
                --             padding = 0,
                --             bordersize = Size.border.thin,
                --             color = Blitbuffer.COLOR_BLACK,
                --             background = Blitbuffer.COLOR_LIGHT_GRAY,
                --             HorizontalSpan:new { width = cover_size.w, height = cover_size.h },
                --         },
                --         size = cover_size
                --     })
                -- end
            end
            -- if #covers == 1 and not self.blanks then
            --     -- if self.settings:isTrue("enable_extra_tweaks_list_menu_view") then
            --     --     return LeftContainer:new {
            --     --         dimen = Geom:new { w = max_w, h = max_h },
            --     --         cover_widgets[1].widget,
            --     --     }
            --     -- end

            --     -- The width has to be the same than the width when there are 4 covers, so we escalate it and center it
            --     local cover_size = cover_widgets[1].size
            --     local width = math.floor((cover_size.w * (1 - (self.factor_y * 3))) + 3 * self.offset_x + border_total)
            --     return CenterContainer:new {
            --         dimen = Geom:new { w = width, h = max_h },
            --         cover_widgets[1].widget,
            --     }
            -- end

            local total_width = cover_widgets[1].size.w + border_total + (#cover_widgets-1)*offset_x
            local total_height = cover_widgets[1].size.h + border_total + (#cover_widgets-1)*offset_y

            if mosaic then
                local total_width, total_height = 0, 0
                for i, cover in ipairs(cover_widgets) do
                    total_width = math.max(total_width, cover.size.w + (i-1)*offset_x)
                    total_height = math.max(total_height, cover.size.h + (i-1)*offset_y)
                end

                -- calcular desplazamiento para centrar
                local start_x = math.floor((max_w - total_width)/2)
                local start_y = math.floor((max_h - total_height)/2)

                -- crear FrameContainer de cada portada con offset + centrado
                local children = {}
                local border_adjustment = 0
                if self.settings:isTrue("enable_extra_tweaks_mosaic_view")
                        or self.settings:isTrue("enable_rounded_corners") then
                        border_adjustment = Size.border.thin
                end

                for i, cover in ipairs(cover_widgets) do
                    local padding_left = start_x + (i - 1) * offset_x - border_adjustment
                    if self.settings:isTrue("invert_covers_stack") then
                        local cw = cover.size.w
                        local x = (total_width - cw) - ((i - 1) * offset_x)
                        padding_left = start_x + x - border_adjustment
                    end
                    children[#children+1] = FrameContainer:new{
                        margin = 0,
                        padding = 0,
                        padding_left = padding_left,
                        padding_top  = start_y + (i - 1) * offset_y,
                        bordersize = 0,
                        cover.widget,
                    }
                end
                local overlap = OverlapGroup:new {
                    dimen = Geom:new { w = total_width, h = total_height},
                    table.unpack(children),
                }

                -- return the center container
                return CenterContainer:new {
                    dimen = Geom:new { w = total_width, h = total_height},
                    dont_draw = fake_cover and true or false,
                    FrameContainer:new {
                        width = total_width,
                        height = total_height,
                        margin = 0,
                        padding = 0,
                        -- background = Blitbuffer.colorFromName("orange"),
                        bordersize = 0,
                        color = Blitbuffer.COLOR_BLACK,
                        overlap,
                    },
                }
            else
                local overlap
                local children = {}
                for i, cover in ipairs(cover_widgets) do
                    local padding_left = (i - 1) * offset_x
                    if self.settings:isTrue("invert_covers_stack") then
                        local cw = cover.size.w + border_total
                        padding_left  = (total_width - cw) - ((i - 1) * offset_x)
                    end
                    children[#children + 1] = FrameContainer:new{
                        margin = 0,
                        padding = 0,
                        padding_left = padding_left,
                        padding_top  = (i - 1) * offset_y,
                        bordersize = 0,
                        cover.widget,
                    }
                end
                -- -- Reverse order
                -- for i = #cover_widgets, 1, -1 do
                --     local idx = (#cover_widgets - i)
                --     children[#children + 1] = FrameContainer:new{
                --         margin = 0,
                --         padding = 0,
                --         padding_left = (i - 1) * offset_x,
                --         padding_top  = (i - 1) * offset_y,
                --         bordersize = 0,
                --         cover_widgets[i].widget,
                --     }
                -- end
                overlap = OverlapGroup:new {
                    dimen = Geom:new { w = total_width, h = total_height },
                    table.unpack(children),
                }

                -- I need the proper real size of a cover without reduction, I take the folder image
                local base_w, base_h = 450, 680
                local new_h = max_h
                local new_w = math.ceil(base_w * (new_h / base_h))
                local width = math.ceil((new_w* (1 - (factor_y * 3))) + 3 * offset_x + border_total)
                return CenterContainer:new {
                    dimen = Geom:new { w = width, h = max_h }, -- Center container to have whole width
                    overlap,
                }
            end
        end
    end

    if mosaic then
        return self:get_empty_folder_cover(max_w, max_h)
    else
        return nil
    end
end

function PageTextInfo:getSubfolderCoverGrid(filepath, max_w, max_h, mosaic)
    local ImageWidget = require("ui/widget/imagewidget")
    local BookInfoManager = require("bookinfomanager")
    local res, fake_cover = self:getCovers(filepath, max_w, max_h)

    local function create_blank_cover(width, height, background_idx)
        local border_size = Size.border.thin
        if (mosaic and self.settings:isTrue("enable_extra_tweaks_mosaic_view"))
        or (not mosaic and self.settings:isTrue("enable_extra_tweaks_list_menu_view")) then
            border_size = 0
        end
        local backgrounds = {
            Blitbuffer.COLOR_LIGHT_GRAY,
            Blitbuffer.COLOR_GRAY_D,
            Blitbuffer.COLOR_GRAY_E,
        }
        local max_img_w = width - (border_size * 2)
        local max_img_h = height - (border_size * 2)
        return FrameContainer:new {
            width = width,
            height = height,
            -- radius = Size.radius.default,
            margin = 0,
            padding = 0,
            bordersize = border_size,
            color = Blitbuffer.COLOR_DARK_GRAY,
            background = backgrounds[background_idx],
            CenterContainer:new {
                dimen = Geom:new { w = max_img_w, h = max_img_h },
                HorizontalSpan:new { width = max_img_w, height = max_img_h },
            }
        }
    end

    local function get_stack_grid_size(max_w, max_h)
        local border = Size.border.thin
        local gap    = Size.padding.small
        if ((mosaic and self.settings:isTrue("enable_extra_tweaks_mosaic_view"))
            or (not mosaic and self.settings:isTrue("enable_extra_tweaks_list_menu_view"))) then
            gap = 0
        end
        local max_img_w = math.floor((max_w - (border * 4) - gap) / 2)
        local max_img_h = math.floor((max_h - (border * 4) - gap) / 2)

        if not mosaic then
            max_img_w = math.ceil((max_w - (border * 4) - gap) / 2)
            max_img_h = math.ceil((max_h - (border * 4) - gap) / 2)
        end
        if max_img_w < 10 then max_img_w = max_w * 0.8 end
        if max_img_h < 10 then max_img_h = max_h * 0.8 end

        return max_img_w, max_img_h
    end

    if fake_cover then
        local bb = res.cover_bb

        local border_total = 2 * Size.border.thin

        -- Usar todo el espacio disponible del hueco (max_w x max_h)
        local scale_w = (max_w - border_total) / res.cover_w
        local scale_h = (max_h - border_total) / res.cover_h
        local scale = math.min(scale_w, scale_h)

        local final_w = math.floor(res.cover_w * scale)
        local final_h = math.floor(res.cover_h * scale)

        if (mosaic and self.settings:isTrue("enable_extra_tweaks_mosaic_view"))
            or (not mosaic and self.settings:isTrue("enable_extra_tweaks_list_menu_view")) then
            final_w = max_w
            final_h = max_h
        end

        local img = ImageWidget:new {
            image = res.cover_bb,
            width = final_w,
            height = final_h,
            scale_factor = nil,
        }

        local border_adjustment = border_total
        if (mosaic and (self.settings:isTrue("enable_rounded_corners") or self.settings:isTrue("enable_extra_tweaks_mosaic_view")) or not mosaic) then
            border_adjustment = 0
        end
        return CenterContainer:new {
            dimen = Geom:new { w = max_w + border_adjustment, h = max_h },
            wide = final_w,
            dont_draw = fake_cover and true or false,
            FrameContainer:new {
                margin = 0,
                padding = 0,
                bordersize = (not mosaic and self.settings:isTrue("enable_extra_tweaks_list_menu_view")) and 0 or Size.border.thin,
                color = Blitbuffer.COLOR_BLACK,
                img,
            },
        }
    end

    local max_img_w, max_img_h = get_stack_grid_size(max_w, max_h)
    if res and res[1] and res[2] and res[1][1] then
        -- print("cover final entro")
        local dir_ending = string.sub(res[1][1],-2,-2)
        local num_books = #res[1]
        if num_books > 0 then

            -- Save all covers
            local images = {}
            local w, h = 0, 0
            for i = 1, num_books do
                if #images >= 4 then break end -- the grid only has 4 slots
                local fullpath = res[1][i] .. res[2][i]

                if util.fileExists(fullpath) then
                    local bookinfo = BookInfoManager:getBookInfo(fullpath, true)
                    -- local FileManagerBookInfo = require("apps/filemanager/filemanagerbookinfo")
                    -- local image = FileManagerBookInfo:getCoverImage(nil, fullpath)
                    -- bookinfo.cover_bb = image
                    -- bookinfo.cover_w = 450
                    -- bookinfo.cover_h = 680
                    if bookinfo and bookinfo.cover_bb and bookinfo.has_cover then
                        local border_total = (Size.border.thin * 2)
                        local _, _, scale_factor = BookInfoManager.getCachedCoverSize(
                            bookinfo.cover_w, bookinfo.cover_h, max_img_w, max_img_h)
                        local wimage = ImageWidget:new{
                            image = bookinfo.cover_bb,
                            width  = max_img_w,
                            height = max_img_h,
                            scale_factor = nil,
                        }

                        w = max_img_w
                        h = max_img_h
                        -- if i == 1 then
                        -- Images sizes may varied depending the cached size
                        -- This is not noticed in stack view
                        local w = math.floor((bookinfo.cover_w * scale_factor) + border_total)
                        local h = math.floor((bookinfo.cover_h * scale_factor) + border_total)

                        local border_size = Size.border.thin
                        if (mosaic and self.settings:isTrue("enable_extra_tweaks_mosaic_view"))
                        or (not mosaic and self.settings:isTrue("enable_extra_tweaks_list_menu_view")) then
                            local final_w = max_img_w + 2*Size.border.thin
                            local final_h = max_img_h + 2*Size.border.thin

                            wimage = ImageWidget:new {
                                image = bookinfo.cover_bb,
                                width = final_w,
                                height = final_h,
                                scale_factor = nil,
                            }

                            w = final_w
                            h = final_h
                            border_size = 0
                        end
                        -- end
                        -- print("cover final: ", w, h)
                        table.insert(images, FrameContainer:new {
                            width = max_img_w + (border_size * 2),
                            height = max_img_h + (border_size * 2),
                            margin = 0,
                            padding = 0,
                            -- radius = Size.radius.default,
                            bordersize = border_size,
                            color = Blitbuffer.COLOR_GRAY_3,
                            background = Blitbuffer.COLOR_GRAY_3,
                            wimage,
                        })
                    end
                end
            end

            local row1 = HorizontalGroup:new {}
            local row2 = HorizontalGroup:new {}
            local layout = VerticalGroup:new {}

            if #images == 3 then
                local w3, h3 = images[3]:getSize().w, images[3]:getSize().h
                table.insert(images, 2, create_blank_cover(w3, h3, 3))
            elseif #images == 2 then
                local w1, h1 = images[1]:getSize().w, images[1]:getSize().h
                local w2, h2 = images[2]:getSize().w, images[2]:getSize().h
                table.insert(images, 2, create_blank_cover(w1, h1, 3))
                table.insert(images, 3, create_blank_cover(w2, h2, 2))
            elseif #images == 1 then
                local w1, h1 = images[1]:getSize().w, images[1]:getSize().h
                table.insert(images, 1, create_blank_cover(w1, h1, 3))
                table.insert(images, 2, create_blank_cover(w1, h1, 2))
                table.insert(images, 4, create_blank_cover(w1, h1, 3))
            end

            local gaps = true
            if (mosaic and self.settings:isTrue("enable_extra_tweaks_mosaic_view")) or (not mosaic and self.settings:isTrue("enable_extra_tweaks_list_menu_view")) then
                gaps = false
            end
            for i, img in ipairs(images) do
                if i < 3 then
                    table.insert(row1, img)
                else
                    table.insert(row2, img)
                end
                if i == 1 and gaps then
                    table.insert(row1, HorizontalSpan:new { width = Size.padding.small })
                elseif i == 3 and gaps then
                    table.insert(row2, HorizontalSpan:new { width = Size.padding.small })
                end
            end

            table.insert(layout, row1)
            if gaps then
                table.insert(layout, VerticalSpan:new { width = Size.padding.small })
            end
            table.insert(layout, row2)
            -- return layout
            local border_adjustment = 2*Size.border.thin
            if (mosaic and (self.settings:isTrue("enable_rounded_corners") or self.settings:isTrue("enable_extra_tweaks_mosaic_view"))) or not mosaic then
                border_adjustment = 0
            end
            return CenterContainer:new {
                dimen = Geom:new { w = max_w + border_adjustment, h = max_h},
                wide = self.settings:isTrue("enable_extra_tweaks_mosaic_view") and layout:getSize().w or layout:getSize().w - 2*Size.border.thin,
                FrameContainer:new {
                    margin = 0,
                    padding = 0,
                    -- background = Blitbuffer.colorFromName("orange"),
                    bordersize = (mosaic and self.settings:isTrue("enable_extra_tweaks_mosaic_view")) and Size.border.thin or 0,
                    color = Blitbuffer.COLOR_BLACK,
                    layout,
                },
            }
        else
            return self:get_empty_folder_cover(max_w, max_h)
        end
    else
        return self:get_empty_folder_cover(max_w, max_h)
    end
end

-- Collects the leaf tweaks (with category headers) from the style tweaks menu table
local function collectTweaks(items, out)
    for __, item in ipairs(items) do
        local title = item.text or (item.text_func and item.text_func())
        if type(item.sub_item_table) == "table" then
            if title then table.insert(out, { header = title }) end
            collectTweaks(item.sub_item_table, out)
        elseif item.checked_func and item.callback then
            table.insert(out, { item = item, label = title or "?" })
        end
    end
end

local function buildTweakEntries(ui)
    local raw = {}
    local tweaks_table = ui.styletweak and ui.styletweak.tweaks_table
    if type(tweaks_table) ~= "table" then return raw end
    collectTweaks(tweaks_table, raw)
    -- Drop headers with no tweaks under them
    local out = {}
    for i, e in ipairs(raw) do
        if not e.header or (raw[i + 1] and not raw[i + 1].header) then
            table.insert(out, e)
        end
    end
    return out
end

function PageTextInfo:closeTweaksMenu()
    local UIManager = require("ui/uimanager")
    local d = self.tweaks_dialog
    self.tweaks_dialog = nil
    if d then
        UIManager:close(d, "ui", d.frame_rect)
    end
end

-- Toggle a tweak (the menu item's own callback applies/removes it), then reopen
function PageTextInfo:toggleTweakAndReopen(item)
    local UIManager = require("ui/uimanager")
    local page = self.tweaks_page

    local ok, err = pcall(item.callback)
    if not ok then
        require("logger").dbg("toggle tweak failed:", err)
    end

    UIManager:nextTick(function()
        self:onShowTweaks(page)
    end)
end

function PageTextInfo:onShowTweaks(page)
    local Blitbuffer = require("ffi/blitbuffer")
    local Device = require("device")
    local Font = require("ui/font")
    local Geom = require("ui/geometry")
    local GestureRange = require("ui/gesturerange")
    local Size = require("ui/size")
    local UIManager = require("ui/uimanager")
    local TextWidget = require("ui/widget/textwidget")
    local FrameContainer = require("ui/widget/container/framecontainer")
    local CenterContainer = require("ui/widget/container/centercontainer")
    local LeftContainer = require("ui/widget/container/leftcontainer")
    local InputContainer = require("ui/widget/container/inputcontainer")
    local HorizontalGroup = require("ui/widget/horizontalgroup")
    local VerticalGroup = require("ui/widget/verticalgroup")
    local Screen = Device.screen

    local ROWS_PER_PAGE = 8
    local FONT_SIZE = 18

    local ui = self.ui
    -- Only reflowable documents
    if not ui or not ui.document or ui.paging or not ui.styletweak then
        return true
    end

    local old_dialog = self.tweaks_dialog
    local old_region = old_dialog and old_dialog.frame_rect
        and old_dialog.frame_rect:copy()
    self.tweaks_dialog = nil

    local entries = buildTweakEntries(ui)
    if #entries == 0 then return true end

    local total_pages = math.max(1, math.ceil(#entries / ROWS_PER_PAGE))
    page = math.min(math.max(page or 1, 1), total_pages)
    self.tweaks_page = page

    local has_prev = page > 1
    local has_next = page < total_pages
    local first = (page - 1) * ROWS_PER_PAGE + 1
    local last = math.min(first + ROWS_PER_PAGE - 1, #entries)

    -- Sizes
    local screen = Screen:getSize()
    local dialog_w = math.floor(screen.w * 0.85)
    local font_px = Screen:scaleBySize(FONT_SIZE)
    local row_h = math.floor(font_px * 2.2)
    local text_h = math.floor(font_px * 1.6)
    local baseline = math.floor(font_px * 1.15)
    local thin = Screen:scaleBySize(1)
    local thick = Screen:scaleBySize(3)
    local pad_x = Screen:scaleBySize(8)
    local cells = {}

    local dialog = InputContainer:new{
        dimen = Geom:new{ x = 0, y = 0, w = screen.w, h = screen.h },
        ges_events = {
            Tap = { GestureRange:new{
                ges = "tap",
                range = Geom:new{ x = 0, y = 0, w = screen.w, h = screen.h },
            } },
            Swipe = { GestureRange:new{
                ges = "swipe",
                range = Geom:new{ x = 0, y = 0, w = screen.w, h = screen.h },
            } },
            Hold = { GestureRange:new{
                ges = "hold",
                range = Geom:new{ x = 0, y = 0, w = screen.w, h = screen.h },
            } },
        },
        key_events = Device:hasKeys() and { Close = { { Device.input.group.Back } } } or {},
    }

    function dialog:onSwipe(arg, ges)
        local dir = ges.direction
        if dir == "west" and has_next then
            UIManager:nextTick(function() self.plugin:onShowTweaks(page + 1) end)
        elseif dir == "east" and has_prev then
            UIManager:nextTick(function() self.plugin:onShowTweaks(page - 1) end)
        end
        return true
    end

    -- Long press: the tweak's own description (if the item defines hold_callback)
    function dialog:onHold(arg, ges)
        for __, cell in ipairs(cells) do
            if cell.frame.dimen and ges.pos:intersectWith(cell.frame.dimen)
                    and cell.item.hold_callback then
                pcall(cell.item.hold_callback)
                break
            end
        end
        return true
    end

    local grid = VerticalGroup:new{ align = "center" }

    for i = first, last do
        local e = entries[i]
        if e.header then
            -- Category header (not tappable)
            table.insert(grid, FrameContainer:new{
                bordersize = 0, margin = 0, padding = 0,
                LeftContainer:new{
                    dimen = Geom:new{ w = dialog_w, h = row_h },
                    FrameContainer:new{
                        bordersize = 0, margin = 0, padding = 0,
                        padding_left = pad_x,
                        TextWidget:new{
                            text = e.header,
                            face = Font:getFace("smallinfofontbold", FONT_SIZE),
                            fgcolor = Blitbuffer.COLOR_DARK_GRAY,
                            forced_height = text_h,
                            forced_baseline = baseline,
                            max_width = dialog_w - 2 * pad_x,
                        },
                    },
                },
            })
        else
            local ok, checked = pcall(e.item.checked_func)
            checked = ok and checked and true or false

            local cell_frame = FrameContainer:new{
                bordersize = thin,
                color = Blitbuffer.COLOR_BLACK,
                margin = 0,
                padding = 0,
                FrameContainer:new{
                    -- Thick border only on enabled tweaks
                    bordersize = thick - thin,
                    color = checked and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_WHITE,
                    background = Blitbuffer.COLOR_WHITE,
                    margin = 0,
                    padding = 0,
                    LeftContainer:new{
                        dimen = Geom:new{
                            w = dialog_w - 2 * thick,
                            h = row_h - 2 * thick,
                        },
                        FrameContainer:new{
                            bordersize = 0, margin = 0, padding = 0,
                            padding_left = pad_x,
                            TextWidget:new{
                                text = (checked and "✓ " or "    ") .. e.label,
                                face = Font:getFace("cfont", FONT_SIZE),
                                forced_height = text_h,
                                forced_baseline = baseline,
                                max_width = dialog_w - 2 * thick - 2 * pad_x,
                            },
                        },
                    },
                },
            }
            table.insert(grid, cell_frame)
            table.insert(cells, { frame = cell_frame, item = e.item })
        end
    end

    -- Navigation row
    local nav_w = math.floor(dialog_w / 3)
    local nav_h = math.floor(font_px * 2)

    local function navCell(text, enabled)
        return FrameContainer:new{
            bordersize = 0, padding = 0, margin = 0,
            CenterContainer:new{
                dimen = Geom:new{ w = nav_w, h = nav_h },
                TextWidget:new{
                    text = text,
                    face = Font:getFace("cfont", 26),
                    fgcolor = enabled and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_LIGHT_GRAY,
                },
            },
        }
    end
    table.insert(grid, HorizontalGroup:new{
        navCell("‹", has_prev),
        navCell(string.format("%d / %d", page, total_pages), true),
        navCell("›", has_next),
    })

    local frame = FrameContainer:new{
        background = Blitbuffer.COLOR_WHITE,
        bordersize = Size.border.window,
        radius = Size.radius.window,
        padding = Size.padding.small,
        grid,
    }
    dialog[1] = CenterContainer:new{
        dimen = Geom:new{ w = screen.w, h = screen.h },
        frame,
    }

    local fsize = frame:getSize()
    local frame_rect = Geom:new{
        x = math.floor((screen.w - fsize.w) / 2),
        y = math.floor((screen.h - fsize.h) / 2),
        w = fsize.w,
        h = fsize.h,
    }

    function dialog:onTap(arg, ges)
        for __, cell in ipairs(cells) do
            if cell.frame.dimen and ges.pos:intersectWith(cell.frame.dimen) then
                self.plugin:toggleTweakAndReopen(cell.item)
                return true
            end
        end

        if ges.pos:intersectWith(frame_rect) then
            local nav_top = frame_rect.y + frame_rect.h
                            - Size.border.window - Size.padding.small - nav_h
            if ges.pos.y >= nav_top then
                local third = frame_rect.w / 3
                local rel_x = ges.pos.x - frame_rect.x
                if rel_x < third then
                    if has_prev then
                        UIManager:nextTick(function() self.plugin:onShowTweaks(page - 1) end)
                    end
                elseif rel_x > 2 * third then
                    if has_next then
                        UIManager:nextTick(function() self.plugin:onShowTweaks(page + 1) end)
                    end
                end
            end
            return true
        end

        self.plugin:closeTweaksMenu()
        return true
    end

    function dialog:onClose()
        self.plugin:closeTweaksMenu()
        return true
    end

    dialog.plugin = self
    dialog.frame_rect = frame_rect
    self.tweaks_dialog = dialog

    local region = frame_rect
    if old_region then region = region:combine(old_region) end

    UIManager:show(dialog, "ui", region)
    if old_dialog then
        UIManager:close(old_dialog, "ui", region)
    end
    return true
end

-- ============================================================================
-- MIXINS
--
-- A mixin is a module that does not define its own class: it adds functions
-- (methods, menu builders, event handlers) to a class that already exists.
-- Each mixin file returns a function that receives the class and attaches
-- its code to it:
--
--     -- reading-stats.lua
--     return function(PageTextInfo)
--         function PageTextInfo:onShowReadingStats() ... end
--     end
--
-- `require("reading-stats")(PageTextInfo)` loads the file (cached by require)
-- and runs that function once, so the methods end up on PageTextInfo as if
-- they were written in this main.lua. It is only a way to split a huge file
-- into several smaller ones; behaviour is the same.
--
-- Notes:
--  * Order matters: if two mixins define the same method, the last one wins.
--  * Each mixin is loaded with pcall, so a broken one only loses its own
--    feature instead of making KOReader disable the whole plugin.
--  * This runs once per process (main.lua is loaded once), not once per
--    FileManager / ReaderUI instance. Per-instance work belongs in init().
-- ============================================================================
local mixins = {
    "settings_menu",
    "font_selection_menu",
    "actions_menu",
    "top_reading_sessions",
    "highlight_translate_vocabulary_words",
    "session_book_map",
    "library_session_map",
    "gesture_times",
    "reading-stats",
    "dogear-custom",
    "typography_popup",
    "book_info_popup",
    "book_styles_popup",
    "track-reading-location",
    "paragraph_line_reader",
    -- "bench_window",
    -- "probe_open",
}
for _, name in ipairs(mixins) do
    local ok, mixin = pcall(require, name)
    if ok and type(mixin) == "function" then
        local ok2, err = pcall(mixin, PageTextInfo)
        if not ok2 then logger.warn("[pagetextinfo] mixin failed:", name, err) end
    else
        logger.warn("[pagetextinfo] could not load mixin:", name, mixin)
    end
end

-- ============================================================================
-- PATCHES
--
-- Unlike mixins, patches are standalone scripts: they do not receive the
-- class and return nothing. They monkey-patch KOReader itself (UIManager,
-- Screensaver, menus...) at load time. Loaded after the mixins so anything
-- they look up lazily (e.g. "reading_summary_embed", registered by
-- top_reading_sessions) already exists.
-- ============================================================================
for _, name in ipairs({
    "kobo-style-sleepscreen-banner",
    "cover-card-lockscreen",
    "genre-cover-sleepscreen",
    "touchmenu-icon-warmup",
    "bookloadcover-plus",
    "bookshelf-overlay",
    "bookshelf-bar-styles",
    "bookshelf-start-menu-to-sessions",
}) do
    local ok, err = pcall(require, name)
    if not ok then logger.warn("[pagetextinfo] patch failed:", name, err) end
end

-- the sleep screen patch (patches/2-genre-cover-sleepscreen.lua) builds the card of the last book from the file manager
package.loaded["pagetextinfo_class"] = PageTextInfo
return PageTextInfo
