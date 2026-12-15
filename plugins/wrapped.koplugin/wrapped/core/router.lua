--[[--
HTTP request parsing and routing for the LAN share server. Pure Lua, no sockets,
so every rule here is unit-tested (tests/test_router.lua).

Security model (PROJECT.md section 9): the server lives only while the share screen
is open, on the local network. Reading history is private, so every route that
returns personal data (the page, wrapped.json, covers) requires the random token
from the QR code. Only GET/HEAD, only whitelisted paths, no directory listing,
no path is ever joined onto a filesystem path from user input.
--]]

local router = {}

local STATUS = {
    [200] = "OK", [400] = "Bad Request", [403] = "Forbidden", [404] = "Not Found",
    [405] = "Method Not Allowed", [500] = "Internal Server Error",
}

local MIME = {
    html = "text/html; charset=utf-8", js = "application/javascript; charset=utf-8",
    css = "text/css; charset=utf-8", json = "application/json; charset=utf-8",
    ttf = "font/ttf", otf = "font/otf", woff2 = "font/woff2",
    jpg = "image/jpeg", jpeg = "image/jpeg", png = "image/png", gif = "image/gif", svg = "image/svg+xml",
}
router.MIME = MIME

--- Public static files (no personal data): served without the token.
router.STATIC = { ["/app.js"] = "app.js", ["/style.css"] = "style.css", ["/cards.js"] = "cards.js" }

--- Fonts the phone page may load, by URL name.
router.FONTS = {
    ["Literata-Regular.ttf"] = true, ["Literata-Italic.ttf"] = true,
    ["Literata72pt-Black.ttf"] = true, ["Literata72pt-BlackItalic.ttf"] = true,
    ["Literata72pt-ExtraBoldItalic.ttf"] = true, ["Literata-ExtraBold.ttf"] = true,
    ["Inter-Medium.ttf"] = true, ["Inter-Bold.ttf"] = true,
}

local function unescape(s)
    s = s:gsub("+", " ")
    return (s:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end))
end

--- Parses "k=abc&x=1" into a table (first value wins).
function router.parse_query(q)
    local out = {}
    for pair in (q or ""):gmatch("[^&]+") do
        local k, v = pair:match("^([^=]*)=?(.*)$")
        k = unescape(k)
        if out[k] == nil then out[k] = unescape(v) end
    end
    return out
end

--- Parses the raw request head ("GET /x?y HTTP/1.1\r\nHost: ...\r\n\r\n").
--- Returns { method, path, query = {}, headers = {} } or nil, reason.
function router.parse_request(raw)
    if type(raw) ~= "string" or #raw > 16384 then return nil, "bad size" end
    local line = raw:match("^([^\r\n]*)")
    local method, target, version = line:match("^(%u+) (%S+) HTTP/(%d%.%d)$")
    if not method then return nil, "bad request line" end
    local path, query = target:match("^([^?#]*)%??([^#]*)")
    if not path or path:sub(1, 1) ~= "/" then return nil, "bad target" end
    local headers = {}
    for k, v in raw:gmatch("\n([%w%-]+):%s*([^\r\n]*)") do headers[k:lower()] = v end
    return { method = method, path = path, query = router.parse_query(query), headers = headers,
             version = version }
end

--- Compares two strings in time independent of where they differ.
function router.same(a, b)
    if type(a) ~= "string" or type(b) ~= "string" or #a ~= #b or #a == 0 then return false end
    local diff = 0
    for i = 1, #a do
        if a:byte(i) ~= b:byte(i) then diff = diff + 1 end
    end
    return diff == 0
end

--- Hex token from random bytes (e.g. 12 bytes of /dev/urandom -> 24 hex chars).
function router.token(bytes)
    return (bytes:gsub(".", function(c) return string.format("%02x", c:byte()) end))
end

local function text(status, body)
    return { status = status, mime = "text/plain; charset=utf-8", body = body or STATUS[status] or "" }
end

--- Routes a parsed request. env:
---   token          the session token
---   page()         -> path of web/index.html
---   static(name)   -> path of a web/ file named in router.STATIC
---   font(name)     -> path of a font named in router.FONTS
---   json()         -> the wrapped.json string
---   cover(key)     -> path, mime of the original cover, or nil
--- Returns { status, mime, body = string } or { status, mime, file = path }.
function router.route(req, env)
    if req.method ~= "GET" and req.method ~= "HEAD" then return text(405) end
    local path = req.path
    local authed = router.same(req.query.k, env.token)

    if path == "/" or path == "/index.html" then
        if not authed then return text(403, "This link has expired. Scan the code on your Kindle again.") end
        return { status = 200, mime = MIME.html, file = env.page() }
    end
    if router.STATIC[path] then
        return { status = 200, mime = MIME[path:match("%.(%w+)$")], file = env.static(router.STATIC[path]) }
    end
    local font = path:match("^/fonts/([%w%-]+%.ttf)$")
    if font then
        if not router.FONTS[font] then return text(404) end
        return { status = 200, mime = MIME.ttf, file = env.font(font) }
    end
    if path == "/wrapped.json" then
        if not authed then return text(403) end
        return { status = 200, mime = MIME.json, body = env.json() }
    end
    local key = path:match("^/cover/(%x+)%.jpg$")
    if key then
        if not authed then return text(403) end
        if #key ~= 32 then return text(404) end
        local file, mime = env.cover(key:lower())
        if not file then return text(404) end
        return { status = 200, mime = mime or MIME.jpg, file = file }
    end
    if path == "/favicon.ico" then return text(404, "") end
    return text(404)
end

--- The response head. Private data must not be cached by the phone's browser.
function router.head(status, mime, length)
    local lines = {
        "HTTP/1.0 " .. status .. " " .. (STATUS[status] or "Unknown"),
        "Content-Type: " .. (mime or "application/octet-stream"),
        "Content-Length: " .. length,
        "Cache-Control: no-store",
        "X-Content-Type-Options: nosniff",
        "Referrer-Policy: no-referrer",
        "Connection: close",
        "", "",
    }
    return table.concat(lines, "\r\n")
end

return router
