--[[--
The LAN share server.

Follows KOReader's httpinspector plugin: LuaSocket, polled from the UI loop through
UIManager:insertZMQ (any object with waitEvent()), and on Kindle a hole is opened in
the firewall with iptables for the port, and closed again on stop. All routing and
token rules live in core/router.lua (unit-tested); this file only moves bytes.

Lifetime: started when the share screen opens, stopped when it closes, and after
5 minutes in any case. The device is kept awake while it runs.
--]]

local Device = require("device")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local socket = require("socket")

local router = require("wrapped/core/router")

local Server = {
    PORTS = { 8080, 8081, 8090, 8765 },
    LIFETIME = 5 * 60,
}
Server.__index = Server

local function read_file(path)
    local f = path and io.open(path, "rb")
    if not f then return nil end
    local s = f:read("*a")
    f:close()
    return s
end

local function random_token()
    local f = io.open("/dev/urandom", "rb")
    local bytes = f and f:read(12)
    if f then f:close() end
    if not bytes or #bytes < 12 then
        -- No urandom (should not happen on Linux): fall back to Lua's PRNG, reseeded.
        math.randomseed(os.time() + math.floor(os.clock() * 1e6))
        local t = {}
        for i = 1, 12 do t[i] = string.char(math.random(0, 255)) end
        bytes = table.concat(t)
    end
    return router.token(bytes)
end

--- The Kindle's IPv4 address on the LAN, or nil.
function Server.local_ip()
    local ok, ip = pcall(function()
        local NetInfo = require("ffi/netinfo")
        local ni = NetInfo:new()
        local best
        for _, iface in ipairs(ni:retrieve()) do
            if iface.ipv4 and not iface.ipv4:match("^127%.") then
                if iface.wireless or not best then best = iface.ipv4 end
            end
        end
        ni:free()
        return best
    end)
    if ok and ip then return ip end
    -- Fallback: the address the OS would use to reach the LAN (no packet is sent).
    local udp = socket.udp()
    if udp then
        udp:setpeername("192.168.0.1", 9)
        local addr = udp:getsockname()
        udp:close()
        if addr and addr ~= "0.0.0.0" then return addr end
    end
    return nil
end

local function firewall(port, open)
    if not Device:isKindle() then return end
    local flag = open and "-A" or "-D"
    os.execute(string.format("iptables %s INPUT -p tcp --dport %d -m conntrack --ctstate NEW,ESTABLISHED -j ACCEPT", flag, port))
    os.execute(string.format("iptables %s OUTPUT -p tcp --sport %d -m conntrack --ctstate ESTABLISHED -j ACCEPT", flag, port))
end

--- o: { web_dir, fonts_dir, json = function() -> string, cover = function(key) -> path, mime,
---      on_stop = function(reason) }
function Server:new(o)
    o = setmetatable(o or {}, self)
    o.token = random_token()
    return o
end

--- Starts listening. Returns the URL for the QR code, or nil, error.
function Server:start()
    local ip = Server.local_ip()
    if not ip then return nil, "no network address (is Wi-Fi connected?)" end
    local err
    for _, port in ipairs(self.PORTS) do
        local srv, e = socket.bind("*", port)
        if srv then
            self.sock, self.port = srv, port
            break
        end
        err = e
    end
    if not self.sock then return nil, "could not open a port: " .. tostring(err) end
    self.sock:settimeout(0)
    firewall(self.port, true)
    self.zmq = UIManager:insertZMQ(self)
    UIManager:preventStandby()
    self.running = true
    self.stop_task = function() self:stop("timeout") end
    UIManager:scheduleIn(self.LIFETIME, self.stop_task)
    self.url = string.format("http://%s:%d/?k=%s", ip, self.port, self.token)
    logger.info("Wrapped: share server on port", self.port)
    return self.url
end

function Server:stop(reason)
    if not self.running then return end
    self.running = false
    if self.stop_task then UIManager:unschedule(self.stop_task) end
    if self.zmq then UIManager:removeZMQ(self.zmq) end
    if self.sock then pcall(self.sock.close, self.sock) end
    firewall(self.port, false)
    UIManager:allowStandby()
    self.sock, self.zmq = nil, nil
    logger.info("Wrapped: share server stopped", reason or "")
    if self.on_stop then pcall(self.on_stop, reason) end
end

--- Sends all of `data`, in chunks, giving up after `timeout` seconds of no progress.
local function send_all(client, data, timeout)
    client:settimeout(timeout)
    local i = 1
    while i <= #data do
        local last, err, partial = client:send(data, i, math.min(#data, i + 65535))
        if last then
            i = last + 1
        elseif partial and partial >= i then
            i = partial + 1
        else
            return false, err
        end
    end
    return true
end

--- Polled by UIManager (insertZMQ). Serves at most one request per call.
function Server:waitEvent()
    if not self.running then return end
    local client = self.sock:accept()
    if not client then return end
    client:settimeout(1)
    local lines = {}
    while #lines < 64 do
        local line = client:receive("*l")
        if not line then break end
        lines[#lines + 1] = line
        if line == "" then break end
    end
    local ok, err = pcall(self.respond, self, client, table.concat(lines, "\r\n"))
    if not ok then logger.warn("Wrapped: share request failed:", err) end
    pcall(client.close, client)
end

function Server:respond(client, raw)
    local req = router.parse_request(raw)
    local res
    if not req then
        res = { status = 400, mime = "text/plain", body = "Bad Request" }
    else
        res = router.route(req, {
            token = self.token,
            page = function() return self.web_dir .. "/index.html" end,
            static = function(name) return self.web_dir .. "/" .. name end,
            font = function(name) return self.fonts_dir .. "/" .. name end,
            json = self.json,
            cover = self.cover,
        })
    end
    local body = res.body
    if res.file then
        body = read_file(res.file)
        if not body then res = { status = 404, mime = "text/plain" } body = "Not Found" end
    end
    body = body or ""
    local head = router.head(res.status, res.mime, #body)
    if req and req.method == "HEAD" then body = "" end
    send_all(client, head .. body, 5)
    -- A request is activity: push the auto-stop back so a slow phone is not cut off.
    if self.stop_task then
        UIManager:unschedule(self.stop_task)
        UIManager:scheduleIn(self.LIFETIME, self.stop_task)
    end
end

return Server
