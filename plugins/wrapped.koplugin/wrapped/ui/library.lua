--[[--
The books on the device, found by walking the library folders once.

Two users:
  - data.lua reads every book's sidecar status, so a book marked complete counts
    even when it is not in KOReader's reading history (history only lists books
    opened since it was last cleared; docs/how-it-works.md D19).
  - covers.lua looks here for the files of books it could not find by cheaper means.

The walk is bounded (depth and entry budget) so a huge SD card cannot stall the UI,
and it only lists folders: sidecars are read later, and only when needed.
--]]

local DocSettings = require("docsettings")
local ReadHistory = require("readhistory")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")

local mobi = require("wrapped/core/mobi")

local library = {}

library.MAX_ENTRIES = 4000   -- directory entries looked at, in total
library.MAX_DEPTH = 4

library.BOOK_EXT = {
    epub = true, kepub = true, fb2 = true, fb3 = true, mobi = true, azw = true, azw3 = true, prc = true,
    pdf = true, djvu = true, cbz = true, cbr = true, xps = true, docx = true, rtf = true,
}

-- Folders that never hold the user's books.
local SKIP_DIRS = { koreader = true, system = true, extensions = true, documents_cache = true }

function library.ext_of(path) return (path:match("%.([^./]+)$") or ""):lower() end
local function is_dir(path) return path and lfs.attributes(path, "mode") == "directory" end

--- Folders to walk: the home folder, folders of books in history, and the Kindle's
--- user area. Duplicates and nested repeats are skipped by the walk itself.
function library.roots(extra)
    local roots = { G_reader_settings and G_reader_settings:readSetting("home_dir") }
    for _, item in ipairs(ReadHistory.hist or {}) do
        if item.file then roots[#roots + 1] = item.file:match("^(.*)/[^/]+$") end
    end
    for _, d in ipairs(extra or {}) do roots[#roots + 1] = d end
    roots[#roots + 1] = "/mnt/us"
    return roots
end

--- Calls visit(path) for every book file under the roots (books in history first).
--- visit may return true to stop early. Never raises.
function library.each_book(visit, extra_roots)
    local seen, scanned, budget, stop = {}, {}, library.MAX_ENTRIES, false
    local function consider(path)
        if stop or seen[path] then return end
        seen[path] = true
        if library.BOOK_EXT[library.ext_of(path)] and lfs.attributes(path, "mode") == "file" then
            stop = visit(path) == true
        end
    end
    for _, item in ipairs(ReadHistory.hist or {}) do
        if item.file then consider(item.file) end
    end
    local function walk(dir, depth)
        if stop or budget <= 0 or scanned[dir] or not is_dir(dir) then return end
        scanned[dir] = true
        local ok, iter, state = pcall(lfs.dir, dir)
        if not ok then return end
        for name in iter, state do
            budget = budget - 1
            if stop or budget <= 0 then break end
            if name:sub(1, 1) ~= "." and not name:match("%.sdr$") then
                local path = dir .. "/" .. name
                local mode = lfs.attributes(path, "mode")
                if mode == "file" then
                    consider(path)
                elseif mode == "directory" and depth < library.MAX_DEPTH and not SKIP_DIRS[name] then
                    walk(path, depth + 1)
                end
            end
        end
    end
    for _, root in ipairs(library.roots(extra_roots)) do
        if root then walk(root:gsub("/$", ""), 0) end
    end
end

--- Every book that has a sidecar: list of { path, sidecar }, plus a signature that
--- changes when any sidecar changes (so the cached result is recomputed).
function library.sidecars()
    local list, parts = {}, {}
    library.each_book(function(path)
        local ok, sidecar = pcall(DocSettings.findSidecarFile, DocSettings, path)
        if ok and sidecar then
            list[#list + 1] = { path = path, sidecar = sidecar }
            parts[#parts + 1] = tostring(lfs.attributes(sidecar, "modification") or 0)
        end
    end)
    table.sort(parts)
    return list, #list .. "/" .. (parts[#parts] or "0")
end

-- KOReader writes "N/A" when a book has no author, and Calibre writes "Unknown";
-- treat both like a missing value.
local PLACEHOLDERS = { [""] = true, ["N/A"] = true, ["Unknown"] = true, ["unknown"] = true }
local function known(s)
    if type(s) ~= "string" then return nil end
    s = s:gsub("^%s+", ""):gsub("%s+$", "")
    if PLACEHOLDERS[s] then return nil end
    return s
end

--- Status records for stats.merge_statuses: { md5, status, modified, title, authors }.
--- Sidecars are only read (DocSettings.openSettingsFile never writes).
function library.status_records(list)
    local out = {}
    for _, e in ipairs(list) do
        local ok, ds = pcall(DocSettings.openSettingsFile, e.sidecar)
        if ok and ds then
            local summary = ds:readSetting("summary")
            local md5 = ds:readSetting("partial_md5_checksum")
            local props = ds:readSetting("doc_props") or {}
            if md5 and type(summary) == "table" then
                -- Title and author for books the statistics never saw: the sidecar's
                -- copy of the book metadata, else the MOBI header, else the file name.
                local title, authors = known(props.title), known(props.authors)
                if (not title or not authors) and mobi.EXTENSIONS[library.ext_of(e.path)] then
                    local meta = mobi.metadata(e.path) or {}
                    title, authors = title or known(meta.title), authors or known(meta.authors)
                end
                out[#out + 1] = { md5 = md5, status = summary.status, modified = summary.modified,
                                  title = title or e.path:match("([^/]+)%.[^./]+$"), authors = authors }
            end
        else
            logger.warn("Wrapped: cannot read sidecar", e.sidecar)
        end
    end
    return out
end

return library
