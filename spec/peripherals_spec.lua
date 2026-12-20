local Harness = require("driverforge.harness")
local openssl = require("openssl")
local fixture = "spec/fixtures/peripheral-driver.lua"

describe("serial, IR, ping and certificate interfaces", function()
  it("records serial and IR output and delivers binary serial data", function()
    local harness = Harness.new()
    local driver = harness:Load({ driver = fixture })
    local serial = harness:Serial(1)
    serial:Send("binary\000data")
    assert.same({ "binary\000data" }, serial:Received())
    driver:ExecuteCommand("SendIR", { 2, 8 })
    driver:ExecuteCommand("SendIRStart", { 5001, 2, 9 })
    driver:ExecuteCommand("SendIRStop", { 5001, 2, 9 })
    assert.same({
      { device = 1, time = harness:Now(), kind = "send", binding = 2, code = 8 },
      { device = 1, time = harness:Now(), kind = "start", binding = 2, code = 9, proxy = 5001 },
      { device = 1, time = harness:Now(), kind = "stop", binding = 2, code = 9, proxy = 5001 },
    }, harness:IRCommands())
  end)

  it("lets the test answer ping requests and reports timeouts asynchronously", function()
    local harness = Harness.new()
    local driver = harness:Load({ driver = fixture })
    harness:Ping():Respond("device.test", true, nil, 10)
    driver:ExecuteCommand("ping", { endpoint = "device.test", rounds = 2 })
    assert.same({ { endpoint = "device.test", rounds = 2, device = 1 } }, harness:Ping():Requests())
    assert.is_nil(driver:ExecuteCommand("outcome"))
    harness:AdvanceClock(10)
    assert.same({ true }, driver:ExecuteCommand("outcome"))
    driver:ExecuteCommand("ping", { endpoint = "unreachable.test", rounds = 1 })
    harness:AdvanceClock(5000)
    assert.same({ false, "ping timed out" }, driver:ExecuteCommand("outcome"))
    assert.same({}, harness:Pending())
  end)

  it("lets tests supply deterministic key-generation and export results", function()
    local key = openssl.pkey.new("rsa", 2048)
    local subject = openssl.x509.name.new({ { commonName = "harness.test" } })
    local request = openssl.x509.req.new(subject, key)
    local certificate = openssl.x509.new(1, request)
    certificate:validat(1790000000, 1900000000)
    certificate:sign(key, certificate)
    local exported = assert(openssl.pkcs12.export(certificate, key, "fixture"))
    local harness = Harness.new()
    local driver = harness:Load({ driver = fixture, certificateReplies = {
      GenerateCSR_RSA = { "csr", "public", "private" },
      GenerateCSR_ECC = function(_, curve) return "csr", curve end,
      WritePKCS12 = { exported },
    } })
    assert.same({ "csr", "public", "private" },
      { driver:ExecuteCommand("GenerateCSR_RSA", { "SHA256", 2048, "/CN=harness.test" }) })
    assert.same({ "csr", "prime256v1" },
      { driver:ExecuteCommand("GenerateCSR_ECC", { "SHA256", "prime256v1", "/CN=harness.test" }) })
    assert.is_true((driver:ExecuteCommand("WritePKCS12", { "fixture.p12", "fixture" })))
    local success, cert, private = driver:ExecuteCommand("LoadPKCS12", { "fixture.p12", "fixture" })
    assert.is_true(success)
    assert.equals(certificate:export("pem"), cert)
    assert.is_string(private)
    assert.is_false((driver:ExecuteCommand("LoadPKCS12", { "fixture.p12", "incorrect" })))
  end)

  it("drives password and notification attachment callbacks", function()
    local driver = Harness.new():Load({ driver = fixture })
    assert.equals("6001:443", driver:GetPrivateKeyPassword(6001, 443))
    assert.equals("aW1hZ2UgZGF0YQ==", driver:NotificationAttachment("bytes"))
    assert.equals("snapshot.jpg", driver:NotificationAttachment("file"))
    assert.equals("https://device.test/snapshot", driver:NotificationAttachment("url"))
    assert.is_false(driver:ExecuteCommand("finished"))
    driver:FinishNotificationAttachment()
    assert.is_true(driver:ExecuteCommand("finished"))
  end)
end)
