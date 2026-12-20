local encoding = require("driverforge.harness.encoding")
local openssl = require("openssl")
local values = require("driverforge.harness.values")

local crypto = {}

local function checked(fn)
  return function(...)
    local ok, result = pcall(fn, ...)
    if ok then
      return result
    end
    return nil, tostring(result)
  end
end

local function hash(_, _, digest, data, options)
  options = options or {}
  local bytes = encoding.decode(data, options.data_encoding)
  return encoding.encode(assert(openssl.digest.digest(digest, bytes, true)), options.return_encoding)
end

local function hmac(_, _, digest, key, data, options)
  options = options or {}
  local secret = encoding.decode(key, options.key_encoding)
  local bytes = encoding.decode(data, options.data_encoding)
  return encoding.encode(assert(openssl.hmac.hmac(digest, bytes, secret, true)), options.return_encoding)
end

local function derive(_, _, digest, password, salt, rounds, length, options)
  options = options or {}
  local decoded = encoding.decode(salt, options.salt_encoding)
  assert(type(rounds) == "number" and rounds >= 1 and rounds % 1 == 0, "invalid PBKDF2 iteration count")
  assert(type(length) == "number" and length >= 1 and length <= 64 and length % 1 == 0, "invalid PBKDF2 output length")
  local key
  if openssl.kdf.fetch then
    key = assert(openssl.kdf.derive("PBKDF2", {
      { name = "pass", data = password },
      { name = "salt", data = decoded },
      { name = "digest", data = digest },
      { name = "iter", data = rounds },
      { name = "pkcs5", data = 1 },
    }, length))
  else
    key = assert(openssl.kdf.derive(password, decoded, digest, rounds, length))
  end
  return encoding.encode(key, options.return_encoding)
end

local function sign(harness, driver, operation, digest, key, data, options)
  options = values.copy(options or {})
  options.return_encoding = options.return_encoding or "HEX"
  if operation:upper() == "HMAC" then
    assert(key ~= "", "HMAC signing requires a key")
    return hmac(harness, driver, digest, key, data, options)
  end
  assert(operation:upper() == "RSA", "unsupported signing operation")
  if (options.key_encoding or ""):upper() ~= "PEM" then
    key = encoding.decode(key, options.key_encoding)
  end
  local privateKey = assert(openssl.pkey.read(key, true), "invalid private key")
  local bytes = encoding.decode(data, options.data_encoding)
  local signature = assert(privateKey:sign(bytes, digest:gsub("_", "-")))
  return encoding.encode(signature, options.return_encoding)
end

local providers
local function legacyProvider()
  if openssl.provider and not providers then
    providers = { assert(openssl.provider.load("default")), assert(openssl.provider.load("legacy")) }
  end
end

local removedCipher = {
  BF = true, CAST = true, CAST5 = true, DES = true, IDEA = true,
  RC2 = true, RC4 = true, RC5 = true, SEED = true,
}

local function cipherFor(harness, algorithm)
  local name = algorithm:upper()
  local prefix = name:match("^[A-Z0-9]+")
  if removedCipher[prefix] then
    assert(values.older(harness.osVersion, { 4, 0, 0 }), "cipher requires a legacy Control4 OS")
    legacyProvider()
  end
  return assert(openssl.cipher.get(algorithm), "unknown cipher " .. name)
end

