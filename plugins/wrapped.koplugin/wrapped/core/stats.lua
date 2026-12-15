--[[--
Turns the small aggregates from core/db.lua into the Wrapped result (the
table cached as wrapped-<year>.json and served to the phone). Pure Lua.
Metric definitions: docs/how-it-works.md section 3.
--]]

local archetype = require("wrapped/core/archetype")
local dates = require("wrapped/core/dates")

local stats = {}

stats.DEFAULTS = {
    day_min_seconds = 60,    -- a "day read" needs at least this much reading
    min_book_seconds = 300,  -- books under this are left out of top lists (D9)
    top_n = 5,
}

--- Days with at least `min_seconds` of reading, as { date, seconds } in date order.
function stats.read_days(daily, min_seconds)
    local out = {}
    for _, d in ipairs(daily) do
        if d.seconds >= min_seconds then out[#out + 1] = { date = d.date, seconds = d.seconds } end
    end
    return out
end

--- Longest run of consecutive read days: { days, start, ["end"] }.
--- Ties go to the earliest run. { days = 0 } when there is none.
function stats.longest_streak(read_days)
    local best = { days = 0 }
    local run_start, run_len, prev
    for _, d in ipairs(read_days) do
        local n = dates.to_day(d.date)
        if prev and n == prev + 1 then
            run_len = run_len + 1
        else
            run_start, run_len = n, 1
        end
        if run_len > best.days then
            best = { days = run_len, start = dates.from_day(run_start), ["end"] = d.date }
        end
        prev = n
    end
    return best
end

--- Seconds per month: array of 12.
function stats.monthly(daily)
    local out = { 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 }
    for _, d in ipairs(daily) do
        local m = tonumber(d.date:sub(6, 7))
        out[m] = out[m] + d.seconds
    end
    return out
end

--- Seconds per weekday: array of 7, index 1 = Sunday.
function stats.weekday(daily)
    local out = { 0, 0, 0, 0, 0, 0, 0 }
    for _, d in ipairs(daily) do
        local w = dates.weekday(dates.to_day(d.date)) + 1
        out[w] = out[w] + d.seconds
    end
    return out
end

--- The day with the most reading (earliest on ties), or nil.
function stats.biggest_day(daily)
    local best
    for _, d in ipairs(daily) do
        if not best or d.seconds > best.seconds then best = { date = d.date, seconds = d.seconds } end
    end
    return best
end

--- Index (0-23) of the hour with the most reading (earliest on ties), or nil.
function stats.peak_hour(hourly)
    local best, best_s = nil, 0
    for h = 1, 24 do
        if hourly[h] > best_s then best, best_s = h - 1, hourly[h] end
    end
    return best
end

-- One median implementation, shared with the archetype engine.
stats.median = archetype.median

-- Authors ---------------------------------------------------------------------

local function clean(name)
    return (name:gsub("%s+", " "):gsub("^ ", ""):gsub(" $", ""))
end

--- KOReader stores several authors separated by newlines. Returns cleaned names.
function stats.split_authors(s)
    local out = {}
    for part in (s or ""):gmatch("[^\n]+") do
        local name = clean(part)
        if name ~= "" then out[#out + 1] = name end
    end
    return out
end

--- Display form for a book's author line: "A, B".
function stats.author_line(s)
    return table.concat(stats.split_authors(s), ", ")
end

-- "Mary Shelley" beats "MARY SHELLEY" and "mary shelley".
local function niceness(name)
    return (name:find("%u") and name:find("%l")) and 2 or 1
end

--- Top authors by reading time, then by number of books. Each co-author gets the
--- book's full time. Names are merged case- and whitespace-insensitively; the nicest
--- spelling wins. books: list of { authors, seconds } (a finished book read outside
--- KOReader comes with seconds = 0, so its author still counts, D22).
function stats.top_authors(books, n, min_seconds)
    local by_key, list = {}, {}
    for _, b in ipairs(books) do
        if b.seconds >= min_seconds then
            local seen = {}
            for _, name in ipairs(stats.split_authors(b.authors)) do
                local key = name:lower()
                if not seen[key] then
                    seen[key] = true
                    local a = by_key[key]
                    if not a then
                        a = { seconds = 0, books = 0, forms = {} }
                        by_key[key] = a
                        list[#list + 1] = a
                    end
                    a.seconds = a.seconds + b.seconds
                    a.books = a.books + 1
                    a.forms[name] = (a.forms[name] or 0) + b.seconds
                end
            end
        end
    end
    local out = {}
    for i, a in ipairs(list) do
        local best, best_rank
        for name, secs in pairs(a.forms) do
            local rank = { niceness(name), secs }
            if not best or rank[1] > best_rank[1] or (rank[1] == best_rank[1] and
                (rank[2] > best_rank[2] or (rank[2] == best_rank[2] and name < best))) then
                best, best_rank = name, rank
            end
        end
        out[i] = { name = best, seconds = a.seconds, books = a.books }
    end
    table.sort(out, function(x, y)
        if x.seconds ~= y.seconds then return x.seconds > y.seconds end
        if x.books ~= y.books then return x.books > y.books end
        return x.name < y.name
    end)
    for i = #out, n + 1, -1 do out[i] = nil end
    return out
end

--- The books whose authors count for the year: every book with enough reading
--- time, plus every finished book not already among them, with whatever time
--- KOReader recorded for it (often 0: read before statistics were on, D22).
function stats.author_books(books, finished, min_seconds)
    local out, counted, seconds = {}, {}, {}
    for _, b in ipairs(books) do
        if b.md5 then seconds[b.md5] = b.seconds end
        if b.seconds >= min_seconds then
            out[#out + 1] = b
            if b.md5 then counted[b.md5] = true end
        end
    end
    for _, f in ipairs(finished) do
        if not (f.cover_key and counted[f.cover_key]) then
            out[#out + 1] = { authors = f.authors, seconds = f.cover_key and seconds[f.cover_key] or 0 }
        end
    end
    return out
end

-- Books -----------------------------------------------------------------------

--- Top books by reading time in the year (title order on ties).
--- days = calendar days from first to last page view in the year, inclusive.
function stats.top_books(books, n, min_seconds)
    local out = {}
    for _, b in ipairs(books) do
        if b.seconds >= min_seconds then
            out[#out + 1] = {
                title = b.title, author = stats.author_line(b.authors),
                seconds = b.seconds, pages = b.pages,
                days = dates.to_day(b.last_date) - dates.to_day(b.first_date) + 1,
                cover_key = b.md5,
            }
        end
    end
    table.sort(out, function(x, y)
        if x.seconds ~= y.seconds then return x.seconds > y.seconds end
        return x.title < y.title
    end)
    for i = #out, n + 1, -1 do out[i] = nil end
    return out
end

--- When a complete book was finished: the earlier of the sidecar's status date
--- and the last page view ever (D8). Either may be missing. Returns "YYYY-MM-DD" or nil.
function stats.finish_date(modified, last_date)
    if not dates.parse(modified) then modified = nil end
    if not dates.parse(last_date) then last_date = nil end
    if modified and last_date then return modified < last_date and modified or last_date end
    return modified or last_date
end

--- One status per book from many sidecar records (list of { md5, status, modified,
--- title, authors }). The same file can have several sidecars (copies in two folders,
--- a renamed file). A book counts as complete if any copy says so, and it was
--- finished when the first copy was marked complete. Returns md5 -> record.
function stats.merge_statuses(records)
    local out = {}
    for _, r in ipairs(records) do
        if r.md5 then
            local cur = out[r.md5]
            local better
            if not cur then
                better = true
            elseif (r.status == "complete") ~= (cur.status == "complete") then
                better = r.status == "complete"
            else
                -- Same kind: keep the earliest valid date.
                better = dates.parse(r.modified) and (not dates.parse(cur.modified) or r.modified < cur.modified)
            end
            if better then
                out[r.md5] = { status = r.status, modified = r.modified,
                               title = r.title or (cur and cur.title), authors = r.authors or (cur and cur.authors) }
            elseif cur then
                cur.title = cur.title or r.title
                cur.authors = cur.authors or r.authors
            end
        end
    end
    return out
end

--- Books marked complete and finished inside `year`, in finish order.
--- statuses: md5 -> { status = "complete"|..., modified = "YYYY-MM-DD", title, authors }
--- (from sidecars). A complete book with no statistics at all (read before statistics
--- were on, or on another reader) still counts, with the title its sidecar knows.
function stats.finished_books(catalog, statuses, year)
    local prefix = tostring(year) .. "-"
    local out, in_catalog = {}, {}
    local function add(title, authors, md5, fd)
        if fd and fd:sub(1, 5) == prefix then
            out[#out + 1] = { title = title, author = stats.author_line(authors), authors = authors,
                              cover_key = md5, finished = fd }
        end
    end
    for _, b in ipairs(catalog) do
        if b.md5 then in_catalog[b.md5] = true end
        local st = b.md5 and statuses[b.md5]
        if st and st.status == "complete" then
            add(b.title, b.authors, b.md5, stats.finish_date(st.modified, b.last_date))
        end
    end
    for md5, st in pairs(statuses) do
        if not in_catalog[md5] and st.status == "complete" and st.title and st.title ~= "" then
            add(st.title, st.authors, md5, stats.finish_date(st.modified, nil))
        end
    end
    table.sort(out, function(x, y)
        if x.finished ~= y.finished then return x.finished < y.finished end
        return x.title < y.title
    end)
    return out
end

--- Days of the year that have happened so far (whole year for past years).
function stats.days_in_window(year, now)
    local today = os.date("*t", now)
    if today.year == year then return today.yday end
    if today.year > year then return dates.days_in_year(year) end
    return 0
end

-- Assembly --------------------------------------------------------------------

--- raw: output of db.collect. opts: { now, statuses, branding, overrides of DEFAULTS }.
function stats.build(raw, opts)
    opts = opts or {}
    local cfg = {}
    for k, v in pairs(stats.DEFAULTS) do cfg[k] = opts[k] or v end
    local now = opts.now or os.time()

    local total = 0
    for _, d in ipairs(raw.daily) do total = total + d.seconds end
    local pages = 0
    for _, b in ipairs(raw.books) do pages = pages + b.pages end
    local read_days = stats.read_days(raw.daily, cfg.day_min_seconds)
    local library = stats.finished_books(raw.catalog, opts.statuses or {}, raw.year)
    local weekday = stats.weekday(raw.daily)

    local session_seconds, longest = {}, 0
    for i, s in ipairs(raw.sessions) do
        session_seconds[i] = s.seconds
        if s.seconds > longest then longest = s.seconds end
    end
    local day_seconds = {}
    for i, d in ipairs(read_days) do day_seconds[i] = d.seconds end

    local days_in_window = stats.days_in_window(raw.year, now)
    local peak = stats.peak_hour(raw.hourly)

    return {
        year = raw.year,
        generated_at = os.date("!%Y-%m-%dT%H:%M:%SZ", now),
        totals = { seconds = total, pages = pages, books_finished = #library, days_read = #read_days },
        days_in_year = dates.days_in_year(raw.year),
        monthly_seconds = stats.monthly(raw.daily),
        hourly_seconds = raw.hourly,
        weekday_seconds = weekday,
        peak_hour = peak,
        heatmap = read_days,
        streak = stats.longest_streak(read_days),
        biggest_day = stats.biggest_day(raw.daily),
        sessions = { count = #session_seconds, median_seconds = stats.median(session_seconds),
                     longest_seconds = longest },
        top_books = stats.top_books(raw.books, cfg.top_n, cfg.min_book_seconds),
        top_authors = stats.top_authors(stats.author_books(raw.books, library, cfg.min_book_seconds), cfg.top_n, 0),
        library = library,
        archetype = archetype.evaluate({
            total_seconds = total, days_read = #read_days, days_in_window = days_in_window,
            hourly = raw.hourly, weekday = weekday, peak_hour = peak,
            session_seconds = session_seconds, longest_session = longest, day_seconds = day_seconds,
        }),
        branding = opts.branding,
    }
end

return stats
