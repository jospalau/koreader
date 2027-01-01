-- Decides when a sample is taken and what goes in it. It knows nothing about
-- KOReader's widgets: main.lua feeds it events, and tests can do the same.

local Recorder = {}
Recorder.__index = Recorder

local PROC_EVERY = 15 * 60 -- seconds between process snapshots while awake
local MERGE_WITHIN = 5     -- quick changes (dragging the light slider) make one row
local GAUGE_DELAY = 0.5 -- seconds before the Kobo battery driver refreshes after resume
local FLUSH_ROWS = 10
local KEEP_PROCS = 12
local MAX_ROWS = 500       -- kept in memory while the database can't be written
local RETRY_AFTER = 300    -- seconds before a failed write is tried again
local EXIT_TAIL = 10       -- seconds in which KOReader closes its windows on the way out

-- reasons after which the rows are written at once
local FLUSH_ON = { start = true, suspend = true, exit = true, off = true, charging = true,
                   unplugged = true, settled = true, close = true }
-- reasons that may be folded into the row just before
local MERGEABLE = { frontlight = true, screen = true, wifi = true, tick = true }

--- args: collector, store, env = { device, powerd, network },
--  clock = { wall(), up() }, screen() -> { context, top, doc_type, book, ... }
function Recorder.new(args)
    args.asleep = false
    args.page_turns, args.inputs = 0, 0
    args.prev = {}
    return setmetatable(args, Recorder)
end

local function delta(now, before)
    if not now or not before then return nil end
    -- a counter that went backwards was reset (reboot, Wi-Fi module reloaded)
    if now < before then return now end
    return now - before
end

function Recorder:resetProcesses()
    self.proc_snapshot = nil
    self:snapshotProcesses(self.clock.up(), self.clock.wall())
end

function Recorder:snapshotProcesses(up, wall, mode)
    if not self.track_processes() then
        self.proc_snapshot = nil
        return
    end
    local now = self.collector.processes()
    if self.proc_snapshot then
        for _, p in ipairs(self.collector.processDelta(self.proc_snapshot, now, KEEP_PROCS)) do
            table.insert(self.store.procs, {
                start_ts = self.proc_wall, end_ts = wall, mode = mode,
                name = p.name, cpu_s = p.cpu_s,
            })
        end
    end
    self.proc_snapshot, self.proc_up, self.proc_wall = now, up, wall
end

--- Goes on counting what plugins do until stopPlugins. session: see batterylog/activity.lua
function Recorder:startPlugins(session)
    self.plugins, self.plugins_up = session, self.clock.up()
end

function Recorder:stopPlugins()
    local session = self.plugins
    if not session then return end
    session.stop() -- first: whatever happens next, KOReader is left as it was
    self:collectPlugins()
    self.plugins = nil
end

-- Adds what plugins did since the last sample to the totals of the day. Work on
-- going to sleep and waking counts, but the time asleep doesn't.
function Recorder:collectPlugins()
    if not self.plugins then return end
    local up = self.clock.up()
    local secs = self.asleep and 0 or math.max(0, up - self.plugins_up)
    self.plugins_up = up
    local ts, context = self.clock.wall(), not self.asleep and self.last_context == "reader" and "reading" or "other"
    self.store:addPlugin(ts, context, "", secs, 0, 0, 0)
    self.plugins.take(function(plugin, ...) self.store:addPlugin(ts, context, plugin, 0, ...) end)
end

--- The last thing it does, when recording is switched off.
function Recorder:stop()
    self:stopPlugins()
    self:sample("off")
end

-- A failed write keeps the rows for later: the drive may only be busy.
function Recorder:flush(now)
    local up = self.clock.up()
    if not now and self.failed_up and up >= self.failed_up and up - self.failed_up < RETRY_AFTER then return end
    local ok, err = pcall(self.store.flush, self.store)
    self.failed_up = not ok and up or nil
    self.write_error = not ok and tostring(err) or nil
end