local function zeroPad(value, size)
  assert(#value <= size, "key or IV is too long")
  return value .. string.rep("\0", size - #value)
end

local function crypt(harness, encrypt, algorithm, rawKey, rawIV, rawData, options)
  options = options or {}
  local cipher = cipherFor(harness, algorithm)
  local info = cipher:info()
  local key = zeroPad(encoding.decode(rawKey, options.key_encoding), info.key_length)
  local iv = zeroPad(encoding.decode(rawIV or "", options.iv_encoding), info.iv_length)
  local data = encoding.decode(rawData, options.data_encoding)
  local result, message = cipher:cipher(encrypt, data, key, iv, options.padding ~= false)
  assert(result, type(message) == "string" and message or "cipher operation failed")
  return encoding.encode(result, options.return_encoding)
end

local function blowfish(harness, encrypt, block)
  local secret = harness.options.blowfishKey
  assert(type(secret) == "string" and #secret == 16, "configure a 16-byte Harness blowfishKey for the legacy ECB mock")
  assert(#block == 8, "Blowfish ECB expects an eight-byte block")
  legacyProvider()
  local cipher = assert(openssl.cipher.get("bf-ecb"))
  return assert(cipher:cipher(encrypt, block, secret, "", false))
end

local wordSize, delta = 4294967296, 2654435769
local xorNibble = {}
for a = 0, 15 do
  local row = {}
  xorNibble[a] = row
  for b = 0, 15 do
    local x, y, result = a, b, 0
    for digit = 0, 3 do
      if x % 2 ~= y % 2 then result = result + 2 ^ digit end
      x, y = math.floor(x / 2), math.floor(y / 2)
    end
    row[b] = result
  end
end

local function xor(a, b)
  local result, place = 0, 1
  for _ = 1, 8 do
    result = result + xorNibble[a % 16][b % 16] * place
    a, b, place = math.floor(a / 16), math.floor(b / 16), place * 16
  end
  return result
end

local function words(data)
  local result = {}
  for offset = 1, #data, 4 do
    local a, b, c, d = data:byte(offset, offset + 3)
    result[#result + 1] = a + b * 256 + c * 65536 + d * 16777216
  end
  return result
end

local function mixed(sum, y, z, key)
  local shiftPairs = xor(math.floor(z / 32), (y * 4) % wordSize) +
    xor(math.floor(y / 8), (z * 16) % wordSize)
  local keyPairs = xor(sum, y) + xor(key, z)
  return xor(shiftPairs % wordSize, keyPairs % wordSize)
end

local function tea(data, rawKey, encrypt)
  assert(type(data) == "string" and #data >= 8 and #data % 4 == 0, "XXTEA input must contain at least two aligned words")
  assert(type(rawKey) == "string" and #rawKey == 32, "XXTEA key must contain 32 hex digits")
  local key, buffer = words(encoding.decode(rawKey, "HEX")), words(data)
  assert(#key == 4, "XXTEA key must contain 32 hex digits")
  local size = #buffer
  local rounds = 6 + math.floor(52 / size)
  local sum = encrypt and 0 or (delta * rounds) % wordSize
  for _ = 1, rounds do
    if encrypt then sum = (sum + delta) % wordSize end
    local e = math.floor(sum / 4) % 4
    for step = 1, size do
      local i = encrypt and step or size - step + 1
      local y = buffer[i % size + 1]
      local z = buffer[(i - 2) % size + 1]
      local change = mixed(sum, y, z, key[xor((i - 1) % 4, e) + 1])
      buffer[i] = (buffer[i] + (encrypt and change or -change)) % wordSize
    end
    if not encrypt then sum = (sum - delta) % wordSize end
  end
  for i, word in ipairs(buffer) do
    buffer[i] = string.char(word % 256, math.floor(word / 256) % 256,
      math.floor(word / 65536) % 256, math.floor(word / 16777216))
  end
  return table.concat(buffer)
end

function crypto.register(mock)
  -- DriverWorks #encryption-interface-hash
  mock("C4:Hash", checked(hash), "1.6.0")
  -- DriverWorks #encryption-interface-hmac
  mock("C4:HMAC", checked(hmac), "1.6.0")
  -- DriverWorks #encryption-interface-pbkdf2
  mock("C4:PBKDF2", checked(derive), "1.6.0")
  -- DriverWorks #encryption-interface-sign
  mock("C4:Sign", checked(sign), "3.1.0")
  -- DriverWorks #encryption-interface-encrypt
  mock("C4:Encrypt", checked(function(harness, _, ...) return crypt(harness, true, ...) end), "1.6.0")
  -- DriverWorks #encryption-interface-decrypt
  mock("C4:Decrypt", checked(function(harness, _, ...) return crypt(harness, false, ...) end), "1.6.0")
  -- DriverWorks #encryption-interface-encode
  mock("C4:Encode", checked(function(_, _, ...) return encoding.encode(...) end), "1.6.0")
  -- DriverWorks #encryption-interface-decode
  mock("C4:Decode", checked(function(_, _, ...) return encoding.decode(...) end), "1.6.0")
  -- DriverWorks #encryption-interface-getsupportedciphers
  mock("C4:GetSupportedCiphers", function(harness)
    local supported = {}
    for _, algorithm in ipairs(openssl.cipher.list()) do
      local ok, cipher = pcall(cipherFor, harness, algorithm)
      if ok then
        local info = cipher:info()
        supported[algorithm:upper()] = { BlockSize = info.block_size, KeyLength = info.key_length, IVLength = info.iv_length }
      end
    end
    return supported
  end, "1.6.0")
  -- DriverWorks #encryption-interface-getsupporteddigests
  mock("C4:GetSupportedDigests", function()
    local supported = {}
    for _, algorithm in ipairs(openssl.digest.list()) do
      local ok, digest = pcall(openssl.digest.get, algorithm)
      if ok and digest then
        supported[algorithm:upper()] = { Size = digest:info().size }
      end
    end
    return supported
  end, "1.6.0")
  -- DriverWorks #miscellaneous-interface-teaencrypt
  mock("C4:TEAEncrypt", checked(function(_, _, data, key) return tea(data, key, true) end), "1.6.0")
  -- DriverWorks #miscellaneous-interface-teadecrypt
  mock("C4:TEADecrypt", checked(function(_, _, data, key) return tea(data, key, false) end), "1.6.0")
  -- DriverWorks #helper-interface-blowfishecbencrypt
  mock("C4:blowfishEcbEncrypt", checked(function(harness, _, data) return blowfish(harness, true, data) end), "1.6.0")
  -- DriverWorks #helper-interface-blowfishecbdecrypt
  mock("C4:blowfishEcbDecrypt", checked(function(harness, _, data) return blowfish(harness, false, data) end), "1.6.0")
end

return crypto
