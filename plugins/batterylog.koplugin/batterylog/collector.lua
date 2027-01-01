-- Reads the device's state for Battery log. Everything here is a read of a
-- small /sys or /proc file or a value KOReader already holds. A reading that
-- isn't available on this device is left nil (NULL in the database).

local lfs = require("libs/libkoreader-lfs")

local Collector = {
    root = "", -- prefix for /sys, /proc and /tmp, so tests can fake a device
}

local CLK_TCK = 100 -- kernel ticks per second on Kindle and Kobo

local function readLine(path)
    local f = io.open(Collector.root .. path, "r")
    if not f then return nil end
    local line = f:read("*line")
    f:close()
    return line
end

local function readNumber(path)
    return tonumber(readLine(path) or "")
end

local function listDir(path)
    local names = {}
    local ok, iter, obj = pcall(lfs.dir, Collector.root .. path)
    if not ok then return names end
    for name in iter, obj do
        if name ~= "." and name ~= ".." then names[#names + 1] = name end
    end
    table.sort(names)
    return names
end

local function try(fn)
    local ok, value = pcall(fn)
    if ok then return value end
end

local function flag(value)
    if value == nil then return nil end
    return value and 1 or 0
end

------------------------------------------------------------ battery

local battery_dir -- false: there is none

local function findBattery()
    if battery_dir ~= nil then return battery_dir end
    battery_dir = false
    for _, name in ipairs(listDir("/sys/class/power_supply")) do
        local dir = "/sys/class/power_supply/" .. name
        -- "cilix" is the Kobo Sage/Elipsa power cover, not the reader's own battery
        if readLine(dir .. "/type") == "Battery" and not name:find("cilix")
           and readNumber(dir .. "/capacity") then
            battery_dir = dir
            break
        end
    end
    return battery_dir
end

local function readLevel(row, powerd, dir)
    local batt = try(function() return powerd:getCapacityHW() end)
    -- 0 is what a failed read gives, and a flat device runs nothing
    if batt and batt > 0 then row.batt = batt end
    row.charging = flag(try(function() return powerd:isCharging() end))
    -- full but still plugged in, where the kernel stops calling that charging
    if row.batt == 100 and row.charging == 0 and try(function() return powerd:isCharged() end) then
        row.charging = 1
    end
    -- KOReader looks for the battery by name and says 0 if a firmware renamed it
    -- (Kobo firmware 6, before KOReader knew). Then its "charging" is a guess too.
    if not row.batt and dir then
        local level, status = readNumber(dir .. "/capacity"), readLine(dir .. "/status")
        if level and level > 0 and level <= 100 then
            row.batt = level
            if status == "Charging" or status == "Full" then row.charging = 1
            elseif status == "Discharging" or status == "Not charging" then row.charging = 0 end
        end
    end
end

local function readBattery(row, powerd)
    local dir = findBattery()
    readLevel(row, powerd, dir)
    if not dir then return end
    -- fuel-gauge readings, finer than whole percent where the kernel has them
    row.charge_now = readNumber(dir .. "/charge_now")   -- uAh
    row.charge_full = readNumber(dir .. "/charge_full") -- uAh
    row.current_now = readNumber(dir .. "/current_now") -- uA
    row.voltage_now = readNumber(dir .. "/voltage_now") -- uV
    local temp = readNumber(dir .. "/temp")             -- tenths of a degree
    if temp then row.temp = temp / 10 end
end

-- The kernel's units are uAh, uA and uV, but the Kindle Oasis reports mAh, mA
-- and mV, though its design capacity in uAh. A reader's battery holds far more
-- than 100,000 uAh and far less than 100,000 mAh, so the size tells which it is.
-- The records keep what the device said.
local function isMilli(n) return n ~= nil and n > 0 and n < 100000 end

--- A recorded capacity in mAh.
function Collector.mAh(n) return isMilli(n) and n or n / 1000 end

-- n in the smaller unit, if by is in the larger one
local function micro(n, by) return n and isMilli(by) and n * 1000 or n end

-- info in uAh, uA and uV. Capacities and the voltage go by their own size. The charge left
-- and a current can be any size: they go by another reading, the design capacity last.
local function toMicro(info)
    local full, design, volts = info.charge_full, info.charge_full_design, info.voltage_now
    info.charge_full, info.charge_full_design, info.voltage_now = micro(full, full), micro(design, design), micro(volts, volts)
    info.charge_now = micro(info.charge_now, full or volts or design)
    info.current_now = micro(info.current_now, volts or full or design)
end

-- Only read these extra attributes on request. This list is also the complete
-- set of fields allowed in the shareable report.
local attributes = {
    "type", "status", "capacity", "charge_now", "charge_full", "charge_full_design",
    "cycle_count", "battery_cycle", "current_now", "voltage_now", "temp", "health",
}

function Collector.batteryInfo()
    local dir = findBattery()
    local info = { dir = dir, fields = attributes, raw = {}, ts = os.time() }
    readLevel(info, try(function() return require("device"):getPowerDevice() end), dir)
    if not dir then return info end
    for _, key in ipairs(attributes) do
        local raw = readLine(dir .. "/" .. key)
        info.raw[key] = raw
        if key == "type" or key == "status" or key == "health" then
            info[key] = raw
        else
            local n = tonumber(raw)
            if n and math.abs(n) < math.huge then info[key] = n end
        end
    end
    if info.temp then info.temp = info.temp / 10 end
    for _, key in ipairs({ "cycle_count", "battery_cycle" }) do
        local n = info[key]
        if n and n >= 0 and n % 1 == 0 then info.cycles = n break end
    end
    -- 0 is no estimate; info.raw keeps what the device said
    for _, key in ipairs({ "charge_full", "charge_full_design" }) do
        if info[key] and info[key] <= 0 then info[key] = nil end
    end
    toMicro(info)
    if info.charge_full and info.charge_full_design then
        info.retained = 100 * info.charge_full / info.charge_full_design
    end
    return info
end

------------------------------------------------------------ light and radios

local function readLight(row, device, powerd)
    if not try(function() return device:hasFrontlight() end) then return end
    local on = try(function() return powerd:isFrontlightOn() end)
    row.fl_on = flag(on)
    row.fl = powerd.fl_intensity
    row.fl_max = powerd.fl_max
    if not on then
        row.fl_pct = 0
    elseif row.fl and row.fl_max and row.fl_max > 0 then
        row.fl_pct = math.floor(row.fl * 100 / row.fl_max + 0.5)
    end
    if try(function() return device:hasNaturalLight() end) then
        row.warmth = try(function() return powerd:frontlightWarmth() end)
    end
end

-- 0 off, 1 on but not connected, 2 connected
local function readWifi(row, network)
    local on = try(function() return network:isWifiOn() end)
    if on == nil then return end
    if not on then
        row.wifi = 0
    else
        row.wifi = try(function() return network:isConnected() end) and 2 or 1
    end
end

-- Cache the radio path, never its state. Retry absent hardware occasionally
-- because some kernels register the switch only after Bluetooth is enabled.
local bt_paths, retry_bt
local function switchState()
    for _, path in ipairs(bt_paths) do
        local state = readNumber(path)
        if state == nil then return nil end
        if state == 1 then return 1 end
    end
    return 0
end

local function readBluetooth(row, powerd)
    local now = os.time()
    if retry_bt and now < retry_bt and retry_bt - now <= 600 then
        if not bt_paths then return end
        row.bt = switchState()
        if row.bt ~= nil then return end
    end
    bt_paths, retry_bt = nil, nil
    -- Kindle: ask Amazon's Bluetooth daemon
    if powerd.lipc_handle then
        local state = try(function()
            return powerd.lipc_handle:get_int_property("com.lab126.btfd", "BTstate")
        end)
        if state then
            row.bt = state > 0 and 1 or 0
            return
        end
    end
    local paths = {}
    for _, name in ipairs(listDir("/sys/class/rfkill")) do
        local dir = "/sys/class/rfkill/" .. name
        if readLine(dir .. "/type") == "bluetooth" then paths[#paths + 1] = dir .. "/state" end
    end
    if #paths > 0 then
        bt_paths = paths
        row.bt = switchState()
    elseif #listDir("/sys/class/bluetooth") > 0 then
        row.bt = 1
        return
    end
    retry_bt = now + 600
end

------------------------------------------------------------ cumulative counters

-- CPU seconds spent busy since boot, all cores together
local function readCpuBusy()
    local line = readLine("/proc/stat")
    if not line or not line:match("^cpu ") then return nil end
    local total, idle, n = 0, 0, 0
    for field in line:gmatch("%d+") do
        n = n + 1
        if n > 8 then break end -- guest time is already counted in user time
        total = total + tonumber(field)
        if n == 4 or n == 5 then idle = idle + tonumber(field) end
    end
    return (total - idle) / CLK_TCK
end

-- bytes over Wi-Fi since the interface came up
local function readNet()
    local f = io.open(Collector.root .. "/proc/net/dev", "r")
    if not f then return nil end
    local rx, tx
    for line in f:lines() do
        local name, rest = line:match("^%s*([%w_%-%.]+):%s*(.*)$")
        if name and (name:match("^wl") or name:match("^eth") or name:match("^mlan")) then
            local n = {}
            for field in rest:gmatch("%d+") do n[#n + 1] = tonumber(field) end
            if n[9] then
                rx, tx = (rx or 0) + n[1], (tx or 0) + n[9]
            end
        end
    end
    f:close()
    return rx, tx
end

local function readMemAvailable()
    local f = io.open(Collector.root .. "/proc/meminfo", "r")
    if not f then return nil end
    local avail, free, cached
    for line in f:lines() do
        local key, kb = line:match("^(%w+):%s+(%d+)")
        if key == "MemAvailable" then avail = tonumber(kb) break
        elseif key == "MemFree" then free = tonumber(kb)
        elseif key == "Cached" then cached = tonumber(kb) break end
    end
    f:close()
    return avail or (free and free + (cached or 0))
end

--- One reading. env = { device, powerd, network }
function Collector.read(env)
    local row = {}
    readBattery(row, env.powerd)
    readLight(row, env.device, env.powerd)
    readWifi(row, env.network)
    readBluetooth(row, env.powerd)
    row.ssh = readLine("/tmp/dropbear_koreader.pid") and 1 or 0
    row.load1 = tonumber((readLine("/proc/loadavg") or ""):match("^%S+") or "")
    row.mem_kb = readMemAvailable()
    row.governor = readLine("/sys/devices/system/cpu/cpu0/cpufreq/scaling_governor")
    -- totals since boot; the recorder turns them into per-interval deltas
    row.cpu_total = readCpuBusy()
    row.rx_total, row.tx_total = readNet()
    return row
end

--- CPU time of every process: { [pid:starttime] = { name, ticks } }
function Collector.processes()
    local procs = {}
    -- not listDir: /proc is long, and needs neither a list nor sorting
    local ok, iter, obj = pcall(lfs.dir, Collector.root .. "/proc")
    if not ok then return procs end
    for pid in iter, obj do
        if pid:match("^%d+$") then
            local stat = readLine("/proc/" .. pid .. "/stat")
            -- "pid (name) state ...": the name may itself hold spaces and brackets
            local name, rest
            if stat then name, rest = stat:match("^%d+ %((.*)%) (.*)$") end
            if name then
                -- Count from state (field 3). Only utime, stime and starttime matter.
                local i, ticks, start = 0, 0, nil
                for field in rest:gmatch("%S+") do
                    i = i + 1
                    if i == 12 or i == 13 then ticks = ticks + (tonumber(field) or 0)
                    elseif i == 20 then start = field break end
                end
                if start then procs[pid .. ":" .. start] = { name = name, ticks = ticks } end
            end
        end
    end
    return procs
end

--- CPU seconds used between two snapshots, busiest first: { { name, cpu_s } }.
-- Processes of one name are added up (kernel workers drop their CPU number).
function Collector.processDelta(before, after, keep)
    local by_name = {}
    for key, p in pairs(after) do
        local ticks = p.ticks - (before[key] and before[key].ticks or 0)
        if ticks > 0 then
            local name = p.name:gsub("^(kworker)/.*", "%1"):gsub("/[%d:]+$", "")
            by_name[name] = (by_name[name] or 0) + ticks
        end
    end
    local list = {}
    for name, ticks in pairs(by_name) do
        list[#list + 1] = { name = name, cpu_s = ticks / CLK_TCK }
    end
    table.sort(list, function(a, b)
        if a.cpu_s ~= b.cpu_s then return a.cpu_s > b.cpu_s end
        return a.name < b.name
    end)
    local other = 0
    for i = #list, 1, -1 do
        if i > keep or list[i].cpu_s < 0.05 then
            other = other + list[i].cpu_s
            table.remove(list, i)
        end
    end
    if other > 0 then list[#list + 1] = { name = "(other)", cpu_s = other } end
    return list
end

function Collector.reset() battery_dir, bt_paths, retry_bt = nil, nil, nil end

return Collector