function Recorder:sample(reason)
    local up, wall = self.clock.up(), self.clock.wall()
    -- closing the book and the windows after "exit" isn't use any more
    if self.exit_up and up - self.exit_up < EXIT_TAIL and reason ~= "start" and reason ~= "resume" then return end
    self.exit_up = reason == "exit" and up or nil
    self:collectPlugins() -- it belongs to the span that ends here
    -- the span that just ended had the old state of asleep
    local span_mode = self.asleep and "sleep" or "awake"
    if reason == "suspend" then self.asleep = true
    elseif reason == "resume" or reason == "start" then self.asleep = false end

    local row = self.collector.read(self.env)
    row.ts, row.up, row.reason = wall, up, reason
    row.mode = (reason == "exit" and "closed") or (reason == "off" and "off") or (self.asleep and "sleep") or "awake"
    for k, v in pairs(self.screen()) do row[k] = v end

    if row.mode ~= "awake" then
        -- the light goes off for sleep, though KOReader may not have done it yet
        if row.fl_on then row.fl_on, row.fl_pct = 0, 0 end
        -- and a Kobo switches Wi-Fi off just after telling plugins
        if row.mode == "sleep" and self.env.device:isKobo() then row.wifi = 0 end
    end

    local device, prev = self.env.device, self.prev
    local standby = nil
    if device:canStandby() then standby = device.total_standby_time end
    local suspend = device.total_suspend_time or 0
    if prev.seen and reason ~= "start" then
        row.page_turns, row.inputs = self.page_turns, self.inputs
        if standby and prev.standby then row.standby_s = self.to_s(standby - prev.standby) end
        row.suspend_s = self.to_s(suspend - prev.suspend)
        row.cpu_s = delta(row.cpu_total, prev.cpu)
        row.rx_bytes = delta(row.rx_total, prev.rx)
        row.tx_bytes = delta(row.tx_total, prev.tx)
    end
    -- A light or Wi-Fi event may arrive before the Kobo gauge refreshes.
    -- Keep the first settled reading when the one-shot wake check merges.
    if self.store.delayed_gauge and prev.resume_up and up - prev.resume_up < GAUGE_DELAY then
        row.pending_gauge = prev.resume_up
    end
    self.prev = { seen = true, resume_up = reason == "resume" and up, standby = standby, suspend = suspend,
                  cpu = row.cpu_total, rx = row.rx_total, tx = row.tx_total }
    self.page_turns, self.inputs = 0, 0

    if reason == "start" or reason == "suspend" or reason == "resume" or reason == "exit" or reason == "off"
       or (self.proc_up and up - self.proc_up >= PROC_EVERY) then
        if reason == "start" then self.proc_snapshot = nil end
        self:snapshotProcesses(up, wall, span_mode)
    end

    local rows = self.store.samples
    local last = rows[#rows]
    if last and MERGEABLE[reason] and MERGEABLE[last.reason] and last.mode == row.mode
       and up >= last.up and up - last.up < MERGE_WITHIN then -- "up" can go back: see poll
        -- Normally the first battery reading wins. Only replace a stale
        -- wake reading if the same gauge has supplied a complete update.
        local elapsed = last.pending_gauge and up - last.pending_gauge
        local settled = elapsed and elapsed >= GAUGE_DELAY and elapsed <= self.store.WAKE_WITHIN
            and row.batt and row.charge_now and row.charge_now > 0 and row.charge_full
            and row.charge_full == last.charge_full and last.charging == 0 and row.charging == 0
        if not settled then
            row.batt, row.charge_now = last.batt, last.charge_now
            row.pending_gauge = last.pending_gauge
        end
        row.ts, row.up = last.ts, last.up
        for _, k in ipairs({ "page_turns", "inputs", "standby_s", "suspend_s",
                             "cpu_s", "rx_bytes", "tx_bytes" }) do
            if row[k] or last[k] then row[k] = (row[k] or 0) + (last[k] or 0) end
        end
        rows[#rows] = row
    else
        rows[#rows + 1] = row
    end
    self.last_up, self.last_context, self.last_charging = up, row.context, row.charging

    if #rows > MAX_ROWS then
        table.remove(rows, 1)
        rows[1].reason = "start" -- what came before is lost, so the view calls it unknown
    end
    while #self.store.procs > MAX_ROWS do table.remove(self.store.procs, 1) end
    if FLUSH_ON[reason] or #rows >= FLUSH_ROWS then
        self:flush(reason == "exit" or reason == "off") -- the last chance
    end
end

--- Called on user input. Cheap: nearly always just two comparisons.
function Recorder:poll(interval, context)
    if self.asleep then return end
    if context ~= self.last_context then
        self:sample("screen")
        return
    end
    local passed = self.last_up and self.clock.up() - self.last_up
    -- on old kernels "up" is the clock, which can be put back
    if not passed or passed >= interval or passed < 0 then self:sample("tick") end
end

return Recorder
