--[[--
Real book covers for the e-ink screens and the phone page.

The statistics database knows a book only by its partial MD5 (book.md5, which we
use as `cover_key`), not by its path, and books get moved between folders. So:

  1. Find each book's file: look at the paths KOReader already knows (reading
     history, the cover-browser cache), then scan the library folders, and match
     on KOReader's own partial MD5 (util.partialMD5 reads 12 KB per file).
  2. Get the cover, best source first:
       custom   a cover the user set in KOReader (DocSettings custom cover file)
       file     the book file: our MOBI/AZW parser (core/mobi.lua), else KOReader's
                document engines (CRE for EPUB/FB2..., MuPDF for PDF/CBZ, DjVu)
       koreader KOReader's cover-browser cache (a 78x117 thumbnail; still the real cover)
     A book with none of these gets the typographic fallback, and is counted.
  3. Cache under <koreader>/wrapped/cache/:
       <md5>.jpg|png|gif     the original image, in color, for the phone page
       <md5>.thumb.png       an 8-bit grayscale thumbnail sized for the largest
                             e-ink use (the top-book cover), so screens never
                             decode a 2 MP JPEG twice
       index.json            md5 -> {src, original, thumb, w, h}, and misses
--]]

local Blitbuffer = require("ffi/blitbuffer")
local DataStorage = require("datastorage")
local DocSettings = require("docsettings")
local ReadHistory = require("readhistory")
local RenderImage = require("ui/renderimage")
local Screen = require("device").screen
local ffi = require("ffi")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local rapidjson = require("rapidjson")
local util = require("util")

local json = require("wrapped/core/json")
local covercheck = require("wrapped/core/covercheck")
local layout = require("wrapped/core/layout")
local library = require("wrapped/ui/library")
local mobi = require("wrapped/core/mobi")

pcall(ffi.cdef, "void free(void *ptr);")

local Covers = {}
Covers.__index = Covers

Covers.INDEX_VERSION = 2   -- 2: title pages are no longer covers
local MISS_RETRY_SECONDS = 24 * 3600   -- look again for missing covers once a day
local BOOK_EXT = library.BOOK_EXT
local IMAGE_EXT = { jpeg = "jpg", png = "png", gif = "gif" }

local is_title_page   -- defined with the extraction code below

local function ext_of(path) return (path:match("%.([^./]+)$") or ""):lower() end
local function exists(path) return path and lfs.attributes(path, "mode") == "file" end
local function is_dir(path) return path and lfs.attributes(path, "mode") == "directory" end

