-- Temporary tool: builds the top reading sessions window many times (without showing it) and logs each time.
-- main.lua, after require("top_reading_sessions")(PageTextInfo):   require("bench_window")(PageTextInfo)
-- It only runs when asked: environment variable PTI_BENCH (emulator), or a file "bench_window.on" in the KOReader
-- folder (devices; it is deleted when used, so it runs once). Then open a book and do not touch anything.
return function()
    local flag = require("datastorage"):getDataDir() .. "/bench_window.on"
    local f = io.open(flag)
    if f then f:close() os.remove(flag) end
    if not (f or os.getenv("PTI_BENCH")) then return end
    local UIManager = require("ui/uimanager")
    local logger = require("logger")
    local time = require("ui/time")
    local N = 30

    local function ms_since(t) return time.to_us(time.monotonic() - t) / 1000 end

    -- LuaJIT traces compiled or aborted while measuring
    local jit_done, jit_aborted = 0, 0
    local function onTrace(what)
        if what == "stop" then jit_done = jit_done + 1 elseif what == "abort" then jit_aborted = jit_aborted + 1 end
    end

    local function once(ui)
        local widget, db = nil, 0
        local stats = ui.statistics
        local own_insert = stats and rawget(stats, "insertDB")
        if stats and stats.insertDB then
            local insert = stats.insertDB
            stats.insertDB = function(...)
                local t = time.monotonic()
                insert(...)
                db = db + ms_since(t)
            end
        end
        local show = UIManager.show
        UIManager.show = function(_self, w) widget = w end -- build it, do not show it
        jit_done, jit_aborted = 0, 0
        local mem = collectgarbage("count")
        local cpu, t = os.clock(), time.monotonic()
        local ok, err = pcall(ui.pagetextinfo.onShowLongestSessions, ui.pagetextinfo)
        local r = { wall = ms_since(t), cpu = (os.clock() - cpu) * 1000 }
        r.mem = collectgarbage("count") - mem
        r.db, r.traces, r.aborts = db, jit_done, jit_aborted
        UIManager.show = show
        if stats then stats.insertDB = own_insert end
        if not ok then logger.warn("[BENCHW] error:", err) end
        if widget and widget.onCloseWidget then widget:onCloseWidget() end
        return r
    end

    local scenarios = {
        { name = "1 seguido", pause = 0 },
        { name = "2 con pausa de 1 s", pause = 1 },
        { name = "3 seguido, sin recolector de basura", pause = 0,
          before = function() collectgarbage() collectgarbage("stop") end,
          after = function() collectgarbage("restart") collectgarbage() end },
        { name = "4 seguido, sin JIT", pause = 0,
          before = function() jit.off() jit.flush() end,
          after = function() jit.on() end },
    }
    local summary = {}

    local function run(index)
        local sc = scenarios[index]
        local ui = require("apps/reader/readerui").instance
        if not sc or not ui then
            if jit.attach then jit.attach(onTrace) end
            logger.info("[BENCHW] ===== RESUMEN (ms) =====")
            for _i, line in ipairs(summary) do logger.info("[BENCHW]", line) end
            return
        end
        logger.info("[BENCHW] ---", sc.name, "---")
        if sc.before then sc.before() end
        local walls, n = {}, 0
        local function step()
            n = n + 1
            local r = once(ui)
            walls[n] = r.wall
            logger.info(string.format("[BENCHW] %2d total %6.2f  cpu %6.2f  db %5.2f  mem %+6.0f KB  jit %d/%d",
                n, r.wall, r.cpu, r.db, r.mem, r.traces, r.aborts))
            if n < N then
                if sc.pause > 0 then UIManager:scheduleIn(sc.pause, step) else step() end
                return
            end
            if sc.after then sc.after() end
            table.sort(walls)
            summary[#summary + 1] = string.format("%-38s min %6.2f  mediana %6.2f  max %6.2f  max/min %.2f",
                sc.name, walls[1], walls[math.ceil(N / 2)], walls[N], walls[N] / walls[1])
            UIManager:scheduleIn(1, function() run(index + 1) end)
        end
        step()
    end

    local function start()
        local ui = require("apps/reader/readerui").instance
        if not (ui and ui.pagetextinfo) then return UIManager:scheduleIn(3, start) end
        if jit.attach then jit.attach(onTrace, "trace") end
        logger.info("[BENCHW] empieza, no tocar nada (unos 40 s)")
        for _i = 1, 3 do once(ui) end -- warm up, not counted
        run(1)
    end
    UIManager:scheduleIn(8, start)
end
