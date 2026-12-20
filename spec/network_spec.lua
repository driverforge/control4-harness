local Harness = require("driverforge.harness")
local source = "spec/fixtures/network-driver.lua"

describe("network binding mocks", function()
  local harness, driver, endpoint
  before_each(function()
    harness = Harness.new({ project = { controllerAddress = "192.0.2.1" } })
    driver = harness:Load({ driver = source, name = "Network Driver" })
    endpoint = harness:Network(6001, 8080)
  end)

  it("records connection intent and sends only after the test connects the endpoint", function()
    assert.is_true(endpoint:ConnectRequested())
    assert.same({ DELIMITER = "\r\n", ipType = "TCP" }, endpoint:Options())
    assert.same({}, driver:ExecuteCommand("statuses"))
    driver:ExecuteCommand("SendToNetwork", { 6001, 8080, "while offline" })
    assert.same({}, endpoint:Received())
    assert.equals("C4:SendToNetwork", driver:Calls()[4].name)

    endpoint:Connect()
    endpoint:Connect()
    driver:ExecuteCommand("SendToNetwork", { 6001, 8080, "binary\0data" })
    assert.same({ "binary\0data" }, endpoint:Received())
    driver:ExecuteCommand("NetDisconnect", { 6001, 8080 })
    assert.is_false(endpoint:ConnectRequested())
    assert.same({ { 6001, 8080, "ONLINE" } }, driver:ExecuteCommand("statuses"))
    endpoint:Disconnect()
    assert.same({ { 6001, 8080, "ONLINE" }, { 6001, 8080, "OFFLINE" } }, driver:ExecuteCommand("statuses"))
  end)

  it("delivers framed messages and passes the source from OS 4.0 onward", function()
    endpoint:Connect()
    endpoint:Send("one\r", "192.0.2.10")
    assert.same({}, driver:ExecuteCommand("received"))
    endpoint:Send("\ntwo\r\nthree", "192.0.2.10")
    endpoint:Send("\r\n", "192.0.2.10")
    assert.same({
      { 6001, 8080, "one", "192.0.2.10" },
      { 6001, 8080, "two", "192.0.2.10" },
      { 6001, 8080, "three", "192.0.2.10" },
    }, driver:ExecuteCommand("received"))

    local older = Harness.new({ osVersion = "3.4.1" })
    local legacy = older:Load({ driver = source })
    local legacyEndpoint = older:Network(6001, 8080)
    legacyEndpoint:Connect()
    legacyEndpoint:Send("one\r\n", "192.0.2.10")
    assert.same({ { 6001, 8080, "one" } }, legacy:ExecuteCommand("received"))
  end)

  it("exposes addresses, connection records and outbound broadcast attempts", function()
    assert.equals("192.0.2.1", driver:ExecuteCommand("GetControllerNetworkAddress"))
    assert.equals("192.0.2.10", driver:ExecuteCommand("GetMyNetworkAddress"))
    endpoint:SetAddress("192.0.2.20")
    endpoint:SetAddress(nil)
    assert.same({ { 6001, true }, { 6001, false } }, driver:ExecuteCommand("addresses"))
    assert.is_nil(driver:ExecuteCommand("GetMyNetworkAddress"))
    endpoint:SetAddress("192.0.2.10")
    endpoint:Connect()
    local connection = driver:ExecuteCommand("GetNetworkConnections")[1]
    assert.equals(6001, connection.bindingid)
    assert.equals(8080, connection.port)
    assert.equals(1, connection.state)
    assert.equals("Network Driver", connection.name)

    local binding = driver:ExecuteCommand("GetNetworkBindingsByDevice", { 0 })[1]
    assert.equals(6001, binding.bindingid)
    assert.is_true(binding.isbound)
    driver:ExecuteCommand("SendBroadcast", { "probe", 123, 321 })
    driver:ExecuteCommand("SendWOL", { "00:0a:95:9d:68:16" })
    assert.same({
      { device = 1, data = "probe", port = 123, sourcePort = 321, kind = "broadcast" },
      { device = 1, mac = "00:0a:95:9d:68:16", port = 9, kind = "wol" },
    }, harness:Broadcasts())
  end)

  it("clears live connections and incomplete messages on restart", function()
    endpoint:Connect()
    endpoint:Send("partial")
    harness:RestartHost()
    assert.is_true(endpoint:ConnectRequested())
    assert.same({}, driver:ExecuteCommand("statuses"))
    assert.has_error(function() endpoint:Send("offline") end)
    endpoint:Connect()
    endpoint:Send("new\r\n")
    assert.equals("new", driver:ExecuteCommand("received")[1][3])
  end)
end)
