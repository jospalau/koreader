-- Battery log: records what the device was doing next to its battery level, so
-- drain can be compared across brightness, Wi-Fi, screen in use and so on.
--
-- It sets no repeating timers, so it never wakes the device or keeps it from standing by.
-- It samples when something changes (sleep, wake, charger, light, Wi-Fi, book,
-- screen) and, on a touch or button press, if the last sample is old enough.

local DataStorage = require("datastorage")
local Device = require("device")
local Dispatcher = require("dispatcher")
local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local logger = require("logger")
local time = require("ui/time")
local util = require("util")
local _ = require("batterylog/gettext")
local T = require("ffi/util").template

local Collector = require("batterylog/collector")
local Recorder = require("batterylog/recorder")
local Store = require("batterylog/store")

local SETTINGS_KEY = "batterylog"

local function settings()
    -- Only allocate a default table on first use. Keep reading live preferences.
    return G_reader_settings:readSetting(SETTINGS_KEY) or G_reader_settings:readSetting(SETTINGS_KEY, {})
end

local DEFAULTS = { large_text = false, enabled = true, processes = true, interval = 120, record_titles = false, plugins = false }

local function setting(key)
    local value = settings()[key]
    if value == nil then return DEFAULTS[key] end
    return value
end

-- One recorder for the whole session: KOReader makes a new plugin object for
-- every book opened or closed.
local recorder
local resume_check, power_check

-- what's on the screen, the closest a KOReader plugin gets to "which app"
local function screenContext()
    local ReaderUI = package.loaded["apps/reader/readerui"]
    local FileManager = package.loaded["apps/filemanager/filemanager"]
    local reader = ReaderUI and ReaderUI.instance
    local context = (reader and "reader") or (FileManager and FileManager.instance and "library") or "other"
    local top
    local stack = UIManager._window_stack
    for i = #stack, 1, -1 do
        local name = stack[i].widget.name
        -- SimpleUI can keep its home screen hidden below the book
        if name == "homescreen" and not stack[i].widget._parked then
            context = "home"
            break
        end
        if not top and type(name) == "string" then top = name end
        if name == "ReaderUI" then break end
    end
    return context, top, reader
end

local function currentScreen()
    local row = { night = G_reader_settings:isTrue("night_mode") and 1 or 0,
                  rotation = Device.screen:getRotationMode() }
    local reader
    row.context, row.top, reader = screenContext()
    local file = reader and reader.document and reader.document.file
    if file then
        row.doc_type = (util.getFileNameSuffix(file) or ""):lower()
        if setting("record_titles") then
            row.book = reader.doc_props and reader.doc_props.display_title
        end
    end
    return row
end

local MAX_FAULTS = 3
local faults, fault = 0, nil -- in a row, and the last one

