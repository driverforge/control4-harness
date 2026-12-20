local Harness = require("driverforge.harness")
local openssl = require("openssl")
local fixture = "spec/fixtures/phase1-driver.lua"

local function call(driver, method, ...)
  return driver:ExecuteCommand(method, { n = select("#", ...), ... })
end

describe("DriverWorks crypto mocks", function()
  local driver
  before_each(function()
    driver = Harness.new({ blowfishKey = string.rep("\0", 16) }):Load({ driver = fixture })
  end)

  it("uses documented hashes, signing and key derivation", function()
    local hex = { return_encoding = "HEX" }
    assert.equals("3fa83003c1c41282cac40d71b680d85f981f1517e5ac4941bd871955aeecbfec",
      call(driver, "Hash", "SHA256", "Hello World, this is London calling", hex))
    local mac = "6402b5430d06db90c84e91a3ed605ba12964ff29e7bbd197b54109ac72aa58ce"
    assert.equals(mac, call(driver, "HMAC", "SHA256", "Super Secret Key", "Hello World, this is London calling", hex))
    assert.equals(mac, call(driver, "Sign", "HMAC", "SHA256", "Super Secret Key", "Hello World, this is London calling"))
    assert.equals("12675672222506b342f05c0406f43e2af944bcb4ba592bf45e1c7cebad0fcdee",
      call(driver, "PBKDF2", "SHA256", "My Voice Is My Passport", "NaCl is one of many", 100000, 32, hex))
    assert.same({ Size = 32 }, call(driver, "GetSupportedDigests").SHA256)
  end)

  it("signs with an RSA private key supplied by the test", function()
    local key = assert(openssl.pkey.new("RSA", 2048))
    local data = "basic driver payload"
    local signature = call(driver, "Sign", "RSA", "SHA256", key:export("pem"),
      data, { key_encoding = "PEM", return_encoding = "NONE" })
    assert.is_string(signature)
    assert.is_true(key:get_public():verify(data, signature, "SHA256"))
  end)

  it("applies the cipher's zero-padding to short keys and IVs", function()
    local ciphertext = "HMQ9QXyBFUBnTAXBl2zi6k6abipQYQjpc37B0nA3WaxK9vBNrqKKAEzIglxWkA46"
    local message = "Hello World, this is London calling"
    assert.equals(ciphertext, call(driver, "Encrypt", "AES-256-CBC", "Super Secret Key", "IV For C4",
      message, { return_encoding = "BASE64" }))
    assert.equals(message, call(driver, "Decrypt", "AES-256-CBC", "Super Secret Key", "IV For C4",
      ciphertext, { data_encoding = "BASE64" }))
    assert.same({ BlockSize = 16, KeyLength = 32, IVLength = 16 }, call(driver, "GetSupportedCiphers")["AES-256-CBC"])
    local result, message = call(driver, "Encrypt", "AES-256-CBC", string.rep("0", 33), "", "data")
    assert.is_nil(result)
    assert.matches("too long", message)
  end)

  it("converts binary formats and round trips aligned XXTEA and Blowfish blocks", function()
    assert.equals("00FF", call(driver, "Encode", "\000\255", "HEX_UPPER"))
    assert.equals("\000\255", call(driver, "Decode", "00ff", "HEX"))
    local testKey = string.rep("a1", 16)
    local data = "Control4 Rocks! "
    local encrypted = call(driver, "TEAEncrypt", data, testKey)
    assert.are_not.equal(data, encrypted)
    assert.equals(data, call(driver, "TEADecrypt", encrypted, testKey))
    local block = string.rep("\0", 8)
    local blowfish = call(driver, "blowfishEcbEncrypt", block)
    assert.equals("4ef997456198dd78", call(driver, "Encode", blowfish, "HEX"))
    assert.equals(block, call(driver, "blowfishEcbDecrypt", blowfish))
  end)
end)
