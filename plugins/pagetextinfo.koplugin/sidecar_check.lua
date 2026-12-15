-- sidecar_check.lua
-- Checks that sidecars, books and statistics.sqlite3 agree. READ ONLY: it changes nothing.
-- Use:  local text, books_dir = require("sidecar_check")()

local DataStorage = require("datastorage")
local SQ3 = require("lua-ljsqlite3/init")
local lfs = require("libs/libkoreader-lfs")
local util = require("util")

-- Server / computer paths. Where they do not exist (e-reader), the home folder is used
local SERVER_BOOKS = "/media/partition/Libros"
local SERVER_SIDECARS = "/media/partition/SidecarFiles"

local EXT = { epub=true, pdf=true, mobi=true, azw=true, azw3=true, fb2=true, cbz=true, cbr=true, djvu=true }

local function isDir(path) return path ~= nil and lfs.attributes(path, "mode") == "directory" end

-- Every file below dir; hidden folders are skipped, sidecar folders are not
local function walk(dir, on_file)
    local ok, iter, obj = pcall(lfs.dir, dir)
    if not ok then return end
    for name in iter, obj do
        local path = dir .. "/" .. name
        local mode = lfs.attributes(path, "mode")
        if mode == "directory" then
            if name:sub(1, 1) ~= "." or (name ~= "." and name ~= ".." and name:match("%.sdr$")) then
                walk(path, on_file)
            end
        elseif mode == "file" then
            on_file(path, dir, name)
        end
    end
end

local function loadTable(path)
    local ok, t = pcall(dofile, path)
    if ok and type(t) == "table" then return t end
end

