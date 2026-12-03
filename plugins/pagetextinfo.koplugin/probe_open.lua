-- Temporary tool: why does opening the top reading sessions window take more some times than others?
-- main.lua, after require("top_reading_sessions")(PageTextInfo):   require("probe_open")(PageTextInfo)
-- On while the file "probe_open.on" exists in the KOReader folder (checked when KOReader starts).
-- Each opening: the time, and next to it everything that could explain it. Every 10 openings: how strongly each
-- column goes with the time (correlation, -1 .. 1). Log lines: [PROBE]
return function(PageTextInfo)
    local flag = io.open(require("datastorage"):getDataDir() .. "/probe_open.on")
    local logger = require("logger")
    if not flag then
        logger.info("[PROBE] apagada: no existe probe_open.on")
        return
    end
    flag:close()
    local original = PageTextInfo.onShowLongestSessions
    if not original then
        logger.warn("[PROBE] apagada: no hay onShowLongestSessions (el require va despues de top_reading_sessions)")
        return
    end
    logger.info("[PROBE] activa (tests antes de abrir): abre la ventana, sale una linea por apertura")
    local time = require("ui/time")
    local function ms_since(t) return time.to_us(time.monotonic() - t) / 1000 end

    local traces, aborts = 0, 0
    if jit.attach then
        jit.attach(function(what)
            if what == "stop" then traces = traces + 1 elseif what == "abort" then aborts = aborts + 1 end
        end, "trace")
    end

    -- two fixed pieces of work, always the same: one only for the processor, one that has to go to main memory
    local big
    local function speedCpu()
        local x, t = 0, time.monotonic()
        for i = 1, 200000 do x = (x * 31 + i) % 65521 end
        return ms_since(t), x
    end
    local function speedMem()
        if not big then
            big = {}
            for i = 1, 262144 do big[i] = i end
        end
        local sum, j, t = 0, 1, time.monotonic()
        for _i = 1, 60000 do
            sum = sum + big[j]
            j = (j + 40503) % 262144 + 1
        end
        return ms_since(t), sum
    end

    local function faults()
        local f = io.open("/proc/self/stat")
        if not f then return 0, 0 end
        local s = f:read("*a")
        f:close()
        local a = {}
        for v in s:gsub("^.*%) ", ""):gmatch("%S+") do a[#a + 1] = v end
        return tonumber(a[8]) or 0, tonumber(a[10]) or 0 -- minor, major page faults
    end

    local function mhz()
        local f = io.open("/sys/devices/system/cpu/cpu0/cpufreq/scaling_cur_freq")
        if not f then return 0 end
        local v = tonumber(f:read("*a"))
        f:close()
        return v and v / 1000 or 0
    end

    local columns = { "cpu_test", "mem_test", "mhz", "wait", "db", "mem_kb", "jit", "faults", "since" }
    local samples, last = {}, nil

    local function correlation(key)
        local n, sx, sy = #samples, 0, 0
        for _i, s in ipairs(samples) do sx, sy = sx + s[key], sy + s.total end
        local mx, my = sx / n, sy / n
        local cov, vx, vy = 0, 0, 0
        for _i, s in ipairs(samples) do
            local dx, dy = s[key] - mx, s.total - my
            cov, vx, vy = cov + dx * dy, vx + dx * dx, vy + dy * dy
        end
        if vx == 0 or vy == 0 then return "  --" end
        return string.format("%+.2f", cov / math.sqrt(vx * vy))
    end

    function PageTextInfo:onShowLongestSessions(...)
        local s = {}
        -- the fixed tests go BEFORE the opening: they show how fast processor and memory are when the tap arrives
        s.cpu_test = speedCpu()
        s.mem_test = speedMem()
        s.mhz = mhz()
        s.since = last and math.min(ms_since(last) / 1000, 60) or 60 -- seconds since the previous opening

        local stats = self.ui and self.ui.statistics
        local own_insert = stats and rawget(stats, "insertDB")
        s.db = 0
        if stats and stats.insertDB then
            local insert = stats.insertDB
            stats.insertDB = function(...)
                local t = time.monotonic()
                insert(...)
                s.db = s.db + ms_since(t)
            end
        end

        local jit_before = traces + aborts
        local minor, major = faults()
        local mem = collectgarbage("count")
        local cpu, t = os.clock(), time.monotonic()
        local result = original(self, ...)
        s.total = ms_since(t)
        local used = (os.clock() - cpu) * 1000
        s.mem_kb = collectgarbage("count") - mem
        local minor2, major2 = faults()
        s.faults = minor2 - minor + major2 - major
        s.jit = traces + aborts - jit_before
        s.wait = math.max(0, s.total - used)
        if stats then stats.insertDB = own_insert end
        last = time.monotonic()

        samples[#samples + 1] = s
        logger.info(string.format(
            "[PROBE] %2d total %6.1f | cpu_test %5.2f mem_test %5.2f mhz %4.0f | wait %5.1f db %5.1f mem_kb %+6.0f jit %2d faults %4d since %4.1f",
            #samples, s.total, s.cpu_test, s.mem_test, s.mhz, s.wait, s.db, s.mem_kb, s.jit, s.faults, s.since))
        if #samples % 10 == 0 then
            local parts = {}
            for _i, key in ipairs(columns) do parts[#parts + 1] = key .. " " .. correlation(key) end
            logger.info("[PROBE] correlacion con total (" .. #samples .. "): " .. table.concat(parts, "  "))
        end
        return result
    end
end
