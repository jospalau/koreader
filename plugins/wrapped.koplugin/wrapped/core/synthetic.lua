--[[--
A believable, fully synthetic year of reading, in KOReader's statistics schema.
Used by the tests, by scripts/make-demo-data.lua, the preview tool and the README pictures
(never on the device), so screenshots and videos never need
anyone's real reading history. Pure Lua and deterministic for a given seed.

The persona matches the design mockups: a night-owl reader of classics with a
long March streak, roughly 170 hours, and around twenty finished books.
--]]

local dates = require("wrapped/core/dates")
local schema = require("wrapped/core/schema")

local floor = math.floor

local synthetic = {}

-- Public-domain books. pages = page count in a typical KOReader rendering.
synthetic.BOOKS = {
    { "Frankenstein", "Mary Shelley", 412 },
    { "Meditations", "Marcus Aurelius", 254 },
    { "Dracula", "Bram Stoker", 610 },
    { "Crime and Punishment", "Fyodor Dostoevsky", 671 },
    { "Pride and Prejudice", "Jane Austen", 432 },
    { "Notes from Underground", "Fyodor Dostoevsky", 136 },
    { "The Picture of Dorian Gray", "Oscar Wilde", 254 },
    { "Persuasion", "Jane Austen", 312 },
    { "The Time Machine", "H. G. Wells", 118 },
    { "Jane Eyre", "Charlotte Brontë", 624 },
    { "The Strange Case of Dr Jekyll and Mr Hyde", "Robert Louis Stevenson", 92 },
    { "Wuthering Heights", "Emily Brontë", 464 },
    { "The Brothers Karamazov", "Fyodor Dostoevsky", 980 },
    { "Heart of Darkness", "Joseph Conrad", 110 },
    { "Emma", "Jane Austen", 560 },
    { "The Wrong Box", "Robert Louis Stevenson\nLloyd Osbourne", 236 },
    { "Little Women", "Louisa May Alcott", 588 },
    { "The War of the Worlds", "H. G. Wells", 210 },
    { "Moby-Dick", "Herman Melville", 720 },      -- abandoned partway (see ABANDON)
    { "Middlemarch", "George Eliot", 904 },
    { "Treasure Island", "Robert Louis Stevenson", 268 },
    { "The Great Gatsby", "F. Scott Fitzgerald", 190 },
    { "Walden", "Henry David Thoreau", 352 },
    { "Anna Karenina", "Leo Tolstoy", 964 },
    { "Alice's Adventures in Wonderland", "Lewis Carroll", 120 },
    { "Sense and Sensibility", "Jane Austen", 448 },
}
local ABANDON = { ["Moby-Dick"] = 90 }  -- title -> page where the reader gives up

-- Relative weight of starting a session at each local hour (index 1 = midnight).
-- Night heavy: about half of the reading lands between 10 PM and 2 AM.
local HOUR_WEIGHTS = { 8, 3, 1, 1, 1, 1, 1, 4, 3, 1, 1, 1, 5, 4, 1, 1, 1, 1, 5, 6, 8, 10, 18, 22 }

-- Chance of reading on a given day, per month (more in autumn, less in summer).
local MONTH_P = { 0.62, 0.60, 0.72, 0.70, 0.75, 0.66, 0.58, 0.55, 0.78, 0.88, 0.86, 0.72 }

local STREAK = { from = { 3, 2 }, to = { 3, 24 } }  -- planted longest streak: Mar 2 to Mar 24
local MAX_OTHER_RUN = 20                            -- other runs are cut so the planted one wins

local function rng(seed)
    local s = seed or 7
    return function(a, b)   -- integer in [a, b], or float in [0, 1) without arguments
        s = (s * 1664525 + 1013904223) % 4294967296
        local x = s / 4294967296
        if a then return a + floor(x * (b - a + 1)) end
        return x
    end
end

local function pick_hour(rand)
    local total = 0
    for _, w in ipairs(HOUR_WEIGHTS) do total = total + w end
    local r = rand() * total
    for h, w in ipairs(HOUR_WEIGHTS) do
        r = r - w
        if r < 0 then return h - 1 end
    end
    return 23
end

