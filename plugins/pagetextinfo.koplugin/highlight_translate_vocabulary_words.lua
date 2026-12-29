-- Module loaded from the plugin's main.lua, at the top level (while the plugin loads):
--
--     require("highlight_translate_vocabulary_words")(PageTextInfo)
--
-- Note: no ".lua" in the name, or require looks for highlight_translate_vocabulary_words/lua.lua.
-- The file must be in the plugin folder, next to main.lua.

local Blitbuffer = require("ffi/blitbuffer")
local DataStorage = require("datastorage")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local ffiUtil = require("ffi/util")
local left_container = require("ui/widget/container/leftcontainer")
local Screen = require("device").screen
local Size = require("ui/size")
local TextWidget = require("ui/widget/textwidget")
local JSON = require("json")
local lfs = require("libs/libkoreader-lfs")
local util = require("util")

-- splitToWords2 only exists in my util.lua: with the stock one, splitToWords
local splitToWords2 = util.splitToWords2 or util.splitToWords

-- The plugin instance (set whenever the plugin paints / updates), so code that has no
-- `self` (the dictionary hook, the panel) can refresh the page after the vocabulary changes.
local active_plugin

return function(PageTextInfo)

-- Grammar labels that dictionaries put in front of / between translations.
-- An explicit set is used instead of a length-based pattern so that real short
-- Spanish words ("dar", "ir", "sol", "luz", "pan"...) are never discarded.
local GRAMMAR_LABELS = {
    n = true, v = true, vt = true, vi = true, vr = true, vtr = true, vpr = true,
    adj = true, adv = true, prep = true, conj = true, pron = true, interj = true,
    art = true, loc = true, m = true, f = true,
    nm = true, nf = true, nmf = true, npl = true, nmpl = true, nfpl = true,
}

-- Dictionaries used for the inline glosses and the panel, in order of preference.
-- The user picks them (and their order) in the "Dictionaries" menu; the names are the
-- "bookname" of each dictionary (the same name sdcv uses with -u). They are stored in
-- G_reader_settings. If none is selected, DEFAULT_DICTIONARIES is used.
local SETTING_DICTIONARIES = "translation_preferred_dictionaries"
local DEFAULT_DICTIONARIES = { "Babylon English-Spanish", "WordReference_EN_ES" }

