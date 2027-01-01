-- Counts plugin calls and scheduled patch callbacks and their CPU time, for as long as it's on. It
-- adds no task and writes nothing: the recorder takes the totals at each sample.
local Activity = {}

local function weak(mode) return setmetatable({}, { __mode = mode }) end

function Activity.start(ui, handler, clock)
    local getinfo = debug and debug.getinfo
    local mt = type(handler) == "table" and getmetatable(handler)
    if type(mt) ~= "table" or type(mt.__call) ~= "function" or handler.fname ~= "onPageUpdate"
        or type(ui.schedule) ~= "function" or type(ui.unschedule) ~= "function"
        or type(ui._task_queue) ~= "table" or type(getinfo) ~= "function" then return end
    -- CPU seconds of this process. KOReader runs plugins in its only thread. A
    -- built-in is also cheaper than FFI wherever LuaJIT interprets the code.
    clock = clock or os.clock
    local s, stats, ended = {}, {}, false

    local function row(name)
        if type(name) ~= "string" then return end
        local r = stats[name]
        if not r then
            r = { events = 0, callbacks = 0, cpu = 0 }
            stats[name] = r
        end
        return r
    end

    -- Charge nested calls only once. No pcall: KOReader's sandbox catches errors
    -- in handlers, and one in a callback must reach KOReader as it would without us.
    -- That call goes untimed. Nobody uses more than one return value.
    local children = 0
    local function timed(r, f, ...)
        local previous, start = children, clock()
        children = 0
        local result = f(...)
        local elapsed = clock() - start
        if elapsed < 0 then elapsed = children end -- a 32-bit clock wraps after 36 minutes of CPU
        r.cpu = r.cpu + math.max(0, elapsed - children)
        children = previous + elapsed
        return result
    end

    -- All loader sandboxes share this metatable, including direct input calls.
    local call = mt.__call
    local function dispatch(box, ...)
        if ended then return call(box, ...) end
        local name = box.context and box.context.name
        local r = stats[name] or row(name)
        if not r then return call(box, ...) end
        r.events = r.events + 1
        return timed(r, call, box, ...)
    end

    local schedule, unschedule = ui.schedule, ui.unschedule
    local prior, cancel = rawget(ui, "schedule"), rawget(ui, "unschedule")
    -- Only the queue keeps a wrapper alive. Anonymous callbacks can be collected.
    local wrappers, originals, names = weak("kv"), weak("k"), weak("k")
    local function wrap(f)
        if type(f) ~= "function" or originals[f] then return f end
        local name = names[f]
        if name == nil then
            local ok, info = pcall(getinfo, f, "S")
            local src = (ok and info and info.source or ""):gsub("^@", "@/") -- relative paths too
            -- Keep just patches/filename.lua, distinct from plugin directory names.
            name = src:match("^@.*/([^/]+)%.koplugin/") or src:match("^@.*/(patches/[^/]+%.lua)$") or false
            names[f] = name
        end
        if not name then return f end
        local wrapped = wrappers[f]
        if not wrapped then
            local r = row(name)
            wrapped = function(...)
                if ended then return f(...) end
                r.callbacks = r.callbacks + 1
                return timed(r, f, ...)
            end
            wrappers[f], originals[wrapped] = wrapped, f
        end
        return wrapped
    end
    local function enqueue(self, at, f, ...)
        return schedule(self, at, ended and f or wrap(f), ...)
    end
    local function remove(self, f)
        local wrapped = wrappers[f]
        local removed = wrapped and unschedule(self, wrapped)
        -- The original may also have been queued before measurement began.
        return unschedule(self, f) or removed or false
    end

    --- Calls fn(plugin, events, callbacks, CPU seconds) with what was counted
    -- since the last time. Wrapped callbacks hold on to their row, so it stays.
    function s.take(fn)
        for name, r in pairs(stats) do
            if r.events + r.callbacks > 0 or r.cpu > 0 then
                fn(name, r.events, r.callbacks, r.cpu)
                r.events, r.callbacks, r.cpu = 0, 0, 0
            end
        end
    end

    function s.stop()
        if ended then return end
        ended = true
        for _, task in ipairs(ui._task_queue) do
            local f = originals[task.action]
            if f then task.action = f end
        end
        if mt.__call == dispatch then mt.__call = call end
        if ui.schedule == enqueue then ui.schedule = prior end
        if ui.unschedule == remove then ui.unschedule = cancel end
    end
    mt.__call, ui.schedule, ui.unschedule = dispatch, enqueue, remove
    -- a slow timer may have been queued long before
    for _, task in ipairs(ui._task_queue) do task.action = wrap(task.action) end
    return s
end

return Activity
