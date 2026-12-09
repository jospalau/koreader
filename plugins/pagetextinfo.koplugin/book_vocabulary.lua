--[[
Vocabulary of one book, as cards in the style of the translation panel.

A rounded card per word: the word as title, "n / total" on the right, the book,
the translation (big), the sentence of the book where it was looked up, and two
buttons (List, Definition).
  * swipe left / right: next / previous word (in a loop)
  * tap on "n / total" or on "List": all the words of the book in a list
  * tap on "Definition": the normal dictionary lookup of KOReader
  * tap outside the card (or Back): close
  * hold and drag: move the card

Usage (double tap on a book of library_session_map.lua):

    require("book_vocabulary").show{ title = "Book title", file = "/path/book.epub" }

`title` / `file` are only used to find the book in the Vocabulary Builder "title" table.
Read-only: the Vocabulary Builder DB is never written.

Translations: settings/vocabulary_translations.json (the ones the highlight plugin paints over the
words, only if made with the dictionaries chosen now) and, for the words not in it, one live sdcv
lookup when the card of that word is shown (kept in memory only). Both use the dictionaries of the
plugin's "Dictionaries" menu (setting translation_preferred_dictionaries; default "Babylon
English-Spanish" then "WordReference_EN_ES"), and any other installed dictionary if those have no entry.
]]
local DataStorage = require("datastorage")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local _ = require("gettext")
local T = require("ffi/util").template

local M = {}

-- ── helpers ────────────────────────────────────────────────────

local function norm(s)
    s = tostring(s or ""):lower():gsub("[%s%p]+", " ")
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function readJson(path)
    local f = io.open(path, "r")
    if not f then return nil end
    local content = f:read("*a")
    f:close()
    if not content or content == "" then return nil end
    local ok, data = pcall(require("json").decode, content)
    return ok and type(data) == "table" and data or nil
end