local function read_file(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local s = f:read("*a")
    f:close()
    return s
end

local function write_file(path, bytes)
    local tmp = path .. ".tmp"
    local f = io.open(tmp, "wb")
    if not f then return false end
    f:write(bytes)
    f:close()
    return os.rename(tmp, path)
end

function Covers.default_dir() return DataStorage:getDataDir() .. "/wrapped/cache" end

--- o: { demo = bool, dir = optional cache folder }
function Covers:new(o)
    o = o or {}
    setmetatable(o, self)
    o.dir = o.dir or Covers.default_dir()
    o.mem = {}            -- "md5 WxH" -> Blitbuffer, freed in :free()
    o.report = { real = 0, fallback = 0, sources = {}, missing = {} }
    return o
end

-- Index ---------------------------------------------------------------------

function Covers:index_path() return self.dir .. "/index.json" end

function Covers:load_index()
    if self.index then return self.index end
    local text = read_file(self:index_path())
    local ok, t = pcall(rapidjson.decode, text or "")
    if ok and type(t) == "table" and t.version == Covers.INDEX_VERSION and type(t.books) == "table" then
        self.index = t
    else
        self.index = { version = Covers.INDEX_VERSION, books = {} }
    end
    return self.index
end

function Covers:save_index()
    if not self.index then return end
    self:ensure_dir()
    write_file(self:index_path(), json.encode(self.index))
end

function Covers:ensure_dir()
    local parent = self.dir:match("^(.*)/[^/]+$")
    if parent and not is_dir(parent) then lfs.mkdir(parent) end
    if not is_dir(self.dir) then lfs.mkdir(self.dir) end
end

--- Forgets which covers were found (menu: "Recompute"). Image files are overwritten on the next run.
function Covers.clear(dir)
    os.remove((dir or Covers.default_dir()) .. "/index.json")
end

-- Finding the book files ----------------------------------------------------

--- md5 -> path for the wanted md5s. Cheap sources first; the folder scan only
--- runs for books still missing.
function Covers:find_files(wanted)
    local found, left = {}, 0
    for _ in pairs(wanted) do left = left + 1 end
    local seen = {}

    local function consider(path, md5)
        if left == 0 or not path or seen[path] then return end
        seen[path] = true
        if not BOOK_EXT[ext_of(path)] or not exists(path) then return end
        md5 = md5 or util.partialMD5(path)
        if md5 and wanted[md5] and not found[md5] then
            found[md5] = path
            left = left - 1
        end
    end

    -- 1. Reading history: the sidecar already stores the partial MD5.
    local dirs = {}
    for _, item in ipairs(ReadHistory.hist or {}) do
        local file = item.file
        if file then
            local md5
            if DocSettings:hasSidecarFile(file) then
                local ok, ds = pcall(DocSettings.open, DocSettings, file)
                if ok and ds then md5 = ds:readSetting("partial_md5_checksum") end
            end
            consider(file, md5)
            dirs[#dirs + 1] = file:match("^(.*)/[^/]+$")
        end
    end

    -- 2. Paths KOReader's cover browser has seen (catches books moved after reading).
    for _, row in ipairs(self:bookinfo_rows()) do
        consider(row.directory .. row.filename)
        dirs[#dirs + 1] = row.directory:gsub("/$", "")
    end

    -- 3. Walk the library (shared with data.lua; bounded in depth and entries).
    if left > 0 then
        library.each_book(function(path)
            consider(path)
            return left == 0
        end, dirs)
    end
    return found
end

-- KOReader's cover-browser cache -------------------------------------------

local function bookinfo_db_path() return DataStorage:getSettingsDir() .. "/bookinfo_cache.sqlite3" end

--- Runs fn(conn) on the cover-browser cache, read-only. Returns fn's result or nil.
local function with_bookinfo(fn)
    if not exists(bookinfo_db_path()) then return nil end
    local SQ3 = require("lua-ljsqlite3/init")
    local ok, conn = pcall(SQ3.open, bookinfo_db_path(), "ro")
    if not ok or not conn then return nil end
    local ok2, res = pcall(fn, conn)
    pcall(conn.close, conn)
    if not ok2 then logger.warn("Wrapped: bookinfo cache read failed:", res) end
    return ok2 and res or nil
end

function Covers:bookinfo_rows()
    if self._bookinfo_rows then return self._bookinfo_rows end
    self._bookinfo_rows = with_bookinfo(function(conn)
        local rows = {}
        local stmt = conn:prepare("SELECT directory, filename, title, has_cover FROM bookinfo")
        local row = stmt:step()
        while row do
            rows[#rows + 1] = { directory = row[1], filename = row[2], title = row[3], has_cover = row[4] }
            row = stmt:step()
        end
        stmt:close()
        return rows
    end) or {}
    return self._bookinfo_rows
end

--- The cached cover as an 8-bit Blitbuffer, by file path or (fallback) exact title.
function Covers:bookinfo_cover(path, title)
    local directory, filename
    if path then directory, filename = path:match("^(.*/)([^/]+)$") end
    if not directory and title then
        local match
        for _, r in ipairs(self:bookinfo_rows()) do
            if r.has_cover == "Y" and r.title == title then
                if match then return nil end  -- ambiguous title: don't guess
                match = r
            end
        end
        if not match then return nil end
        directory, filename = match.directory, match.filename
    end
    if not directory then return nil end
    return with_bookinfo(function(conn)
        local zstd = require("ffi/zstd")
        local stmt = conn:prepare([[SELECT cover_w, cover_h, cover_bb_type, cover_bb_stride, cover_bb_data
            FROM bookinfo WHERE directory = ? AND filename = ? AND has_cover = 'Y']])
        stmt:bind(directory, filename)
        local row = stmt:step()
        local bb
        if row and row[5] then
            local w, h = tonumber(row[1]), tonumber(row[2])
            local bbtype, stride = tonumber(row[3]), tonumber(row[4])
            local blob = row[5]   -- ljsqlite3 blob: { pointer, size }, valid until the next step
            local data, size = zstd.zstd_uncompress_ctx(blob[1], blob[2])
            if tonumber(size) == stride * h then
                bb = Blitbuffer.new(w, h, bbtype, data, stride, w)
                bb:setAllocated(1)
            end
        end
        stmt:close()
        return bb
    end)
end

-- Extracting a cover from a book file --------------------------------------

--- Returns { bytes = original image, kind = "jpeg"|"png"|"gif" } or { bb = Blitbuffer }, and src.
function Covers:extract(path)
    -- A cover the user picked in KOReader wins: it is what their library shows.
    local custom = DocSettings.findCustomCoverFile and DocSettings:findCustomCoverFile(path)
    if custom then
        local bytes = read_file(custom)
        local kind = mobi.image_kind(bytes)
        if kind then return { bytes = bytes, kind = kind }, "custom" end
    end

    if mobi.EXTENSIONS[ext_of(path)] then
        local bytes, kind, how = mobi.cover(path)
        if bytes then
            -- The weakest source (first picture in the text) is sometimes a scanned
            -- title page; show the typographic cover instead (D20). CRE would only
            -- find the same picture, so stop here.
            if how == "first_text_image" and kind == "jpeg" and is_title_page(bytes) then
                return nil, "title_page"
            end
            return { bytes = bytes, kind = kind }, "file"
        end
    end

    -- Other formats (and MOBI files our parser rejected): KOReader's document engines,
    -- as FileManagerBookInfo:getCoverImage does. Metadata-only load for CRE.
    local DocumentRegistry = require("document/documentregistry")
    if not DocumentRegistry:hasProvider(path) then return nil end
    local ok, doc = pcall(DocumentRegistry.openDocument, DocumentRegistry, path)
    if not ok or not doc then return nil end
    local result
    pcall(function()
        if doc.loadDocument then doc:loadDocument(false) end
        local engine = doc._document
        if engine and engine.getCoverPageImageData then   -- CRE: original bytes, in color
            local data, size = engine:getCoverPageImageData()
            if data and size then
                local bytes = ffi.string(data, size)
                ffi.C.free(data)
                local kind = mobi.image_kind(bytes)
                if kind then result = { bytes = bytes, kind = kind } end
            end
        end
        if not result and not mobi.EXTENSIONS[ext_of(path)] then
            -- PDF/DjVu/CBZ: the first page rendered (MOBI's CRE "cover" is page 1 text: skip)
            local bb = doc:getCoverPageImage()
            if bb then result = { bb = bb } end
        end
    end)
    pcall(doc.close, doc)
    return result, result and "file" or nil
end

--- True when a JPEG looks like a title page (core/covercheck.lua). Decodes once in
--- color (KOReader decodes in gray on a gray screen); errors mean "no".
is_title_page = function(bytes)
    local ok, result = pcall(function()
        local Jpeg = require("ffi/jpeg")
        local bb, w, h = Jpeg.openDocumentFromMem(bytes, true)
        local verdict = covercheck.title_page(function(x, y)
            local c = bb:getPixel(x, y)
            return c.r, c.g, c.b
        end, w, h)
        bb:free()
        return verdict
    end)
    if not ok then logger.warn("Wrapped: title-page check failed", result) end
    return ok and result
end

-- Thumbnails ------------------------------------------------------------------

--- The largest cover drawn on e-ink: the top-book cover, 210 x 300 mockup units.
function Covers.thumb_box()
    local u = Screen:getWidth() / 536
    return math.floor(210 * u + 0.5), math.floor(300 * u + 0.5)
end

local function to_gray(bb)
    if bb:getType() == Blitbuffer.TYPE_BB8 then return bb end
    local g = Blitbuffer.new(bb:getWidth(), bb:getHeight(), Blitbuffer.TYPE_BB8)
    g:blitFrom(bb, 0, 0, 0, 0, bb:getWidth(), bb:getHeight())
    bb:free()
    return g
end

--- Writes <md5>.thumb.png from image bytes or a Blitbuffer. Returns w, h or nil.
function Covers:write_thumb(md5, cover)
    local bb = cover.bb
    if cover.bytes then bb = RenderImage:renderImageData(cover.bytes, #cover.bytes, false) end
    if not bb then return nil end
    local bw, bh = Covers.thumb_box()
    local tw, th = layout.contain(bb:getWidth(), bb:getHeight(), bw, bh)
    local scaled = RenderImage:scaleBlitBuffer(bb, tw, th, false)
    if scaled ~= bb and bb ~= cover.bb then bb:free() end
    local gray = to_gray(scaled == cover.bb and scaled:copy() or scaled)
    local ok = pcall(gray.writePNG, gray, self.dir .. "/" .. md5 .. ".thumb.png")
    gray:free()
    return ok and tw or nil, th
end

-- Preparing all covers for a Wrapped result ---------------------------------

--- Books that need a cover: the top books and every finished book.
local function wanted_books(result)
    local books, seen = {}, {}
    local function add(b)
        if b and b.cover_key and not seen[b.cover_key] then
            seen[b.cover_key] = true
            books[#books + 1] = b
        end
    end
    for _, b in ipairs(result.top_books or {}) do add(b) end
    for _, b in ipairs(result.library or {}) do add(b) end
    return books
end

--- Finds, extracts and caches covers for `result`, a few books per UI tick so the
--- screens stay responsive ("never block the UI on cover extraction"). Screens draw the
--- typographic fallback until a cover is ready; done(report) runs at the end.
--- Never raises. report = { real, fallback, sources = {src -> n}, missing = {titles} }.
function Covers:prepare_async(result, done)
    local UIManager = require("ui/uimanager")
    local books = wanted_books(result)
    if self.demo then
        -- Demo books are synthetic: they have no files, so every cover is the typographic one.
        self.report = { real = 0, fallback = #books, sources = {}, missing = {}, demo = true }
        if done then done(self.report) end
        return
    end
    local ok, queue = pcall(self.plan, self, books)
    if not ok then
        logger.warn("Wrapped: cover planning failed:", queue)
        queue = {}
    end
    local i = 0
    local function step()
        if self.cancelled then return end
        i = i + 1
        local job = queue[i]
        if job then
            local ok2, entry = pcall(self.resolve, self, job.md5, job.book, job.path)
            self:load_index().books[job.md5] = ok2 and entry or { none = true, at = os.time() }
            if not ok2 then logger.warn("Wrapped: cover failed for", job.book.title, entry) end
            UIManager:scheduleIn(0.05, step)
            return
        end
        if #queue > 0 then pcall(self.save_index, self) end
        self:summarize(books)
        if done then pcall(done, self.report) end
    end
    UIManager:nextTick(step)
end

--- Synchronous version (dev tools, tests): same result, blocks until done.
function Covers:prepare(result)
    local books = wanted_books(result)
    if self.demo then
        self.report = { real = 0, fallback = #books, sources = {}, missing = {}, demo = true }
        return self.report
    end
    local ok, err = pcall(function()
        for _, job in ipairs(self:plan(books)) do
            self:load_index().books[job.md5] = self:resolve(job.md5, job.book, job.path)
        end
        self:save_index()
    end)
    if not ok then logger.warn("Wrapped: cover preparation failed:", err) end
    self:summarize(books)
    return self.report
end

--- The books whose cover still has to be found, with their file paths (if found).
function Covers:plan(books)
    local index = self:load_index()
    local now = os.time()
    local pending, queue = {}, {}
    for _, b in ipairs(books) do
        local e = index.books[b.cover_key]
        local thumb_ok = e and e.thumb and exists(self.dir .. "/" .. e.thumb)
        if not thumb_ok and not (e and e.none and now - (e.at or 0) < MISS_RETRY_SECONDS) then
            pending[b.cover_key] = b
        end
    end
    if not next(pending) then return queue end
    self:ensure_dir()
    local paths = self:find_files(pending)
    for md5, book in pairs(pending) do queue[#queue + 1] = { md5 = md5, book = book, path = paths[md5] } end
    return queue
end

function Covers:summarize(books)
    local index = self:load_index()
    local report = { real = 0, fallback = 0, sources = {}, missing = {} }
    for _, b in ipairs(books) do
        local e = index.books[b.cover_key]
        if e and e.thumb then
            report.real = report.real + 1
            report.sources[e.src] = (report.sources[e.src] or 0) + 1
        else
            report.fallback = report.fallback + 1
            report.missing[#report.missing + 1] = b.title
        end
    end
    self.report = report
    self.ready = true
    logger.info("Wrapped: covers", report.real, "real,", report.fallback, "typographic fallback")
    return report
end

--- One book: returns its index entry.
function Covers:resolve(md5, book, path)
    local cover, src
    if path then
        local ok, c, s = pcall(self.extract, self, path)
        if ok then cover, src = c, s else logger.warn("Wrapped: cover extract failed", path, c) end
    end
    if src == "title_page" then return { none = true, reason = "title_page", at = os.time() } end
    if not cover then
        local ok, bb = pcall(self.bookinfo_cover, self, path, book.title)
        if ok and bb then cover, src = { bb = bb }, "koreader" end
    end
    if not cover then return { none = true, at = os.time() } end

    local entry = { src = src, at = os.time() }
    if cover.bytes then
        entry.original = md5 .. "." .. IMAGE_EXT[cover.kind]
        write_file(self.dir .. "/" .. entry.original, cover.bytes)
    elseif cover.bb then
        -- No original bytes (rendered page or cache thumbnail): the PNG is the original.
        entry.original = md5 .. ".png"
        pcall(cover.bb.writePNG, cover.bb, self.dir .. "/" .. entry.original)
    end
    local ok, w, h = pcall(self.write_thumb, self, md5, cover)
    if cover.bb then cover.bb:free() end
    if not ok or not w then return { none = true, at = os.time() } end
    entry.thumb, entry.w, entry.h = md5 .. ".thumb.png", w, h
    return entry
end

-- Drawing -------------------------------------------------------------------

--- A w x h grayscale Blitbuffer of the cover (crop-to-fill), or nil for the fallback.
--- Cached in memory until :free().
function Covers:get(md5, w, h)
    if self.demo or not md5 then return nil end
    w, h = math.floor(w), math.floor(h)
    local key = md5 .. " " .. w .. "x" .. h
    if self.mem[key] ~= nil then return self.mem[key] or nil end
    local e = self:load_index().books[md5]
    local bb
    if e and e.thumb then
        local ok, thumb = pcall(RenderImage.renderImageFile, RenderImage, self.dir .. "/" .. e.thumb, false)
        if ok and thumb then
            local fit = layout.cover_fit(thumb:getWidth(), thumb:getHeight(), w, h)
            local scaled = RenderImage:scaleBlitBuffer(thumb, fit.w, fit.h, false)
            bb = Blitbuffer.new(w, h, Blitbuffer.TYPE_BB8)
            bb:blitFrom(scaled, 0, 0, fit.x, fit.y, w, h)
            if scaled ~= thumb then scaled:free() end
            thumb:free()
        end
    end
    -- Remember a miss only once preparation is over: until then the cover may still arrive.
    if bb then self.mem[key] = bb elseif self.ready then self.mem[key] = false end
    return bb
end

--- Path and MIME type of the original (color) cover, for the share server.
function Covers:original(md5)
    local e = self:load_index().books[md5 or ""]
    if not (e and e.original) then return nil end
    local path = self.dir .. "/" .. e.original
    if not exists(path) then return nil end
    local ext = ext_of(path)
    local mime = ({ jpg = "image/jpeg", png = "image/png", gif = "image/gif" })[ext]
    return path, mime
end

function Covers:free()
    self.cancelled = true
    for _, bb in pairs(self.mem) do if bb then bb:free() end end
    self.mem = {}
end

return Covers