local function fake_md5(rand)
    return string.format("%08x%08x%08x%08x", rand(0, 0x7fffffff), rand(0, 0x7fffffff),
        rand(0, 0x7fffffff), rand(0, 0x7fffffff))
end

--- Generates the year. opts: { seed, until_ts } (until_ts: stop before this time, e.g. now).
--- Returns { books = { {id, title, authors, md5, pages} }, views = { {id_book, page, start, duration, total_pages} },
---           statuses = { [md5] = {status, modified} } }.
function synthetic.generate(year, opts)
    opts = opts or {}
    local rand = rng(opts.seed or 2026)
    local books, statuses = {}, {}
    for i, b in ipairs(synthetic.BOOKS) do
        books[i] = { id = i, title = b[1], authors = b[2], pages = b[3], md5 = fake_md5(rand) }
    end

    local views = {}
    local current, page = 1, 1
    local streak_from = dates.days_from_civil(year, STREAK.from[1], STREAK.from[2])
    local streak_to = dates.days_from_civil(year, STREAK.to[1], STREAK.to[2])
    local first = dates.days_from_civil(year, 1, 1)
    local run = 0

    for day = first, first + dates.days_in_year(year) - 1 do
        local y, m, d = dates.civil_from_days(day)
        local reads
        if day >= streak_from and day <= streak_to then
            reads = true
        elseif day == streak_from - 1 or day == streak_to + 1 or run >= MAX_OTHER_RUN then
            reads = false
        else
            reads = rand() < MONTH_P[m]
        end
        run = reads and run + 1 or 0

        if reads and current <= #books then
            local hours = {}
            for i = 1, rand(1, 3) do hours[i] = pick_hour(rand) end
            table.sort(hours)
            local last_end = 0
            for _, hour in ipairs(hours) do
                local t = os.time({ year = y, month = m, day = d, hour = hour, min = rand(0, 40), sec = rand(0, 59) })
                if opts.until_ts and t >= opts.until_ts then break end
                if t >= last_end + 600 then   -- sessions never overlap
                    -- stop at midnight so a late session never makes the next day a "read" day
                    local midnight = os.time({ year = y, month = m, day = d + 1, hour = 0 })
                    local session_end = math.min(t + rand(6, 40) * 60, midnight)
                    while t < session_end and current <= #books do
                        local book = books[current]
                        -- KOReader records 5..120 s per page view; occasionally a page is left open
                        local duration = rand() < 0.04 and 120 or rand(25, 110)
                        views[#views + 1] = { book.id, page, t, duration, book.pages }
                        t = t + duration + rand(0, 4)
                        page = page + 1
                        local give_up = ABANDON[book.title]
                        if page > book.pages or (give_up and page > give_up) then
                            local date = string.format("%04d-%02d-%02d", y, m, d)
                            if give_up then
                                statuses[book.md5] = { status = "abandoned", modified = date }
                            else
                                -- every fourth book gets marked complete a few days late, like real readers
                                local late = (current % 4 == 0) and rand(1, 4) or 0
                                statuses[book.md5] = { status = "complete", modified = dates.from_day(day + late) }
                            end
                            current, page = current + 1, 1
                            break
                        end
                    end
                    last_end = t
                end
            end
        end
    end
    if current <= #books and page > 1 then
        statuses[books[current].md5] = { status = "reading", modified = string.format("%04d-01-01", year) }
    end
    return { books = books, views = views, statuses = statuses }
end

--- Creates KOReader's schema and inserts the generated data through `query`
--- (the same query(sql, ...) function core/db.lua uses). One transaction.
function synthetic.load(query, data)
    for stmt in schema.SQL:gmatch("(.-);%s*\n") do
        if stmt:match("%S") then query(stmt) end
    end
    query("BEGIN")
    for _, b in ipairs(data.books) do
        query("INSERT INTO book (id, title, authors, md5, pages, notes, highlights, last_open)" ..
              " VALUES (?, ?, ?, ?, ?, 0, 0, 0)", b.id, b.title, b.authors, b.md5, b.pages)
    end
    for _, v in ipairs(data.views) do
        query("INSERT INTO page_stat_data (id_book, page, start_time, duration, total_pages) VALUES (?, ?, ?, ?, ?)",
              v[1], v[2], v[3], v[4], v[5])
    end
    query("COMMIT")
end

return synthetic