-- A fault in here must never get in the way of reading: give up after a few in
-- a row. (A database that can't be written is no fault: see Recorder:flush.)
local function record(fn, ...)
    if faults >= MAX_FAULTS or not recorder then return end
    local ok, err = pcall(fn, recorder, ...)
    if ok then
        faults, fault = 0, nil
    else
        faults, fault = faults + 1, tostring(err)
        if faults >= MAX_FAULTS then pcall(recorder.stopPlugins, recorder) end
        logger.warn("batterylog:", faults >= MAX_FAULTS and "stopped recording:" or "could not record:", err)
    end
end

local function sample(reason)
    record(Recorder.sample, reason)
end

local function env()
    return { device = Device, powerd = Device:getPowerDevice(), network = NetworkMgr }
end

local store -- keeps rows that couldn't be written yet, also while recording is off

local function getStore()
    store = store or Store.new(DataStorage:getSettingsDir() .. "/batterylog.sqlite3", Device:canUseWAL(),
        function() settings().damaged = true end, Device:isKobo() and Device.isMTK and Device:isMTK())
    return store
end

local function newRecorder()
    return Recorder.new{
        collector = Collector,
        store = getStore(),
        env = env(),
        clock = {
            wall = os.time,
            -- runs on through sleep, and isn't moved by clock corrections
            up = function() return time.to_s(time.boottime_or_realtime_coarse()) end,
        },
        to_s = time.to_s,
        screen = currentScreen,
        track_processes = function() return setting("processes") end,
    }
end

local BatteryLog = WidgetContainer:extend{
    name = "batterylog",
    is_doc_only = false,
}

function BatteryLog:init()
    self:onDispatcherRegisterActions()
    if self.ui and self.ui.menu then self.ui.menu:registerToMainMenu(self) end
    if setting("enabled") then self:start() end
end

local function pollInput(r)
    r:poll(setting("interval"), (screenContext()))
end

-- Only once KOReader has listed this plugin: its handlers lead to all others.
local function startPlugins(r)
    if r.plugins or not setting("plugins") then return end
    local loaded = require("pluginloader").loaded_plugins
    local own = loaded and loaded.batterylog
    local session = require("batterylog/activity").start(UIManager, own and own.onPageUpdate)
    r.plugins_unsupported = not session -- by this version of KOReader
    if session then r:startPlugins(session) end
end

function BatteryLog:start()
    if not self.hooked then -- once per object, however often recording is toggled
        UIManager.event_hook:registerWidget("InputEvent", self)
        -- InputEvent precedes dispatch. Reuse one callback per widget so we
        -- still see screen changes made by the input, even between ticks.
        self.poll_input = function()
            self.poll_pending = false
            record(pollInput)
        end
        self.hooked = true
    end
    if recorder then
        -- a book was opened or closed; let the new screen come up first
        UIManager:nextTick(sample, "screen")
    else
        recorder = newRecorder()
        sample("start")
        if setting("plugins") then UIManager:nextTick(record, startPlugins) end
    end
end

function BatteryLog:onInputEvent()
    if not recorder then return end
    recorder.inputs = recorder.inputs + 1 -- batches of input, a rough measure of use
    if self.poll_pending then return end
    self.poll_pending = true
    UIManager:nextTick(self.poll_input)
end

local function countPage(self, page)
    if not page or page == self.last_page then return end
    if self.last_page then
        if recorder then recorder.page_turns = recorder.page_turns + 1 end
        local Pages = package.loaded["batterylog/page"]
        if Pages then Pages.bookMoved() end
    end
    self.last_page = page
end

function BatteryLog:onPageUpdate(page) countPage(self, page) end
function BatteryLog:onPosUpdate(pos, page) countPage(self, page or pos) end

-- the book or file browser this object belongs to is closing
function BatteryLog:onCloseWidget()
    local Pages = package.loaded["batterylog/page"]
    if Pages then Pages.belowClosed() end
    -- Leaving with Back sends no Exit: KOReader stops once no window is left.
    UIManager:nextTick(function()
        if #UIManager._window_stack == 0 then sample("exit") end
    end)
end

-- Event handlers must not return true: other plugins need the events too.
function BatteryLog:onReaderReady() sample("screen") end
function BatteryLog:onCloseDocument() sample("close") end
function BatteryLog:onFrontlightStateChanged() sample("frontlight") end
function BatteryLog:onNetworkConnected() sample("wifi") end
function BatteryLog:onNetworkDisconnected() sample("wifi") end

function BatteryLog:onCharging()
    if power_check then UIManager:unschedule(power_check) end
    sample("charging")
end

-- A Kobo's kernel goes on saying "charging" for a moment after the cable is out.
-- Asleep, nothing would correct that until it wakes: look once more. The device
-- is awake now, and KOReader itself waits as long before it asks.
function BatteryLog:onNotCharging()
    sample("unplugged")
    if not recorder or recorder.last_charging ~= 1 then return end
    power_check = power_check or function() sample("settled") end
    UIManager:unschedule(power_check)
    UIManager:scheduleIn(4, power_check)
end

function BatteryLog:onSuspend()
    if resume_check then UIManager:unschedule(resume_check) end
    sample("suspend")
end

function BatteryLog:onResume()
    sample("resume")
    -- the light and Wi-Fi come back a moment later; the device is awake anyway
    resume_check = resume_check or function() sample("screen") end
    UIManager:unschedule(resume_check)
    UIManager:scheduleIn(3, resume_check)
end

function BatteryLog:onExit() sample("exit") end
function BatteryLog:onRestart() sample("exit") end
function BatteryLog:onPowerOff() sample("exit") end
function BatteryLog:onReboot() sample("exit") end

-- KOReader is saving its own settings (every few minutes, and before sleep)
function BatteryLog:onFlushSettings()
    record(Recorder.flush)
end

------------------------------------------------------------ menu and actions

function BatteryLog:onDispatcherRegisterActions()
    Dispatcher:registerAction("batterylog_dashboard", {
        category = "none", event = "ShowBatteryLog", title = _("Battery log"), device = true,
    })
end

local showLog
function showLog(self, archived)
    local Dashboard = require("batterylog/dashboard")
    require("batterylog/page").guard(function()
        if setting("enabled") then sample("tick") end
        local db = getStore()
        if archived then db = require("batterylog/history").withArchive(db) end
        local ok, err = pcall(Dashboard.show, Dashboard, {
            store = db,
            prefs = settings(),
            export_dir = DataStorage:getFullDataDir() .. "/batterylog",
            device_name = Device.model,
            now = function() return Collector.read(env()) end,
            setProcesses = function(on) self:setProcesses(on) end,
            setPlugins = function(on) self:setPlugins(on) end,
            status = function() return self:status() end,
            setRecording = function(on) self:setRecording(on) end,
            stopRecording = function(done) self:stopRecording(done) end,
            setting = setting,
            removeTitles = function() getStore():removeTitles() end, -- also from a copy with compressed records
            openLog = function(with_archive) showLog(self, with_archive) end,
        })
        if not ok then
            db:close()
            error(err, 0)
        end
        if settings().damaged then
            settings().damaged = nil
            require("batterylog/page").say(_("The file with your records was damaged, so Battery log has started a new one.\n\n"
                .. "The old one is kept in koreader/settings, as batterylog.sqlite3.damaged."))
        end
    end)
    return true
end

function BatteryLog:onShowBatteryLog()
    return showLog(self, false)
end

--- { enabled, error (nil if all is well), stopped (it won't try again by itself) }
function BatteryLog:status()
    return { enabled = setting("enabled"), stopped = faults >= MAX_FAULTS,
             plugins_unsupported = recorder and recorder.plugins_unsupported,
             error = fault or (recorder and #store.samples > 0 and recorder.write_error) or nil }
end

function BatteryLog:setRecording(on)
    if on and recorder and faults < MAX_FAULTS then return end
    record(Recorder.stop)
    settings().enabled = on
    recorder, faults, fault = nil, 0, nil
    if on then self:start() end
end

function BatteryLog:setProcesses(on)
    if setting("processes") == on then return end
    settings().processes = on
    record(Recorder.resetProcesses)
end

function BatteryLog:setPlugins(on)
    settings().plugins = on
    record(on and startPlugins or Recorder.stopPlugins)
end

--- Asks first, then calls done.
function BatteryLog:stopRecording(done)
    require("batterylog/page").ask(_("Stop recording? What the battery does from now on will be missing from Battery log. "
        .. "What is already recorded stays."), _("Stop recording"), function()
            self:setRecording(false)
            done()
        end)
end

-- The log can be open under the menu, and shows these settings too.
local function changedInMenu()
    local Pages = package.loaded["batterylog/page"]
    if not Pages then return end
    require("batterylog/draw").setLarge(setting("large_text"))
    Pages.settingChanged()
end

-- Only what has to work when Battery log can't be opened. The rest is on its
-- own Settings and Records pages (batterylog/data.lua).
function BatteryLog:addToMainMenu(menu_items)
    menu_items.batterylog = {
        text = _("Battery log"),
        sorting_hint = "tools",
        sub_item_table = {
            { text = _("Open Battery log"), callback = function() self:onShowBatteryLog() end },
            {
                text_func = function()
                    local status = self:status()
                    return status.enabled and status.error and _("Keep recording (having trouble: open Battery log)")
                        or _("Keep recording")
                end,
                checked_func = function() return setting("enabled") end,
                callback = function(touchmenu)
                    if not setting("enabled") then
                        self:setRecording(true)
                        return changedInMenu()
                    end
                    self:stopRecording(function()
                        changedInMenu()
                        if touchmenu then touchmenu:updateItems() end
                    end)
                end,
            },
            {
                text = _("Large text"),
                checked_func = function() return setting("large_text") end,
                callback = function()
                    settings().large_text = not setting("large_text")
                    changedInMenu()
                end,
            },
            {
                text = _("Delete all recorded data"),
                keep_menu_open = true,
                callback = function()
                    local Pages = require("batterylog/page")
                    -- deleting is also the way out when the records can't be read
                    local ok, first = pcall(function()
                        if require("batterylog/history").hasArchive(getStore()) then return false end
                        return require("batterylog/analysis").firstTime(getStore())
                    end)
                    if ok and first == nil and not getStore():hasDamaged() then
                        Pages.say(_("Nothing has been recorded yet."))
                        return
                    end
                    Pages.ask((ok and first and T(_("Delete everything recorded since %1? This can't be undone.\n\n"
                        .. "To keep a copy, first choose Save CSV files on Battery log's Advanced page."),
                        require("batterylog/text").fullDate(first))
                        or _("Delete everything recorded? This can't be undone."))
                        .. "\n\n" .. _("This includes compressed records. Exported files will not be deleted."),
                        _("Delete all records"), function()
                            getStore():clear()
                            settings().damaged = nil
                            Pages.say(_("All records deleted."))
                        end)
                end,
            },
        },
    }
end

return BatteryLog