local function clean(s) return (tostring(s or ""):gsub("%z", "")) end
local function parent(path) return path:match("^(.*)/[^/]*$") end
local function basename(path) return path:match("[^/]*$") end
local function inside(path, root) return root ~= nil and path:sub(1, #root + 1) == root .. "/" end

local function normalize(s) return (s:lower():gsub("[^%w]", "")) end

-- Comparable forms of a title: without series prefix, "(608p - 177,899w)" suffix, punctuation,
-- and also without subtitle ("Title: Subtitle", "Title (Series Book 1)")
local function titleKeys(title)
    title = clean(title)
    title = title:gsub("%s*%([%d,.]+p %- [%d,.]+w%)%s*$", "")
    title = title:gsub("^.*%[%d+%.?%d*%]%s*", "")
    local keys = {}
    for _, form in ipairs({ title, title:match("^(.-)%s*[:(]") or title }) do
        local key = normalize(form)
        if key ~= "" then keys[key] = true end
    end
    return keys
end

-- Titles of a book: from its file name ("Title - Author.ext") and from Calibre's .opf next to it
local function bookTitles(path, name)
    local stem = name:match("^(.*)%.[^.]+$") or name
    local keys = titleKeys(stem:match("^(.*) %- ") or stem)
    local f = io.open((path:gsub("%.[^.]+$", ".opf")), "r")
    if f then
        local opf = f:read("*a") or ""
        f:close()
        local title = opf:match("<dc:title[^>]*>(.-)</dc:title>")
        if title then
            title = title:gsub("&lt;", "<"):gsub("&gt;", ">"):gsub("&quot;", '"'):gsub("&apos;", "'")
                :gsub("&#39;", "'"):gsub("&amp;", "&")
            for k in pairs(titleKeys(title)) do keys[k] = true end
        end
    end
    return keys
end

-- True if a key of the first set is equal to, or contained in (min 8 letters), a key of the second
local function related(a, b)
    for ka in pairs(a) do
        for kb in pairs(b) do
            if ka == kb or (math.min(#ka, #kb) >= 8 and (ka:find(kb, 1, true) or kb:find(ka, 1, true))) then
                return true
            end
        end
    end
    return false
end

local function wrap(text, width, indent)
    local lines, cur = {}, ""
    for word in text:gmatch("%S+") do
        if cur ~= "" and #cur + #word + 1 > width then lines[#lines + 1] = indent .. cur; cur = word
        else cur = cur == "" and word or cur .. " " .. word end
    end
    if cur ~= "" then lines[#lines + 1] = indent .. cur end
    return lines
end

local function sortedKeys(t)
    local keys = {}
    for k in pairs(t) do keys[#keys + 1] = k end
    table.sort(keys)
    return keys
end

return function()
    local books_dir = isDir(SERVER_BOOKS) and SERVER_BOOKS
        or G_reader_settings:readSetting("home_dir") or require("device").home_dir
    if not isDir(books_dir) then return "Books folder not found.", tostring(books_dir) end
    books_dir = books_dir:gsub("/+$", "")
    local sidecars_dir = isDir(SERVER_SIDECARS) and SERVER_SIDECARS or nil

    local books, book_list, sidecars, seen, local_keys = {}, {}, {}, {}, {}
    local names = {} -- file name -> books with that name

    local function addSidecar(path, dir, name)
        local ext = name:match("^metadata%.(.+)%.lua$")
        if ext and dir:match("%.sdr$") and not seen[path] then
            seen[path] = true
            sidecars[#sidecars + 1] = { path = path, dir = dir, ext = ext, key = basename(dir) .. "/" .. name }
            return true
        end
    end

    walk(books_dir, function(path, dir, name)
        if addSidecar(path, dir, name) then
            local_keys[basename(dir) .. "/" .. name] = true
        elseif name:sub(1, 2) ~= "._" and EXT[(name:match("%.([^.]+)$") or ""):lower()] then
            local book = { path = path, name = name }
            books[path] = book
            book_list[#book_list + 1] = book
            names[name] = names[name] or {}
            table.insert(names[name], book)
        end
    end)
    local data_dir = DataStorage:getDataDir()
    walk(DataStorage.getDocSettingsDir and DataStorage:getDocSettingsDir() or data_dir .. "/docsettings", addSidecar)
    walk(DataStorage.getDocSettingsHashDir and DataStorage:getDocSettingsHashDir() or data_dir .. "/hashdocsettings", addSidecar)
    -- a sidecar next to its book wins; the server copy is used only when there is none
    if sidecars_dir then
        walk(sidecars_dir, function(path, dir, name)
            if not local_keys[basename(dir) .. "/" .. name] then addSidecar(path, dir, name) end
        end)
    end
    table.sort(sidecars, function(a, b) return a.path < b.path end)
    table.sort(book_list, function(a, b) return a.path < b.path end)

    local problems = {}
    local function report(kind, text)
        problems[kind] = problems[kind] or {}
        table.insert(problems[kind], text)
    end

    local by_md5 = {}
    local all_titles, title_names = {}, {} -- title key -> true / file name it comes from
    for _, b in ipairs(book_list) do
        b.md5 = util.partialMD5(b.path)
        if not b.md5 then
            report("Unreadable book", b.path)
        else
            if by_md5[b.md5] then report("Same content in two files", b.path .. "  =  " .. by_md5[b.md5].path) end
            by_md5[b.md5] = b
        end
        b.titles = bookTitles(b.path, b.name)
        for k in pairs(b.titles) do
            all_titles[k] = true
            title_names[k] = title_names[k] or (b.name:match("^(.*)%.[^.]+$") or b.name)
        end
    end
    local db_title_keys = {}

    -- database
    local db_path = DataStorage:getSettingsDir() .. "/statistics.sqlite3"
    if lfs.attributes(db_path, "mode") ~= "file" then return "Database not found: " .. db_path, books_dir end
    local db_by_md5, db_count = {}, 0
    local conn = SQ3.open(db_path, "ro")
    local res = conn:exec("SELECT id, title, authors, md5 FROM book;")
    for i = 1, res and #res[1] or 0 do
        local row = { id = tonumber(res[1][i]), title = res[2][i] or "", authors = res[3][i] or "" }
        local md = res[4][i] or ""
        db_by_md5[md] = db_by_md5[md] or {}
        table.insert(db_by_md5[md], row)
        db_count = db_count + 1
        for k in pairs(titleKeys(row.title)) do db_title_keys[k] = true end
    end
    for _, t in ipairs({ "page_stat_data", "wpm_stat_data" }) do
        if conn:rowexec("SELECT name FROM sqlite_master WHERE type='table' AND name='" .. t .. "';") then
            local orphan = conn:exec("SELECT id_book, count(*) FROM " .. t ..
                " WHERE id_book IS NULL OR id_book NOT IN (SELECT id FROM book) GROUP BY id_book;")
            for i = 1, orphan and #orphan[1] or 0 do
                report("Statistics rows without a book", string.format("%s: id_book %s, %d rows",
                    t, tostring(tonumber(orphan[1][i])), tonumber(orphan[2][i])))
            end
        end
    end
    conn:close()

    -- sidecars: checks, and the reading summary of those in the books and sidecars folders
    local has_sidecar = {}
    local info = { changed = 0, no_stats = 0, no_checksum = 0, old_hash = 0 } -- not problems: only counted
    local status_by_title, sidecar_info, old_kind, loose = {}, {}, {}, {} -- see the report
    local link = {} -- kind of link with the database -> { complete = n, other = n }
    local function addLink(kind, done)
        link[kind] = link[kind] or { complete = 0, other = 0 }
        link[kind][done] = link[kind][done] + 1
    end
    local by_status, years, origin, total = {}, {}, { 0, 0 }, 0
    local no_epub, old_format, no_date = {}, {}, {}
    for _, s in ipairs(sidecars) do
        local data = loadTable(s.path)
        local root = inside(s.path, books_dir) and books_dir or inside(s.path, sidecars_dir) and sidecars_dir
        if root then
            total = total + 1
            local i = root == books_dir and 1 or 2
            origin[i] = origin[i] + 1
            local rel = s.dir:sub(#root + 2)
            local summary = data and data.summary or {}
            local status = summary.status or "sin_estado"
            by_status[status] = by_status[status] or {}
            table.insert(by_status[status], rel)
            if status == "complete" then
                local year = tostring(summary.modified or ""):match("^%d%d%d%d")
                if year then years[year] = (years[year] or 0) + 1 else no_date[#no_date + 1] = rel end
            end
            local f = io.open(s.path, "r")
            if f then
                if ("\n" .. f:read("*a")):find("\n%s*status%s*=") then old_format[#old_format + 1] = rel end
                f:close()
            end
            if not names[basename(s.dir):sub(1, -5) .. ".epub"] then no_epub[#no_epub + 1] = rel end
        end

        if not data then
            report("Corrupt sidecar", s.path)
        else
            local sum = data.partial_md5_checksum
            local file = basename(s.dir):sub(1, -5) .. "." .. s.ext
            -- the book next to the .sdr folder; for a server sidecar, the same folder in books, else the only
            -- book with that name; then the path saved inside, then the same content
            local beside = parent(s.dir) .. "/" .. file
            if inside(s.path, sidecars_dir) then
                beside = books_dir .. parent(s.dir):sub(#sidecars_dir + 1) .. "/" .. file
                if not books[beside] and names[file] and #names[file] == 1 then beside = names[file][1].path end
            end
            local book = books[beside] or books[data.doc_path or ""] or (sum and by_md5[sum])
            if not book then
                report("Sidecar without book", s.path)
            else
                has_sidecar[book] = (has_sidecar[book] or 0) + 1
                local status = (data.summary or {}).status or "sin_estado"
                local done = status == "complete" and "complete" or "other"
                for k in pairs(book.titles) do
                    status_by_title[k] = status_by_title[k] or {}
                    status_by_title[k][status] = true
                end
                table.insert(sidecar_info, { titles = book.titles, md = sum })
                if sum and db_by_md5[sum] then addLink("1 with checksum, found in database", done)
                elseif sum and related(book.titles, db_title_keys) then addLink("2 with checksum, not in database, but the title is", done)
                elseif sum then addLink("3 with checksum, not in database, no title either", done)
                elseif related(book.titles, db_title_keys) then addLink("4 without checksum, the title is in the database", done)
                else addLink("5 without checksum, not in database", done) end
                if not sum then
                    info.no_checksum = info.no_checksum + 1
                else
                    if sum ~= book.md5 then info.changed = info.changed + 1 end
                    local rows = db_by_md5[sum]
                    if not rows then
                        info.no_stats = info.no_stats + 1
                    else
                        local props = data.doc_props or {}
                        local custom = (loadTable(s.dir .. "/custom_metadata.lua") or {}).custom_props or {}
                        local title = custom.title or props.title
                        if not title or title == "" then title = book.name:match("^(.*)%.[^.]+$") end
                        local authors = custom.authors or props.authors or "N/A"
                        local match = false
                        for _, r in ipairs(rows) do
                            if clean(r.title) == clean(title) and clean(r.authors) == clean(authors) then match = true end
                        end
                        if not match then
                            report("Title or author differs from database", string.format("%s\n    sidecar: %s\n    db %d: %s\n",
                                book.path, title, rows[1].id, rows[1].title))
                        end
                    end
                end
            end
        end
    end

    local unopened = 0
    for _, b in ipairs(book_list) do
        if not has_sidecar[b] then
            if db_by_md5[b.md5 or ""] then report("Book in database but without sidecar", b.path)
            else unopened = unopened + 1 end
        elseif has_sidecar[b] > 1 then
            report("Book with more than one sidecar", b.path)
        end
    end
    local no_file = "In database, no file with that title"
    for md, rows in pairs(db_by_md5) do
        if #rows > 1 then
            local ids = {}
            for _, r in ipairs(rows) do ids[#ids + 1] = r.id end
            report("Duplicated book in database", rows[1].title .. "  (ids " .. table.concat(ids, ", ") .. ")")
        end
        if not by_md5[md] then
            for _, r in ipairs(rows) do
                local keys = titleKeys(r.title)
                if related(keys, all_titles) then
                    info.old_hash = info.old_hash + 1
                    local kind, found = "nosidecar", false
                    for _, si in ipairs(sidecar_info) do
                        if related(keys, si.titles) then
                            if si.md == md then kind = "checksum"; found = true; break
                            elseif si.md then kind = "other"; found = true
                            elseif not found then kind = "none" end
                        end
                    end
                    old_kind[kind] = (old_kind[kind] or 0) + 1
                    local exact = false
                    for k in pairs(keys) do if all_titles[k] then exact = true end end
                    if not exact then
                        for k in pairs(all_titles) do
                            if related(keys, { [k] = true }) then loose[r.title .. "  ~  " .. title_names[k]] = true end
                        end
                    end
                else
                    report(no_file, "id " .. r.id .. ": " .. r.title)
                end
            end
        end
    end
    -- DNF: sessions in the database, but not marked as finished or being read
    local not_done = {}
    for _, rows in pairs(db_by_md5) do
        for _, r in ipairs(rows) do
            local keys, statuses = titleKeys(r.title), {}
            for k, st in pairs(status_by_title) do
                if related(keys, { [k] = true }) then for name in pairs(st) do statuses[name] = true end end
            end
            if not statuses.complete and not statuses.reading then
                local names = sortedKeys(statuses)
                not_done[#not_done + 1] = string.format("%s  (id %d, %s)", r.title, r.id,
                    #names > 0 and table.concat(names, ", ") or "no sidecar")
            end
        end
    end
    table.sort(not_done)

    -- report text
    local out = {}
    local function line(text) out[#out + 1] = text end
    local function list(title, items)
        line(string.format("%s: %d", title, #items))
        for _, item in ipairs(items) do line("  " .. item) end
        line("")
    end
    local function section(kind)
        table.sort(problems[kind])
        line(string.format("== %s (%d)", kind, #problems[kind]))
        -- paths relative to the books folder, so they are not wrapped so much
        local prefix = (books_dir .. "/"):gsub("%p", "%%%0")
        for _, item in ipairs(problems[kind]) do line("  " .. (item:gsub(prefix, ""))) end
        line("")
    end

    if problems[no_file] then section(no_file) end
    line(string.format("sidecars: %d  (books: %d, server: %d)", total, origin[1], origin[2]))
    for _, status in ipairs(sortedKeys(by_status)) do line(string.format("  %s: %d", status, #by_status[status])) end
    line("")
    line("terminados por año:")
    for _, year in ipairs(sortedKeys(years)) do line(string.format("  %s: %d", year, years[year])) end
    line("")
    for _, status in ipairs(sortedKeys(by_status)) do
        if status ~= "complete" then list(status, by_status[status]) end
    end
    list("sin .epub en Libros", no_epub)
    list("en formato antiguo (status =)", old_format)
    list("terminados sin fecha", no_date)
    line(string.format("Books: %d  Sidecars: %d  Database books: %d  Never opened: %d",
        #book_list, #sidecars, db_count, unopened))
    line("")
    for _, kind in ipairs(sortedKeys(problems)) do
        if kind ~= no_file then section(kind) end
    end

    -- sidecars against the database
    local function sum(prefix, which)
        local n = 0
        for kind, c in pairs(link) do
            if kind:sub(1, 1) == prefix and (not which or which == "complete") then n = n + c.complete end
            if kind:sub(1, 1) == prefix and (not which or which == "other") then n = n + c.other end
        end
        return n
    end
    line("== Sidecars and the database")
    local tc, to = 0, 0
    for _, kind in ipairs(sortedKeys(link)) do
        line(string.format("  %s", kind:sub(3)))
        line(string.format("      complete: %d   not complete: %d", link[kind].complete, link[kind].other))
        tc, to = tc + link[kind].complete, to + link[kind].other
    end
    line(string.format("  TOTAL  complete: %d   not complete: %d", tc, to))
    line("")

    local function block(count, head, ...)
        for _, l in ipairs(wrap(string.format("%d  %s", count, head), 52, "")) do line(l) end
        for _, paragraph in ipairs({ ... }) do
            for _, l in ipairs(wrap(paragraph, 50, "    ")) do line(l) end
        end
        line("")
    end
    line("== Information only, nothing to fix")
    for _, l in ipairs(wrap("Two different units are counted: BOOKS IN THE DATABASE (those with sessions) and "
        .. "SIDECARS. They overlap but are not the same list, so the numbers do not add up between the two groups.",
        54, "  ")) do line(l) end
    line("")
    block(info.old_hash, "DATABASE books whose epub no longer has the checksum saved in the database",
        "The epub was modified after the sessions were recorded (probably re-converted in Calibre). "
        .. "The sessions are still in the database, just linked to the old file content.",
        string.format("By the sidecar of the book: %d have one with the checksum of the database (still linked); "
            .. "%d have one with another checksum; %d have one without checksum; %d have no sidecar.",
            old_kind.checksum or 0, old_kind.other or 0, old_kind.none or 0, old_kind.nosidecar or 0))
    block(info.changed, "SIDECARS whose saved checksum differs from the current epub",
        string.format("Counted only among the %d sidecars that have a checksum. KOReader uses the checksum "
            .. "saved in the sidecar, so position and statistics keep working after a re-conversion.",
            sum("1") + sum("2") + sum("3")))
    block(info.no_stats, "SIDECARS with a checksum that no database book has",
        string.format("%d of them have a book with the same title in the database (the sessions are saved under "
            .. "another checksum); %d do not (read as paper books, or sessions lost).", sum("2"), sum("3")))
    block(info.no_checksum, "SIDECARS with NO checksum at all",
        "KOReader writes the checksum when the book is opened, so these were either only marked as read from "
        .. "the file manager, or the sidecar was rewritten later without it.",
        string.format("%d have a book with the same title in the database (they do have sessions); %d do not.",
            sum("4"), sum("5")))

    local loose_list = sortedKeys(loose)
    line(string.format("== Matched by a partial title, check they are the same book (%d)", #loose_list))
    for _, item in ipairs(loose_list) do line("  " .. item) end
    line("")
    line(string.format("== DNF: books with sessions in the database, neither complete nor being read (%d)", #not_done))
    for _, item in ipairs(not_done) do line("  " .. item) end
    line("")
    return table.concat(out, "\n"), books_dir
end
