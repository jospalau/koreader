--[[--
SQL aggregation over KOReader's statistics database. Pure Lua: it never opens
the database itself. Every function takes `query`, a function

    query(sql, ...bound values) -> array of rows (each an array of columns)

supplied by the caller: lua-ljsqlite3 on the Kindle (ui/ layer), a small FFI
binding in tests. All heavy lifting (sums, grouping, session detection) runs
in SQLite; Lua only receives small results (at most 366 days, 24 hours, one
row per book or session).

Time windows are [t0, t1) in unix seconds, so the start_time index is used.
Local dates/hours come from SQLite's 'localtime', exactly as KOReader does.
--]]

local dates = require("wrapped/core/dates")

local db = {}

db.SESSION_GAP = 300 -- seconds; a longer pause between page views starts a new session

local LOCAL_DATE = "date(start_time, 'unixepoch', 'localtime')"

--- Years that have reading data, newest first.
--- Uses min/max (index lookups) plus one indexed EXISTS per year, instead of
--- formatting a date for every row in the table.
function db.years(query)
    local r = query("SELECT min(start_time), max(start_time) FROM page_stat_data")[1]
    if not r or not r[1] then return {} end
    local first = tonumber(os.date("%Y", r[1]))
    local last = tonumber(os.date("%Y", r[2]))
    local years = {}
    for y = last, first, -1 do
        local t0, t1 = dates.year_bounds(y)
        local hit = query("SELECT 1 FROM page_stat_data WHERE start_time >= ? AND start_time < ? LIMIT 1", t0, t1)
        if hit[1] then years[#years + 1] = y end
    end
    return years
end

--- Reading seconds per local date: { {date = "YYYY-MM-DD", seconds = n}, ... } in date order.
function db.daily(query, t0, t1)
    local rows = query(
        "SELECT " .. LOCAL_DATE .. " AS d, sum(duration) FROM page_stat_data" ..
        " WHERE start_time >= ? AND start_time < ? GROUP BY d ORDER BY d", t0, t1)
    local out = {}
    for i, r in ipairs(rows) do out[i] = { date = r[1], seconds = r[2] } end
    return out
end

--- Reading seconds per local hour of day: array of 24 (index 1 = midnight hour).
--- A page view counts toward the hour it started in.
function db.hourly(query, t0, t1)
    local out = {}
    for h = 1, 24 do out[h] = 0 end
    local rows = query(
        "SELECT CAST(strftime('%H', start_time, 'unixepoch', 'localtime') AS INTEGER) AS h, sum(duration)" ..
        " FROM page_stat_data WHERE start_time >= ? AND start_time < ? GROUP BY h", t0, t1)
    for _, r in ipairs(rows) do out[r[1] + 1] = r[2] end
    return out
end

--- Per-book totals inside the window, most-read first:
--- { id, title, authors, md5, seconds, pages, days, first_date, last_date }.
--- `pages` = distinct pages from KOReader's page_stat view, which rescales old
--- rows to the book's current page count (same as KOReader's own totals).
function db.books(query, t0, t1)
    local rows = query(
        "SELECT b.id, b.title, b.authors, b.md5, sum(p.duration)," ..
        " count(DISTINCT " .. LOCAL_DATE .. "), min(" .. LOCAL_DATE .. "), max(" .. LOCAL_DATE .. ")" ..
        " FROM page_stat_data p JOIN book b ON b.id = p.id_book" ..
        " WHERE p.start_time >= ? AND p.start_time < ?" ..
        " GROUP BY b.id ORDER BY 5 DESC, b.title", t0, t1)
    local pages = {}
    for _, r in ipairs(query(
        "SELECT id_book, count(DISTINCT page) FROM page_stat" ..
        " WHERE start_time >= ? AND start_time < ? GROUP BY id_book", t0, t1)) do
        pages[r[1]] = r[2]
    end
    local out = {}
    for i, r in ipairs(rows) do
        out[i] = {
            id = r[1], title = r[2] or "", authors = r[3] or "", md5 = r[4],
            seconds = r[5], days = r[6], first_date = r[7], last_date = r[8],
            pages = pages[r[1]] or 0,
        }
    end
    return out
end

--- Every book in the database with the local date of its last page view ever
--- (nil if never read). Used with sidecar status to decide "finished in year".
function db.catalog(query)
    local rows = query(
        "SELECT b.id, b.title, b.authors, b.md5," ..
        " (SELECT date(max(start_time), 'unixepoch', 'localtime') FROM page_stat_data WHERE id_book = b.id)" ..
        " FROM book b ORDER BY b.id")
    local out = {}
    for i, r in ipairs(rows) do
        out[i] = { id = r[1], title = r[2] or "", authors = r[3] or "", md5 = r[4], last_date = r[5] }
    end
    return out
end

--- Reading sessions inside the window, in start order: { {book_id, start, seconds}, ... }.
--- A session is a run of page views of ONE book where each view starts at most
--- `gap` seconds after the previous one ended. Detected in SQL with window
--- functions: LAG finds each view's pause, a running SUM numbers the sessions.
function db.sessions(query, t0, t1, gap)
    local rows = query([[
        WITH views AS (
            SELECT id_book, start_time, duration,
                CASE WHEN start_time - LAG(start_time + duration)
                          OVER (PARTITION BY id_book ORDER BY start_time) <= ?
                     THEN 0 ELSE 1 END AS is_new
            FROM page_stat_data
            WHERE start_time >= ? AND start_time < ?
        ), numbered AS (
            SELECT id_book, start_time, duration,
                SUM(is_new) OVER (PARTITION BY id_book ORDER BY start_time
                                  ROWS UNBOUNDED PRECEDING) AS session
            FROM views
        )
        SELECT id_book, min(start_time), sum(duration)
        FROM numbered GROUP BY id_book, session ORDER BY 2, 1]],
        gap or db.SESSION_GAP, t0, t1)
    local out = {}
    for i, r in ipairs(rows) do out[i] = { book_id = r[1], start = r[2], seconds = r[3] } end
    return out
end

--- Everything stats.build needs for one year, in one call.
function db.collect(query, year, opts)
    opts = opts or {}
    local t0, t1 = dates.year_bounds(year)
    return {
        year = year,
        daily = db.daily(query, t0, t1),
        hourly = db.hourly(query, t0, t1),
        books = db.books(query, t0, t1),
        sessions = db.sessions(query, t0, t1, opts.session_gap),
        catalog = db.catalog(query),
    }
end

return db