-- Selected dictionaries (list of names), or DEFAULT_DICTIONARIES when there is none
local function getSelectedDictionaries()
    local saved = G_reader_settings:readSetting(SETTING_DICTIONARIES)
    local list = {}
    if type(saved) == "table" then
        for _, name in ipairs(saved) do
            if type(name) == "string" and name ~= "" then list[#list + 1] = name end
        end
    end
    return list
end

local function getDictionaries()
    local list = getSelectedDictionaries()
    return #list > 0 and list or DEFAULT_DICTIONARIES
end

-- An empty list clears the setting (the defaults are used again)
local function saveDictionaries(list)
    G_reader_settings:saveSetting(SETTING_DICTIONARIES, (list and #list > 0) and list or nil)
    G_reader_settings:flush()
end

-- Identifies the dictionaries (and their order) that the cached translations come from
local function dictionariesSignature()
    return table.concat(getDictionaries(), "|")
end

-- Persistent cache of translations (only non-empty ones are stored on disk).
local function translationsFile()
    return DataStorage:getSettingsDir() .. "/vocabulary_translations.json"
end

-- Key of the file that holds the dictionaries the translations were made with. It is not a word.
local SIGNATURE_KEY = "__dictionaries__"

-- Merges the translations saved on disk into self.translations (once per session).
-- If the file was written with other dictionaries it is ignored (a file without the
-- signature, from before it existed, is accepted).
local function loadPersistedTranslations(self)
    if self._translations_loaded then return end
    self._translations_loaded = true
    self.translations = self.translations or {}
    local f = io.open(translationsFile(), "r")
    if not f then return end
    local content = f:read("*a")
    f:close()
    local ok, decoded = pcall(JSON.decode, content)
    if ok and type(decoded) == "table" then
        local stored = decoded[SIGNATURE_KEY]
        if stored ~= nil and stored ~= dictionariesSignature() then return end
        for k, v in pairs(decoded) do
            if k ~= SIGNATURE_KEY and type(k) == "string" and type(v) == "string" and v ~= ""
                and self.translations[k] == nil then
                self.translations[k] = v
            end
        end
    end
end

-- Writes the translations to disk, only if something new was added.
local function savePersistedTranslations(self)
    if not self._translations_dirty then return end
    self._translations_dirty = false
    local out = {}
    for k, v in pairs(self.translations or {}) do
        if type(v) == "string" and v ~= "" then out[k] = v end
    end
    out[SIGNATURE_KEY] = dictionariesSignature()
    local ok, encoded = pcall(JSON.encode, out)
    if not ok or not encoded then return end
    local f = io.open(translationsFile(), "w")
    if f then
        f:write(encoded)
        f:close()
    end
end

-- Cheap "has the DB changed?" stamp. The -wal file is included because with
-- SQLite WAL mode the main file's mtime may not change on writes.
local function dbStamp(path)
    local m = lfs.attributes(path, "modification") or 0
    local w = lfs.attributes(path .. "-wal", "modification") or 0
    return m .. ":" .. w
end

local function tailAfterFirstHyphen(str)
    local pos = str:find("-")
    return pos and str:sub(pos + 1) or str
end

local function nestedTail(str, depth)
    local segment = tailAfterFirstHyphen(str)
    for _ = 2, depth do
        segment = tailAfterFirstHyphen(segment)
    end
    return segment
end

local function findBestHyphenatedMatch(doc, hyphenatedWord)
    local attempts = {
        tailAfterFirstHyphen(hyphenatedWord),       -- level 1
        nestedTail(hyphenatedWord, 2),              -- level 2
        nestedTail(hyphenatedWord, 3),              -- level 3
        nestedTail(hyphenatedWord, 4),              -- level 4
        nestedTail(hyphenatedWord, 5),              -- level 5
        (hyphenatedWord:gsub("%-", "")),            -- without hyphens
    }

    for _, suggestion in ipairs(attempts) do
        local found = doc:findText(suggestion, 1, false, true, -1, false, 1)
        if found then return found end
    end

    return nil
end

local function removeDupes(tab)
    local seen = {}
    local result = {}
    for _, val in ipairs(tab) do
        if not seen[val] then
            seen[val] = true
            table.insert(result, val)
        end
    end
    return result
end

-- Extracts the shortest, cleanest translation from a dictionary definition.
-- Tries each line in order, preferring short lines that look like translations
-- (Spanish accents, semicolons, commas) and discarding headers and long prose.
local function extractDefinition(def)
    if not def or def == "" then return "" end

    -- FIX: turn block-level HTML tags into line breaks BEFORE stripping tags,
    -- otherwise multi-line HTML definitions collapse into a single line.
    for _, pat in ipairs({ "<[bB][rR]%s*/?>", "</[pP]>", "</[lL][iI]>", "</[dD][iI][vV]>" }) do
        def = def:gsub(pat, "\n")
    end

    -- FIX: decode numeric entities (&#233; / &#xE9;) so accents are not lost.
    local function entityToUtf8(cp)
        if not cp or not util.unicodeCodepointToUtf8 then return "" end
        local ok, ch = pcall(util.unicodeCodepointToUtf8, cp)
        return ok and ch or ""
    end
    def = def:gsub("&#[xX](%x+);", function(h) return entityToUtf8(tonumber(h, 16)) end)
    def = def:gsub("&#(%d+);", function(d) return entityToUtf8(tonumber(d)) end)

    -- Strip HTML tags and normalize whitespace
    def = def:gsub("%b<>", ""):gsub("[\r\n]+", "\n"):gsub("&nbsp;", " "):gsub("&[a-z]+;", "")

    local lines = {}
    for line in def:gmatch("[^\n]+") do
        local clean = line:match("^%s*(.-)%s*$")
        if clean and clean ~= "" then
            table.insert(lines, clean)
        end
    end

    local function score(line)
        -- Strip leading numbering and part-of-speech labels: "1. ", "adj. ", "v. "
        -- FIX: only KNOWN labels are stripped (it used to remove any word followed by
        -- a dot), and the duplicated %) in the character class is gone.
        local s = line:gsub("^%d+[%.%)]%s*", "")
        local label = s:match("^(%a+)[%.%)]%s*")
        if label and GRAMMAR_LABELS[label:lower()] then
            s = s:gsub("^%a+[%.%)]%s*", "")
        end
        -- Too short or too long to be a useful inline gloss
        if #s < 2 or #s > 60 then return nil end
        -- Must contain at least one letter
        if not s:match("%a") then return nil end
        return s
    end

    -- First pass: prefer lines with Spanish diacritics, semicolons or commas
    -- (strong signals that this is a translation, not an English-only definition)
    for _, line in ipairs(lines) do
        local s = score(line)
        if s and (s:match("[áéíóúüñÁÉÍÓÚÜÑ]") or s:match("[,;]")) then
            return s
        end
    end

    -- Second pass: accept any short line that looks like a word or phrase
    for _, line in ipairs(lines) do
        local s = score(line)
        if s then return s end
    end

    return lines[#lines] or def
end

-- Truncates a translation to fit comfortably as an inline gloss.
-- Cuts at the first separator (, ; () and trims to max_len characters.
local function formatTranslation(text, max_len)
    if not text or text == "" then return "" end
    max_len = max_len or 50

    -- Split on , or ; and take first 3 alternatives
    local parts = {}
    for part in text:gmatch("[^,;]+") do
        local p = part:match("^%s*(.-)%s*$")
        -- Skip parts that look like grammar labels: "vtr", "adj", etc.
        -- FIX: explicit label set; the old pattern ^%a%a?%a?%.?$ also dropped real
        -- words of 1-3 letters ("dar", "ir", "sol", "luz"...).
        local label = p and p:lower():gsub("%.$", "")
        -- Parts of 1-3 letters (plus an optional dot) are dropped on purpose, as the
        -- original code did: it filters out the many abbreviated labels ("pl", "fam.",
        -- "abr"...) that GRAMMAR_LABELS does not list, at the price of also dropping
        -- very short real words. GRAMMAR_LABELS stays as an extra filter.
        if p and #p > 1 and not GRAMMAR_LABELS[label] and not p:match("^%a%a?%a?%.?$") then
            table.insert(parts, p)
            if #parts >= 3 then break end
        end
    end

    local result = table.concat(parts, " / ")
    if #result > max_len then
        result = result:sub(1, max_len - 1) .. "…"
    end
    return result ~= "" and result or text
end

-- Queries the dictionary for a word and returns a short inline gloss.
-- Tries each result in order until one yields a non-empty translation,
-- so that if WordReference fails Babylon is used as fallback.
-- (the dictionaries come from getDictionaries(), defined at the top of the file)

-- Orders sdcv results by the position of their dictionary in getDictionaries() (the first
-- one is the preferred); the other dictionaries go last. sdcv returns the results in its own
-- order, so the order of the list alone does not decide which dictionary is used.
local function sortByPreferredDictionary(results)
    local rank = {}
    for i, name in ipairs(getDictionaries()) do rank[name] = i end
    local indexed = {}
    for i, r in ipairs(results) do indexed[i] = { r = r, i = i } end
    table.sort(indexed, function(a, b)
        local ra, rb = rank[a.r.dict] or math.huge, rank[b.r.dict] or math.huge
        if ra ~= rb then return ra < rb end
        return a.i < b.i   -- table.sort is not stable: keep the sdcv order inside a rank
    end)
    local sorted = {}
    for i, e in ipairs(indexed) do sorted[i] = e.r end
    return sorted
end

-- Runs sdcv synchronously with a plain io.popen and returns the decoded entries
-- (the same list startSdcv returns, minus its dummy "no result" entry).
-- ReaderDictionary:startSdcv() is not used here because it goes through
-- Trapper:dismissablePopen(), which logs "unwrapped dismissablePopen()" and falls
-- back to a blocking io.popen() anyway when called outside Trapper:wrap().
-- This runs while painting, so it cannot be wrapped (or deferred): going straight
-- to io.popen gives the same blocking behaviour, without the warning.
-- On Android "./sdcv" cannot be run this way: then startSdcv() is used (see below).
-- nil: not known yet; true: the direct call works; false: it does not (use startSdcv)
local direct_sdcv_works = nil
local function sdcvLookup(dictionary, word, dict_names, fuzzy_search)
    local dict_dirs = { dictionary.data_dir }
    local dict_ext = dictionary.data_dir .. "_ext"
    if lfs.attributes(dict_ext, "mode") == "directory" then
        table.insert(dict_dirs, dict_ext)
    end

    local entries = {}
    local sdcv_ran = false   -- true when sdcv answered with JSON (even "[]": no results)
    for _, dict_dir in ipairs(dict_dirs) do
        local args = {
            "./sdcv", "--utf8-input", "--utf8-output", "--json-output",
            "--non-interactive", "--data-dir", dict_dir,
        }
        if not fuzzy_search then
            table.insert(args, "--exact-search")
        end
        if dict_names then
            for _, name in pairs(dict_names) do
                table.insert(args, "-u")
                table.insert(args, name)
            end
        end
        table.insert(args, "--")   -- a word starting with "-" is not an option
        table.insert(args, word)

        if direct_sdcv_works ~= false then
            local cmd = util.shell_escape(args) .. "; echo"   -- the echo guarantees some output
            local pipe = io.popen(cmd, "r")
            if pipe then
                local out = pipe:read("*a")
                pipe:close()
                local line = out and out:match("[^\n]+")
                if line then
                    local ok, decoded = pcall(JSON.decode, line)
                    if ok and type(decoded) == "table" then
                        sdcv_ran = true
                        for _, entry in ipairs(decoded) do
                            table.insert(entries, entry)
                        end
                    end
                end
            end
        end
    end

    if sdcv_ran then
        direct_sdcv_works = true
        return entries
    end

    -- "./sdcv" gave no JSON at all (not even "[]"): it did not run. This happens on
    -- Android, where the binary can't be started this way. KOReader's own launcher
    -- (the one the dictionary window uses, and that works there) is used instead.
    -- After the first failure the direct call is not tried again in this session.
    if direct_sdcv_works == nil then
        require("logger").info("[PTI] ./sdcv did not run, using ReaderDictionary:startSdcv(). cwd:",
            lfs.currentdir and lfs.currentdir())
    end
    direct_sdcv_works = false
    if dictionary.startSdcv then
        local ok, res = pcall(dictionary.startSdcv, dictionary, word, dict_names, fuzzy_search)
        if ok and type(res) == "table" then
            for _, r in ipairs(res) do
                -- drop the dummy "No results." entry
                if r.definition and r.dict and r.dict ~= "" and not r.no_result then
                    table.insert(entries, r)
                end
            end
        else
            require("logger").warn("[PTI] startSdcv failed:", res)
        end
    end
    return entries
end

-- With fuzzy search sdcv may return approximate matches ("have" -> "haven").
-- If any entry matches the word exactly, keep only those; otherwise keep all
-- (same behaviour as before for words that only have fuzzy matches).
local function preferExactEntries(results, key)
    local exact = {}
    for _, r in ipairs(results) do
        if type(r.word) == "string" and r.word:lower() == key then
            table.insert(exact, r)
        end
    end
    return #exact > 0 and exact or results
end

-- FIX: local (it used to leak into the global namespace).
local function getTranslation(self, word)
    -- Translations saved in previous sessions (loaded once).
    loadPersistedTranslations(self)
    self.translations = self.translations or {}

    -- Normalise to lowercase so "Have" and "have" share the same cache entry.
    local key = word:lower()
    if self.translations[key] then
        return self.translations[key]
    end

    local dictionary = self.ui.dictionary
    local results = sdcvLookup(dictionary, key, getDictionaries(), true)

    -- If the preferred dictionaries have no entry for this word, fall back to
    -- whatever dictionaries are installed.
    if #results == 0 then
        results = sdcvLookup(dictionary, key, nil, true)
    end
    results = sortByPreferredDictionary(preferExactEntries(results, key))

    local translation = ""

    for _, result in ipairs(results) do
        if result.definition then
            local candidate = extractDefinition(result.definition)
            if candidate and candidate ~= "" then
                translation = formatTranslation(candidate)
                break
            end
        end
    end

    self.translations[key] = translation
    -- Empty results stay in memory only, so they are retried in a later session
    -- (e.g. after installing a dictionary).
    if translation ~= "" then self._translations_dirty = true end
    return translation
end

-- ─────────────────────────────────────────────────────────────────────────────

local DEBUG_VOCAB = false  -- flip to false to silence
local dbg = require("dbg")
local function dbg_vocab(fmt, ...)
    if DEBUG_VOCAB then
        dbg(string.format("[vocab-paint] " .. fmt, ...))
    end
end


-- Returns the ascender ratio for the given font name.
-- The ascender defines where the baseline sits within the line box.
local function getFontAscenderRatio(font_name)
    if font_name:find(".*UglyQua.*") or font_name:find(".*Literata.*")
        or font_name:find(".*BitterPro.*") or font_name:find(".*ChartereBook.*") then
        return 0.90
    elseif font_name:find(".*Chare.*") then
        return 0.72
    elseif font_name:find(".*Vollkorn.*") or font_name:find(".*Garamond.*")
        or font_name:find(".*APHont.*") or font_name:find(".*Thesis.*") then
        return 0.68
    end
    return 0.80
end

-- Computes the y coordinate of the baseline for a given bounding box and font.
local function getBaseline(box, font_name)
    local ratio    = getFontAscenderRatio(font_name)
    local ascender = box.h * ratio
    local baseline = box.y + ascender
    dbg_vocab("getBaseline: font=%s ratio=%.2f box={x=%s,y=%s,w=%s,h=%s} → baseline=%.1f",
        font_name, ratio, box.x, box.y, box.w, box.h, baseline)
    return baseline
end

-- Paints an underline at the baseline of each non-empty box.
local function paintBaselines(bb, boxes, font_name)
    dbg_vocab("paintBaselines: %d boxes, font=%s", #boxes, font_name)
    for i, box in ipairs(boxes) do
        dbg_vocab("  box[%d]: x=%s y=%s w=%s h=%s", i, box.x, box.y, box.w, box.h)
        if box.h == 0 then
            dbg_vocab("  box[%d]: SKIPPED — h is zero", i)
        else
            local y_baseline = getBaseline(box, font_name)
            dbg_vocab("  box[%d]: painting underline at y=%.1f", i, y_baseline)
            -- FIX: integer y and explicit colour (it used to pass a fractional y and nil)
            bb:paintRect(box.x, math.floor(y_baseline), box.w, Size.line.thick, Blitbuffer.COLOR_BLACK)
        end
    end
end

-- (paintTranslationLabel is currently unused: the chips drawn by paintGloss replaced it)
-- Paints a floating translation label above a bounding box.
-- Horizontally positions the label depending on where the box falls on screen:
--   left quarter  → align label to the left edge of the word
--   right quarter → align label to the right edge of the word
--   centre        → centre label over the word
-- Paints a floating translation label above a bounding box.
-- The label has a light-gray background and slightly dimmed text so it reads
-- as an annotation rather than body text.
-- Horizontal alignment:
--   left quarter  → align to the left edge of the word
--   right quarter → align to the right edge of the word
--   centre        → centre over the word
local function paintTranslationLabel(bb, box, translation, font_face, font_size, bottom_padding)
    if not translation or translation == "" then
        dbg_vocab("paintTranslationLabel: SKIPPED — translation is nil or empty")
        return
    end
    dbg_vocab("paintTranslationLabel: text=%q font_size=%s box={x=%s,y=%s,w=%s,h=%s}",
        translation, font_size, box.x, box.y, box.w, box.h)

    local label = FrameContainer:new{
        left_container:new{
            dimen = Geom:new(),
            TextWidget:new{
                text    = translation,
                face    = font_face,
                fgcolor = Blitbuffer.COLOR_DARK_GRAY,
            },
        },
        background     = Blitbuffer.COLOR_LIGHT_GRAY,
        bordersize     = 0,
        padding        = 1,
        padding_bottom = bottom_padding,
    }

    local label_w  = label[1][1]:getSize().w
    local screen_w = Screen:getWidth()
    local label_x

    if box.x < screen_w / 4 then
        label_x = box.x
        dbg_vocab("  label alignment: LEFT edge (box.x=%s < screen_w/4=%s)", box.x, screen_w/4)
    elseif box.x > screen_w - screen_w / 4 then
        label_x = box.x + box.w - label_w
        dbg_vocab("  label alignment: RIGHT edge (box.x=%s > %s)", box.x, screen_w - screen_w/4)
    else
        label_x = box.x + box.w / 2 - label_w / 2
        dbg_vocab("  label alignment: CENTRE")
    end

    local label_y = box.y + font_size / 2
    dbg_vocab("  label_w=%s label_x=%s label_y=%s screen_w=%s", label_w, label_x, label_y, screen_w)
    label:paintTo(bb, label_x, label_y)
end

-- ─────────────────────────────────────────────────────────────────────────────

-- (wordVariants is no longer used by updateWordsVocabulary, which now indexes the
-- lowercase form only; it is kept in case it is needed again)
-- Returns the capitalisation variants to search for a given vocabulary word.
-- "have" → { "have", "Have", "HAVE" }
-- Duplicates are removed (e.g. "I" would not produce "i" and "I" twice).
local function wordVariants(word)
    local lower      = word:lower()
    local capitalized = lower:gsub("^%l", string.upper)
    local upper      = word:upper()
    local seen, variants = {}, {}
    for _, v in ipairs({ lower, capitalized, upper }) do
        if not seen[v] then
            seen[v] = true
            table.insert(variants, v)
        end
    end
    dbg_vocab("wordVariants(%q) → %s", word, table.concat(variants, ", "))
    return variants
end

-- ─────────────────────────────────────────────────────────────────────────────

-- Splits an xpointer into its node path and its character offset
-- ("/body/DocFragment[3]/body/p[5]/text().12" -> "/body/DocFragment[3]/body/p[5]/text()", 12).
local function xpointerParts(xp)
    local path, offset = tostring(xp):match("^(.*)%.(%d+)$")
    return path, tonumber(offset)
end

-- True when the xpointer `xp` lies inside one of the search results in `words`.
-- Used so that the tail search of the first word never marks twice a word that the
-- normal search already found.
local function insideAnyMatch(words, xp)
    local path, offset = xpointerParts(xp)
    if not path then return false end
    for _, w in ipairs(words or {}) do
        local p1, o1 = xpointerParts(w.start)
        local p2, o2 = xpointerParts(w["end"])
        if p1 == path and p2 == path and o1 and o2 and offset >= o1 and offset <= o2 then
            return true
        end
    end
    return false
end

-- True when the search result `hit` lies on the first line of the page (or above it).
-- The tail of a word split from the previous page is always there, so a tail search hit
-- further down is a different word that just contains the fragment ("ing" in "going").
-- If the position cannot be known the hit is kept, as it was before this check.
local function isOnFirstLine(self, hit)
    local ok1, pos = pcall(self.document.getPosFromXPointer, self.document, hit.start)
    local ok2, boxes = pcall(self.document.getScreenBoxesFromPositions, self.document,
        hit.start, hit["end"], true)
    if not (ok1 and ok2 and pos and boxes and boxes[1] and boxes[1].h) then return true end
    local line_h = boxes[1].h
    local on_first_line = pos - self.document:getCurrentPos() < line_h * 0.75
    dbg_vocab("tail hit at pos=%s top=%s line_h=%s -> first line: %s",
        tostring(pos), tostring(self.document:getCurrentPos()), tostring(line_h), tostring(on_first_line))
    return on_first_line
end

-- True when the first word of the page lies completely on this page, i.e. the first
-- normal search result starts where the page text starts (or on its first line).
-- When it does not, the first word is the tail of a word split from the previous
-- page and the tail search is needed, even if the word is repeated further down.
local function firstWordIsWhole(self, words, res)
    if not (words and words[1] and res and res.pos0) then return false end
    if words[1].start == res.pos0 then return true end
    local ok1, y_word = pcall(self.document.getPosFromXPointer, self.document, words[1].start)
    local ok2, y_top  = pcall(self.document.getPosFromXPointer, self.document, res.pos0)
    return ok1 and ok2 and y_word <= y_top
end

function PageTextInfo:updateWordsVocabulary()
    active_plugin = self
    if not ffiUtil.realpath(DataStorage:getSettingsDir() .. "/vocabulary_builder.sqlite3") then return end
    local db_location = DataStorage:getSettingsDir() .. "/vocabulary_builder.sqlite3"
    self.words = {}

    -- FIX: the DB is only re-read when it changed (it used to be opened and fully
    -- read on every page update). Errors are contained with pcall and the
    -- connection is always closed.
    local stamp = dbStamp(db_location)
    if not self.all_words or self._vocab_stamp ~= stamp then
        local all_words = {}
        local ok_open, conn = pcall(function()
            return require("lua-ljsqlite3/init").open(db_location)
        end)
        if ok_open and conn then
            local ok_read = pcall(function()
                local stmt = conn:prepare("SELECT DISTINCT LOWER(word) FROM vocabulary")
                while true do
                    local row = {}
                    if not stmt:step(row) then break end
                    local word = row[1]
                    if word and not word:find("%s+") then
                        -- Index the lowercase form only: page words are lowercased before
                        -- the lookup, so any capitalisation ("Have" at the start of a
                        -- sentence, "HAVE", "McDonald"...) matches the entry "have".
                        -- The typographic apostrophe is normalised to a plain one.
                        local key = word:gsub("’", "'")
                        all_words[key] = word  -- value = canonical DB form
                    end
                end
                if stmt.close then stmt:close() end
            end)
            conn:close()
            if ok_read then
                self.all_words = all_words
                self._vocab_stamp = stamp
            end
        end
    end

    if not self.all_words then return end

    local res = self.document._document:getTextFromPositions(0, 0, Screen:getWidth(), Screen:getHeight(), false)
    if not (res and res.text) then return end

    local words_page = removeDupes(splitToWords2(res.text))
    if not words_page then return end

    -- Track which canonical words have already been searched on this page.
    -- Without this, "have", "Have" and "HAVE" would each trigger a separate
    -- findText() call and produce duplicate entries in self.words.
    local seen_canonical = {}

    for i = 1, #words_page do
        local word_page = words_page[i]
        -- E-book text may contain Unicode whitespace (e.g. non-breaking space U+00A0,
        -- zero-width space U+200B) that the DB never stores. Strip them so the
        -- lookup against all_words succeeds.
        word_page = word_page:gsub("\xC2\xA0", ""):gsub("\xE2\x80\x8B", "")
        -- Lowercase and normalise the typographic apostrophe, as the keys of all_words are.
        word_page = word_page:lower():gsub("’", "'")
        local canonical = self.all_words[word_page]

        if canonical and not seen_canonical[canonical] then
            seen_canonical[canonical] = true

            local words      = nil
            local hyphenated = false

            -- case_insensitive = true: finds "have", "Have" and "HAVE" in one call.
            -- FIX: this normal search now also runs for the FIRST word of the page;
            -- before, that word got a single result and every other occurrence of it
            -- on the page was missed (seen_canonical blocked any further search).
            words = self.document:findText(canonical, 1, false, true, -1, false, 30)

            -- The DB stores a plain apostrophe, but the book may use the typographic one.
            if not (words and #words > 0) and canonical:find("'", 1, true) then
                words = self.document:findText((canonical:gsub("'", "’")), 1, false, true, -1, false, 30)
            end

            if i == 1 then
                dbg_vocab("first word %q: pos0=%s first_hit=%s", canonical, tostring(res.pos0),
                    tostring(words and words[1] and words[1].start))
            end

            -- FIX: the tail search only runs when the first word is NOT whole on this page
            -- (it is the tail of a word split from the previous page). Running it for a
            -- whole word hit the same word twice, or a stray fragment ("ing") elsewhere.
            -- It also runs when the word is repeated further down the page: the normal
            -- search finds those copies but not the fragment cut at the top of the page.
            if i == 1 and not firstWordIsWhole(self, words, res) then
                -- First word on the page may be hyphenated; handle separately and
                -- append those hits (each one flagged individually) to the list.
                local cre = require("libs/libkoreader-cre")
                local hyphenation = cre.getHyphenationForWord(canonical)
                if hyphenation:find("-") then
                    local hyph_words = findBestHyphenatedMatch(self.document, hyphenation)
                    if hyph_words then
                        words = words or {}
                        for _, hw in ipairs(hyph_words) do
                            -- skip a hit inside a word the normal search already found,
                            -- and a hit that is not on the first line of the page
                            if not insideAnyMatch(words, hw.start) and isOnFirstLine(self, hw) then
                                hw.hyphenated = true
                                table.insert(words, hw)
                            end
                        end
                    end
                end
            end

            if words then
                for j = 1, #words do
                    local wordi = words[j]
                    -- Store the canonical form; drawXPointerVocabulary compares
                    -- with :upper() so capitalisation differences are handled there.
                    wordi.text = canonical
                    if hyphenated then
                        wordi.hyphenated = true
                    end
                    local page = self.document:getPageFromXPointer(wordi.start)
                    if not self.words[page] then self.words[page] = {} end
                    table.insert(self.words[page], wordi)
                    local page2 = self.document:getPageFromXPointer(wordi["end"])
                    if page2 ~= page then
                        if not self.words[page2] then self.words[page2] = {} end
                        table.insert(self.words[page2], wordi)
                    end
                end
            end
        end
    end

    self.ui.document:clearSelection()
end

-- ─────────────────────────────────────────────────────────────────────────────

-- Underline style (adjust here)
-- (VOCAB_UNDERLINE_COLOR and VOCAB_UNDERLINE_THICK are currently unused)
local VOCAB_UNDERLINE_COLOR = Blitbuffer.COLOR_DARK_GRAY -- needs: local Blitbuffer = require("ffi/blitbuffer") (already required at the top)
local VOCAB_UNDERLINE_THICK = Size.line.medium
-- (VOCAB_MIN_TRANSLATION_SIZE is declared again below with the other style constants)
-- local VOCAB_MIN_TRANSLATION_SIZE = 7

-- Keeps only the last word of the text returned by the engine, normalising the typographic apostrophe.
local function lastWord(text)
    text = (text:gsub("’", "'"):gsub("%s+$", ""))
    return text:match("[A-Za-zÁÉÍÓÚÜÑáéíóúüñ']+$") or text
end



-- ─────────────────────────────────────────────────────────────────────────────
-- Notes
-- Marks, with a small icon, the words that have a note in the annotations of the book.
-- This code lives here, after the vocabulary helpers (firstWordIsWhole, isOnFirstLine,
-- insideAnyMatch, lastWord), because it reuses them.

-- Normalises a word so that it can be compared: lowercase, plain apostrophe and without
-- the invisible characters (non-breaking space, zero-width space) that e-book text may have.
local function normalizeNoteWord(text)
    text = tostring(text or ""):gsub("\xC2\xA0", ""):gsub("\xE2\x80\x8B", "")
    return (text:lower():gsub("’", "'"))
end

-- Shallow copy of a search result, so each annotation can carry its own note.
local function copyHit(hit)
    local copy = {}
    for k, v in pairs(hit) do copy[k] = v end
    return copy
end

-- Finds the occurrences of the annotated word `text` (up to 60, from the current page on).
-- `is_first_word`: the word is the first one of the page, so it may be the tail of a word
-- split from the previous page. Same strategy as updateWordsVocabulary: a normal search,
-- plus a search of the tail only when the first word is not whole on this page.
local function findNoteHits(self, text, res, is_first_word)
    local hits = self.document:findText(text, 1, false, true, -1, false, 60)

    -- The annotation may use the typographic apostrophe and the book the plain one, or vice versa.
    if not (hits and #hits > 0) then
        local alt
        if text:find("'", 1, true) then
            alt = text:gsub("'", "’")
        elseif text:find("’", 1, true) then
            alt = text:gsub("’", "'")
        end
        if alt then
            hits = self.document:findText(alt, 1, false, true, -1, false, 60)
        end
    end

    if is_first_word and not firstWordIsWhole(self, hits, res) then
        local cre = require("libs/libkoreader-cre")
        local hyphenation = cre.getHyphenationForWord(text)
        if hyphenation:find("-") then
            local tail_hits = findBestHyphenatedMatch(self.document, hyphenation)
            if tail_hits then
                hits = hits or {}
                for _, hit in ipairs(tail_hits) do
                    -- skip a hit inside a word the normal search already found,
                    -- and a hit that is not on the first line of the page
                    if not insideAnyMatch(hits, hit.start) and isOnFirstLine(self, hit) then
                        hit.hyphenated = true
                        table.insert(hits, hit)
                    end
                end
            end
        end
    end
    return hits
end

-- Builds self.pages_notes (page -> list of occurrences, each one with its `note`) and
-- self.notes (the annotations that were found on the page).
function PageTextInfo:updateNotes()
    self._notes_page = self.ui.view.state.page   -- page it was built for (see getNotesCache)
    self.pages_notes = {}
    self.notes = {}
    local annotations = self.ui.annotation.annotations
    local res = self.document._document:getTextFromPositions(0, 0, Screen:getWidth(), Screen:getHeight(), false)
    if res and res.text and annotations then
        local t = splitToWords2(res.text)
        -- Words of the page (normalised): annotations of other words are skipped
        local words_page = {}
        for i = 1, #t do
            words_page[normalizeNoteWord(t[i])] = true
        end
        local first_key = t[1] and normalizeNoteWord(t[1])
        -- Search results by word: annotations of the same word share one search
        local hits_cache = {}

        for _, item in ipairs(annotations) do
            -- Only notes on a single word are marked. This is checked first, so highlights
            -- without a note (most of the annotations) never trigger a search.
            if item.note and item.text and not item.text:find("%s") then
                local key = normalizeNoteWord(item.text)
                if key ~= "" and words_page[key] then
                    local hits = hits_cache[key]
                    if hits == nil then
                        hits = findNoteHits(self, item.text, res, key == first_key) or false
                        hits_cache[key] = hits
                    end
                    if hits then
                        table.insert(self.notes, item)
                        for _, hit in ipairs(hits) do
                            -- own copy per annotation: the hits are shared between them
                            local word = copyHit(hit)
                            word.note = item.note
                            word.text = item.text
                            local page = self.document:getPageFromXPointer(word.start)
                            if not self.pages_notes[page] then
                                self.pages_notes[page] = {}
                            end
                            table.insert(self.pages_notes[page], word)
                            -- a word split over two pages belongs to both of them
                            local page2 = self.document:getPageFromXPointer(word["end"])
                            if page2 ~= page then
                                if not self.pages_notes[page2] then
                                    self.pages_notes[page2] = {}
                                end
                                table.insert(self.pages_notes[page2], word)
                            end
                        end
                    end
                end
            end
        end
    end
    self.ui.document:clearSelection()
end

-- Paints the note icon on the words of the current page that have a note.
-- The geometry is cached (it is only recomputed when the page, position, font or layout
-- change), so a repaint of the same page only paints.
-- Style of the note indicator: "bubble" (speech bubble with three dots), "page" (page with
-- a folded corner and lines) or "dot" (small filled dot).
local NOTE_MARK_STYLE = "page"
local NOTE_MARK_RADIUS = 3   -- only for "dot": radius (scaled to the screen)

-- Icon chosen in the menu (Highlight > Note mark icon of main.lua): any character, stored in
-- G_reader_settings "highlight_note_mark_text" (nil or "@stock" = the NOTE_MARK_STYLE drawing)
-- and "highlight_note_mark_size". The widget is kept while the choice does not change.
local custom_mark_widget, custom_mark_key
local function customNoteMark()
    local text = G_reader_settings:readSetting("highlight_note_mark_text")
    if type(text) ~= "string" or text == "" or text == "@stock" then return nil end
    local size = tonumber(G_reader_settings:readSetting("highlight_note_mark_size")) or 14
    local key = text .. "\0" .. size
    if custom_mark_key ~= key then
        if custom_mark_widget then pcall(custom_mark_widget.free, custom_mark_widget) end
        local ok, widget = pcall(TextWidget.new, TextWidget, {
            text = text,
            face = Font:getFace("cfont", size),   -- the symbol fallback fonts give the icons
            fgcolor = Blitbuffer.COLOR_BLACK,
            padding = 0,
        })
        custom_mark_widget = ok and widget or nil
        custom_mark_key = key
    end
    return custom_mark_widget
end

local function paintNoteMark(bb, box)
    local sc = Screen.scaleBySize
    local black, white = Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_WHITE
    local W = Screen:getWidth()
    local mark = customNoteMark()
    if mark then
        -- same place as the "page" icon: top right corner of the word
        local size = mark:getSize()
        local w, h = size.w, size.h
        local x = math.min(box.x + box.w - math.floor(w * 0.5), W - w - 1)
        local y = math.max(0, box.y - math.floor(h * 0.6))
        -- no background: only the icon is drawn, the text under it stays visible
        mark:paintTo(bb, x, y)
        return
    end
    if NOTE_MARK_STYLE == "bubble" then
        local w, h = sc(Screen, 13), sc(Screen, 9)
        local x = math.min(box.x + box.w - math.floor(w * 0.6), W - w - 1)
        local y = box.y - math.floor(h * 0.55)
        -- white halo, so it reads over the text of the line above
        bb:paintRoundedRect(x - 1, y - 1, w + 2, h + 2, white, sc(Screen, 3))
        bb:paintRoundedRect(x, y, w, h, black, sc(Screen, 3))
        -- tail: three rows that get narrower
        local tx = x + sc(Screen, 2)
        for i = 0, 2 do
            bb:paintRect(tx, y + h + i - 1, math.max(1, sc(Screen, 4) - i * 2), 1, black)
        end
        -- the three dots
        local d = math.max(1, sc(Screen, 1))
        local gap = math.floor((w - 3 * d) / 4)
        for i = 0, 2 do
            bb:paintRect(x + gap + i * (d + gap), y + math.floor((h - d) / 2), d, d, white)
        end
    elseif NOTE_MARK_STYLE == "page" then
        local w, h = sc(Screen, 9), sc(Screen, 12)
        local x = math.min(box.x + box.w - math.floor(w * 0.5), W - w - 1)
        local y = box.y - math.floor(h * 0.6)
        local fold = sc(Screen, 3)
        local bw = math.max(1, Size.border.thin)
        bb:paintRect(x - 1, y - 1, w + 2, h + 2, white)            -- halo
        bb:paintRect(x, y, w, h, black)                             -- outline
        bb:paintRect(x + bw, y + bw, w - 2 * bw, h - 2 * bw, white) -- paper
        -- folded corner (top right): black triangle made of rows
        for i = 0, fold - 1 do
            bb:paintRect(x + w - fold + i, y, fold - i, i + 1, black)
        end
        -- text lines
        for i = 0, 2 do
            local ly = y + fold + sc(Screen, 2) * i + bw
            if ly < y + h - bw - 1 then
                bb:paintRect(x + sc(Screen, 2), ly, w - sc(Screen, 4), 1, black)
            end
        end
    else -- "dot"
        local r = sc(Screen, NOTE_MARK_RADIUS)
        local cx = math.min(box.x + box.w, W - r - 1)
        local cy = box.y + r
        bb:paintCircle(cx, cy, r + Size.border.thin, white)
        bb:paintCircle(cx, cy, r, black)
    end
end

-- Signature of the notes that are marked (the words of the annotations with a note). When it
-- changes (a note was added or deleted) the marks are rebuilt, so a deleted note loses its mark.
local function notesSignature(self)
    local parts = {}
    for _, item in ipairs(self.ui.annotation and self.ui.annotation.annotations or {}) do
        if item.note and item.text and not item.text:find("%s") then
            parts[#parts + 1] = normalizeNoteWord(item.text)
        end
    end
    return #parts .. ":" .. table.concat(parts, "|")
end

-- The marked notes of the current page ({ key, entries = { boxes, text }, page, ... }), or nil
-- when the page has none. The geometry is cached. It builds the notes by itself when nobody
-- did it for this page (taps work in any mode, not only when the notes are painted).
function PageTextInfo:getNotesCache()
    if not self.pages_notes or self._notes_page ~= self.ui.view.state.page then
        self:updateNotes()
    end
    -- A note was added or deleted since the marks were built: build them again
    if self.pages_notes then
        local sig = notesSignature(self)
        if self._notes_signature ~= nil and self._notes_signature ~= sig then
            self._notes_draw_cache = nil
            self:updateNotes()
        end
        self._notes_signature = sig
    end

    local page_notes = self.pages_notes and self.pages_notes[self.ui.view.state.page]
    if not page_notes then
        self._notes_draw_cache = nil   -- no notes on this page: a tap must not use the previous one
        return nil
    end

    local cur_view_top = self.document:getCurrentPos()
    local key = table.concat({
        self.ui.view.state.page, cur_view_top, self.ui.document:getFontFace(),
        self.ui.document.configurable.font_size,
        self.document:getPageCount(),
        Screen:getWidth(), Screen:getHeight(),
        tostring(self.ui.document.configurable.line_spacing),
        tostring(self.document._global_call_cache),
    }, ":")

    -- (not the same cache as the vocabulary: that one is self._draw_cache)
    local cache = self._notes_draw_cache
    if not cache or cache.key ~= key or cache.pages_notes ~= self.pages_notes then
        local entries = {}
        local seen = {}
        for _, item in ipairs(page_notes) do
            -- the same word can come from several annotations: it is only marked once
            local id = tostring(item.start) .. "|" .. tostring(item["end"])
            if not seen[id] then
                seen[id] = true
                -- Cheap check first: skip words above the viewport.
                -- getScreenBoxesFromPositions() is expensive.
                local end_pos = self.document:getPosFromXPointer(item["end"])
                if end_pos >= cur_view_top then
                    local boxes = self.document:getScreenBoxesFromPositions(item.start, item["end"], true) -- get_segments=true
                    if boxes and boxes[1] then
                        -- Sample from the center of the first box so we don't land on a neighbor word
                        local mid_x = boxes[1].x + math.floor(boxes[1].w / 2)
                        local mid_y = boxes[1].y + math.floor(boxes[1].h / 2)
                        local word = self.ui.document._document:getTextFromPositions(
                            mid_x, mid_y, mid_x, mid_y, false, false)
                        if word and word.text
                            and normalizeNoteWord(lastWord(word.text)) == normalizeNoteWord(item.text) then
                            -- Text matches: recompute precise boxes for the word
                            local precise
                            if item.hyphenated then
                                precise = self.document:getScreenBoxesFromPositions(word.pos0, word.pos1, true)
                            else
                                precise = self.document:getScreenBoxesFromPositions(item.start, word.pos1, true)
                            end
                            if precise then
                                entries[#entries + 1] = { boxes = precise, text = item.text }
                            end
                        end
                    end
                end
            end
        end
        cache = { key = key, entries = entries, pages_notes = self.pages_notes,
                  page = self.ui.view.state.page }
        self._notes_draw_cache = cache
    end
    return cache
end

function PageTextInfo:drawXPointerSavedHighlightNotes(bb, x, y)
    local cache = self:getNotesCache()
    if not cache then return end

    self:registerNoteDoubleTap()
    -- The single taps on the notes go through the tap zone of the vocabulary (see onTapVocabularyWord)
    self:registerWordTap()

    -- Note indicator at the top right corner of the word (the last box of it, when the word
    -- is split over two lines). It is drawn with the blitbuffer, so it does not depend on
    -- any font. Style: NOTE_MARK_STYLE.
    for _, entry in ipairs(cache.entries) do
        local last_box
        for _, box in ipairs(entry.boxes) do
            if box.h ~= 0 then last_box = box end
        end
        local panel = self._panel_rect
            and self.settings:isTrue("highlight_all_words_vocabulary_builder_and_notes") and self._panel_rect
        if last_box and not (panel and last_box.y + last_box.h > panel.y and last_box.y < panel.y + panel.h) then
            paintNoteMark(bb, last_box)
        end
    end
end

-- The note (entry of the cache) under a tap, or nil. Only in the vocabulary mode.
local function noteAt(self, ges)
    if not (ges and ges.pos) then return nil end
    -- Only in the vocabulary mode ("Highlight all words vocabulary builder and notes")
    if not self.settings:isTrue("highlight_all_words_vocabulary_builder_and_notes") then return nil end
    local cache = self:getNotesCache()
    if not cache then return nil end
    local pad = Screen:scaleBySize(4)   -- a little margin: the words are small
    for _, entry in ipairs(cache.entries) do
        -- the boxes of the word (several when it is split over two lines)
        for _, box in ipairs(entry.boxes) do
            if box.h ~= 0
                and ges.pos.x >= box.x - pad and ges.pos.x <= box.x + box.w + pad
                and ges.pos.y >= box.y - pad and ges.pos.y <= box.y + box.h + pad then
                return entry
            end
        end
    end
    return nil
end

-- Single tap on a note: PageTextInfo:showNote() of main.lua shows it
local function showNoteOf(self, entry)
    local logger = require("logger")
    logger.dbg("[PTI] tap on the note of", entry.text)
    if not self.showNote then
        logger.warn("[PTI] PageTextInfo:showNote() does not exist")
        return
    end
    local ok, err = pcall(self.showNote, self, entry.text)
    if not ok then logger.warn("[PTI] showNote failed:", err) end
end

-- Double tap on a note: the standard note editor of the reader
local function editNoteOf(self, entry)
    local logger = require("logger")
    logger.dbg("[PTI] double tap on the note of", entry.text)
    local annotations = self.ui.annotation and self.ui.annotation.annotations
    for i, item in ipairs(annotations or {}) do
        if item.note and item.text and item.text:upper() == entry.text:upper() then
            local ok, err = pcall(self.ui.highlight.editNote, self.ui.highlight, i)
            if not ok then logger.warn("[PTI] editNote failed:", err) end
            return
        end
    end
    logger.warn("[PTI] no annotation with a note for", entry.text)
end

-- The single tap waits a short time to know whether it is the first of a double tap
local NOTE_DOUBLE_TAP_SECONDS = 0.4

local function cancelPendingNoteTap(self)
    if self._pending_note_tap then
        require("ui/uimanager"):unschedule(self._pending_note_tap)
        self._pending_note_tap = nil
    end
end

-- Double tap on a note when KOReader sends it as a double tap gesture
function PageTextInfo:onDoubleTapNote(ges)
    local entry = noteAt(self, ges)
    if not entry then return false end
    cancelPendingNoteTap(self)
    self._last_note_tap = nil
    editNoteOf(self, entry)
    return true
end

-- Taps on a note, called from onTapVocabularyWord. The tap is always taken here, so the
-- standard behaviour of the reader (which opens the editor) does not run. A first tap
-- schedules showNote; a second one on the same note before it runs cancels it and edits
-- the note. This works with KOReader's double tap on or off.
function PageTextInfo:onTapNote(ges)
    local entry = noteAt(self, ges)
    if not entry then
        self._last_note_tap = nil
        return false
    end
    local last = self._last_note_tap
    if last and last.text == entry.text and self._pending_note_tap then
        cancelPendingNoteTap(self)
        self._last_note_tap = nil
        editNoteOf(self, entry)
        return true
    end
    cancelPendingNoteTap(self)
    self._last_note_tap = { text = entry.text }
    self._pending_note_tap = function()
        self._pending_note_tap = nil
        self._last_note_tap = nil
        showNoteOf(self, entry)
    end
    require("ui/uimanager"):scheduleIn(NOTE_DOUBLE_TAP_SECONDS, self._pending_note_tap)
    return true
end

-- Registers the double tap zone once per reader. It is done on the first paint of a page
-- with notes, when self.ui is surely ready.
function PageTextInfo:registerNoteDoubleTap()
    if self._note_double_tap_registered then return end
    local function register(overrides)
        self.ui:registerTouchZones({
            {
                id = "pagetextinfo_note_double_tap",
                ges = "double_tap",
                screen_zone = { ratio_x = 0, ratio_y = 0, ratio_w = 1, ratio_h = 1 },
                overrides = overrides,
                handler = function(ges) return self:onDoubleTapNote(ges) end,
            },
        })
    end
    -- Before the double tap zones of the gestures of KOReader. If one of those ids is not
    -- known the registration may fail: then it is tried again without them.
    local ok = pcall(register, {
        "double_tap_left_side", "double_tap_right_side",
        "double_tap_top_left_corner", "double_tap_top_right_corner",
        "double_tap_left_bottom_corner", "double_tap_right_bottom_corner",
    })
    if not ok then
        ok = pcall(register, nil)
    end
    -- Only a registration that worked is final; otherwise it is tried again on the next paint
    self._note_double_tap_registered = ok
end

-- ─────────────────────────────────────────────────────────────────────────────

local RenderText = require("ui/rendertext")
-- (Blitbuffer is already required at the top of the file)
-- local Blitbuffer = require("ffi/blitbuffer")

-- Style constants
local VOCAB_MIN_TRANSLATION_SIZE = 7   -- minimum font size for the gloss
local GLOSS_MAX_CHARS = 14             -- max visible characters before truncating with "…"
local GLOSS_SCALE = 0.70   -- gloss size relative to the book text (lower = smaller)
local GLOSS_INVERTED  = false          -- true = black background, white text
local GLOSS_PAD_X     = Screen:scaleBySize(3)  -- horizontal padding inside the chip
local GLOSS_PAD_Y     = Screen:scaleBySize(1)  -- vertical padding inside the chip

-- (lastWord is already defined above; this second definition was identical)
-- Keep only the last word of the text returned by the engine.
-- Also normalizes the typographic apostrophe to a plain one.
-- local function lastWord(text)
--     text = (text:gsub("’", "'"):gsub("%s+$", ""))
--     return text:match("[A-Za-zÁÉÍÓÚÜÑáéíóúüñ']+$") or text
-- end

-- (getGlossFace is defined below, after the helpers that find the font of the book)

-- Keep only the first meaning of a translation and truncate it with "…".
-- Uses utf8.len so accented characters are never cut in half.
local function shortGloss(text)
    text = text:gsub("%s+", " ")                -- collapse whitespace
    text = text:match("^[^;,/\n]+") or text     -- first meaning only
    text = text:gsub("^%s+", ""):gsub("%s+$", "")  -- trim
    if utf8 and utf8.len(text) and utf8.len(text) > GLOSS_MAX_CHARS then
        local cut = utf8.offset(text, GLOSS_MAX_CHARS + 1)
        if cut then text = text:sub(1, cut - 1) .. "…" end
    elseif #text > GLOSS_MAX_CHARS then
        text = text:sub(1, GLOSS_MAX_CHARS) .. "…"
    end
    return text
end

-- Dotted underline: black, thick, longer dashes so it is visible on e-ink.
local VOCAB_UNDERLINE_DOTTED = true  -- true = dotted underline, false = solid line

local function paintDotted(bb, x, y, w, thick)
    -- Solid underline (same look as the fallback underline for hyphenated words)
    if not VOCAB_UNDERLINE_DOTTED then
        bb:paintRect(x, y, w, thick, Blitbuffer.COLOR_BLACK)
        return
    end
    local dash = Screen:scaleBySize(5)
    local gap  = Screen:scaleBySize(2)
    local x1 = x + w
    while x < x1 do
        bb:paintRect(x, y, math.min(dash, x1 - x), thick, Blitbuffer.COLOR_BLACK)
        x = x + dash + gap
    end
end

-- Paint a gloss as a "chip" (background + optional border) above the word.
-- It is always centered on the word (clamped to the screen).
-- Overlaps with neighbouring glosses are tolerated.
-- `layout` is an optional table used to memoize the text measurements, so the
-- text is not measured again on every paint of the same page.
-- `faux_bold`: draw the text with simulated bold (the face is not a real bold).
local function paintGloss(bb, box, gloss, face, layout, faux_bold)
    layout = layout or {}
    -- Measure the text and the font height/ascender
    if not layout.text_w then
        local size = RenderText:sizeUtf8Text(0, Screen:getWidth(), face, gloss, true, faux_bold)
        layout.text_w = size.x
        local h, a = face.ftsize:getHeightAndAscender()
        layout.height, layout.ascender = math.ceil(h), math.ceil(a)
    end
    local text_w = layout.text_w
    local height, ascender = layout.height, layout.ascender

    local chip_w = text_w + 2 * GLOSS_PAD_X
    local chip_h = height + 2 * GLOSS_PAD_Y
    local margin = Screen:scaleBySize(2)

    -- Center the chip directly above the word
    local x = box.x + math.floor((box.w - chip_w) / 2)
    x = math.max(margin, math.min(x, Screen:getWidth() - chip_w - margin))

    -- Place the chip just above the word; skip if it would go off the top
    local y = box.y - chip_h + Screen:scaleBySize(3)
    if y < 0 then return end

    local bg = GLOSS_INVERTED and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_WHITE
    local fg = GLOSS_INVERTED and Blitbuffer.COLOR_WHITE or Blitbuffer.COLOR_BLACK

    -- Background and border (border only in the non-inverted style)
    bb:paintRect(x, y, chip_w, chip_h, bg)
    if not GLOSS_INVERTED then
        bb:paintBorder(x, y, chip_w, chip_h, Size.border.thin, Blitbuffer.COLOR_BLACK, Size.radius.default)
    end

    -- Text, vertically aligned using the font ascender
    RenderText:renderUtf8Text(bb, x + GLOSS_PAD_X, y + GLOSS_PAD_Y + ascender,
        face, gloss, true, faux_bold, fg)
end

-- ─────────────────────────────────────────────────────────────────────────────

-- "Interlinear" style, the alternative to the dotted underline + chip (setting "vocabulary_style"):
-- a thin bracket under the word and the translation in italics between the lines, without box.
-- The layout of the book is not changed: the translation is fitted between its lines.
local SETTING_VOCAB_STYLE = "vocabulary_style"   -- nil / "chip" or "interlinear"
local INTERLINEAR_SCALE = 0.50                   -- gloss size relative to a line at 100%
local INTERLINEAR_SHIFT = 0                      -- moves the gloss down (> 0) or up (< 0), in pixels
local INTERLINEAR_TICK  = Screen:scaleBySize(4)  -- height of the two ends of the bracket
local INTERLINEAR_LINE  = Screen:scaleBySize(1)  -- thickness of the bracket
local INTERLINEAR_HALO  = Screen:scaleBySize(1)  -- white outline around the letters

-- └──────┘ under the word; `y` is the horizontal line
local function paintBracket(bb, x, y, w)
    local t, tick = INTERLINEAR_LINE, INTERLINEAR_TICK
    bb:paintRect(x, y, w, t, Blitbuffer.COLOR_BLACK)
    bb:paintRect(x, y - tick, t, tick, Blitbuffer.COLOR_BLACK)
    bb:paintRect(x + w - t, y - tick, t, tick, Blitbuffer.COLOR_BLACK)
end

-- crengine's word box is the whole line box, with half of the extra spacing above the text
-- and half below. Returns the height of the text at 100% and the extra spacing.
local function lineMetrics(box_h, spacing)
    local natural = box_h * 100 / math.max(100, spacing or 100)
    return natural, box_h - natural
end

-- Gloss size in pixels (a little smaller when the lines are very tight)
local function interlinearPixelSize(box_h, spacing)
    local natural, lead = lineMetrics(box_h, spacing)
    return math.min(natural * INTERLINEAR_SCALE, natural * 0.44 + lead * 0.5)
end

-- Translation centered in the gap above the word
local function paintInterlinear(bb, box, gloss, face, layout, spacing)
    if not layout.text_w then
        layout.text_w = RenderText:sizeUtf8Text(0, Screen:getWidth(), face, gloss, true, false).x
        local h, a = face.ftsize:getHeightAndAscender()
        layout.height, layout.ascender = math.ceil(h), math.ceil(a)
    end
    local r = INTERLINEAR_HALO
    local margin = r + Screen:scaleBySize(1)
    local x = box.x + math.floor((box.w - layout.text_w) / 2)
    x = math.max(margin, math.min(x, Screen:getWidth() - layout.text_w - margin))
    -- The middle of its letters goes to the middle of the space between the two lines, which
    -- is just below the top of the line box, whatever the line spacing
    local natural = lineMetrics(box.h, spacing)
    local size = face.size or layout.height * 0.74
    local baseline = math.floor(box.y + natural * 0.03 + size * 0.33 + 0.5) + INTERLINEAR_SHIFT
    if baseline - layout.ascender < 0 then return end
    for dx = -1, 1 do
        for dy = -1, 1 do
            if dx ~= 0 or dy ~= 0 then
                RenderText:renderUtf8Text(bb, x + dx * r, baseline + dy * r,
                    face, gloss, true, false, Blitbuffer.COLOR_WHITE)
            end
        end
    end
    RenderText:renderUtf8Text(bb, x, baseline, face, gloss, true, false, Blitbuffer.COLOR_BLACK)
end

-- Tap on a gloss chip: a centered window with the full dictionary translation.

-- Fixes the layout of a definition that is already plain text (the tags are gone, so
-- spaces and line breaks that they provided are missing): dictionaries like the OED
-- glue the pronunciation, the numbered senses and the dated quotations together.
local function prettifyDefinition(def)
    -- "tippling.1858 in" -> "tippling. 1858 in"
    def = def:gsub("([%a%)%]])%.(%d%d%d%d)(%D)", "%1. %2%3")
    -- "fig.c 1375" / "smiling.a 1500" -> a space before the c / a of a dated quotation
    def = def:gsub("([%a%)%]]%.)([ca] %d%d%d%d)", "%1 %2")
    -- numbered senses start a new paragraph: "...]1. The action" / "reasonable.2. U.S."
    def = def:gsub("([%.%]%)])%s*(%d%d?)%.%s+(%u)", "%1\n\n%2. %3")
    -- "smiling.attrib." / "x.Comb." glued to the end of the previous sense
    def = def:gsub("([%a%)%]])%.(attrib%.)", "%1.\n%2")
    def = def:gsub("([%a%)%]])%.(Comb%.)", "%1.\n%2")
    -- each dated quotation on its own line: "...Peace iv. Wks. IX. 92 ... 1846 M{supc}Culloch"
    def = def:gsub("([%.%]%)!%?])[ \t]+(%d%d%d%d)[ \t]+(%u)", "%1\n%2 %3")
    def = def:gsub("([%.%]%)!%?])[ \t]+([ca] %d%d%d%d)[ \t]+(%u)", "%1\n%2 %3")
    -- lettered sub-senses: ". b. Of or pertaining" (first: the two rules below put
    -- back together what this one splits after "A." / "1.")
    def = def:gsub("([%.%]%)])[ \t]+(%l)%.[ \t]+(%u)", "%1\n%2. %3")
    -- main divisions: "A. adj." / "B. sb." / "B. n."
    def = def:gsub("([%.%]%)])[ \t]+([A-D])%.[ \t\n]+(%l+%.)", "%1\n\n%2. %3")
    -- numbered senses followed by a letter: "1. a. Of, belonging"
    def = def:gsub("([%.%]%)])[ \t]+(%d%d?)%.[ \t\n]+(%l)%.[ \t]", "%1\n\n%2. %3. ")
    -- tidy the blank lines
    def = def:gsub("[ \t]+\n", "\n"):gsub("\n\n\n+", "\n\n")
    return (def:gsub("^%s+", ""):gsub("%s+$", ""))
end

-- Returns the whole definition as plain text: HTML removed, one entry per line.
local function fullDefinitionText(def)
    if not def or def == "" then return "" end

    -- Block-level HTML tags become line breaks BEFORE stripping the tags
    for _, pat in ipairs({ "<[bB][rR]%s*/?>", "</[pP]>", "</[lL][iI]>", "</[dD][iI][vV]>" }) do
        def = def:gsub(pat, "\n")
    end

    -- Numeric entities (&#233; / &#xE9;) so accents are not lost
    local function entityToUtf8(cp)
        if not cp or not util.unicodeCodepointToUtf8 then return "" end
        local ok, ch = pcall(util.unicodeCodepointToUtf8, cp)
        return ok and ch or ""
    end
    def = def:gsub("&#[xX](%x+);", function(h) return entityToUtf8(tonumber(h, 16)) end)
    def = def:gsub("&#(%d+);", function(d) return entityToUtf8(tonumber(d)) end)

    -- Strip the tags. Each tag leaves a marker (\1), so that text which only the tags
    -- were separating ("fig.</i>c 1375", "reasonable.</b><b>2.</b>") can be spaced below.
    def = def:gsub("%b<>", "\1")
    local named = {
        aacute = "á", eacute = "é", iacute = "í", oacute = "ó", uacute = "ú", uuml = "ü", ntilde = "ñ",
        Aacute = "Á", Eacute = "É", Iacute = "Í", Oacute = "Ó", Uacute = "Ú", Uuml = "Ü", Ntilde = "Ñ",
        iquest = "¿", iexcl = "¡", laquo = "«", raquo = "»",
    }
    def = def:gsub("&(%a+);", function(name) return named[name] end)   -- unknown names are kept
    def = def:gsub("&nbsp;", " "):gsub("&lt;", "<"):gsub("&gt;", ">"):gsub("&quot;", '"'):gsub("&amp;", "&")
    def = def:gsub("&%a+;", "")                                         -- the rest of the named entities

    -- Spacing / line breaks lost with the tags (dictionaries like the OED glue the
    -- pronunciation, the numbered senses and the quotations together)
    def = def:gsub("\1+", "\1")
    -- a tag between a closing punctuation mark and the next word was a separation
    def = def:gsub("([%.%]%)%?!;:])\1([%w%(%[\128-\255])", "%1 %2")
    def = def:gsub("\1", "")
    def = prettifyDefinition(def)

    def = def:gsub("\r", ""):gsub("[ \t]+\n", "\n"):gsub("\n\n\n+", "\n\n")
    return (def:gsub("^%s+", ""):gsub("%s+$", ""))
end

-- The panel that shows the full translation: a rounded card with the word, the name of
-- the dictionary and the scrollable text. When several dictionaries have the word, a
-- swipe left / right goes to the next / previous one, in a loop ("n / total" on the
-- right of the title). It opens at the bottom of the screen when the tapped word is in
-- the upper half, and at the top when it is in the lower half, so it does not cover the
-- word, and it can be moved (hold and drag). A tap outside the card (or the Back key)
-- closes it.
-- The class is built on first use, so nothing is required until a word is tapped.
-- Is the translation panel the dictionary? Setting "translation_panel_dictionary", off
-- until it is turned on.
local SETTING_PANEL_DICTIONARY = "translation_panel_dictionary"

local function panelDictionaryEnabled()
    return G_reader_settings:isTrue(SETTING_PANEL_DICTIONARY)
end

-- True only while a tap on an underlined word starts its lookup: that lookup always goes
-- to the panel (even with the setting off) and must not open "Vocabulary exists".
local silence_vocab_once = false

-- The word that the last lookup added to the vocabulary (nil if it was already there)
local word_added_by_lookup = nil

-- Vocabulary (vocabulary_builder.sqlite3) helpers for the panel.
-- Words are stored as looked up ("smiling"); the comparison ignores the case.
local function vocabKey(word)
    return (tostring(word or ""):lower():gsub("’", "'"))
end

local function vocabDbPath()
    local path = DataStorage:getSettingsDir() .. "/vocabulary_builder.sqlite3"
    return ffiUtil.realpath(path) and path or nil
end

-- True when `word` is in the vocabulary.
local function wordInVocabulary(word)
    local key = vocabKey(word)
    local path = vocabDbPath()
    if key == "" or not path then return false end
    local found = false
    pcall(function()
        local conn = require("lua-ljsqlite3/init").open(path)
        local ok = pcall(function()
            local stmt = conn:prepare("SELECT 1 FROM vocabulary WHERE LOWER(word) = ? LIMIT 1")
            stmt:bind(key)
            found = stmt:step({}) ~= nil
            if stmt.close then stmt:close() end
        end)
        conn:close()
        if not ok then found = false end
    end)
    return found
end

-- Title of the book in which `word` was added to the vocabulary, or nil
local function bookOfVocabularyWord(word)
    local key = vocabKey(word)
    local path = vocabDbPath()
    if key == "" or not path then return nil end
    local book
    pcall(function()
        local conn = require("lua-ljsqlite3/init").open(path)
        pcall(function()
            local stmt = conn:prepare("SELECT title.name FROM vocabulary INNER JOIN title "
                .. "ON vocabulary.title_id = title.id WHERE LOWER(vocabulary.word) = ? LIMIT 1")
            stmt:bind(key)
            local row = stmt:step({})
            if row and row[1] and row[1] ~= "" then book = tostring(row[1]) end
            if stmt.close then stmt:close() end
        end)
        conn:close()
    end)
    return book
end

-- Deletes `word` from the vocabulary. Returns true if the query ran without errors.
local function removeFromVocabulary(word)
    local key = vocabKey(word)
    local path = vocabDbPath()
    if key == "" or not path then return false end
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

-- Repaints the page so the underline / gloss of a removed word disappears.
local function refreshVocabularyHighlights()
    local plugin = active_plugin
    if not plugin then return end
    pcall(function()
        plugin.all_words = nil        -- read the DB again (the mtime may not have changed yet)
        plugin._vocab_stamp = nil
        plugin._draw_cache = nil
        plugin:updateWordsVocabulary()
        require("ui/uimanager"):setDirty("all", "ui")
    end)
end

-- The font of the open document (the panel text uses it) ---------------------

-- Name of the font family of the book that is open, or nil
local function documentFontName()
    local plugin = active_plugin
    local ok, name = pcall(function() return plugin.ui.document._document:getFontFace() end)
    return ok and type(name) == "string" and name ~= "" and name or nil
end

-- Real file of the regular style of a family, found through KOReader's font list
local _family_path_cache = {}
local function fontPathForFamily(name)
    if _family_path_cache[name] ~= nil then return _family_path_cache[name] or nil end
    local function norm(s) return (s:gsub("%s+", ""):lower()) end
    local want = norm(name)
    local FontList = require("fontlist")
    pcall(function() FontList:getFontList() end)   -- makes sure fontinfo is filled
    local best, any
    for path, info in pairs(FontList.fontinfo or {}) do
        for _, f in ipairs(info) do
            if f.name and norm(f.name) == want then
                -- tie-break on path so the result doesn't depend on pairs() order
                if not f.bold and not f.italic then
                    if not best or path < best then best = path end
                elseif not any or path < any then
                    any = path
                end
            end
        end
    end
    _family_path_cache[name] = best or any or false
    return best or any
end

-- Font files of a family by style: { regular =, bold =, italic =, bolditalic = } (paths)
local function familyFontFiles(name)
    local function norm(s) return (s:gsub("%s+", ""):lower()) end
    local want = norm(name)
    local FontList = require("fontlist")
    pcall(function() FontList:getFontList() end)
    local files = {}
    for path, info in pairs(FontList.fontinfo or {}) do
        for _, f in ipairs(info) do
            if f.name and norm(f.name) == want then
                local style = (f.bold and f.italic) and "bolditalic"
                    or f.bold and "bold" or f.italic and "italic" or "regular"
                if not files[style] or path < files[style] then files[style] = path end
            end
        end
    end
    return files
end

-- Face of the document font at `size`, or nil if it can't be loaded
local function documentFace(size)
    local name = documentFontName()
    local path = name and fontPathForFamily(name)
    if not path then return nil end
    local ok, face = pcall(Font.getFace, Font, path, size)
    return ok and face or nil
end

-- Face of the gloss: the font of the book, so the chip matches the text around it.
-- Returns the face and `faux_bold`: true when the face is not a real bold, so the
-- text must be drawn with the `bold` flag of renderUtf8Text (simulated bold).
-- Order: the real bold file of the family, then its regular file with simulated bold,
-- then the generic UI font ("cfont", it always exists) with simulated bold.
-- A face that cannot be loaded never reaches the painting code.
local function getGlossFace(self, font_name, size)
    local ckey = tostring(font_name) .. ":" .. tostring(size)
    if self._gloss_face_key == ckey and self._gloss_face then
        return self._gloss_face, self._gloss_faux_bold
    end

    local face, faux_bold
    if type(font_name) == "string" and font_name ~= "" then
        -- real bold of the family, if its file exists
        local bold_path = familyFontFiles(font_name).bold
        if bold_path then
            local ok, f = pcall(Font.getFace, Font, bold_path, size)
            if ok and f and f.ftsize then face, faux_bold = f, false end
        end
        -- regular file of the family, with simulated bold
        if not face then
            local regular_path = fontPathForFamily(font_name)
            if regular_path then
                local ok, f = pcall(Font.getFace, Font, regular_path, size)
                if ok and f and f.ftsize then face, faux_bold = f, true end
            end
        end
    end
    if not face then
        dbg_vocab("getGlossFace: font %s not usable, using cfont", tostring(font_name))
        face, faux_bold = Font:getFace("cfont", size), true
    end

    self._gloss_face_key = ckey
    self._gloss_face = face
    self._gloss_faux_bold = faux_bold
    return face, faux_bold
end

-- Face of the interlinear gloss: the italic of the book font; without it, its regular file;
-- and as a last resort the italic of the interface.
local function getInterlinearFace(self, font_name, size)
    local ckey = tostring(font_name) .. ":" .. tostring(size)
    if self._interlinear_face_key == ckey and self._interlinear_face then
        return self._interlinear_face
    end
    local paths = {}
    if type(font_name) == "string" and font_name ~= "" then
        paths[#paths + 1] = familyFontFiles(font_name).italic
        paths[#paths + 1] = fontPathForFamily(font_name)
    end
    paths[#paths + 1] = "NotoSans-Italic.ttf"
    local face
    for _, path in ipairs(paths) do
        local ok, f = pcall(Font.getFace, Font, path, size)
        if ok and f and f.ftsize then face = f; break end
    end
    face = face or Font:getFace("cfont", size)
    self._interlinear_face_key, self._interlinear_face = ckey, face
    return face
end

local TranslationPanel
local function getTranslationPanelClass()
    if TranslationPanel then return TranslationPanel end

    local CenterContainer = require("ui/widget/container/centercontainer")
    local MovableContainer = require("ui/widget/container/movablecontainer")
    local GestureRange = require("ui/gesturerange")
    local HorizontalGroup = require("ui/widget/horizontalgroup")
    local InputContainer = require("ui/widget/container/inputcontainer")
    local LineWidget = require("ui/widget/linewidget")
    local RightContainer = require("ui/widget/container/rightcontainer")
    local ScrollTextWidget = require("ui/widget/scrolltextwidget")
    local TextBoxWidget = require("ui/widget/textboxwidget")
    local UIManager = require("ui/uimanager")
    local VerticalGroup = require("ui/widget/verticalgroup")
    local VerticalSpan = require("ui/widget/verticalspan")
    local Device = require("device")
    local ok_html, ScrollHtmlWidget = pcall(require, "ui/widget/scrollhtmlwidget")

    -- Same base CSS as KOReader's dictionary window (Noto Sans has the IPA symbols);
    -- `extra` is the dictionary's own css, if it has one
    -- Returns the css and the folder of the document font files (the folder must be the
    -- resource directory of the html, MuPDF loads @font-face files relative to it).
    -- `has_res_dir`: the dictionary has its own resource directory (images...); then the
    -- font files can't be reached and only Noto Sans is used.
    local function htmlDictionaryCss(extra, has_res_dir)
        local justify = G_reader_settings:nilOrTrue("dict_justify") and "text-align: justify;" or ""
        -- The document font first (if MuPDF knows it), Noto Sans (it has the IPA symbols) after
        -- MuPDF only knows its own fonts, so the document font is loaded with @font-face
        local family, font_face_css, font_dir = "'Noto Sans'", "", nil
        local doc_font = documentFontName()
        if doc_font and not has_res_dir then
            pcall(function()
                local files = familyFontFiles(doc_font)
                local dir = files.regular and files.regular:match("^(.*)/[^/]+$")
                if not dir then return end
                local styles = {
                    regular = "font-weight: normal; font-style: normal;",
                    bold = "font-weight: bold; font-style: normal;",
                    italic = "font-weight: normal; font-style: italic;",
                    bolditalic = "font-weight: bold; font-style: italic;",
                }
                local have = {}
                for style, props in pairs(styles) do
                    local path = files[style]
                    -- only the files of the same folder can be reached
                    if path and path:match("^(.*)/[^/]+$") == dir then
                        -- The file name goes as it is (MuPDF does not decode %20), in double quotes
                        local file = path:match("[^/]+$")
                        if not file:find('"', 1, true) then
                            font_face_css = font_face_css .. string.format(
                                "@font-face { font-family: 'DocumentFont'; %s src: url(\"%s\"); }\n", props, file)
                            have[style] = true
                        end
                    end
                end
                if font_face_css ~= "" then
                    family = "'DocumentFont', 'Noto Sans'"
                    font_dir = dir
                    -- MuPDF never fakes bold or italic: a family without those files shows
                    -- <b> and <i> as plain text. For every missing style the tags go back to
                    -- Noto Sans, which has them, so the dictionary keeps its formatting.
                    if not have.bold then
                        font_face_css = font_face_css ..
                            "b, strong, th, h1, h2, h3, h4, h5, h6 { font-family: 'Noto Sans'; }\n"
                    end
                    if not have.italic then
                        font_face_css = font_face_css ..
                            "i, em, cite, dfn, var { font-family: 'Noto Sans'; }\n"
                    end
                    if not have.bolditalic then
                        font_face_css = font_face_css ..
                            "b i, i b, b em, em b, strong i, i strong, strong em, em strong { font-family: 'Noto Sans'; }\n"
                    end
                end
            end)
        end
        local css = font_face_css .. [[
            @page { margin: 0; font-family: ]] .. family .. [[; }
            body { margin: 0; line-height: 1.3; ]] .. justify .. [[ }
            blockquote, dd { margin: 0 1em; }
            ol, ul, menu { margin: 0; padding: 0 1.7em; }
        ]]
        return (extra and (css .. extra) or css), font_dir
    end

    -- The text scrolls vertically, but the horizontal swipes must reach the panel
    -- (they change the dictionary), so the text lets them through.
    local PassthroughScrollText = ScrollTextWidget:extend{}
    if ScrollTextWidget.onScrollText then
        function PassthroughScrollText:onScrollText(arg, ges)
            if ges.direction == "east" or ges.direction == "west" then
                return false
            end
            return ScrollTextWidget.onScrollText(self, arg, ges)
        end
    end

    TranslationPanel = InputContainer:extend{
        modal = true,
        name = "vocabulary_translation_panel",
        word = "",       -- the word, shown as the title
        entries = nil,   -- list of { dict = <dictionary name>, text = <full translation> }
        index = 1,       -- the entry that is shown
        anchor_y = 0,    -- y of the tapped word; decides if the panel goes up or down
        on_close = nil,  -- optional function called once when the panel is closed
        in_vocab = nil,  -- is the word in the vocabulary? (nil: it is looked up)
        in_vocab_book = nil,  -- book it was added in (nil: it is looked up; false: unknown)
    }

    function TranslationPanel:init()
        local sw, sh = Screen:getWidth(), Screen:getHeight()
        local margin = Screen:scaleBySize(10)
        local pad = Screen:scaleBySize(14)
        local border = Screen:scaleBySize(2)
        local inner_w = sw - 2 * margin - 2 * pad - 2 * border
        local muted = Blitbuffer.Color8(110)
        local entry = self.entries[self.index]
        local several = #self.entries > 1

        -- Title row: the word on the left, "n / total" on the right (several dictionaries)
        local counter_w = several and Screen:scaleBySize(56) or 0
        local title = TextWidget:new{
            text = entry.word or self.word,   -- entry.word: headword of that dictionary
            -- The UI title font ("tfont") at the same size as KOReader's own window: the
            -- font selected for the interface, not the one of the book
            face = Font:getFace("tfont", math.max(22, G_reader_settings:readSetting("dict_font_size") or 20)),
            bold = true,
            fgcolor = Blitbuffer.COLOR_BLACK,
            max_width = inner_w - counter_w,
        }
        local content = VerticalGroup:new{ align = "left" }
        if several then
            local title_h = title:getSize().h
            table.insert(content, HorizontalGroup:new{
                align = "center",
                left_container:new{
                    dimen = Geom:new{ w = inner_w - counter_w, h = title_h },
                    title,
                },
                RightContainer:new{
                    dimen = Geom:new{ w = counter_w, h = title_h },
                    TextWidget:new{
                        text = string.format("%d / %d", self.index, #self.entries),
                        face = Font:getFace("cfont", 14),
                        fgcolor = muted,
                    },
                },
            })
        else
            table.insert(content, title)
        end
        if entry.dict and entry.dict ~= "" then
            table.insert(content, TextWidget:new{
                text = entry.dict,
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
        table.insert(content, VerticalSpan:new{ width = Screen:scaleBySize(8) })

        local max_h = math.floor(sh * 0.45)
        local body_widget
        -- HTML dictionaries (sametypesequence=h) are drawn like KOReader's own window does
        -- (bold, italics, paragraphs, lists...), instead of as plain text
        if entry.html and ok_html and ScrollHtmlWidget then
            local css_text, font_dir = htmlDictionaryCss(entry.css, entry.res_dir ~= nil)
            local function newHtmlWidget(height)
                return ScrollHtmlWidget:new{
                    html_body = entry.html,
                    html_resource_directory = entry.res_dir or font_dir,
                    css = css_text,
                    default_font_size = Screen:scaleBySize(G_reader_settings:readSetting("dict_font_size") or 20),
                    width = inner_w,
                    height = height,
                    dialog = self,
                }
            end
            local ok_w, widget = pcall(newHtmlWidget, max_h)
            if ok_w then
                -- A short definition fits on one page: use only the height it needs
                -- (getSinglePageHeight() is nil when the text needs several pages)
                local ok_h, used = pcall(function() return widget:getSinglePageHeight() end)
                if ok_h and used and used > 0 and used < max_h then
                    local ok_t, tight = pcall(newHtmlWidget, math.min(max_h, used + Screen:scaleBySize(6)))
                    if ok_t then
                        pcall(function() if widget.free then widget:free() end end)
                        widget = tight
                    end
                end
                body_widget = widget
            end
        end
        if not body_widget then
            -- The text box is as tall as its text, up to 45% of the screen (then it scrolls)
            -- Same font and size as KOReader's dictionary window. Not justified: in a
            -- narrow card the justification opens huge gaps between the words
            local justified = false
            local body_size = G_reader_settings:readSetting("dict_font_size") or 20
            local body_face = documentFace(body_size) or Font:getFace("cfont", body_size)
            local probe = TextBoxWidget:new{
                text = entry.text, face = body_face, width = inner_w,
                justified = justified, auto_para_direction = true,
            }
            local text_h = probe:getSize().h
            probe:free()
            body_widget = PassthroughScrollText:new{
                text = entry.text,
                face = body_face,
                width = inner_w,
                height = math.min(text_h, max_h),
                dialog = self,
                justified = justified,
                auto_para_direction = true,
            }
        end
        table.insert(content, body_widget)

        -- "Remove from vocabulary" button, only when the word is in the vocabulary
        self.remove_btn = nil
        if self.in_vocab == nil then self.in_vocab = wordInVocabulary(self.word) end
        if self.in_vocab then
            -- the book in which the word was added, just above the button
            if self.in_vocab_book == nil then self.in_vocab_book = bookOfVocabularyWord(self.word) or false end
            if self.in_vocab_book then
                table.insert(content, VerticalSpan:new{ width = Screen:scaleBySize(8) })
                table.insert(content, TextBoxWidget:new{
                    text = "Added in: " .. self.in_vocab_book,
                    face = Font:getFace("cfont", 14),
                    width = inner_w,
                    fgcolor = muted,
                })
            end
            local bs = Size.border.thin
            local btn_h = Screen:scaleBySize(36)
            self.remove_label = TextWidget:new{
                text = "Remove from vocabulary",
                face = Font:getFace("cfont", 16),
                fgcolor = Blitbuffer.COLOR_BLACK,
                max_width = inner_w - 2 * Screen:scaleBySize(10),
            }
            self.remove_btn = FrameContainer:new{
                bordersize = bs,
                color = Blitbuffer.COLOR_DARK_GRAY,
                background = Blitbuffer.COLOR_WHITE,
                radius = Size.radius.button,
                margin = 0,
                padding = 0,
                CenterContainer:new{
                    dimen = Geom:new{ w = inner_w - 2 * bs, h = btn_h - 2 * bs },
                    self.remove_label,
                },
            }
            table.insert(content, VerticalSpan:new{ width = Screen:scaleBySize(10) })
            table.insert(content, self.remove_btn)
        end

        self.frame = FrameContainer:new{
            radius = Screen:scaleBySize(16),
            bordersize = border,
            padding = pad,
            background = Blitbuffer.COLOR_WHITE,
            content,
        }

        -- The card can be moved (hold and drag). It is centered on the screen by default,
        -- so it is first moved to the top or to the bottom, with a margin.
        self.movable = MovableContainer:new{ self.frame }
        if self.movable.setMovedOffset then
            local free = math.floor((sh - self.frame:getSize().h) / 2)
            local at_bottom = self.anchor_y < sh / 2
            self.movable:setMovedOffset({ x = 0, y = at_bottom and (free - margin) or (margin - free) })
        end
        self.dimen = Geom:new{ x = 0, y = 0, w = sw, h = sh }
        self[1] = CenterContainer:new{ dimen = self.dimen, self.movable }

        if Device:hasKeys() then
            self.key_events.Close = { { Device.input.group.Back } }
        end
        if Device:isTouchDevice() then
            self.ges_events.TapClose = {
                GestureRange:new{ ges = "tap", range = self.dimen },
            }
            self.ges_events.Swipe = {
                GestureRange:new{ ges = "swipe", range = self.dimen },
            }
        end
    end

    -- The children (the movable container, the scrolling text) get the gestures before the
    -- panel and may keep them, so the two gestures that the panel needs are caught here,
    -- before they go down: a horizontal swipe (change dictionary) and a tap outside the card.
    function TranslationPanel:handleEvent(event)
        if event.handler == "onGesture" and event.args then
            local ges = event.args[1]
            if ges and ges.ges == "swipe"
                and (ges.direction == "west" or ges.direction == "east") then
                return self:onSwipe(nil, ges)
            elseif ges and ges.ges == "tap" and ges.pos
                and self.frame.dimen and ges.pos:notIntersectWith(self.frame.dimen) then
                return self:onClose()
            elseif ges and ges.ges == "tap" and ges.pos and self.remove_btn
                and self.remove_btn.dimen and ges.pos:intersectWith(self.remove_btn.dimen) then
                return self:onRemoveWord()
            end
        end
        return InputContainer.handleEvent(self, event)
    end

    -- A tap outside the card closes it; taps inside go to the scrolling text
    function TranslationPanel:onTapClose(arg, ges)
        if self.frame.dimen and ges.pos:notIntersectWith(self.frame.dimen) then
            self:onClose()
            return true
        end
        return false
    end

    -- Swipe left / right: next / previous dictionary, in a loop. The new panel is shown
    -- first and then this one is closed.
    function TranslationPanel:onSwipe(arg, ges)
        local BD = require("ui/bidi")
        local direction = BD.flipDirectionIfMirroredUILayout(ges.direction)
        if #self.entries > 1 and (direction == "west" or direction == "east") then
            local step = (direction == "west") and 1 or -1
            local index = (self.index - 1 + step) % #self.entries + 1
            UIManager:show(TranslationPanel:new{
                word = self.word,
                entries = self.entries,
                index = index,
                anchor_y = self.anchor_y,
                on_close = self.on_close,
                in_vocab = self.in_vocab,
                in_vocab_book = self.in_vocab_book,
            })
            -- The new panel owns on_close now: closing this one must not call it
            self.on_close = nil
            UIManager:close(self)
        end
        return true   -- the panel is modal: no swipe goes through to the page
    end

    -- Remove the word from the vocabulary and close the panel. Closing it repaints the
    -- page (onCloseWidget), so the underline and the gloss of the word disappear.
    function TranslationPanel:onRemoveWord()
        if removeFromVocabulary(self.word) then
            self.vocab_changed = true
            UIManager:close(self)
        else
            -- keep the panel open and say what happened
            self.remove_label:setText("Could not remove the word")
            UIManager:setDirty(self, function()
                return "ui", self.frame.dimen
            end)
        end
        return true
    end

    function TranslationPanel:onShow()
        UIManager:setDirty(self, function()
            return "ui", self.frame.dimen
        end)
        return true
    end

    function TranslationPanel:onCloseWidget()
        local dimen = self.frame.dimen
        if dimen then
            UIManager:setDirty(nil, function()
                return "ui", dimen
            end)
        end
        if self.vocab_changed then
            -- A word was removed: repaint the page once the panel is gone
            UIManager:nextTick(refreshVocabularyHighlights)
        end
        if self.on_close then
            local callback = self.on_close
            self.on_close = nil
            callback()
        end
    end

    function TranslationPanel:onClose()
        UIManager:close(self)
        return true
    end

    return TranslationPanel
end

-- Returns the full translations of `key` as a list of { dict = <name>, text = <text> }:
-- first the preferred dictionaries (WordReference, Babylon), then every other installed
-- dictionary that has exactly that word. Repeated entries are dropped.
local function collectTranslations(self, key)
    local dictionary = self.ui.dictionary
    local list, seen = {}, {}

    local function add(results, strict)
        if not strict then results = preferExactEntries(results, key) end
        for _, result in ipairs(results) do
            -- strict: with fuzzy search sdcv also returns similar words ("house" -> "housed")
            local exact = type(result.word) == "string" and result.word:lower() == key
            if result.definition and (exact or not strict) then
                local body = fullDefinitionText(result.definition)
                local id = tostring(result.dict) .. "\0" .. body
                if body ~= "" and not seen[id] then
                    seen[id] = true
                    list[#list + 1] = { dict = result.dict, text = body }
                end
            end
        end
    end

    add(sdcvLookup(dictionary, key, getDictionaries(), true), false)
    add(sdcvLookup(dictionary, key, nil, true), true)
    return list
end

-- Phrasal verbs ------------------------------------------------------------
-- When a tapped word is followed by a particle ("gave up", "look out for"), or when the
-- tapped word is the particle ("up" in "gave up"), the panel also shows the phrasal verb, as
-- its first page. Separable verbs ("gave it up", "look the word up") are found too.

-- Particles that make a phrasal verb with the word before them
local PARTICLES = {
    ["up"] = true, ["down"] = true, ["in"] = true, ["out"] = true, ["on"] = true,
    ["off"] = true, ["over"] = true, ["away"] = true, ["back"] = true, ["about"] = true,
    ["around"] = true, ["round"] = true, ["along"] = true, ["through"] = true, ["by"] = true,
    ["for"] = true, ["with"] = true, ["of"] = true, ["to"] = true, ["at"] = true,
    ["into"] = true, ["onto"] = true, ["after"] = true, ["across"] = true, ["ahead"] = true,
    ["apart"] = true, ["aside"] = true, ["forward"] = true, ["together"] = true,
    ["behind"] = true, ["from"] = true, ["against"] = true, ["past"] = true, ["under"] = true,
    ["upon"] = true, ["beyond"] = true, ["toward"] = true, ["towards"] = true,
    ["inside"] = true, ["outside"] = true, ["within"] = true, ["without"] = true,
    ["forth"] = true, ["above"] = true, ["below"] = true, ["between"] = true,
    ["alongside"] = true, ["underneath"] = true, ["overboard"] = true, ["via"] = true,
}
local MAX_PARTICLES = 2   -- "come up with"

-- Words that can sit between the verb and its particle: "gave IT up", "look THE WORD up"
local OBJECT_PRONOUNS = {
    it = true, them = true, him = true, her = true, me = true, us = true, you = true,
    this = true, that = true, these = true, those = true, something = true, someone = true,
    somebody = true, everything = true, myself = true, himself = true, herself = true,
    itself = true, themselves = true, yourself = true, ourselves = true, one = true,
}
local DETERMINERS = {
    the = true, a = true, an = true, my = true, your = true, his = true, her = true,
    our = true, their = true, its = true, this = true, that = true, these = true,
    those = true, some = true, any = true,
}

-- First words that make a "phrase" of the dictionary a preposition group, not a verb
local NOT_A_VERB = {
    ["a"] = true, ["an"] = true, ["the"] = true, ["because"] = true, ["instead"] = true,
    ["kind"] = true, ["sort"] = true, ["lot"] = true, ["out"] = true, ["as"] = true,
    ["in"] = true, ["on"] = true, ["up"] = true, ["according"] = true, ["thanks"] = true,
    ["regardless"] = true, ["due"] = true, ["ahead"] = true, ["next"] = true, ["close"] = true,
    ["prior"] = true, ["much"] = true, ["most"] = true, ["all"] = true, ["one"] = true,
}

-- Irregular verbs: one line per verb, "base form form ...". Add more here when one is missing.
-- A form can belong to several verbs ("lay": lay / lie, "wound": wind), so each form maps to a list.
local IRREGULAR_VERB_LINES = [[
arise arose arisen
awake awoke awoken
be was were been am is are being
bear bore born borne
beat beaten
become became
beget begot begotten
begin began begun
bend bent
bet betted
bid bade bidden
bind bound
bite bit bitten
bleed bled
blow blew blown
break broke broken
breed bred
bring brought
build built
burn burnt
buy bought
catch caught
choose chose chosen
cling clung
come came
creep crept
deal dealt
dig dug
dive dove
do did does done
draw drew drawn
dream dreamt
drink drank drunk
drive drove driven
dwell dwelt
eat ate eaten
fall fell fallen
feed fed
feel felt
fight fought
find found
flee fled
fling flung
fly flew flown
forbid forbade forbidden
forecast forecasted
foresee foresaw foreseen
forego forewent foregone
forget forgot forgotten
forgive forgave forgiven
forsake forsook forsaken
freeze froze frozen
get got gotten
give gave given
go went gone goes
grind ground
grow grew grown
hang hung
have had has
hear heard
hide hid hidden
hold held
keep kept
kneel knelt
know knew known
lay laid
lead led
lean leant
leap leapt
learn learnt
leave left
lend lent
lie lay lain
light lit
lose lost
make made
mean meant
meet met
mislead misled
mistake mistook mistaken
misunderstand misunderstood
outdo outdid outdone
outgrow outgrew outgrown
overcome overcame
override overrode overridden
overrun overran
oversee oversaw overseen
overtake overtook overtaken
partake partook partaken
pay paid
prove proved proven
rebuild rebuilt
redo redid redone
rethink rethought
retell retold
rewrite rewrote rewritten
ride rode ridden
ring rang rung
rise rose risen
run ran
say said
see saw seen
seek sought
sell sold
send sent
sew sewed sewn
shake shook shaken
shine shone
shoot shot
show showed shown
shrink shrank shrunk
sing sang sung
sink sank sunk
sit sat
slay slew slain
sleep slept
slide slid
sling slung
smell smelt
sneak snuck
sow sowed sown
speak spoke spoken
speed sped
spell spelt
spend spent
spill spilt
spin spun
spit spat
spoil spoilt
spring sprang sprung
stand stood
steal stole stolen
stick stuck
sting stung
stink stank stunk
stride strode stridden
strike struck stricken
strive strove striven
swear swore sworn
sweep swept
swell swelled swollen
swim swam swum
swing swung
take took taken
teach taught
tear tore torn
tell told
think thought
thrive throve thrived
throw threw thrown
tread trod trodden
undergo underwent undergone
understand understood
undertake undertook undertaken
undo undid undone
unwind unwound
uphold upheld
wake woke woken
wear wore worn
weave wove woven
weep wept
win won
wind wound
withdraw withdrew withdrawn
withhold withheld
withstand withstood
wring wrung
write wrote written
abide abode abided
alight alit
bereave bereft
beseech besought
bide bode bided bidden
blend blent
bless blest
chide chid chode chidden
cleave clove cleft cloven
clothe clad
dress drest
earn earnt
fret frate fretten
forbear forbore forbare forborne forborn
forgo forwent forgone
gild gilt
gird girt
glide glid glidden
heave hove
hew hewn
ken kent
lade laden
melt molten
mix mixt
mow mown
quit quitted
rend rent
rid ridded
saw sawn
shave shaven
shear shore shorn
shoe shod shodden
shrive shrove shriven
slink slunk slank
smite smote smitten smit
stave stove stoven
strew strewn
string strung
swing swang
swell swole
sting stang
thrive thriven
work wrought
wreak wrought
wring wrang
writhe writhen wrothe
]]

local IRREGULAR_VERBS = {}   -- form -> list of base verbs
for line in IRREGULAR_VERB_LINES:gmatch("[^\n]+") do
    local base
    for form in line:gmatch("%S+") do
        if not base then
            base = form
        elseif form ~= base then
            local list = IRREGULAR_VERBS[form]
            if not list then list = {}; IRREGULAR_VERBS[form] = list end
            list[#list + 1] = base
        end
    end
end

-- Prefixes that make compounds of the irregular verbs ("overtake", "rebuild", "withdraw"...)
local VERB_PREFIXES = {
    "be", "fore", "for", "mis", "out", "over", "re", "under", "up", "with", "un", "in",
    "inter", "off", "on", "down", "dis", "pre", "sub", "trans", "counter", "cross", "free",
}

-- Candidate base forms of a verb as written in the book ("gave" -> give; "carrying" -> carry,
-- "stopped" -> stop, "tries" -> try). More than one: the dictionary decides which one exists.
local function verbBases(word)
    local w = vocabKey(word)
    local list, seen = {}, {}
    local function add(v)
        if v and #v >= 2 and not seen[v] then
            seen[v] = true
            list[#list + 1] = v
        end
    end
    add(w)
    for _, base in ipairs(IRREGULAR_VERBS[w] or {}) do add(base) end
    -- compounds: "overslept" -> over + slept -> "oversleep", "rebuilt" -> "rebuild"
    for _, prefix in ipairs(VERB_PREFIXES) do
        if #w > #prefix + 2 and w:sub(1, #prefix) == prefix then
            for _, base in ipairs(IRREGULAR_VERBS[w:sub(#prefix + 1)] or {}) do add(prefix .. base) end
        end
    end
    local stem
    -- -ing
    stem = w:match("^(.-)ing$")
    if stem and #stem >= 2 then
        add(stem); add(stem .. "e")
        local c = stem:match("(.)%1$")   -- stopping -> stop
        if c then add(stem:sub(1, -2)) end
    end
    -- -ying of short verbs: lying -> lie, dying -> die, tying -> tie, vying -> vie
    stem = w:match("^(.-)ying$")
    if stem and #stem >= 1 and #stem <= 2 then add(stem .. "ie") end
    -- -ed / -d
    stem = w:match("^(.-)ed$")
    if stem and #stem >= 2 then
        add(stem); add(stem .. "e")
        local c = stem:match("(.)%1$")
        if c then add(stem:sub(1, -2)) end
        local y = w:match("^(.-)ied$")
        if y then add(y .. "y") end
    end
    -- -s / -es / -ies
    local y = w:match("^(.-)ies$")
    if y then add(y .. "y") end
    stem = w:match("^(.-)es$")
    if stem then add(stem) end
    stem = w:match("^(.-)s$")
    if stem then add(stem) end
    return list
end

-- Set of the phrasal verbs that the installed dictionaries have ------------------
-- Looking a phrase up with sdcv costs a process; knowing which phrases exist costs nothing.
-- The headwords that look like a phrasal verb ("give up", "come up with": 2 to 4 words,
-- ending in a particle) are read once from the .idx files of the dictionaries, and kept in
-- settings/phrasal_verbs_index.json (made again when the dictionaries change).
local phrasal_set = nil   -- nil: not loaded; false: not available (sdcv is asked instead)

local function phrasalIndexFile()
    return DataStorage:getSettingsDir() .. "/phrasal_verbs_index.json"
end

-- All the .ifo files under `path` (without walking into "res" folders)
local function findIfos(path, out)
    local ok, iter, dir_obj = pcall(lfs.dir, path)
    if not ok then return out end
    for name in iter, dir_obj do
        if name ~= "." and name ~= ".." and name ~= "res" then
            local full = path .. "/" .. name
            local mode = lfs.attributes(full, "mode")
            if mode == "directory" then
                findIfos(full, out)
            elseif full:match("%.ifo$") then
                out[#out + 1] = full
            end
        end
    end
    return out
end

-- A headword is kept when it is "verb particle(s)": 2-4 words of letters, the last one a
-- particle, the first one a plausible verb.
local function phrasalHeadword(word)
    if not word:find(" ", 1, true) or #word > 40 then return nil end
    local key = vocabKey(word)
    if not key:match("^[a-z' ]+$") then return nil end
    local words = {}
    for w in key:gmatch("%S+") do words[#words + 1] = w end
    if #words < 2 or #words > 4 then return nil end
    if not PARTICLES[words[#words]] or PARTICLES[words[1]] or NOT_A_VERB[words[1]] then return nil end
    return table.concat(words, " ")
end

-- Phrasal headwords of an .idx file, added to `set`. `bits`: 32 or 64 (idxoffsetbits).
local function readPhrasalIdx(path, bits, set)
    local f = io.open(path, "rb")
    if not f then return end
    local data = f:read("*a")
    f:close()
    local skip = (bits == 64 and 8 or 4) + 4   -- offset + size, after the word and its \0
    local pos, len = 1, #data
    while pos <= len do
        local z = data:find("\0", pos, true)
        if not z then break end
        if z > pos then
            local key = phrasalHeadword(data:sub(pos, z - 1))
            if key then set[key] = true end
        end
        pos = z + 1 + skip
    end
end

-- Loads (or builds) the set. `ui` gives the dictionary folders.
local function getPhrasalSet(ui)
    if phrasal_set ~= nil then return phrasal_set or nil end
    phrasal_set = false

    local dictionary = ui and ui.dictionary
    local base = (dictionary and dictionary.data_dir)
        or (G_defaults and G_defaults:readSetting("STARDICT_DATA_DIR"))
        or os.getenv("STARDICT_DATA_DIR")
        or DataStorage:getDataDir() .. "/data/dict"
    local ifos = findIfos(base, {})
    if lfs.attributes(base .. "_ext", "mode") == "directory" then findIfos(base .. "_ext", ifos) end
    table.sort(ifos)

    -- The dictionaries (.idx next to each .ifo) and the signature of all of them
    local idxs, parts = {}, {}
    for _, ifo in ipairs(ifos) do
        local idx = ifo:gsub("%.ifo$", ".idx")
        local size = lfs.attributes(idx, "size")
        if size then
            local f = io.open(ifo, "r")
            local content = f and f:read("*a") or ""
            if f then f:close() end
            local bits = tonumber(content:match("idxoffsetbits=(%d+)")) or 32
            idxs[#idxs + 1] = { path = idx, bits = bits }
            parts[#parts + 1] = idx .. ":" .. size
        end
    end
    if #idxs == 0 then return nil end
    local signature = table.concat(parts, "|")

    -- From the file, if it is for these dictionaries
    local f = io.open(phrasalIndexFile(), "r")
    if f then
        local content = f:read("*a")
        f:close()
        local ok, decoded = pcall(JSON.decode, content)
        if ok and type(decoded) == "table" and decoded.signature == signature
            and type(decoded.phrases) == "table" then
            local set = {}
            for _, p in ipairs(decoded.phrases) do set[p] = true end
            phrasal_set = set
            return set
        end
    end

    -- Built from the .idx files (a second or two, once)
    local UIManager = require("ui/uimanager")
    local msg = require("ui/widget/infomessage"):new{ text = "Indexing phrasal verbs..." }
    pcall(function()
        UIManager:show(msg)
        UIManager:forceRePaint()
    end)
    local set = {}
    local ok = pcall(function()
        for _, d in ipairs(idxs) do readPhrasalIdx(d.path, d.bits, set) end
    end)
    pcall(function() UIManager:close(msg) end)
    if not ok then return nil end

    local list = {}
    for p in pairs(set) do list[#list + 1] = p end
    table.sort(list)
    local okj, encoded = pcall(JSON.encode, { signature = signature, phrases = list })
    if okj and encoded then
        local out = io.open(phrasalIndexFile(), "w")
        if out then out:write(encoded); out:close() end
    end
    phrasal_set = set
    return set
end

-- Words around the tapped one ----------------------------------------------------

-- The text of `doc` between two xpointers, or ""
local function textBetween(doc, a, b)
    local ok, t = pcall(function() return doc:getTextFromXPointers(a, b) end)
    return ok and t or ""
end

-- True when the text has punctuation that ends a clause ("gave, up", "gave. Up", "gave — up")
local function hasClausePunctuation(text)
    if text:find("[%.,;:!%?%(%)%[%]\"]") then return true end
    for _, mark in ipairs({ "…", "—", "–", "“", "”", "‘", "’ " }) do
        if text:find(mark, 1, true) then return true end
    end
    return false
end

local function wordOf(text)
    local w = tostring(text or ""):lower():gsub("’", "'"):match("[a-z']+")
    return w
end

-- The particles that follow the word of `entry` (a draw cache entry), in order, up to
-- MAX_PARTICLES, as a list. A pronoun, or a determiner and a noun, may come between the verb
-- and the first particle ("gave IT up", "look THE word up"). It stops at the first word that
-- is not a particle and at punctuation (a comma, a full stop, a dash...).
local function followingParticles(self, entry)
    local found = {}
    local doc = self.ui and self.ui.document
    if not (doc and entry and entry.pos1) then
        dbg_vocab("followingParticles: %q has no end xpointer", tostring(entry and entry.text))
        return found
    end

    local ok = pcall(function()
        local xp = entry.pos1
        local stage = 0   -- 0: right after the verb; -1: after a determiner (a noun comes);
                          -- 1: after the pronoun / the noun (a particle must come)
        while #found < MAX_PARTICLES do
            local start = doc:getNextVisibleWordStart(xp)
            local stop = start and doc:getNextVisibleWordEnd(start)
            if not stop then break end
            -- punctuation between the previous word and this one ends the phrase
            if hasClausePunctuation(textBetween(doc, xp, start)) then break end
            local w = wordOf(doc:getTextFromXPointers(start, stop))
            dbg_vocab("followingParticles: %q is followed by %q", tostring(entry.text), tostring(w))
            if not w then break end
            if PARTICLES[w] and stage ~= -1 then
                found[#found + 1] = w
            elseif #found == 0 and stage == 0 and OBJECT_PRONOUNS[w] then
                stage = 1                                    -- "gave IT up"
            elseif #found == 0 and stage == 0 and DETERMINERS[w] then
                stage = -1                                   -- "look THE word up"
            elseif #found == 0 and stage == -1 then
                stage = 1                                    -- the noun
            else
                break
            end
            xp = stop
        end
    end)
    if not ok then dbg_vocab("followingParticles: xpointer API failed") end
    return found
end

-- When the tapped word is a particle ("up" in "gave up", "with" in "come up with"): the verb
-- before it and the particles between them. Returns { verb = "gave", particles = { "up" } },
-- where `particles` are the ones BEFORE the tapped word, or nil.
-- The verb is looked for before the particles, and also before a pronoun or "the + noun".
local function precedingContext(self, entry)
    local doc = self.ui and self.ui.document
    if not (doc and entry and entry.pos0) then return nil end
    if not PARTICLES[vocabKey(entry.text)] then return nil end

    local result
    pcall(function()
        -- previous words (nearest first), each { word, start, stop }, cut at punctuation
        local prev, xp = {}, entry.pos0
        while #prev < 5 do
            local start = doc:getPrevVisibleWordStart(xp)
            local stop = start and doc:getNextVisibleWordEnd(start)
            if not (start and stop) then break end
            if hasClausePunctuation(textBetween(doc, stop, xp)) then break end
            local w = wordOf(doc:getTextFromXPointers(start, stop))
            if not w then break end
            prev[#prev + 1] = w
            xp = start
        end

        -- skip the other particles: "come UP with": the tapped word is "with", before it "up"
        local i, particles = 1, {}
        while prev[i] and PARTICLES[prev[i]] and #particles < MAX_PARTICLES - 1 do
            table.insert(particles, 1, prev[i])
            i = i + 1
        end
        local verb
        if not prev[i] then return end
        if OBJECT_PRONOUNS[prev[i]] and #particles == 0 and prev[i + 1] then
            verb = prev[i + 1]                                   -- "gave IT up"
        elseif prev[i + 1] and DETERMINERS[prev[i + 1]] and prev[i + 2] and #particles == 0 then
            verb = prev[i + 2]                                   -- "look THE word up"
        else
            verb = prev[i]
        end
        if verb and not PARTICLES[verb] then
            result = { verb = verb, particles = particles }
        end
    end)
    return result
end

-- Entries of the dictionaries that have exactly `key` as a headword (no fuzzy matches:
-- "give up" must not fall back to "give"). A list of { dict, text, word }.
-- One sdcv lookup, in all the dictionaries; the preferred dictionaries go first.
-- The answers are kept for the session, also the "nothing" ones.
local exact_cache, exact_cache_signature = {}, nil
local function collectExactTranslations(ui, key)
    local dictionary = ui and ui.dictionary
    if not dictionary then return {} end

    local signature = dictionariesSignature()
    if exact_cache_signature ~= signature then
        exact_cache, exact_cache_signature = {}, signature
    end
    local cached = exact_cache[key]
    if cached ~= nil then return cached or {} end

    local list, seen = {}, {}
    for _, result in ipairs(sortByPreferredDictionary(sdcvLookup(dictionary, key, nil, false))) do
        if result.definition and type(result.word) == "string" and result.word:lower() == key then
            local body = fullDefinitionText(result.definition)
            local id = tostring(result.dict) .. "\0" .. body
            if body ~= "" and not seen[id] then
                seen[id] = true
                list[#list + 1] = { dict = result.dict, text = body, word = key }
            end
        end
    end
    exact_cache[key] = #list > 0 and list or false
    return list
end

-- The phrasal verb around `word`, as panel entries, or nil when the dictionaries do not have
-- it. `following`: the particles after the word; `preceding`: the verb before it when the word
-- is a particle (see precedingContext). The verb is tried as written, as the headwords of the
-- lookup and as its base forms ("gave" -> "give"); the longest phrase first.
local MAX_VERB_FORMS = 6
local function phrasalVerbEntries(ui, word, results, following, preceding)
    local has_following = following and #following > 0
    if not (has_following or preceding) then
        dbg_vocab("phrasalVerbEntries: %q has no particle around it", tostring(word))
        return nil
    end

    -- verb candidates and the particles of the phrase
    local verbs, seen = {}, {}
    local function addVerb(v)
        v = vocabKey(v)
        if v ~= "" and not v:find("%s") and not seen[v] and #verbs < MAX_VERB_FORMS then
            seen[v] = true
            verbs[#verbs + 1] = v
        end
    end
    local particles = {}
    if preceding then
        for _, v in ipairs(verbBases(preceding.verb)) do addVerb(v) end
        for _, p in ipairs(preceding.particles or {}) do particles[#particles + 1] = p end
        particles[#particles + 1] = vocabKey(word)
    else
        addVerb(word)
        for _, result in ipairs(results or {}) do
            if type(result.word) == "string" then addVerb(result.word) end
        end
        for _, v in ipairs(verbBases(word)) do addVerb(v) end
    end
    local first_following = #particles + 1
    for _, p in ipairs(following or {}) do particles[#particles + 1] = p end

    local set = getPhrasalSet(ui)
    -- the longest phrase first; at least the tapped particle must be in it
    local last_min = preceding and (first_following - 1) or 1
    for n = #particles, last_min, -1 do
        local tail = table.concat(particles, " ", 1, n)
        for _, verb in ipairs(verbs) do
            local phrase = verb .. " " .. tail
            if not set or set[phrase] then
                local list = collectExactTranslations(ui, phrase)
                dbg_vocab("phrasalVerbEntries: %q -> %d entries", phrase, #list)
                if #list > 0 then return list end
            end
        end
    end
    return nil
end

-- The particles after the word of `entry`, and the verb before it (only when the word is a
-- particle). Both are optional.
local function wordContext(self, entry)
    return followingParticles(self, entry), precedingContext(self, entry)
end

-- Shows the full translation of `word`.
-- `anchor_y` is the y of the tapped word (the panel goes to the opposite half).
-- `following` is the optional list of particles that follow the word in the book;
-- `preceding` the optional verb before the word, when the word is a particle.
function PageTextInfo:showFullTranslation(word, anchor_y, following, preceding)
    active_plugin = self
    local UIManager = require("ui/uimanager")

    -- Panel as dictionary: do a normal KOReader lookup. It goes through the dictionary
    -- hook below, so the panel gets the same results as the standard window (HTML
    -- dictionaries drawn as HTML, the dictionary order and presets of KOReader...).
    -- `boxes` only tells the panel where the word is (it opens on the other half).
    -- Always, also with the setting off: tapping an underlined word has always opened the
    -- panel, and this way it gets the HTML formatting (`force_panel` makes the hook use it).
    if self.ui and self.ui.dictionary then
        silence_vocab_once = true   -- the word is in the vocabulary: no "Vocabulary exists"
        local ok, err = pcall(function()
            self.ui.dictionary:onLookupWord(word, true,
                { { x = 0, y = anchor_y or 0, w = 0, h = 0 }, force_panel = true,
                  following = following, preceding = preceding })
        end)
        silence_vocab_once = false   -- the event is sent at the start of the lookup
        if not ok then require("logger").warn("[PTI] lookup failed:", err) end
        return
    end

    local entries = collectTranslations(self, word:lower())

    if #entries == 0 then
        UIManager:show(require("ui/widget/infomessage"):new{ text = word .. ": no translation found" })
        return
    end

    UIManager:show(getTranslationPanelClass():new{
        word = word,
        entries = entries,
        index = 1,
        anchor_y = anchor_y or 0,
    })
end

-- ─────────────────────────────────────────────────────────────────────────────

-- Default dictionary window.
-- KOReader opens every dictionary lookup (tap on a word, selection > Dictionary,
-- the dictionary search box...) through ReaderDictionary:showDict(), which builds
-- the standard DictQuickLookup window. It is replaced here by the translation panel:
-- one entry per dictionary result (swipe left / right to change dictionary).
-- Everything before showDict is untouched, so the lookup itself, the lookup history
-- and the "WordLookedUp" event (vocabulary builder) work as always.
-- Not replaced: Wikipedia (it needs the standard window) and lookups without results
-- (KOReader's own "no results" dialog).
-- It is controlled by the setting "translation_panel_dictionary" (see
-- panelDictionaryEnabled above). Menu entry: PageTextInfo:getDictionaryPanelMenuItem(),
-- or the one in main.lua.

-- Menu entry (same style as the other checkable entries) that turns the setting on / off
function PageTextInfo:getDictionaryPanelMenuItem()
    local _ = require("gettext")
    return {
        text = _("Translation panel as dictionary"),
        checked_func = panelDictionaryEnabled,
        help_text = _([[Show dictionary lookups in the translation panel (one page per dictionary, swipe left / right to change) instead of KOReader's standard dictionary window.]]),
        callback = function()
            G_reader_settings:saveSetting(SETTING_PANEL_DICTIONARY, not panelDictionaryEnabled())
            G_reader_settings:flush()
            return true
        end,
    }
end

-- ─────────────────────────────────────────────────────────────────────────────
-- Dictionaries menu: choose which installed dictionaries are used and in which order.

-- Get all the .ifo under directory path.
-- Don't walk into "res/" subdirectories, as per Stardict specs, they
-- may contain possibly many resource files (image, audio files...)
-- that could slow down our walk here.
local function getIfosInDir(path)
    local ifos = {}
    local ok, iter, dir_obj = pcall(lfs.dir, path)
    if ok then
        for name in iter, dir_obj do
            if name ~= "." and name ~= ".." and name ~= "res" then
                local fullpath = path .. "/" .. name
                local attributes = lfs.attributes(fullpath)
                if attributes ~= nil then
                    if attributes.mode == "directory" then
                        local dirifos = getIfosInDir(fullpath) -- recurse
                        for _, ifo in pairs(dirifos) do
                            table.insert(ifos, ifo)
                        end
                    elseif fullpath:match("%.ifo$") then
                        table.insert(ifos, fullpath)
                    end
                end
            end
        end
    end
    return ifos
end

-- Names ("bookname" of the .ifo) of the installed dictionaries, sorted. The same folders that
-- sdcvLookup() uses are scanned: the data dir of KOReader's dictionary and its "_ext" one.
local function listInstalledDictionaries(self)
    local dictionary = self.ui and self.ui.dictionary
    local base = (dictionary and dictionary.data_dir)
        or (G_defaults and G_defaults:readSetting("STARDICT_DATA_DIR"))
        or os.getenv("STARDICT_DATA_DIR")
        or DataStorage:getDataDir() .. "/data/dict"
    local dirs = { base }
    if lfs.attributes(base .. "_ext", "mode") == "directory" then
        table.insert(dirs, base .. "_ext")
    end

    local names, seen = {}, {}
    for _, dir in ipairs(dirs) do
        for _, ifo_file in ipairs(getIfosInDir(dir)) do
            local f = io.open(ifo_file, "r")
            if f then
                local content = f:read("*all")
                f:close()
                local name = content:match("\nbookname=(.-)\r?\n")
                name = name and name:gsub("^%s+", ""):gsub("%s+$", "")
                if name and name ~= "" and not seen[name] then
                    seen[name] = true
                    table.insert(names, name)
                end
            end
        end
    end
    table.sort(names, function(a, b) return a:lower() < b:lower() end)
    return names
end

-- The dictionaries changed: the translations (and the glosses drawn) are made again
local function applyDictionariesChange(self)
    self.translations = {}
    self._translations_loaded = false   -- the file on disk is only used if it matches the new dictionaries
    self._tr_cache = {}
    self._long_cache = {}
    self._draw_cache = nil
    pcall(function()
        local doc = self.ui and self.ui.document
        if doc and self.settings:isTrue("highlight_all_words_vocabulary_builder_and_notes")
            and not self.ui.searching and util.getFileNameSuffix(doc.file) == "epub" then
            self:updateWordsVocabulary()
        end
    end)
    require("ui/uimanager"):setDirty("all", "ui")
end

-- Window to drag the selected dictionaries into the order they are tried in
function PageTextInfo:showDictionariesOrder(touchmenu_instance)
    local _ = require("gettext")
    local UIManager = require("ui/uimanager")
    local ok, SortWidget = pcall(require, "ui/widget/sortwidget")
    if not ok then
        UIManager:show(require("ui/widget/infomessage"):new{ text = _("Sort widget not available") })
        return
    end
    local item_table = {}
    for _i, name in ipairs(getSelectedDictionaries()) do
        item_table[#item_table + 1] = { text = name, orig_item = name }
    end
    if #item_table < 2 then return end
    local sort_widget
    sort_widget = SortWidget:new{
        title = _("Dictionaries order"),
        item_table = item_table,
        callback = function()
            local list = {}
            for _j, item in ipairs(sort_widget.item_table) do
                list[#list + 1] = item.orig_item
            end
            saveDictionaries(list)
            applyDictionariesChange(self)
            if touchmenu_instance then touchmenu_instance:updateItems() end
        end,
    }
    UIManager:show(sort_widget)
end

-- Items of the "Dictionaries" menu (use it as sub_item_table_func so the installed dictionaries
-- are scanned every time the menu opens):
--   * "Default dictionaries": nothing selected, the two hardcoded ones are used
--   * "Order…": reorder the selected dictionaries
--   * one checkable item per installed dictionary; the number is its position in the order
-- A dictionary is added at the end of the order when it is checked.
function PageTextInfo:getDictionariesMenu()
    local _ = require("gettext")
    local plugin = self
    local items = {}

    table.insert(items, {
        text_func = function()
            return _("Default dictionaries") .. ": " .. table.concat(DEFAULT_DICTIONARIES, ", ")
        end,
        checked_func = function() return #getSelectedDictionaries() == 0 end,
        keep_menu_open = true,
        callback = function(touchmenu_instance)
            saveDictionaries(nil)
            applyDictionariesChange(plugin)
            if touchmenu_instance then touchmenu_instance:updateItems() end
        end,
    })
    table.insert(items, {
        text = _("Order…"),
        enabled_func = function() return #getSelectedDictionaries() > 1 end,
        keep_menu_open = true,
        separator = true,
        callback = function(touchmenu_instance)
            plugin:showDictionariesOrder(touchmenu_instance)
        end,
    })

    local installed = listInstalledDictionaries(plugin)
    if #installed == 0 then
        table.insert(items, { text = _("No dictionaries found"), enabled = false })
    end
    for _k, name in ipairs(installed) do
        local function position()
            for i, selected in ipairs(getSelectedDictionaries()) do
                if selected == name then return i end
            end
        end
        table.insert(items, {
            text_func = function()
                local pos = position()
                return pos and (pos .. ". " .. name) or name
            end,
            checked_func = function() return position() ~= nil end,
            keep_menu_open = true,
            callback = function(touchmenu_instance)
                local list = getSelectedDictionaries()
                local pos = position()
                if pos then
                    table.remove(list, pos)
                else
                    table.insert(list, name)
                end
                saveDictionaries(list)
                applyDictionariesChange(plugin)
                if touchmenu_instance then touchmenu_instance:updateItems() end
            end,
        })
    end
    return items
end

local function installDefaultDictionaryPanel()
    local ok, ReaderDictionary = pcall(require, "apps/reader/modules/readerdictionary")
    if not (ok and ReaderDictionary and ReaderDictionary.showDict) then
        require("logger").warn("[PTI] readerdictionary not found: the panel is not the default dictionary")
        return
    end
    -- The module can be loaded again: wrap showDict only once
    if ReaderDictionary._pti_panel_installed then return end
    ReaderDictionary._pti_panel_installed = true

    local original_showDict = ReaderDictionary.showDict
    local original_stardictLookup = ReaderDictionary.stardictLookup

    -- The vocabulary builder shows its "Vocabulary exists" window when a looked up word is
    -- already in the vocabulary (event "WordLookedUp", sent at the start of the lookup).
    -- While the panel is the dictionary that window is not wanted: this answers the event
    -- first and lets it through only for new words (they are added as always) or when the
    -- panel is off.
    local function findVocabularyBuilder(ui)
        if not ui then return nil end
        -- the plugin is registered under its folder name ("vocabbuilder"), not under the
        -- name it has inside its main.lua
        local vb = ui.vocabbuilder or ui.vocabulary_builder
        if vb then return vb end
        for _, module in ipairs(ui) do
            if type(module) == "table" and module.onWordLookedUp
                and tostring(module.name):lower():find("vocab", 1, true) then
                return module
            end
        end
        return nil
    end

    local function silenceVocabularyExists(ui)
        local vb = findVocabularyBuilder(ui)
        if not (vb and vb.onWordLookedUp) or vb._pti_silenced then return end
        vb._pti_silenced = true
        local original = vb.onWordLookedUp
        vb.onWordLookedUp = function(this, word, title, is_manual)
            local exists = wordInVocabulary(word)
            word_added_by_lookup = (not exists and not is_manual) and vocabKey(word) or nil
            if not is_manual and (panelDictionaryEnabled() or silence_vocab_once) and exists then
                return true
            end
            return original(this, word, title, is_manual)
        end
    end

    if original_stardictLookup then
        function ReaderDictionary:stardictLookup(...)
            silenceVocabularyExists(self.ui)
            return original_stardictLookup(self, ...)
        end
    end

    function ReaderDictionary:showDict(word, results, boxes, link, dict_close_callback)
        local forced = boxes and boxes.force_panel   -- tap on an underlined word
        if not (panelDictionaryEnabled() or forced) or self.is_wiki or not (results and results[1]) then
            return original_showDict(self, word, results, boxes, link, dict_close_callback)
        end

        local entries = {}
        for _, result in ipairs(results) do
            local def = result.definition
            if type(def) == "string" and def ~= "" then
                if result.is_html then
                    -- Drawn as HTML by the panel; the plain text is only the fallback
                    entries[#entries + 1] = {
                        dict = result.dict, word = result.word,
                        html = def, css = result.css, res_dir = result.dictionary_resource_directory,
                        text = fullDefinitionText(def),
                    }
                else
                    -- KOReader already turned it into plain text (without the tags)
                    local body = prettifyDefinition(def)
                    if body ~= "" then
                        entries[#entries + 1] = { dict = result.dict, word = result.word, text = body }
                    end
                end
            end
        end
        if #entries == 0 then
            return original_showDict(self, word, results, boxes, link, dict_close_callback)
        end

        -- The word is followed by a particle ("gave up"): the phrasal verb is the first page.
        -- A tap on an underlined word brings the particles in `boxes`; any other lookup (the
        -- word is not underlined yet) has none, so they are read after the looked up word.
        local following = boxes and boxes.following
        local preceding = boxes and boxes.preceding
        if not following and not tostring(word):find("%s") then
            -- Start and end of the word: from the selection, or, for lookups that do not come
            -- from one (the double tap), from the word that is under its box on the screen
            local selected = self.highlight and self.highlight.selected_text
            local pos0, pos1 = selected and selected.pos0, selected and selected.pos1
            if not pos1 then
                local box = boxes and ((#boxes > 0 and boxes[#boxes]) or (boxes.w and boxes))
                if box and box.w and box.w > 0 then
                    local mid_x = box.x + math.floor(box.w / 2)
                    local mid_y = box.y + math.floor(box.h / 2)
                    local ok_t, found = pcall(function()
                        return self.ui.document._document:getTextFromPositions(
                            mid_x, mid_y, mid_x, mid_y, false, false)
                    end)
                    -- only if it is the same word that was looked up
                    if ok_t and found and found.text and found.pos1
                        and vocabKey(lastWord(found.text)) == vocabKey(word) then
                        pos0, pos1 = found.pos0, found.pos1
                    end
                end
            end
            dbg_vocab("showDict: lookup of %q, selection=%s, boxes=%s, start=%s, end=%s",
                tostring(word), tostring(selected ~= nil), tostring(boxes ~= nil),
                tostring(pos0), tostring(pos1))
            if pos1 then
                following, preceding = wordContext({ ui = self.ui }, { pos0 = pos0, pos1 = pos1, text = word })
            end
        end
        local phrasal = phrasalVerbEntries(self.ui, word, results, following, preceding)
        if phrasal then
            -- copies: the list is cached, and the label is only for this panel
            for i = #phrasal, 1, -1 do
                local copy = {}
                for k, v in pairs(phrasal[i]) do copy[k] = v end
                copy.word = phrasal[i].word .. " (phrasal verb detected)"
                table.insert(entries, 1, copy)
            end
            -- It is a phrasal verb: the single word that this lookup has just added is not kept
            if word_added_by_lookup == vocabKey(word) then
                removeFromVocabulary(word)
                word_added_by_lookup = nil
            end
        end

        local UIManager = require("ui/uimanager")
        self:dismissLookupInfo()   -- close the "Searching..." message

        -- `boxes` is the list of boxes of the looked up word (or a single box)
        local box = boxes and (boxes[1] or boxes)
        local anchor_y = box and tonumber(box.y) or 0

        local highlight = self.highlight
        UIManager:show(getTranslationPanelClass():new{
            word = word,
            entries = entries,
            index = 1,
            anchor_y = anchor_y,
            -- Same as DictQuickLookup:onClose: clear the selection a moment later,
            -- then run KOReader's own close callback
            on_close = function()
                if highlight then
                    local clear_id = highlight:getClearId()
                    local delay = G_defaults and G_defaults:readSetting("DELAY_CLEAR_HIGHLIGHT_S") or 0.5
                    UIManager:scheduleIn(delay, function() highlight:clear(clear_id) end)
                end
                if dict_close_callback then dict_close_callback() end
                -- The vocabulary builder may have added the word when it was looked up:
                -- repaint the page so it is underlined (and glossed) right away
                UIManager:nextTick(refreshVocabularyHighlights)
            end,
        })
    end
end

installDefaultDictionaryPanel()

-- A tap on the panel: "×" hides it, a row opens the full translation of its word. Taps on the
-- rest of the card do nothing (they must not reach what is under it).
local function tapOnPanel(self, ges)
    local rect = self._panel_rect
    if not (rect and ges and ges.pos) then return false end
    if not self.settings:isTrue("highlight_all_words_vocabulary_builder_and_notes") then return false end
    local x, y = ges.pos.x, ges.pos.y
    if x < rect.x or x > rect.x + rect.w or y < rect.y or y > rect.y + rect.h then return false end
    local corner = Screen:scaleBySize(40)
    if x > rect.x + rect.w - corner and y < rect.y + corner then
        self._draw_cache.panel_hidden = true
        self._panel_rect = nil
        require("ui/uimanager"):setDirty("all", "ui")
        return true
    end
    for _, row in ipairs(self._draw_cache.panel_rows) do
        if y >= rect.y + row.top and y <= rect.y + row.top + row.height then
            -- the full translation opens on the other half of the screen
            local following, preceding = wordContext(self, row.entry)
            self:showFullTranslation(row.entry.text, rect.y, following, preceding)
            break
        end
    end
    return true
end

-- Moving the panel: hold on it and release somewhere else (it goes to that height, kept
-- while the book is open). A hold that does not move puts it back in its automatic place.
-- Anything that is not on the panel goes on to the rest of the reader (text selection...).
local function panelHold(self, ges)
    local rect = self._panel_rect
    self._panel_drag = nil
    if not (rect and ges and ges.pos) then return false end
    if not self.settings:isTrue("highlight_all_words_vocabulary_builder_and_notes") then return false end
    local x, y = ges.pos.x, ges.pos.y
    if x < rect.x or x > rect.x + rect.w or y < rect.y or y > rect.y + rect.h then return false end
    self._panel_drag = { y = y, panel_y = rect.y }
    return true
end

local function panelHoldPan(self, _ges)
    return self._panel_drag ~= nil   -- taken, so the text under it is not selected
end

local function panelHoldRelease(self, ges)
    local drag, rect = self._panel_drag, self._panel_rect
    self._panel_drag = nil
    if not (drag and rect and ges and ges.pos) then return false end
    local dy = ges.pos.y - drag.y
    if math.abs(dy) < Screen:scaleBySize(5) then
        self._panel_user_y = nil
    else
        self._panel_user_y = math.max(0, math.min(drag.panel_y + dy, Screen:getHeight() - rect.h))
    end
    require("ui/uimanager"):setDirty("all", "ui")
    return true
end

-- Tap handler: opens the full translation if the tap lands on an underlined word.
-- Returns false otherwise, so the tap goes on to the rest of the reader (turning page...).
function PageTextInfo:onTapVocabularyWord(ges)
    if tapOnPanel(self, ges) then return true end
    -- The taps on a note (a double tap shows the note). It goes first because it must also
    -- work on pages without vocabulary words, and because the word of a note may be in the
    -- vocabulary too.
    if self:onTapNote(ges) then return true end
    if not (self._draw_cache and ges and ges.pos) then return false end
    -- Only in the highlight mode ("Highlight all words vocabulary builder and notes")
    if not self.settings:isTrue("highlight_all_words_vocabulary_builder_and_notes") then return false end
    local pad = Screen:scaleBySize(4)   -- a little margin: the words are small
    for _, entry in ipairs(self._draw_cache.entries) do
        if entry.text then
            -- the boxes of the word (several when it is split over two lines)
            for _, box in ipairs(entry.boxes or entry.fallback or {}) do
                if box.h ~= 0
                    and ges.pos.x >= box.x - pad and ges.pos.x <= box.x + box.w + pad
                    and ges.pos.y >= box.y - pad and ges.pos.y <= box.y + box.h + pad then
                    local following, preceding = wordContext(self, entry)
                    self:showFullTranslation(entry.text, box.y, following, preceding)
                    return true
                end
            end
        end
    end
    return false
end

-- showNote (moved here from main.lua, so remove it from there)
-- If no argument, the call is coming from a new entry Notes added in the readerhighlight.lua source
-- to show possible notes associate to a word
function PageTextInfo:showNote(text_note)
    local UIManager = require("ui/uimanager")
    local TextViewer = require("ui/widget/textviewer")
    local _ = require("gettext")
    if text_note then
        -- local text = ""
        -- local annotations = self.ui.annotation.annotations
        -- for i, item in ipairs(annotations) do
        --     if item.note and item.text:upper() == text_note:upper() then
        --         text = text .. '<p style="display:block;font-size:1.25em;">' .. item.note .. "</p>"
        --     end
        -- end
        -- local FootnoteWidget = require("ui/widget/footnotewidget")
        -- local popup
        -- popup = FootnoteWidget:new{
        --     html = text,
        --     doc_font_name = self.ui.font.font_face,
        --     doc_font_size = Screen:scaleBySize(self.document.configurable.font_size),
        --     doc_margins = self.document:getPageMargins(),
        --     follow_callback = function() -- follow the link on swipe west
        --         UIManager:close(popup)
        --     end,
        --     dialog = self.dialog,
        -- }
        -- UIManager:show(popup)
        -- return true

        local annotations = self.ui.annotation.annotations
        for i, item in ipairs(annotations) do
            if item.note and item.text:upper() == text_note:upper() then
                local bookmark_note = item.note
                local index = i
                local textviewer
                textviewer = TextViewer:new{
                    title = _("Note"),
                    show_menu = false,
                    text = bookmark_note,
                    width = math.floor(math.min(self.ui.highlight.screen_w, self.ui.highlight.screen_h) * 0.8),
                    height = math.floor(math.max(self.ui.highlight.screen_w, self.ui.highlight.screen_h) * 0.4),
                    anchor = function()
                        return self.ui.highlight:_getDialogAnchor(textviewer, index)
                    end,
                    buttons_table = {
                        {
                            {
                                text = _("Delete note"),
                                callback = function()
                                    UIManager:close(textviewer)
                                    -- Deleting the highlight also deletes its note
                                    self.ui.highlight:deleteHighlight(index)
                                    if self.settings:isTrue("highlight_all_notes_and_allow_to_edit_them_on_tap") or self.settings:isTrue("highlight_all_words_vocabulary_builder_and_notes") then
                                        self:updateNotes()
                                        UIManager:setDirty("all", "full")
                                    end
                                end,
                            },
                            {
                                text = _("Edit note"),
                                callback = function()
                                    UIManager:close(textviewer)
                                    self.ui.highlight:editNote(index)
                                end,
                            },
                        },
                    },
                }
                UIManager:show(textviewer)
                return true
            end
        end
    end

    -- No argument: the call comes from the "Notes" button of the highlight dialog, and the
    -- word is the selected text. All the notes of that text are shown. Only annotations WITH
    -- a note count (the last annotation with the same text used to overwrite the note with
    -- nil), and the comparison ignores the case and the spaces around the text.
    local selected = self.ui.highlight and self.ui.highlight.selected_text
    local wanted = selected and selected.text and selected.text:gsub("^%s+", ""):gsub("%s+$", ""):upper()
    local text = nil
    if wanted and wanted ~= "" then
        for _, item in ipairs(self.ui.annotation.annotations or {}) do
            if item.note and item.text
                and item.text:gsub("^%s+", ""):gsub("%s+$", ""):upper() == wanted then
                text = (text and (text .. "<br/>") or "") .. item.note
            end
        end
    end
    if self.ui.highlight.highlight_dialog then
        UIManager:close(self.ui.highlight.highlight_dialog)
    end
    local FootnoteWidget = require("ui/widget/footnotewidget")
    local popup = nil
    if text then
        text = '<p style="display:block;font-size:1.25em;">' .. text .. "</p>"
        --if true then
            --UIManager:show( require("ui/widget/textviewer"):new{text = text})
        --end
        popup = FootnoteWidget:new{
            html = text,
            doc_font_name = self.ui.font.font_face,
            doc_font_size = Screen:scaleBySize(self.document.configurable.font_size),
            doc_margins = self.document:getPageMargins(),
            follow_callback = function() -- follow the link on swipe west
                UIManager:close(popup)
            end,
            dialog = self.dialog,
        }
    else
        popup = FootnoteWidget:new{
            html = "No notes",
            doc_font_name = self.ui.font.font_face,
            doc_font_size = Screen:scaleBySize(self.document.configurable.font_size),
            doc_margins = self.document:getPageMargins(),
            follow_callback = function() -- follow the link on swipe west
                UIManager:close(popup)
            end,
            dialog = self.dialog,
        }
        -- local UIManager = require("ui/uimanager")
        -- local Notification = require("ui/widget/notification")
        -- UIManager:show(Notification:new{
        --     text = _("No note"),
        -- })
    end
    UIManager:show(popup)
    self.ui.highlight:clear()
    return false
end

-- Registers the tap zone once per reader. It is done on the first paint, when self.ui
-- is surely ready, and it goes before the zones that would take the tap otherwise.
function PageTextInfo:registerWordTap()
    if self._word_tap_registered then return end
    self._word_tap_registered = true
    pcall(function()
        self.ui:registerTouchZones({
            {
                id = "pagetextinfo_vocabulary_word_tap",
                ges = "tap",
                screen_zone = { ratio_x = 0, ratio_y = 0, ratio_w = 1, ratio_h = 1 },
                overrides = { "tap_link", "readerhighlight_tap", "tap_forward", "tap_backward",
                    "readermenu_tap", "readermenu_ext_tap" },
                handler = function(ges) return self:onTapVocabularyWord(ges) end,
            },
            {
                -- Hold, drag and release on the floating panel move it (panelHold)
                id = "pagetextinfo_panel_hold",
                ges = "hold",
                screen_zone = { ratio_x = 0, ratio_y = 0, ratio_w = 1, ratio_h = 1 },
                overrides = { "readerhighlight_hold" },
                handler = function(ges) return panelHold(self, ges) end,
            },
            {
                id = "pagetextinfo_panel_hold_pan",
                ges = "hold_pan",
                screen_zone = { ratio_x = 0, ratio_y = 0, ratio_w = 1, ratio_h = 1 },
                overrides = { "readerhighlight_hold_pan" },
                handler = function(ges) return panelHoldPan(self, ges) end,
            },
            {
                id = "pagetextinfo_panel_hold_release",
                ges = "hold_release",
                screen_zone = { ratio_x = 0, ratio_y = 0, ratio_w = 1, ratio_h = 1 },
                overrides = { "readerhighlight_hold_release" },
                handler = function(ges) return panelHoldRelease(self, ges) end,
            },
            {
                -- A two finger swipe to the east shows a popup (FootnoteWidget) with the notes of
                -- all the words of the page that have one
                id = "pagetextinfo_two_finger_swipe_east",
                ges = "two_finger_swipe",
                screen_zone = { ratio_x = 0, ratio_y = 0, ratio_w = 1, ratio_h = 1 },
                -- Before the zone of the gestures plugin for the same gesture, if there is one
                overrides = { "two_finger_swipe_east" },
                handler = function(ges)
                    local BD = require("ui/bidi")
                    -- only the east direction (mirrored UI layouts flip it)
                    if BD.flipDirectionIfMirroredUILayout(ges.direction) ~= "east" then
                        return false
                    end
                    -- the words with a note on this page, in page order, each one once
                    local cache = self._notes_draw_cache
                    if not (cache and cache.page == self.ui.view.state.page) then return false end
                    local html, seen = "", {}
                    for _, entry in ipairs(cache.entries) do
                        local id = entry.text:upper()
                        if not seen[id] then
                            seen[id] = true
                            local notes = ""
                            for _, item in ipairs(self.ui.annotation.annotations or {}) do
                                if item.note and item.text and item.text:upper() == id then
                                    notes = notes .. '<p style="display:block;font-size:1.15em;margin:0 0 0.4em 0;">'
                                        .. item.note .. "</p>"
                                end
                            end
                            if notes ~= "" then
                                html = html .. '<p style="display:block;font-size:1.25em;font-weight:bold;'
                                    .. 'margin:0.6em 0 0.2em 0;">' .. entry.text .. "</p>" .. notes
                            end
                        end
                    end
                    if html == "" then return false end
                    local UIManager = require("ui/uimanager")
                    local popup
                    popup = require("ui/widget/footnotewidget"):new{
                        html = html,
                        doc_font_name = self.ui.font.font_face,
                        doc_font_size = Screen:scaleBySize(self.document.configurable.font_size),
                        doc_margins = self.document:getPageMargins(),
                        follow_callback = function() -- follow the link on swipe west
                            UIManager:close(popup)
                        end,
                        dialog = self.dialog,
                    }
                    UIManager:show(popup)
                    return true
                end,
            },
        })
    end)
end

-- "Panel" style (setting "vocabulary_style" = "panel"): a small number next to each word and a
-- numbered glossary with longer translations. The layout of the book is not changed: the panel
-- floats over the page, at the top, or at the bottom when that hides fewer of the marked words.
-- The "×" hides it until the page changes.
local PANEL_FRACTION  = 0.20   -- maximum height, as a part of the screen
local PANEL_FONT_SIZE = 13
local PANEL_MAX_LINES = 1      -- per word, as far as there is room
local PANEL_LONG_CHARS = 160   -- how much translation is collected for each word

local function panelMaxHeight()
    return math.floor(Screen:getHeight() * PANEL_FRACTION)
end

-- Longer than the inline gloss: the same first line plus the next ones that look like translations
local function longTranslation(self, word)
    self._long_cache = self._long_cache or {}
    local key = word:lower()
    if self._long_cache[key] then return self._long_cache[key] end

    local dictionary = self.ui.dictionary
    local results = sdcvLookup(dictionary, key, getDictionaries(), true)
    if #results == 0 then results = sdcvLookup(dictionary, key, nil, true) end
    results = sortByPreferredDictionary(preferExactEntries(results, key))

    local text = ""
    for _, result in ipairs(results) do
        local first = result.definition and extractDefinition(result.definition)
        if first and first ~= "" then
            local parts, seen, length = { first }, { [first:lower()] = true }, #first
            for line in fullDefinitionText(result.definition):gmatch("[^\n]+") do
                if length >= PANEL_LONG_CHARS then break end
                local l = line:gsub("^%s+", ""):gsub("%s+$", ""):gsub("^%d+[%.%)]%s*", "")
                local label = l:match("^(%a+)%.%s*")
                if label and GRAMMAR_LABELS[label:lower()] then l = l:gsub("^%a+%.%s*", "") end
                local low = l:lower()
                if #l > 2 and #l <= 80 and low ~= key and not seen[low] and not l:match("^[/%[]")
                    and (l:find("[,;]") or l:find("\195[\161\169\173\179\186\177]"))
                    and not first:lower():find(low, 1, true) then
                    seen[low] = true
                    parts[#parts + 1] = l
                    length = length + #l
                end
            end
            text = table.concat(parts, "; ")
            break
        end
    end
    if text == "" then text = getTranslation(self, word) or "" end
    self._long_cache[key] = text
    return text
end

-- The words of the page in reading order, each one once, with their number
local function numberVocabularyEntries(entries)
    local ordered = {}
    for i, entry in ipairs(entries) do
        local box
        for _, b in ipairs(entry.boxes or entry.fallback or {}) do
            if b.h ~= 0 then box = b; break end
        end
        if box and entry.text then
            ordered[#ordered + 1] = { entry = entry, box = box, i = i }
        end
    end
    table.sort(ordered, function(a, b)
        if a.box.y ~= b.box.y then return a.box.y < b.box.y end
        if a.box.x ~= b.box.x then return a.box.x < b.box.x end
        return a.i < b.i
    end)
    local numbers, words = {}, {}
    for _, o in ipairs(ordered) do
        local key = o.entry.text:lower()
        if not numbers[key] then
            words[#words + 1] = { text = o.entry.text, entry = o.entry }
            numbers[key] = #words
        end
        o.entry.number = numbers[key]
    end
    return words
end

-- Small bold superscript number after the word
local function paintWordNumber(bb, box, number, face)
    local text = tostring(number)
    local h, ascender = face.ftsize:getHeightAndAscender()
    local width = RenderText:sizeUtf8Text(0, Screen:getWidth(), face, text, true, true).x
    local r = Screen:scaleBySize(1)
    local x = math.min(box.x + box.w, Screen:getWidth() - width - r)
    local baseline = math.floor(box.y + math.ceil(ascender) * 0.95)
    for dx = -1, 1 do
        for dy = -1, 1 do
            if dx ~= 0 or dy ~= 0 then
                RenderText:renderUtf8Text(bb, x + dx * r, baseline + dy * r, face, text, true, true,
                    Blitbuffer.COLOR_WHITE)
            end
        end
    end
    RenderText:renderUtf8Text(bb, x, baseline, face, text, true, true, Blitbuffer.COLOR_BLACK)
end

-- The card with the glossary. Returns the widget and the rows ({ widget_top, height, entry }),
-- relative to the top of the card, so a tap on a row can open the full translation.
-- How many pixels lower the text must go for its letters to look centered in a row.
-- The line box of a font has room for ascenders and descenders, so the letters (their cap
-- height band, from the baseline up) are not in the middle of it. It is measured from the
-- real glyph "H" of the face, so it adapts to any font and size. 0 if it cannot be measured.
local function textCenterShift(face)
    local ok, shift = pcall(function()
        local height, ascender = face.ftsize:getHeightAndAscender()
        local glyph = RenderText:getGlyph(face, 72)   -- "H"
        local cap = glyph and glyph.t
        if not cap then return 0 end
        local ink_center = ascender - cap / 2        -- from the top of the line box
        return math.max(0, math.floor(height / 2 - ink_center + 0.5))
    end)
    return ok and shift or 0
end

local function buildVocabularyPanel(self, words)
    local CenterContainer = require("ui/widget/container/centercontainer")
    local HorizontalGroup = require("ui/widget/horizontalgroup")
    local HorizontalSpan = require("ui/widget/horizontalspan")
    local LineWidget = require("ui/widget/linewidget")
    local TextBoxWidget = require("ui/widget/textboxwidget")
    local VerticalGroup = require("ui/widget/verticalgroup")
    local VerticalSpan = require("ui/widget/verticalspan")

    local margin, pad = Screen:scaleBySize(6), Screen:scaleBySize(5)
    local border = Screen:scaleBySize(2)
    local gap = Screen:scaleBySize(8)
    local row_space = Screen:scaleBySize(1)
    local badge = Screen:scaleBySize(15)
    local inner_w = Screen:getWidth() - 2 * (margin + pad + border)
    local word_w = math.floor(inner_w * 0.27)
    local text_w = inner_w - badge - word_w - 2 * gap - badge   -- the last one: room for "×"
    local max_h = panelMaxHeight() - 2 * (pad + border)
    local face = documentFace(PANEL_FONT_SIZE) or Font:getFace("cfont", PANEL_FONT_SIZE)
    local number_face = Font:getFace("cfont", 9)
    -- room above the text (and the same below it) so that the letters are centered in the row
    local shift = textCenterShift(face)

    -- Lines that every translation needs
    local texts, need = {}, {}
    local line_h
    for i, word in ipairs(words) do
        texts[i] = longTranslation(self, word.text)
        local probe = TextBoxWidget:new{ text = texts[i], face = face, width = text_w }
        line_h = probe.line_height_px
        need[i] = math.min(PANEL_MAX_LINES, math.max(1, math.floor(probe:getSize().h / line_h + 0.5)))
        probe:free()
    end

    local function rowHeight(lines) return math.max(badge, lines * line_h + 2 * shift) end
    local separator = 2 * row_space + Size.line.thin

    -- First every word that fits gets one line (leaving room for "+N more" if some do not)
    local shown, lines, used = 0, {}, 0
    for i = 1, #words do
        local extra = (i > 1 and separator or 0) + rowHeight(1)
        if used + extra + (i < #words and badge or 0) > max_h then break end
        shown, lines[i], used = i, 1, used + extra
    end
    -- then the room left is shared out, one line at a time, among those that need more
    for n = 2, PANEL_MAX_LINES do
        for i = 1, shown do
            local extra = rowHeight(n) - rowHeight(n - 1)
            if need[i] >= n and used + extra <= max_h then
                lines[i], used = n, used + extra
            end
        end
    end

    local group = VerticalGroup:new{ align = "left" }
    local rows, top = {}, 0
    for i = 1, shown do
        local word = words[i]
        local text
        if need[i] > lines[i] or lines[i] == PANEL_MAX_LINES then
            text = TextBoxWidget:new{ text = texts[i], face = face, width = text_w,
                height = lines[i] * line_h, height_adjust = true, height_overflow_show_ellipsis = true }
        else
            text = TextBoxWidget:new{ text = texts[i], face = face, width = text_w }
        end
        if i > 1 then
            group[#group + 1] = VerticalSpan:new{ width = row_space }
            group[#group + 1] = LineWidget:new{ background = Blitbuffer.COLOR_LIGHT_GRAY,
                dimen = Geom:new{ w = inner_w, h = Size.line.thin } }
            group[#group + 1] = VerticalSpan:new{ width = row_space }
            top = top + separator
        end
        local row_h = math.max(badge, text:getSize().h + 2 * shift)
        local word_widget = TextWidget:new{ text = word.text:lower(), face = face, bold = true, max_width = word_w }
        -- Everything in the row is centered vertically: the number, the word and the text
        group[#group + 1] = HorizontalGroup:new{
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
            left_container:new{
                dimen = Geom:new{ w = word_w, h = row_h },
                VerticalGroup:new{ align = "left", VerticalSpan:new{ width = 2 * shift }, word_widget },
            },
            HorizontalSpan:new{ width = gap },
            VerticalGroup:new{ align = "left", VerticalSpan:new{ width = 2 * shift }, text },
        }
        rows[#rows + 1] = { top = top, height = row_h, entry = word.entry }
        top = top + row_h
    end
    if shown < #words then
        group[#group + 1] = TextWidget:new{
            text = string.format("+%d more", #words - shown),
            face = Font:getFace("cfont", 11),
            fgcolor = Blitbuffer.COLOR_DARK_GRAY,
        }
    end
    local card = FrameContainer:new{
        background = Blitbuffer.COLOR_WHITE,
        bordersize = border,
        radius = Screen:scaleBySize(8),
        padding = pad,
        margin = 0,
        group,
    }
    for _, row in ipairs(rows) do row.top = row.top + border + pad end   -- from the card top
    return card, rows, margin
end

-- y of the card: top, unless at the bottom it hides fewer marked words
local function panelPosition(entries, height, margin)
    local top_y, bottom_y = margin, Screen:getHeight() - height - margin
    local function hidden(y)
        local n = 0
        for _, entry in ipairs(entries) do
            for _, box in ipairs(entry.boxes or entry.fallback or {}) do
                if box.h ~= 0 and box.y + box.h > y and box.y < y + height then n = n + 1 end
            end
        end
        return n
    end
    return hidden(bottom_y) < hidden(top_y) and bottom_y or top_y
end

-- Menu entry: how the vocabulary words are marked on the page
function PageTextInfo:getVocabularyStyleMenuItem()
    local _ = require("gettext")
    local function current()
        local style = self.settings:readSetting(SETTING_VOCAB_STYLE)
        return (style == "interlinear" or style == "panel") and style or "chip"
    end
    local function option(style, text)
        return {
            text = text,
            checked_func = function() return current() == style end,
            callback = function()
                self.settings:saveSetting(SETTING_VOCAB_STYLE, style)
                self.settings:flush()
                self._draw_cache = nil   -- the text measurements are kept in it
                require("ui/uimanager"):setDirty("all", "full")
                return true
            end,
        }
    end
    return {
        text = _("Vocabulary words style"),
        sub_item_table = {
            option("chip", _("Dotted underline and box")),
            option("interlinear", _("Interlinear (bracket and italics)")),
            option("panel", _("Numbers and floating panel")),
        },
    }
end

function PageTextInfo:drawXPointerVocabulary(bb, x, y)
    active_plugin = self
    self._panel_rect = nil   -- taps: only the panel painted now
    local page_words = self.words[self.ui.view.state.page]
    if not page_words then return end

    self:registerWordTap()

    local cur_view_top = self.document:getCurrentPos()
    local current_font = self.ui.document:getFontFace():gsub(" ", "")
    local font_size    = self.ui.document.configurable.font_size
    local show_defs    = self.settings:isTrue("show_definitions")
    local interlinear  = self.settings:readSetting(SETTING_VOCAB_STYLE) == "interlinear"
    local panel        = show_defs and self.settings:readSetting(SETTING_VOCAB_STYLE) == "panel"

    -- Gloss font: the font of the book, larger and bold so it stands out
    -- pt -> px of the book text, then -> getFace units
    local book_px = font_size * Screen:getDPI() / 72
    local translation_size = math.max(
        book_px * GLOSS_SCALE / Screen:scaleBySize(1),
        VOCAB_MIN_TRANSLATION_SIZE)
    local translation_face, translation_faux_bold
    local spacing = self.ui.document.configurable.line_spacing
    if show_defs and not interlinear and not panel then
        translation_face, translation_faux_bold =
            getGlossFace(self, self.ui.document:getFontFace(), translation_size)
    end

    self._tr_cache = self._tr_cache or {}

    -- Geometry cache: only recomputed when page, position, font or layout change
    -- FIX: screen size (rotation) and line spacing are part of the key too.
    local key = table.concat({
        self.ui.view.state.page, cur_view_top, current_font, font_size,
        self.document:getPageCount(),
        Screen:getWidth(), Screen:getHeight(),
        tostring(self.ui.document.configurable.line_spacing),
        tostring(self.document._global_call_cache),
    }, ":")
    if not self._draw_cache
        or self._draw_cache.key ~= key
        or self._draw_cache.words ~= self.words then
        local entries = {}
        for _, item in ipairs(page_words) do
            -- Cheap check: skip words above the viewport
            local end_pos = self.document:getPosFromXPointer(item["end"])
            if end_pos >= cur_view_top then
                local boxes = self.document:getScreenBoxesFromPositions(item.start, item["end"], true)
                if boxes and boxes[1] then
                    -- Sample from the center of the first box so we don't land on a neighbor word
                    local mid_x = boxes[1].x + math.floor(boxes[1].w / 2)
                    local mid_y = boxes[1].y + math.floor(boxes[1].h / 2)
                    local word = self.ui.document._document:getTextFromPositions(
                        mid_x, mid_y, mid_x, mid_y, false, false)

                    if word and word.text then
                        local got  = lastWord(word.text)
                        local want = item.text:gsub("’", "'")
                        if got:upper() == want:upper() then
                            -- Text matches: recompute precise boxes for the word
                            local precise
                            if item.hyphenated then
                                precise = self.document:getScreenBoxesFromPositions(word.pos0, word.pos1, true)
                            else
                                precise = self.document:getScreenBoxesFromPositions(item.start, word.pos1, true)
                            end
                            if precise then
                                -- pos0 / pos1: start and end of the word, to read the words around it
                                entries[#entries + 1] = {
                                    boxes = precise, text = got, pos1 = word.pos1,
                                    pos0 = item.hyphenated and word.pos0 or item.start,
                                }
                            end
                        elseif item.hyphenated then
                            -- No match but hyphenated: still underline with the rough boxes
                            entries[#entries + 1] = { fallback = boxes, text = item.text }
                        end
                    elseif item.hyphenated then
                        entries[#entries + 1] = { fallback = boxes, text = item.text }
                    end
                end
            end
        end
        if self._draw_cache and self._draw_cache.panel then self._draw_cache.panel:free() end
        self._draw_cache = { key = key, entries = entries, words = self.words }
    end

    -- Painting (cheap: only uses already computed data).
    -- Two passes: first all the underlines, then all the glosses, so a gloss is never covered
    -- by the underline of another word (the entries are grouped by word, not in page order).
    for _, entry in ipairs(self._draw_cache.entries) do
        if entry.fallback and not interlinear then
            paintBaselines(bb, entry.fallback, current_font)
        else
            for _, box in ipairs(entry.boxes or entry.fallback) do
                if box.h ~= 0 then
                    -- Dotted underline / bracket slightly below the baseline
                    -- FIX: integer y (getBaseline returns a fractional value)
                    if interlinear then
                        -- right under the text, not at the bottom of the (taller) line box
                        local natural, lead = lineMetrics(box.h, spacing)
                        local baseline = box.y + lead / 2 + natural * getFontAscenderRatio(current_font)
                        paintBracket(bb, box.x, math.floor(baseline) + Screen:scaleBySize(3), box.w)
                    else
                        local y_line = math.floor(getBaseline(box, current_font) + Screen:scaleBySize(1))
                        paintDotted(bb, box.x, y_line, box.w, Size.line.thick)
                    end
                end
            end
        end
    end

    if panel then
        local cache = self._draw_cache
        if not cache.panel_words then
            cache.panel_words = numberVocabularyEntries(cache.entries)
        end
        if #cache.panel_words > 0 then
            if not cache.panel then
                cache.panel, cache.panel_rows, cache.panel_margin = buildVocabularyPanel(self, cache.panel_words)
            end
            local number_face = Font:getFace("cfont", math.max(VOCAB_MIN_TRANSLATION_SIZE,
                math.floor(translation_size * 0.65)))
            for _, entry in ipairs(cache.entries) do
                local last_box
                for _, box in ipairs(entry.boxes or entry.fallback or {}) do
                    if box.h ~= 0 then last_box = box end
                end
                if last_box and entry.number then
                    paintWordNumber(bb, last_box, entry.number, number_face)
                end
            end
            if not cache.panel_hidden then
                local size = cache.panel:getSize()
                local x = cache.panel_margin
                local y = self._panel_user_y
                    and math.max(0, math.min(self._panel_user_y, Screen:getHeight() - size.h))
                    or panelPosition(cache.entries, size.h, cache.panel_margin)
                cache.panel:paintTo(bb, x, y)
                local face = Font:getFace("cfont", 16)
                local width = RenderText:sizeUtf8Text(0, Screen:getWidth(), face, "×", true, false).x
                local _, ascender = face.ftsize:getHeightAndAscender()
                RenderText:renderUtf8Text(bb, x + size.w - width - Screen:scaleBySize(9),
                    y + Screen:scaleBySize(4) + math.ceil(ascender), face, "×", true, false,
                    Blitbuffer.COLOR_BLACK)
                self._panel_rect = { x = x, y = y, w = size.w, h = size.h }
            end
        end
    elseif show_defs then
        for _, entry in ipairs(self._draw_cache.entries) do
            if not entry.fallback then
                -- Gloss: only on the first box of the word
                local first_box
                for _, box in ipairs(entry.boxes) do
                    if box.h ~= 0 then first_box = box; break end
                end
                if first_box then
                    -- The gloss is memoized in the entry (entries are rebuilt whenever
                    -- the page / font / layout change).
                    local gloss = entry.gloss
                    if gloss == nil then
                        local lkey = entry.text:lower()
                        gloss = self._tr_cache[lkey]
                        if not gloss then
                            local tr = getTranslation(self, entry.text)
                            if tr then
                                gloss = shortGloss(tr)
                                self._tr_cache[lkey] = gloss   -- cache only valid results
                            end
                        end
                        entry.gloss = gloss or false
                    end
                    -- FIX: an empty gloss ("" is truthy in Lua) used to paint an empty chip.
                    if gloss and gloss ~= "" then
                        entry.layout = entry.layout or {}
                        if interlinear then
                            -- the size depends on the room there is between the lines
                            local size = math.floor(interlinearPixelSize(first_box.h, spacing) * 1000
                                / Screen:scaleBySize(1000))
                            local face = getInterlinearFace(self, self.ui.document:getFontFace(),
                                math.max(VOCAB_MIN_TRANSLATION_SIZE, size))
                            paintInterlinear(bb, first_box, gloss, face, entry.layout, spacing)
                        else
                            paintGloss(bb, first_box, gloss, translation_face, entry.layout, translation_faux_bold)
                        end
                    end
                end
            end
        end
    end

    -- Persist any translation looked up during this paint (no-op if nothing new).
    savePersistedTranslations(self)
end
end
