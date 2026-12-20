local json = require("dkjson")
local datetime = require("driverforge.harness.datetime")
local xml = require("driverforge.harness.xml")

local encoding = { null = newproxy(false) }

local function jsonValue(value, arrays, symmetric, active)
  if value == encoding.null then
    return json.null
  end
  local kind = type(value)
  if kind == "string" or kind == "boolean" then
    return value
  end
  if kind == "number" and value == value and math.abs(value) < math.huge then
    return value
  end
  assert(kind == "table", "unsupported JSON value: " .. kind)
  assert(not active[value], "cannot encode a cyclic table")
  active[value] = true
  local result, keys, largest, count = {}, {}, 0, 0
  local array = arrays
  for key in pairs(value) do
    local index = type(key) == "number" and key > 0 and key % 1 == 0
    array = array and index
    if index then
      largest = math.max(largest, key)
    end
    count = count + 1
  end
  array = array and largest == count and count > 0
  for key, item in pairs(value) do
    local keyType = type(key)
    assert(keyType == "string" or keyType == "number", "unsupported JSON key: " .. keyType)
    if not array then
      key = keyType == "number" and symmetric and (":index:" .. tostring(key)) or tostring(key)
      assert(result[key] == nil, "duplicate JSON key " .. key)
      keys[#keys + 1] = key
    end
    result[key] = jsonValue(item, arrays, symmetric, active)
  end
  active[value] = nil
  if not array then
    table.sort(keys)
    setmetatable(result, { __jsontype = "object", __jsonorder = keys })
  end
  return result
end

local primitiveTags = { number = ":number:", string = ":string:", boolean = ":boolean:" }

local function encodeJSON(value, formatted, arrays, symmetric)
  local ok, result = pcall(function()
    local tag = primitiveTags[type(value)]
    local data = jsonValue(tag and { [tag] = value } or value, arrays, symmetric, {})
    return json.encode(data, { indent = formatted })
  end)
  if ok then
    return result
  end
  return nil, result
end

local function decodeJSONValue(value, preserveNull)
  if value == json.null then
    return preserveNull and encoding.null or {}
  end
  if type(value) ~= "table" then
    return value
  end
  local result = {}
  for key, item in pairs(value) do
    if type(key) == "string" then
      key = tonumber(key:match("^:index:(.+)$")) or key
    end
    result[key] = decodeJSONValue(item, preserveNull)
  end
  return result
end

local function decodeJSON(text, preserveNull)
  if type(text) ~= "string" then
    return nil, "expected JSON text"
  end
  local result, continuation, message = json.decode(text, 1, json.null)
  if message then
    return nil, message
  end
  if text:find("%S", continuation) then
    return nil, "unexpected data after JSON value"
  end
  if type(result) == "table" and result ~= json.null then
    local key, value = next(result)
    if key and not next(result, key) and primitiveTags[type(value)] == key then
      return value
    end
  end
  return decodeJSONValue(result, preserveNull)
end

local base64Alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local base64Indices = {}
for i = 1, #base64Alphabet do
  base64Indices[base64Alphabet:sub(i, i)] = i - 1
end

local function base64Char(value)
  return base64Alphabet:sub(value + 1, value + 1)
end

local function encodeBase64(input)
  assert(type(input) == "string", "expected binary or text data")
  local pieces = {}
  for i = 1, #input, 3 do
    local a, b, c = input:byte(i, i + 2)
    local low = (a % 4) * 16 + math.floor((b or 0) / 16)
    pieces[#pieces + 1] = base64Char(math.floor(a / 4)) .. base64Char(low) ..
      (b and base64Char((b % 16) * 4 + math.floor((c or 0) / 64)) or "=") ..
      (c and base64Char(c % 64) or "=")
  end
  return table.concat(pieces)
end

local function decodeBase64(input)
  assert(type(input) == "string", "expected Base64 text")
  input = input:gsub("%s", "")
  assert(#input % 4 == 0 and input:match("^[%w+/]*=?=?$"), "invalid Base64 data")
  local pieces = {}
  for i = 1, #input, 4 do
    local a, b, c, d = input:sub(i, i), input:sub(i + 1, i + 1), input:sub(i + 2, i + 2), input:sub(i + 3, i + 3)
    a, b, c, d = base64Indices[a], base64Indices[b], base64Indices[c], base64Indices[d]
    assert(a and b, "invalid Base64 data")
    pieces[#pieces + 1] = string.char(a * 4 + math.floor(b / 16))
    if c then
      pieces[#pieces + 1] = string.char((b % 16) * 16 + math.floor(c / 4))
    end
    if d then
      pieces[#pieces + 1] = string.char((c % 4) * 64 + d)
    end
  end
  return table.concat(pieces)
end

local function hexBytes(text)
  text = text:gsub("%s", "")
  assert(#text % 2 == 0 and not text:find("[^%x]"), "invalid hexadecimal data")
  return (text:gsub("%x%x", function(pair) return string.char(tonumber(pair, 16)) end))
end

local function bytesHex(text)
  return (text:gsub(".", function(byte) return ("%02x"):format(byte:byte()) end))
end

function encoding.encode(data, kind)
  kind = (kind or "NONE"):upper()
  assert(type(data) == "string", "expected binary or text data")
  if kind == "BASE64" then return encodeBase64(data) end
  if kind == "HEX" then return bytesHex(data) end
  if kind == "HEX_UPPER" then return bytesHex(data):upper() end
  assert(kind == "NONE", "unsupported encoding " .. kind)
  return data
end

function encoding.decode(data, kind)
  kind = (kind or "NONE"):upper()
  assert(type(data) == "string", "expected binary or text data")
  if kind == "BASE64" then return decodeBase64(data) end
  if kind == "HEX" or kind == "HEX_UPPER" then return hexBytes(data) end
  assert(kind == "NONE", "unsupported encoding " .. kind)
  return data
end

local function formatUUID(hex)
  return table.concat({ hex:sub(1, 8), hex:sub(9, 12), hex:sub(13, 16),
    hex:sub(17, 20), hex:sub(21, 32) }, "-"):lower()
end

local namespaces = {
  DNS = "6ba7b8109dad11d180b400c04fd430c8", URL = "6ba7b8119dad11d180b400c04fd430c8",
  OID = "6ba7b8129dad11d180b400c04fd430c8", X500DN = "6ba7b8149dad11d180b400c04fd430c8",
}

function encoding.uuid(harness, kind, value, namespace, name)
  kind = type(kind) == "string" and kind:upper()
  if kind == "NIL" then
    return formatUUID(string.rep("0", 32))
  elseif kind == "STRING" then
    if type(value) ~= "string" then
      return nil, "invalid UUID string"
    end
    value = value:match("^{(.*)}$") or value
    local hex = value:gsub("-", "")
    if #hex ~= 32 or hex:find("[^%x]") or (value ~= hex and value:lower() ~= formatUUID(hex)) then
      return nil, "invalid UUID string"
    end
    return formatUUID(hex)
  end

  local bytes, version
  if kind == "RANDOM" then
    bytes = {}
    for i = 1, 16 do
      bytes[i] = string.char(math.floor(harness:random() * 256))
    end
    bytes, version = table.concat(bytes), 4
  elseif kind == "NAME" then
    local digest = type(value) == "string" and value:lower()
    local prefix = namespaces[namespace]
    if (digest ~= "md5" and digest ~= "sha1") or not prefix or type(name) ~= "string" then
      return nil, "invalid UUID hash, namespace or name"
    end
    bytes = require("openssl").digest.digest(digest, hexBytes(prefix) .. name, true)
    version = digest == "md5" and 3 or 5
  else
    return nil, "unknown UUID type"
  end
  local versionByte = version * 16 + bytes:byte(7) % 16
  local variantByte = 128 + bytes:byte(9) % 64
  bytes = bytes:sub(1, 6) .. string.char(versionByte) .. bytes:sub(8, 8) ..
    string.char(variantByte) .. bytes:sub(10, 16)
  return formatUUID(bytesHex(bytes))
end

-- C4:hton_l and C4:ntoh_l reverse the byte order of a number's low 32 bits,
-- as on a little-endian controller, and return the result as 8 lowercase hex
-- digits: 0x12345678 gives "78563412", -1 gives "ffffffff". Both behave the
-- same, since swapping is its own inverse. Probed on a controller.
function encoding.swap32(value)
  if type(value) ~= "number" then
    error("val should be a number", 0)
  end
  local word = math.floor(value) % 4294967296
  local bytes = {}
  for i = 1, 4 do
    bytes[i] = word % 256
    word = math.floor(word / 256)
  end
  return ("%02x%02x%02x%02x"):format(bytes[1], bytes[2], bytes[3], bytes[4])
end

function encoding.register(mock, log)
  -- DriverWorks #json-interface-jsonencode
  mock("C4:JsonEncode", function(_, _, ...) return encodeJSON(...) end)
  -- DriverWorks #json-interface-jsondecode
  mock("C4:JsonDecode", function(_, _, ...) return decodeJSON(...) end)
  -- DriverWorks #miscellaneous-interface-base64encode
  mock("C4:Base64Encode", function(_, _, data) return encodeBase64(data) end, "1.6.0")
  -- DriverWorks #miscellaneous-interface-base64decode
  mock("C4:Base64Decode", function(_, _, data) return decodeBase64(data) end, "1.6.0")
  -- DriverWorks #helper-interface-tohex
  mock("C4:tohex", function(_, _, data) return hexBytes(data) end, "1.6.0")
  -- DriverWorks #miscellaneous-interface-htoh-2, which documents it as htoh_1
  mock("C4:hton_l", function(_, _, value) return encoding.swap32(value) end, "1.6.0")
  -- DriverWorks #miscellaneous-interface-ntoh-1, which documents it as ntoh_1
  mock("C4:ntoh_l", function(_, _, value) return encoding.swap32(value) end, "1.6.0")
  -- DriverWorks #helper-interface-hexdump
  mock("C4:hexdump", function(_, driver, data)
    for i = 1, #data, 8 do
      local bytes = data:sub(i, i + 7)
      local hex = bytesHex(bytes):upper():gsub("(%x%x)", "%1 "):sub(1, -2)
      log(driver, "print", ("%08X  %-23s  %s"):format(i - 1, hex, bytes:gsub("[^A-Za-z0-9]", ".")))
    end
  end, "1.6.0")
  -- DriverWorks #helper-interface-xmlescapestring
  mock("C4:XmlEscapeString", function(_, _, data) return xml.escape(data) end, "1.6.0")
  -- DriverWorks #helper-interface-parsexml
  mock("C4:ParseXml", function(_, _, data)
    local node, message = xml.parse(data)
    if not node then
      return nil, message
    end
    return xml.driverNode(node)
  end, "2.7.0")
  -- DriverWorks #helper-interface-uuid
  mock("C4:UUID", function(harness, _, ...) return encoding.uuid(harness, ...) end, "3.3.0")
  -- DriverWorks #miscellaneous-interface-parseiso8601datetime
  mock("C4:ParseIso8601DateTime", function(_, _, ...) return datetime.parseISO8601(...) end, "2.7.0")
  -- DriverWorks #helper-interface-tonumber_loc
  mock("C4:tonumber_loc", function(_, _, input, radix)
    if type(input) == "string" then
      input = input:gsub(",", ".")
    end
    return tonumber(input, radix)
  end, "1.6.0")
  -- DriverWorks #helper-interface-tostringlocalec
  mock("C4:ToStringLocaleC", function(_, _, number)
    assert(type(number) == "number", "expected a number")
    return (tostring(number):gsub(",", "."))
  end, "1.6.0")
end

return encoding
