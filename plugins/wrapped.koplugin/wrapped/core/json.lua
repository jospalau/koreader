--[[--
Small JSON encoder for the Wrapped result. Pure Lua, deterministic output
(object keys sorted) so cached files diff cleanly and tests can compare strings.
Empty tables encode as [] because every empty table in the result is a list.
Decoding on the device uses KOReader's rapidjson.
--]]

local json = {}

local ESCAPES = { ['"'] = '\\"', ["\\"] = "\\\\", ["\b"] = "\\b", ["\f"] = "\\f",
                  ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t" }

local function escape(s)
    return '"' .. s:gsub('[%c"\\]', function(c)
        return ESCAPES[c] or string.format("\\u%04x", c:byte())
    end) .. '"'
end

local function is_array(t)
    local n = #t
    if n == 0 then return next(t) == nil end
    for k in pairs(t) do
        if type(k) ~= "number" or k < 1 or k > n or k % 1 ~= 0 then return false end
    end
    return true
end

local encode

local function encode_number(v)
    if v ~= v or v == math.huge or v == -math.huge then return "null" end
    if v % 1 == 0 and math.abs(v) < 2 ^ 53 then return string.format("%d", v) end
    return string.format("%.14g", v)
end

encode = function(v, out)
    local ty = type(v)
    if v == nil then
        out[#out + 1] = "null"
    elseif ty == "boolean" then
        out[#out + 1] = tostring(v)
    elseif ty == "number" then
        out[#out + 1] = encode_number(v)
    elseif ty == "string" then
        out[#out + 1] = escape(v)
    elseif ty == "table" then
        if is_array(v) then
            out[#out + 1] = "["
            for i = 1, #v do
                if i > 1 then out[#out + 1] = "," end
                encode(v[i], out)
            end
            out[#out + 1] = "]"
        else
            local keys = {}
            for k in pairs(v) do keys[#keys + 1] = tostring(k) end
            table.sort(keys)
            out[#out + 1] = "{"
            for i, k in ipairs(keys) do
                if i > 1 then out[#out + 1] = "," end
                out[#out + 1] = escape(k)
                out[#out + 1] = ":"
                local val = v[k]
                if val == nil then val = v[tonumber(k)] end
                encode(val, out)
            end
            out[#out + 1] = "}"
        end
    else
        error("json: cannot encode a " .. ty)
    end
end

function json.encode(v)
    local out = {}
    encode(v, out)
    return table.concat(out)
end

return json
