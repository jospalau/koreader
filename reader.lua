#!./luajit

-- Enforce line-buffering for stdout (this is the default if it points to a tty, but we redirect to a file on most platforms).
io.stdout:setvbuf("line")
-- Enforce a reliable locale for numerical representations
os.setlocale("C", "numeric")

io.write([[
---------------------------------------------
                launching...
  _  _____  ____                _
 | |/ / _ \|  _ \ ___  __ _  __| | ___ _ __
 | ' / | | | |_) / _ \/ _` |/ _` |/ _ \ '__|
 | . \ |_| |  _ <  __/ (_| | (_| |  __/ |
 |_|\_\___/|_| \_\___|\__,_|\__,_|\___|_|

 It's a scroll... It's a codex... It's KOReader!

 [*] Current time: ]], os.date("%x-%X"), "\n")

-- Set up Lua and ffi search paths
require("setupkoenv")

-- Apply startup user patches and execute startup user scripts
local userpatch = require("userpatch")
userpatch.applyPatches(userpatch.early_once)
userpatch.applyPatches(userpatch.early)

local Version = require("version")
io.write(" [*] Version: ", Version:getCurrentRevision(), "\n\n")

-- Load default settings
G_defaults = require("luadefaults"):open()

-- Read settings and check for language override
-- Has to be done before requiring other files because
-- they might call gettext on load
local DataStorage = require("datastorage")
G_reader_settings = require("luasettings"):open(
    DataStorage:getDataDir().."/settings.reader.lua")

local device_id = G_reader_settings:readSetting("device_id")
if device_id == nil or device_id == "" then
    local random = require("random")
    G_reader_settings:saveSetting("device_id", random.uuid())
end

-- Apply the JIT opt tweaks ASAP when the C BB is disabled,
-- because we want to avoid the jit.flush() from bb:enableCBB,
-- which only makes the mcode allocation issues worse on Android...
local is_cbb_enabled = G_reader_settings:nilOrFalse("dev_no_c_blitter")
if not is_cbb_enabled then
    jit.opt.start("loopunroll=45")
end

local lang_locale = G_reader_settings:readSetting("language")
-- Allow quick switching to Arabic for testing RTL/UI mirroring
if os.getenv("KO_RTL") then lang_locale = "ar" end
local _ = require("gettext")
if lang_locale then
    _.changeLang(lang_locale)
end

-- Try to turn the C blitter on/off, and synchronize setting so that UI config reflects real state
local bb = require("ffi/blitbuffer")
bb:setUseCBB(is_cbb_enabled)
is_cbb_enabled = bb:enableCBB(G_reader_settings:nilOrFalse("dev_no_c_blitter"))
G_reader_settings:saveSetting("dev_no_c_blitter", not is_cbb_enabled)

-- Should check DEBUG option in arg and turn on DEBUG before loading other
-- modules, otherwise DEBUG in some modules may not be printed.
local dbg = require("dbg")
if G_reader_settings:isTrue("debug") then dbg:turnOn() end
if G_reader_settings:isTrue("debug") and G_reader_settings:isTrue("debug_verbose") then dbg:setVerbose(true) end

-- Option parsing:
local longopts = {
    debug = "d",
    verbose = "v",
    profile = "p",
    help = "h",
}

local function showusage()
    print("usage: ./reader.lua [OPTION] ... path")
    print("Read all the books on your E-Ink reader")
    print("")
    print("-d               start in debug mode")
    print("-v               debug in verbose mode")
    print("-p               enable Lua code profiling")
    print("-h               show this usage help")
    print("")
    print("If you give the name of a directory instead of a file path, a file")
    print("chooser will show up and let you select a file")
    print("")
    print("If you don't pass any path, the File Manager will be opened")
    print("")
    print("This software is licensed under the AGPLv3.")
    print("See http://github.com/koreader/koreader for more info.")
end

local function getPathFromURI(str)
    local hexToChar = function(x)
        return string.char(tonumber(x, 16))
    end

    local unescape = function(url)
       return url:gsub("%%(%x%x)", hexToChar)
    end

    local prefix = "file://"
    if str:sub(1, #prefix) ~= prefix then
        return str
    end
    return unescape(str):sub(#prefix+1)
end

local lfs = require("libs/libkoreader-lfs")
local file
local directory
local Profiler = nil
local ARGV = arg
local argidx = 1
while argidx <= #ARGV do
    local arg = ARGV[argidx]
    argidx = argidx + 1
    if arg == "--" then break end
    -- parse longopts
    if arg:sub(1,2) == "--" then
        local opt = longopts[arg:sub(3)]
        if opt ~= nil then arg = "-"..opt end
    end
    -- code for each option
    if arg == "-h" then
        return showusage()
    elseif arg == "-d" then
        dbg:turnOn()
    elseif arg == "-v" then
        dbg:setVerbose(true)
    elseif arg == "-p" then
        Profiler = require("jit.p")
        Profiler.start("la")
    else
        -- not a recognized option, should be a filename or directory
        local sanitized_path = getPathFromURI(arg)
        local mode = lfs.attributes(sanitized_path, "mode")
        if mode == "file" then
            file = sanitized_path
        elseif mode == "directory" or mode == "link" then
            directory = sanitized_path
        end
        break
    end
end

-- Setup device
local Device = require("device")

-- Document renderers canvas
local CanvasContext = require("document/canvascontext")
CanvasContext:init(Device)

-- Update the version log file if there was an update or the device has changed
Version:updateVersionLog(Device.model)

-- Handle one time migration stuff (settings, deprecation, ...) in case of an upgrade...
do
    dofile("frontend/ui/data/onetime_migration.lua")
end

-- UI mirroring for RTL languages, and text shaping configuration
local Bidi = require("ui/bidi")
Bidi.setup(lang_locale)
-- Avoid loading UIManager and widgets before here, as they may
-- cache Bidi mirroring settings. Check that with:
-- for name, _ in pairs(package.loaded) do print(name) end

-- User fonts override
local fontmap = G_reader_settings:readSetting("fontmap")
if fontmap ~= nil then
    local Font = require("ui/font")
    for k, v in pairs(fontmap) do
        Font.fontmap[k] = v
    end
end

local UIManager = require("ui/uimanager")

-- Apply developer patches
userpatch.applyPatches(userpatch.late)

-- Load the patches manually here
-- The parameter userpatch.late means patches with 2- prepended to the file name:
-- To be started after UIManager is ready (always)
-- The patch ui-font.lua needs to be loaded first
if G_reader_settings:isTrue("apply_extra_patches") then
    local ok, err = pcall(dofile, "plugins/pagetextinfo.koplugin/ui-font.lua")
    -- local ok, err = pcall(dofile, "plugins/pagetextinfo.koplugin/browser-folder-cover.lua") -- Different approach which works quicker adapted in mosaicmenu.lua
    if not G_reader_settings:readSetting("start_with") == "bookshelf" then
        local ok, err = pcall(dofile, "plugins/pagetextinfo.koplugin/filemanager-titlebar.lua")
        -- local ok, err = pcall(dofile, "plugins/pagetextinfo.koplugin/custom-titlebar.lua")
    end
    if not G_reader_settings:isTrue("simpleui_enabled") then
        local ok, err = pcall(dofile, "plugins/pagetextinfo.koplugin/browser-up-folder.lua")
    end
        local ok, err = pcall(dofile, "plugins/pagetextinfo.koplugin/home-collections.lua")
    local ok, err = pcall(dofile, "plugins/pagetextinfo.koplugin/kobo-style-sleepscreen-banner.lua")
    local ok, err = pcall(dofile, "plugins/pagetextinfo.koplugin/bookloadcover-plus.lua")
    local ok, err = pcall(dofile, "plugins/pagetextinfo.koplugin/bookshelf-overlay.lua")
    local ok, err = pcall(dofile, "plugins/pagetextinfo.koplugin/touchmenu-icon-warmup.lua")
    local ok, err = pcall(dofile, "plugins/pagetextinfo.koplugin/bookshelf-bar-styles.lua")
    local ok, err = pcall(dofile, "plugins/pagetextinfo.koplugin/bookshelf-start-menu-to-sessions.lua")
    -- local ok, err = pcall(dofile, "plugins/pagetextinfo.koplugin/cvs-receipt.lua") -- requires book_receipt_background folder inside main koreader folder
    -- local ok, err = pcall(dofile, "plugins/pagetextinfo.koplugin/sleep-overlay.lua") -- requires sleepoverlays folder inside main koreader folder
    -- local ok, err = pcall(dofile, "plugins/pagetextinfo.koplugin/statusbar-cycle-presets.lua")
    -- local ok, err = pcall(dofile, "plugins/pagetextinfo.koplugin/screensaver-cover.lua")
    -- local ok, err = pcall(dofile, "plugins/pagetextinfo.koplugin/home-metadata.lua")
    -- local ok, err = pcall(dofile, "plugins/pagetextinfo.koplugin/reading-insights-popup.lua") -- In Reading insights plugin
    -- local ok, err = pcall(dofile, "plugins/pagetextinfo.koplugin/reading-stats.lua")
    -- local ok, err = pcall(dofile, "plugins/pagetextinfo.koplugin/Reading_History_Popup_Table_Plus.lua")
    -- local ok, err = pcall(dofile, "plugins/pagetextinfo.koplugin/other_books_author.lua")
    -- local ok, err = pcall(dofile, "plugins/pagetextinfo.koplugin/real-books.lua")
    -- local ok, err = pcall(dofile, "plugins/pagetextinfo.koplugin/mosaic-vertical-label-left.lua")
    -- local ok, err = pcall(dofile, "plugins/pagetextinfo.koplugin/folder-cover-stack-left-spine-label-top.lua")
    -- local ok, err = pcall(dofile, "plugins/pagetextinfo.koplugin/pageno-in-subtitle.lua")
    -- local ok, err = pcall(dofile, "plugins/pagetextinfo.koplugin/hide-pagination.lua")
    -- local ok, err = pcall(dofile, "plugins/pagetextinfo.koplugin/quick-settings.lua")
    -- local ok, err = pcall(dofile, "plugins/pagetextinfo.koplugin/dogear-custom.lua")
    -- local ok, err = pcall(dofile, "plugins/pagetextinfo.koplugin/reading-stats-popup.lua") -- In Reading insights plugin
    -- local ok, err = pcall(dofile, "plugins/pagetextinfo.koplugin/suppress-frontlight-notifications.lua")
    -- local ok, err = pcall(dofile, "plugins/pagetextinfo.koplugin/typography_popup.lua")
    -- local ok, err = pcall(dofile, "plugins/pagetextinfo.koplugin/book_info_popup.lua")
    -- local ok, err = pcall(dofile, "plugins/pagetextinfo.koplugin/animation-Koreader.lua")
    -- local ok, err = pcall(dofile, "plugins/pagetextinfo.koplugin/track-reading-location.lua")
    -- local ok, err = pcall(dofile, "plugins/pagetextinfo.koplugin/fonts-menu.lua")
    -- local ok, err = pcall(dofile, "plugins/pagetextinfo.koplugin/book_styles_popup.lua")
    -- local ok, err = pcall(dofile, "plugins/pagetextinfo.koplugin/timing.lua")
end

-- Inform once about color rendering on newly supported devices
-- (there are some android devices that may not have a color screen,
-- and we are not (yet?) able to guess that fact)
if Device:hasColorScreen() and not G_reader_settings:has("color_rendering") then
    -- enable it to prevent further display of this message
    G_reader_settings:makeTrue("color_rendering")
    local InfoMessage = require("ui/widget/infomessage")
    UIManager:show(InfoMessage:new{
        text = _("Documents will be rendered in color on this device.\nIf your device is grayscale, you can disable color rendering in the screen sub-menu for reduced memory usage."),
    })
end

-- Conversely, if color is enabled on a Grayscale screen (e.g., after importing settings from a color device), warn that it'll break stuff and adversely affect performance.
if G_reader_settings:isTrue("color_rendering") and not Device:hasColorScreen() then
    local ConfirmBox = require("ui/widget/confirmbox")
    UIManager:show(ConfirmBox:new{
        text = _("Color rendering is mistakenly enabled on your grayscale device.\nThis will subtly break some features, and adversely affect performance."),
        cancel_text = _("Ignore"),
        cancel_callback = function()
            return
        end,
        ok_text = _("Disable"),
        ok_callback = function()
            local Event = require("ui/event")
            G_reader_settings:delSetting("color_rendering")
            CanvasContext:setColorRenderingEnabled(false)
            UIManager:broadcastEvent(Event:new("ColorRenderingUpdate"))
        end,
    })
    -- This will only return once the user has made a choice.
    UIManager:runOnce()
end

local exit_code

if not Device:isStartupScriptUpToDate() then
    local ConfirmBox = require("ui/widget/confirmbox")
    UIManager:show(ConfirmBox:new{
        text = _("KOReader's startup script has been updated. You'll need to completely exit KOReader to finalize the update."),
        cancel_text = _("Ignore"),
        ok_text = _("Quit"),
        ok_callback = function()
            exit_code = 0
        end,
    })
    -- This will only return once the user has made a choice.
    UIManager:runOnce()
end

-- The function util.generateStats() calls the function getList() also in the source util.lua
-- This function invokes _G.all_files to start the loop which goes over all the files:
-- for fullpath, file_properties in pairs(_G.all_files) do
-- The files are loaded in the property all_files of the filemanager module on the fly
-- just the first time the module is loaded calling the function getListAll()
-- And this happens in this very moment with this first call to generateStats()

-- Finally I am using a global variable _G.all_files. It can be defined simply as all_files = util.getListAll()
-- but I define it and use it explicitly prefixing _G. on the front
local util = require("util")
if G_reader_settings:isTrue("top_manager_infmandhistory") and util.getListAll and util.generateStats then
    _G.all_files = util.getListAll()
    util.generateStats()
end

_G.calibre_data = {}
local DataStorage = require("datastorage")
local ffiutil = require("ffi/util")
local t_calibre = os.clock()
if ffiutil.realpath(DataStorage:getSettingsDir() .. "/calibre.lua") then
    local ok, calibre_data = pcall(dofile, DataStorage:getSettingsDir() .. "/calibre.lua")
    -- a broken calibre.lua leaves the empty table (not the error message, which pcall gives in its place)
    if ok and type(calibre_data) == "table" then
        _G.calibre_data = calibre_data
    else
        require("logger").warn("calibre.lua could not be loaded:", calibre_data)
    end
end
require("logger").info(string.format("[LS-PERF] startup: calibre.lua %.1f ms", (os.clock() - t_calibre) * 1000))

-- book_complexity.lua (made by bookComplexity.py), loaded once here like calibre.lua, so the Reading Summary
-- (top_reading_sessions.lua) does not read it from disk when it opens. A broken or missing file leaves an empty table
_G.book_complexity = {}
local t_complexity = os.clock()
if ffiutil.realpath(DataStorage:getSettingsDir() .. "/book_complexity.lua") then
    local ok, complexity = pcall(dofile, DataStorage:getSettingsDir() .. "/book_complexity.lua")
    if ok and type(complexity) == "table" then
        _G.book_complexity = complexity
    else
        require("logger").warn("book_complexity.lua could not be loaded:", complexity)
    end
end
require("logger").info(string.format("[LS-PERF] startup: book_complexity.lua %.1f ms", (os.clock() - t_complexity) * 1000))

local date_and_version_file_path = "./dateandversion"
local date_and_version = io.open(date_and_version_file_path, "r")
_G.date_and_version = date_and_version and date_and_version:read("*line") or "No dateandversion file"


-- Start app
if exit_code then -- luacheck: ignore
    -- We're quitting to finalize an update.
elseif file then
    local ReaderUI = require("apps/reader/readerui")
    ReaderUI:showReader(file)
    exit_code = UIManager:run()
elseif directory then
    local FileManager = require("apps/filemanager/filemanager")
    FileManager:showFiles(directory)
    exit_code = UIManager:run()
else
    -- Get which file to start with
    local last_file = G_reader_settings:readSetting("lastfile")
    local start_with = G_reader_settings:readSetting("start_with") or "filemanager"

    local QuickStart = require("ui/quickstart")
    if not QuickStart:isShown() then
        start_with = "last"
        last_file = QuickStart:getQuickStart()
    end

    if start_with == "last" and last_file and lfs.attributes(last_file, "mode") ~= "file" then
        local function retryLastFile()
            local ConfirmBox = require("ui/widget/confirmbox")
            return ConfirmBox:new{
                text = _("Cannot open last file.\nThis could be because it was deleted or because external storage is still being mounted.\nDo you want to retry?"),
                ok_callback = function()
                    if lfs.attributes(last_file, "mode") ~= "file" then
                        UIManager:show(retryLastFile())
                    end
                end,
                cancel_callback = function()
                    start_with = "filemanager"
                end,
            }
        end
        UIManager:show(retryLastFile())
        -- This will only return once the file is available or the user gave up.
        UIManager:runOnce()
    end
    if start_with == "last" and last_file then
        local ReaderUI = require("apps/reader/readerui")
        -- Instantiate RD
        ReaderUI:showReader(last_file)
        exit_code = UIManager:run()
    else
        local FileManager = require("apps/filemanager/filemanager")
        local home_dir = G_reader_settings:readSetting("home_dir") or Device.home_dir or lfs.currentdir()
        -- Instantiate FM
        FileManager:showFiles(home_dir)
        -- Always open FM modules on top of filemanager, so closing 'em doesn't result in an exit
        -- because of an empty widget stack, and so they can interact with the FM instance as expected.
        if start_with == "history" then
            if not G_reader_settings:isTrue("simpleui_enabled") then
                FileManager.instance.history:onShowHist()
            end
        elseif start_with == "favorites" then
            FileManager.instance.collections:onShowColl()
        elseif start_with == "folder_shortcuts" then
            FileManager.instance.folder_shortcuts:onShowFolderShortcutsDialog()
        end
        exit_code = UIManager:run()
    end
end

-- Exit
local function exitReader()
    -- Shutdown hardware abstraction (it'll also flush G_reader_settings to disk)
    Device:exit()

    if Profiler then Profiler.stop() end

    if type(exit_code) == "number" then
        return exit_code
    else
        return true
    end
end

-- Apply before_exit patches and execute user scripts
userpatch.applyPatches(userpatch.before_exit)

local reader_retval = exitReader()

-- Apply exit user patches and execute user scripts
userpatch.applyPatches(userpatch.on_exit)

-- Close the Lua state on exit
os.exit(reader_retval, true)