local function titleCandidates(opts)
    local list, seen = {}, {}
    local function add(s)
        local n = norm(s)
        if n ~= "" and not seen[n] then seen[n] = true; list[#list + 1] = n end
    end
    add(opts.title)
    if opts.file then
        local base = opts.file:match("([^/]+)$") or opts.file
        add(base:gsub("%.[%w]+$", ""))
        add(base)
        pcall(function()
            local DocSettings = require("docsettings")
            local props = DocSettings:open(opts.file):readSetting("doc_props")
            if props then add(props.title) end
        end)
    end
    return list
end

-- ── data ───────────────────────────────────────────────────────

-- A list of { word, context, reviews }, or nil, reason
local function loadBookWords(opts)
    local db_path = DataStorage:getSettingsDir() .. "/vocabulary_builder.sqlite3"
    if require("ffi/util").realpath(db_path) == nil then return nil, "no_db" end

    local candidates = titleCandidates(opts)
    if #candidates == 0 then return nil, "no_title" end

    local SQ3 = require("lua-ljsqlite3/init")
    local words, found_title = {}, false
    local conn = SQ3.open(db_path, "ro")
    local ok, err = pcall(function()
        local ids, loose = {}, {}
        local stmt = conn:prepare("SELECT id, name FROM title")
        while true do
            local row = stmt:step()
            if not row then break end
            local n = norm(row[2])
            for _i, c in ipairs(candidates) do
                if n == c then
                    ids[#ids + 1] = tonumber(row[1]); break
                elseif n ~= "" and (n:find(c, 1, true) or c:find(n, 1, true)) then
                    loose[#loose + 1] = tonumber(row[1])
                end
            end
        end
        stmt:close()
        if #ids == 0 then ids = loose end
        if #ids == 0 then return end
        found_title = true

        local list = {}
        for _i, id in ipairs(ids) do if id then list[#list + 1] = tostring(math.floor(id)) end end
        local st = conn:prepare([[SELECT word, prev_context, next_context, review_count
                    FROM vocabulary WHERE title_id IN (]] .. table.concat(list, ",") .. [[)]])
        while true do
            local row = st:step()
            if not row then break end
            local w = row[1]
            if w and w ~= "" then
                local prev, nxt = row[2], row[3]
                local ctx
                if (prev and prev ~= "") or (nxt and nxt ~= "") then
                    ctx = ((prev or "") .. w .. (nxt or "")):gsub("[%c%s]+", " ")
                end
                words[#words + 1] = { word = w, context = ctx, reviews = tonumber(row[4]) or 0 }
            end
        end
        st:close()
    end)
    conn:close()
    if not ok then
        logger.warn("[book_vocab] DB read failed:", tostring(err))
        return nil, "db_error"
    end
    if not found_title then return nil, "not_found" end
    table.sort(words, function(a, b) return a.word:lower() < b.word:lower() end)
    return words
end

-- The dictionaries of the translations: the ones chosen in the "Dictionaries" menu of the highlight
-- plugin (setting translation_preferred_dictionaries), or its defaults. Same logic as the plugin.
local DEFAULT_DICTIONARIES = { "Babylon English-Spanish", "WordReference_EN_ES" }
local function preferredDictionaries()
    local saved = G_reader_settings and G_reader_settings:readSetting("translation_preferred_dictionaries")
    local list = {}
    if type(saved) == "table" then
        for _i, name in ipairs(saved) do
            if type(name) == "string" and name ~= "" then list[#list + 1] = name end
        end
    end
    return #list > 0 and list or DEFAULT_DICTIONARIES
end

-- Saved translations of the highlight plugin (the same ones it paints over the words). The file is
-- only used if it was written with the dictionaries that are chosen now, as the plugin does.
local function loadGlosses()
    local glosses = {}
    local plugin = readJson(DataStorage:getSettingsDir() .. "/vocabulary_translations.json")
    local stored = plugin and plugin["__dictionaries__"]
    if plugin and (stored == nil or stored == table.concat(preferredDictionaries(), "|")) then
        for k, v in pairs(plugin) do
            if type(k) == "string" and type(v) == "string" and v ~= "" and k:sub(1, 2) ~= "__" then
                glosses[k:lower()] = v
            end
        end
    end
    return glosses
end

-- Deletes a word from the Vocabulary Builder (as "Remove from vocabulary" of the panel does)
local function removeFromVocabulary(word)
    local path = DataStorage:getSettingsDir() .. "/vocabulary_builder.sqlite3"
    if require("ffi/util").realpath(path) == nil then return false end
    local key = (tostring(word):lower():gsub("’", "'"))
    local done = false
    pcall(function()
        local conn = require("lua-ljsqlite3/init").open(path)
        done = pcall(function()
            local stmt = conn:prepare("DELETE FROM vocabulary WHERE LOWER(word) = ?")
            stmt:bind(key)
            stmt:step()
            if stmt.close then stmt:close() end
        end)
        conn:close()
    end)
    return done
end

-- ── live lookup for the words with no saved translation ────────

local function stripTags(def)
    for _i, pat in ipairs({ "<[bB][rR]%s*/?>", "</[pP]>", "</[lL][iI]>", "</[dD][iI][vV]>" }) do
        def = def:gsub(pat, "\n")
    end
    def = def:gsub("%b<>", "")
    def = def:gsub("&nbsp;", " "):gsub("&lt;", "<"):gsub("&gt;", ">"):gsub("&amp;", "&")
    def = def:gsub("&[%a#%d]+;", "")
    return def
end

local function firstUsefulLine(def)
    local best
    for line in stripTags(def):gmatch("[^\n]+") do
        local s = line:gsub("^%s+", ""):gsub("%s+$", ""):gsub("^%d+[%.%)]%s*", "")
        if #s >= 2 and #s <= 80 and s:match("%a") then
            if s:match("[áéíóúüñÁÉÍÓÚÜÑ]") or s:match("[,;]") then return s end
            best = best or s
        end
    end
    return best
end

-- nil: not known yet; true: running ./sdcv directly works; false: it does not (Android): startSdcv
local direct_sdcv_works = nil

-- Entries of sdcv for `key`. Same strategy as the highlight plugin: ./sdcv through io.popen, and when
-- it gives no JSON at all (Android) KOReader's own launcher, ReaderDictionary:startSdcv().
local function sdcvEntries(dictionary, key, names, fuzzy)
    local lfs = require("libs/libkoreader-lfs")
    local util = require("util")
    local JSON = require("json")
    local entries, ran = {}, false

    if direct_sdcv_works ~= false and dictionary.data_dir then
        local dirs = { dictionary.data_dir }
        if lfs.attributes(dictionary.data_dir .. "_ext", "mode") == "directory" then
            dirs[#dirs + 1] = dictionary.data_dir .. "_ext"
        end
        for _i, dir in ipairs(dirs) do
            local args = { "./sdcv", "--utf8-input", "--utf8-output", "--json-output",
                           "--non-interactive", "--data-dir", dir }
            if not fuzzy then args[#args + 1] = "--exact-search" end
            for _j, n in ipairs(names or {}) do args[#args + 1] = "-u"; args[#args + 1] = n end
            args[#args + 1] = "--"
            args[#args + 1] = key
            local pipe = io.popen(util.shell_escape(args) .. "; echo", "r")
            if pipe then
                local out = pipe:read("*a")
                pipe:close()
                local line = out and out:match("[^\n]+")
                if line then
                    local ok, decoded = pcall(JSON.decode, line)
                    if ok and type(decoded) == "table" then
                        ran = true
                        for _j, e in ipairs(decoded) do entries[#entries + 1] = e end
                    end
                end
            end
        end
    end
    if ran then
        direct_sdcv_works = true
        return entries
    end

    direct_sdcv_works = false
    if dictionary.startSdcv then
        local ok, res = pcall(dictionary.startSdcv, dictionary, key, names, fuzzy)
        if ok and type(res) == "table" then
            for _i, r in ipairs(res) do
                if r.definition and r.dict and r.dict ~= "" and not r.no_result then
                    entries[#entries + 1] = r
                end
            end
        else
            logger.warn("[book_vocab] startSdcv failed:", tostring(res))
        end
    end
    return entries
end

local function sdcvGloss(dictionary, word)
    if not dictionary then return nil end
    local key = word:lower()
    local preferred = preferredDictionaries()
    local rank = {}
    for i, name in ipairs(preferred) do rank[name] = i end

    local results = sdcvEntries(dictionary, key, preferred, true)
    if #results == 0 then results = sdcvEntries(dictionary, key, nil, true) end

    -- With fuzzy search sdcv also returns similar words: keep the exact ones if there are any
    local exact = {}
    for _i, r in ipairs(results) do
        if type(r.word) == "string" and r.word:lower() == key then exact[#exact + 1] = r end
    end
    if #exact > 0 then results = exact end

    -- The first one in the order of the chosen dictionaries (table.sort is not stable: keep the order)
    local indexed = {}
    for i, r in ipairs(results) do indexed[i] = { r = r, i = i } end
    table.sort(indexed, function(a, b)
        local ra, rb = rank[a.r.dict] or math.huge, rank[b.r.dict] or math.huge
        if ra ~= rb then return ra < rb end
        return a.i < b.i
    end)
    for _i, e in ipairs(indexed) do
        local def = e.r.definition
        local line = type(def) == "string" and firstUsefulLine(def)
        if line then
            if utf8 and utf8.len(line) and utf8.len(line) > 70 then
                local cut = utf8.offset(line, 70)
                if cut then line = line:sub(1, cut - 1) .. "…" end
            end
            return line
        end
    end
    return nil
end

-- ── UI ─────────────────────────────────────────────────────────

local function getDictionary()
    local ok, fm = pcall(require, "apps/filemanager/filemanager")
    if ok and fm.instance and fm.instance.dictionary then return fm.instance.dictionary end
    local ok2, rui = pcall(require, "apps/reader/readerui")
    if ok2 and rui.instance and rui.instance.dictionary then return rui.instance.dictionary end
end

local function info(text)
    UIManager:show(require("ui/widget/infomessage"):new{ text = text })
end

local function italicFace(size)
    local Font = require("ui/font")
    for _i, f in ipairs({ "NotoSerif-Italic.ttf", "NotoSans-Italic.ttf" }) do
        local ok, face = pcall(Font.getFace, Font, f, size)
        if ok and face and face.ftsize then return face end
    end
    return Font:getFace("cfont", size)
end

-- Gloss of a word of the state: saved one, else one live lookup (kept in memory)
local function glossOf(state, entry)
    local key = entry.word:lower()
    local g = state.glosses[key]
    if g == nil then
        local dict = getDictionary()
        local ok, res = pcall(sdcvGloss, dict, entry.word)
        if not ok then logger.warn("[book_vocab] lookup failed for", entry.word, ":", tostring(res)) end
        if ok and not res then
            logger.dbg("[book_vocab] no translation for", entry.word, "(dictionary object:", tostring(dict ~= nil), ")")
        end
        g = (ok and res) or false
        state.glosses[key] = g
    end
    return g or nil
end

-- Drops from the state the words that are no longer in the Vocabulary Builder DB (removed with
-- "Remove from vocabulary" in the dictionary panel). Returns true if any was dropped.
local function pruneRemoved(state)
    local words, reason = loadBookWords(state.opts or {})
    if not words and reason ~= "not_found" then return false end   -- unreadable DB: keep everything
    local present = {}
    for _i, e in ipairs(words or {}) do present[e.word:lower()] = true end
    local kept = {}
    for _i, e in ipairs(state.words) do
        if present[e.word:lower()] then kept[#kept + 1] = e end
    end
    if #kept == #state.words then return false end
    -- in place: the open widgets share this table
    for i = #state.words, 1, -1 do state.words[i] = nil end
    for i, e in ipairs(kept) do state.words[i] = e end
    return true
end

-- Topmost window of the UI (to know when the dictionary panel opened over a card has closed)
local function topWidget()
    local ok, w = pcall(function() return UIManager:getTopmostVisibleWidget() end)
    if ok and w then return w end
    local st = UIManager._window_stack
    return st and st[#st] and st[#st].widget or nil
end

local showCard   -- forward

-- All the words of the book: a floating rounded card with numbered rows (word + translation),
-- paged. Swipe left / right or the arrows: next / previous page (in a loop). A tap on a row opens
-- the card of that word. A tap outside (or Back) closes it.
local ListClass
local function getListClass()
    if ListClass then return ListClass end

    local Blitbuffer = require("ffi/blitbuffer")
    local CenterContainer = require("ui/widget/container/centercontainer")
    local Device = require("device")
    local Font = require("ui/font")
    local FrameContainer = require("ui/widget/container/framecontainer")
    local Geom = require("ui/geometry")
    local GestureRange = require("ui/gesturerange")
    local HorizontalGroup = require("ui/widget/horizontalgroup")
    local HorizontalSpan = require("ui/widget/horizontalspan")
    local InputContainer = require("ui/widget/container/inputcontainer")
    local LeftContainer = require("ui/widget/container/leftcontainer")
    local LineWidget = require("ui/widget/linewidget")
    local RightContainer = require("ui/widget/container/rightcontainer")
    local Size = require("ui/size")
    local TextWidget = require("ui/widget/textwidget")
    local VerticalGroup = require("ui/widget/verticalgroup")
    local VerticalSpan = require("ui/widget/verticalspan")
    local Screen = Device.screen

    ListClass = InputContainer:extend{
        modal = true,
        name = "book_vocabulary_list",
        state = nil,
        page = 1,
    }

    local function perPage()
        local row_h = Screen:scaleBySize(40)
        local room = math.floor(Screen:getHeight() * 0.78) - Screen:scaleBySize(150)
        return math.max(4, math.floor(room / row_h)), row_h
    end

    function ListClass:init()
        local sw, sh = Screen:getWidth(), Screen:getHeight()
        local margin = Screen:scaleBySize(10)
        local pad = Screen:scaleBySize(14)
        local border = Screen:scaleBySize(2)
        local inner_w = sw - 2 * margin - 2 * pad - 2 * border
        local muted = Blitbuffer.Color8(110)
        local state = self.state
        local total = #state.words
        local per_page, row_h = perPage()
        local pages = math.max(1, math.ceil(total / per_page))
        self.pages = pages
        self.page = math.max(1, math.min(self.page, pages))
        local first = (self.page - 1) * per_page + 1
        local last = math.min(total, first + per_page - 1)

        local content = VerticalGroup:new{ align = "left" }

        -- Title: "Vocabulary" and how many words
        local count = TextWidget:new{
            text = tostring(total) .. " " .. (total == 1 and _("word") or _("words")),
            face = Font:getFace("cfont", 14), fgcolor = muted,
        }
        local count_w = count:getSize().w + Screen:scaleBySize(8)
        local title = TextWidget:new{
            text = _("Vocabulary"),
            face = Font:getFace("tfont", math.max(24, G_reader_settings:readSetting("dict_font_size") or 20)),
            bold = true, fgcolor = Blitbuffer.COLOR_BLACK, max_width = inner_w - count_w,
        }
        local title_h = title:getSize().h
        table.insert(content, HorizontalGroup:new{
            align = "center",
            LeftContainer:new{ dimen = Geom:new{ w = inner_w - count_w, h = title_h }, title },
            RightContainer:new{ dimen = Geom:new{ w = count_w, h = title_h }, count },
        })
        if state.book and state.book ~= "" then
            table.insert(content, TextWidget:new{
                text = state.book, face = Font:getFace("cfont", 14), fgcolor = muted, max_width = inner_w,
            })
        end
        table.insert(content, VerticalSpan:new{ width = Screen:scaleBySize(6) })
        table.insert(content, LineWidget:new{
            background = Blitbuffer.Color8(225), dimen = Geom:new{ w = inner_w, h = Size.line.thin },
        })

        -- Rows: badge with the number, the word in bold, the translation in grey
        local badge = Screen:scaleBySize(20)
        local gap = Screen:scaleBySize(8)
        local word_w = math.floor(inner_w * 0.34)
        local gloss_w = inner_w - badge - word_w - 2 * gap
        local word_face = Font:getFace("cfont", 18)
        local gloss_face = Font:getFace("cfont", 16)
        local number_face = Font:getFace("cfont", 11)
        local vpad = math.floor((row_h - badge) / 2)
        self.rows = {}
        for i = first, last do
            local entry = state.words[i]
            local g = glossOf(state, entry) or "–"
            local row = FrameContainer:new{
                bordersize = 0, margin = 0, padding = 0,
                padding_top = vpad, padding_bottom = vpad,
                HorizontalGroup:new{
                    align = "center",
                    FrameContainer:new{
                        background = Blitbuffer.COLOR_BLACK, bordersize = 0, padding = 0, margin = 0,
                        radius = math.floor(badge / 2),
                        CenterContainer:new{
                            dimen = Geom:new{ w = badge, h = badge },
                            TextWidget:new{ text = tostring(i), face = number_face, bold = true,
                                fgcolor = Blitbuffer.COLOR_WHITE },
                        },
                    },
                    HorizontalSpan:new{ width = gap },
                    LeftContainer:new{
                        dimen = Geom:new{ w = word_w, h = badge },
                        TextWidget:new{ text = entry.word, face = word_face, bold = true,
                            fgcolor = Blitbuffer.COLOR_BLACK, max_width = word_w },
                    },
                    HorizontalSpan:new{ width = gap },
                    LeftContainer:new{
                        dimen = Geom:new{ w = gloss_w, h = badge },
                        TextWidget:new{ text = g, face = gloss_face,
                            fgcolor = Blitbuffer.Color8(90), max_width = gloss_w },
                    },
                },
            }
            self.rows[#self.rows + 1] = { frame = row, index = i }
            table.insert(content, row)
            if i < last then
                table.insert(content, LineWidget:new{
                    background = Blitbuffer.Color8(235), dimen = Geom:new{ w = inner_w, h = Size.line.thin },
                })
            end
        end
        -- The last page is padded so the card does not change size from page to page
        for _i = last - first + 2, per_page do
            table.insert(content, VerticalSpan:new{ width = row_h + Size.line.thin })
        end

        -- Pager: ‹ 1 / 3 ›
        self.prev_btn, self.next_btn = nil, nil
        if pages > 1 then
            local bs = Size.border.thin
            local bw, bh = Screen:scaleBySize(56), Screen:scaleBySize(34)
            local function arrow(label)
                return FrameContainer:new{
                    bordersize = bs, color = Blitbuffer.COLOR_DARK_GRAY, background = Blitbuffer.COLOR_WHITE,
                    radius = Size.radius.button, margin = 0, padding = 0,
                    CenterContainer:new{
                        dimen = Geom:new{ w = bw - 2 * bs, h = bh - 2 * bs },
                        TextWidget:new{ text = label, face = Font:getFace("cfont", 20),
                            fgcolor = Blitbuffer.COLOR_BLACK },
                    },
                }
            end
            self.prev_btn, self.next_btn = arrow("‹"), arrow("›")
            local label = TextWidget:new{
                text = string.format("%d / %d", self.page, pages),
                face = Font:getFace("cfont", 16), fgcolor = muted,
            }
            local label_w = inner_w - 2 * bw
            table.insert(content, VerticalSpan:new{ width = Screen:scaleBySize(8) })
            table.insert(content, HorizontalGroup:new{
                align = "center",
                self.prev_btn,
                CenterContainer:new{ dimen = Geom:new{ w = label_w, h = bh }, label },
                self.next_btn,
            })
        end

        self.frame = FrameContainer:new{
            radius = Screen:scaleBySize(16), bordersize = border, padding = pad,
            background = Blitbuffer.COLOR_WHITE, content,
        }
        self.dimen = Geom:new{ x = 0, y = 0, w = sw, h = sh }
        self[1] = CenterContainer:new{ dimen = self.dimen, self.frame }

        if Device:hasKeys() then
            self.key_events.Close = { { Device.input.group.Back } }
        end
        if Device:isTouchDevice() then
            self.ges_events.TapClose = { GestureRange:new{ ges = "tap", range = self.dimen } }
            self.ges_events.Swipe = { GestureRange:new{ ges = "swipe", range = self.dimen } }
        end
    end

    local function hit(widget, pos)
        return widget and widget.dimen and pos and pos:intersectWith(widget.dimen)
    end

    function ListClass:goToPage(step)
        local page = (self.page - 1 + step) % self.pages + 1
        UIManager:show(ListClass:new{ state = self.state, page = page, return_index = self.return_index })
        UIManager:close(self)
        return true
    end

    function ListClass:handleEvent(event)
        if event.handler == "onGesture" and event.args then
            local ges = event.args[1]
            if ges and ges.ges == "swipe"
                and (ges.direction == "west" or ges.direction == "east") then
                if self.pages > 1 then
                    local BD = require("ui/bidi")
                    local direction = BD.flipDirectionIfMirroredUILayout(ges.direction)
                    return self:goToPage(direction == "west" and 1 or -1)
                end
                return true
            elseif ges and ges.ges == "tap" and ges.pos then
                if self.frame.dimen and ges.pos:notIntersectWith(self.frame.dimen) then
                    return self:onClose()
                elseif hit(self.prev_btn, ges.pos) then
                    return self:goToPage(-1)
                elseif hit(self.next_btn, ges.pos) then
                    return self:goToPage(1)
                end
                for _i, row in ipairs(self.rows) do
                    if hit(row.frame, ges.pos) then
                        local state, index = self.state, row.index
                        UIManager:close(self)
                        UIManager:nextTick(function() showCard(state, index) end)
                        return true
                    end
                end
            end
        end
        return InputContainer.handleEvent(self, event)
    end

    function ListClass:onShow()
        UIManager:setDirty(self, function() return "ui", self.frame.dimen end)
        return true
    end

    function ListClass:onCloseWidget()
        local dimen = self.frame.dimen
        if dimen then
            UIManager:setDirty(nil, function() return "ui", dimen end)
        end
    end

    -- Back or a tap outside: back to the card the list was opened from
    function ListClass:onClose()
        local state, index = self.state, self.return_index
        UIManager:close(self)
        if state and index then
            UIManager:nextTick(function() showCard(state, index) end)
        end
        return true
    end

    return ListClass
end

local function showList(state, from_index)
    pruneRemoved(state)
    if #state.words == 0 then
        info(_("No words left in this book."))
        return
    end
    local per_page = 1
    do
        local Screen = require("device").screen
        local row_h = Screen:scaleBySize(40)
        per_page = math.max(4, math.floor((math.floor(Screen:getHeight() * 0.78) - Screen:scaleBySize(150)) / row_h))
    end
    local page = math.max(1, math.ceil((from_index or 1) / per_page))
    UIManager:show(getListClass():new{ state = state, page = page, return_index = from_index })
end

local CardClass
local function getCardClass()
    if CardClass then return CardClass end

    local Blitbuffer = require("ffi/blitbuffer")
    local CenterContainer = require("ui/widget/container/centercontainer")
    local Device = require("device")
    local Font = require("ui/font")
    local FrameContainer = require("ui/widget/container/framecontainer")
    local Geom = require("ui/geometry")
    local GestureRange = require("ui/gesturerange")
    local HorizontalGroup = require("ui/widget/horizontalgroup")
    local HorizontalSpan = require("ui/widget/horizontalspan")
    local InputContainer = require("ui/widget/container/inputcontainer")
    local LeftContainer = require("ui/widget/container/leftcontainer")
    local LineWidget = require("ui/widget/linewidget")
    local MovableContainer = require("ui/widget/container/movablecontainer")
    local RightContainer = require("ui/widget/container/rightcontainer")
    local Size = require("ui/size")
    local TextBoxWidget = require("ui/widget/textboxwidget")
    local TextWidget = require("ui/widget/textwidget")
    local VerticalGroup = require("ui/widget/verticalgroup")
    local VerticalSpan = require("ui/widget/verticalspan")
    local Screen = Device.screen

    CardClass = InputContainer:extend{
        modal = true,
        name = "book_vocabulary_card",
        state = nil,   -- { words, glosses, book }
        index = 1,
    }

    function CardClass:init()
        local sw, sh = Screen:getWidth(), Screen:getHeight()
        local margin = Screen:scaleBySize(10)
        local pad = Screen:scaleBySize(14)
        local border = Screen:scaleBySize(2)
        local inner_w = sw - 2 * margin - 2 * pad - 2 * border
        local muted = Blitbuffer.Color8(110)
        local state = self.state
        local entry = state.words[self.index]
        local gloss = glossOf(state, entry)

        -- Title row: the word, and "n / total" (tap: the list)
        local counter = TextWidget:new{
            text = string.format("%d / %d", self.index, #state.words),
            face = Font:getFace("cfont", 14),
            fgcolor = muted,
        }
        local counter_w = counter:getSize().w + Screen:scaleBySize(16)
        local title = TextWidget:new{
            text = entry.word,
            face = Font:getFace("tfont", math.max(24, G_reader_settings:readSetting("dict_font_size") or 20)),
            bold = true,
            fgcolor = Blitbuffer.COLOR_BLACK,
            max_width = inner_w - counter_w,
        }
        local title_h = title:getSize().h
        self.counter_frame = FrameContainer:new{
            bordersize = 0, padding = Screen:scaleBySize(4), margin = 0, counter,
        }
        local content = VerticalGroup:new{ align = "left" }
        table.insert(content, HorizontalGroup:new{
            align = "center",
            LeftContainer:new{ dimen = Geom:new{ w = inner_w - counter_w, h = title_h }, title },
            RightContainer:new{ dimen = Geom:new{ w = counter_w, h = title_h }, self.counter_frame },
        })
        if state.book and state.book ~= "" then
            table.insert(content, TextWidget:new{
                text = state.book,
                face = Font:getFace("cfont", 14),
                fgcolor = muted,
                max_width = inner_w,
            })
        end
        table.insert(content, VerticalSpan:new{ width = Screen:scaleBySize(8) })
        table.insert(content, LineWidget:new{
            background = Blitbuffer.Color8(225),
            dimen = Geom:new{ w = inner_w, h = Size.line.thin },
        })
        table.insert(content, VerticalSpan:new{ width = Screen:scaleBySize(10) })

        -- Translation
        table.insert(content, TextBoxWidget:new{
            text = gloss or _("No saved translation: tap Definition"),
            face = Font:getFace("cfont", gloss and 22 or 16),
            bold = gloss and true or false,
            fgcolor = gloss and Blitbuffer.COLOR_BLACK or muted,
            width = inner_w,
            auto_para_direction = true,
        })

        -- Sentence of the book where the word was looked up
        if entry.context and entry.context ~= "" then
            table.insert(content, VerticalSpan:new{ width = Screen:scaleBySize(12) })
            table.insert(content, LineWidget:new{
                background = Blitbuffer.Color8(235),
                dimen = Geom:new{ w = inner_w, h = Size.line.thin },
            })
            table.insert(content, VerticalSpan:new{ width = Screen:scaleBySize(8) })
            local qface = italicFace(17)
            local qline = math.floor((qface.size or 17) * 1.35 + 0.5)
            table.insert(content, TextBoxWidget:new{
                text = "\u{201C}" .. entry.context .. "\u{201D}",
                face = qface,
                fgcolor = Blitbuffer.Color8(70),
                width = inner_w,
                height = qline * 5,
                height_adjust = true,
                height_overflow_show_ellipsis = true,
            })
        end

        -- Buttons
        local bs = Size.border.thin
        local gap = Screen:scaleBySize(10)
        local btn_w = math.floor((inner_w - gap) / 2)
        local btn_h = Screen:scaleBySize(36)
        local function button(label, w)
            w = w or btn_w
            return FrameContainer:new{
                bordersize = bs,
                color = Blitbuffer.COLOR_DARK_GRAY,
                background = Blitbuffer.COLOR_WHITE,
                radius = Size.radius.button,
                margin = 0, padding = 0,
                CenterContainer:new{
                    dimen = Geom:new{ w = w - 2 * bs, h = btn_h - 2 * bs },
                    TextWidget:new{ text = label, face = Font:getFace("cfont", 16),
                        fgcolor = Blitbuffer.COLOR_BLACK, max_width = w - 2 * Screen:scaleBySize(8) },
                },
            }
        end
        self.list_btn = button(_("List"))
        self.def_btn = button(_("Definition"))
        self.remove_btn = button(_("Remove from vocabulary"), inner_w)
        table.insert(content, VerticalSpan:new{ width = Screen:scaleBySize(14) })
        table.insert(content, HorizontalGroup:new{
            self.list_btn, HorizontalSpan:new{ width = gap }, self.def_btn,
        })
        table.insert(content, VerticalSpan:new{ width = Screen:scaleBySize(8) })
        table.insert(content, self.remove_btn)

        self.frame = FrameContainer:new{
            radius = Screen:scaleBySize(16),
            bordersize = border,
            padding = pad,
            background = Blitbuffer.COLOR_WHITE,
            content,
        }
        self.movable = MovableContainer:new{ self.frame }
        self.dimen = Geom:new{ x = 0, y = 0, w = sw, h = sh }
        self[1] = CenterContainer:new{ dimen = self.dimen, self.movable }

        if Device:hasKeys() then
            self.key_events.Close = { { Device.input.group.Back } }
        end
        if Device:isTouchDevice() then
            self.ges_events.TapClose = { GestureRange:new{ ges = "tap", range = self.dimen } }
            self.ges_events.Swipe = { GestureRange:new{ ges = "swipe", range = self.dimen } }
        end
    end

    local function hit(widget, pos)
        return widget and widget.dimen and pos and pos:intersectWith(widget.dimen)
    end

    -- The children may keep the gestures: the ones the card needs are caught first
    function CardClass:handleEvent(event)
        if event.handler == "onGesture" and event.args then
            local ges = event.args[1]
            if ges and ges.ges == "swipe"
                and (ges.direction == "west" or ges.direction == "east") then
                return self:onSwipe(nil, ges)
            elseif ges and ges.ges == "tap" and ges.pos then
                if self.frame.dimen and ges.pos:notIntersectWith(self.frame.dimen) then
                    return self:onClose()
                elseif hit(self.counter_frame, ges.pos) or hit(self.list_btn, ges.pos) then
                    return self:onShowList()
                elseif hit(self.def_btn, ges.pos) then
                    return self:onDefinition()
                elseif hit(self.remove_btn, ges.pos) then
                    return self:onRemoveWord()
                end
            end
        end
        return InputContainer.handleEvent(self, event)
    end

    function CardClass:onTapClose(_arg, ges)
        if self.frame.dimen and ges.pos:notIntersectWith(self.frame.dimen) then
            self:onClose()
            return true
        end
        return false
    end

    -- Swipe left / right: next / previous word, in a loop
    function CardClass:onSwipe(_arg, ges)
        local BD = require("ui/bidi")
        local direction = BD.flipDirectionIfMirroredUILayout(ges.direction)
        local n = #self.state.words
        if n > 1 and (direction == "west" or direction == "east") then
            local step = (direction == "west") and 1 or -1
            local index = (self.index - 1 + step) % n + 1
            UIManager:show(CardClass:new{ state = self.state, index = index })
            UIManager:close(self)
        end
        return true
    end

    function CardClass:onShowList()
        local state, index = self.state, self.index
        UIManager:close(self)
        UIManager:nextTick(function() showList(state, index) end)
        return true
    end

    -- Remove the word from the vocabulary and go to the next card
    function CardClass:onRemoveWord()
        local state, index = self.state, self.index
        if removeFromVocabulary(state.words[index].word) then
            UIManager:close(self)
            pruneRemoved(state)
            if #state.words == 0 then
                info(_("No words left in this book."))
            else
                showCard(state, math.min(index, #state.words))
            end
        else
            info(_("Could not remove the word"))
        end
        return true
    end

    function CardClass:onDefinition()
        local dict = getDictionary()
        if dict then
            dict:onLookupWord(self.state.words[self.index].word)
            self:watchRemoval()
        else
            info(_("Dictionary not available here"))
        end
        return true
    end

    -- While the dictionary panel is over this card, nothing is done; once the card is on top again,
    -- if the word was removed from the vocabulary in the panel, it goes from the card too.
    function CardClass:watchRemoval()
        local state, index = self.state, self.index
        local word = state.words[index].word
        local ticks = 0
        if self._poll then UIManager:unschedule(self._poll) end
        local function poll()
            if self.closed then return end
            ticks = ticks + 1
            if ticks > 300 then return end
            if topWidget() == self and pruneRemoved(state) then
                local still = false
                for _i, e in ipairs(state.words) do
                    if e.word == word then still = true; break end
                end
                if not still then
                    UIManager:close(self)
                    if #state.words == 0 then
                        info(_("No words left in this book."))
                    else
                        showCard(state, math.min(index, #state.words))
                    end
                    return
                end
            end
            UIManager:scheduleIn(1, poll)
        end
        self._poll = poll
        UIManager:scheduleIn(1, poll)
    end

    function CardClass:onShow()
        UIManager:setDirty(self, function() return "ui", self.frame.dimen end)
        return true
    end

    function CardClass:onCloseWidget()
        self.closed = true
        if self._poll then UIManager:unschedule(self._poll); self._poll = nil end
        local dimen = self.frame.dimen
        if dimen then
            UIManager:setDirty(nil, function() return "ui", dimen end)
        end
    end

    function CardClass:onClose()
        UIManager:close(self)
        return true
    end

    return CardClass
end

showCard = function(state, index)
    pruneRemoved(state)
    if #state.words == 0 then
        info(_("No words left in this book."))
        return
    end
    index = math.max(1, math.min(index or 1, #state.words))
    UIManager:show(getCardClass():new{ state = state, index = index })
end

-- opts = { title = <book title>, file = <path> }
function M.show(opts)
    opts = opts or {}
    local words, reason = loadBookWords(opts)
    if not words then
        local msgs = {
            no_db = _("No vocabulary yet: the Vocabulary Builder database does not exist."),
            no_title = _("Could not identify the book."),
            not_found = _("No words looked up in this book yet."),
            db_error = _("Could not read the vocabulary database."),
        }
        info(msgs[reason] or msgs.db_error)
        return
    end
    if #words == 0 then
        info(_("No words looked up in this book yet."))
        return
    end
    showCard({ words = words, glosses = loadGlosses(), book = opts.title, opts = opts }, 1)
end

return M
