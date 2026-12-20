local Harness = require("driverforge.harness")
local fixture = "spec/fixtures/driver.lua"

local function load(harness)
  return harness:Load({ driver = fixture })
end

describe("Control4 Harness", function()
  it("runs lifecycle callbacks and keeps each driver's globals and modules isolated", function()
    local harness = Harness.new()
    local driver = harness:Load({ driver = fixture, init = false })
    local second = load(harness)

    assert.same({}, driver:Logs())
    driver:Init()
    driver:LateInit()
    assert.equals("init\tDIT_ADDING", driver:Logs()[1].message)
    assert.equals("late\tDIT_ADDING", driver:Logs()[2].message)
    assert.equals(1, driver:ExecuteCommand("state"))
    assert.equals(2, driver:ExecuteCommand("state"))
    assert.equals(1, second:ExecuteCommand("state"))
    assert.is_nil(_G.C4)
  end)

  it("runs on driver.xml's minimum OS and excludes newer C4 methods", function()
    local driver = load(Harness.new({ driverXml = "spec/fixtures/minimum-os.xml" }))
    assert.equals("3.2.2", driver:ExecuteCommand("version"))
    assert.is_false(driver:ExecuteCommand("hasTime"))
  end)

  it("records calls with their argument arity and returns callback values unchanged", function()
    local harness = Harness.new({ startTime = 946684800 })
    local driver = load(harness)
    local date = { driver:ExecuteCommand("time") }
    assert.equals(946684800000, date[1])
    assert.is_nil(date[2])
    assert.equals(0, date[3])
    assert.equals(946684800, date[4])
    assert.equals("2000-01-01", date[5])
    local calls = driver:Calls()
    assert.same({ name = "C4:GetTime", time = 946684800, arguments = { n = 0 } }, calls[3])
    calls[3].name = "changed"
    assert.equals("C4:GetTime", driver:Calls()[3].name)
  end)

  it("guards C4 and points missing calls to the extension file", function()
    local driver = load(Harness.new())
    driver:ExpectError("C4 is read%-only")
    driver:ExecuteCommand("readOnly")
    driver:ExpectError("C4:UnknownCall.*spec/harness_ext%.lua")
    driver:ExecuteCommand("unmocked")
    assert.equals(2, #driver:Errors())
    assert.equals("C4:UnknownCall", driver:Calls()[3].name)
    driver:Verify()
  end)

  it("records the undocumented Statsd metrics calls without failing", function()
    local driver = load(Harness.new())
    driver:ExecuteCommand("metrics")
    assert.equals(0, #driver:Errors())
    local reported = {}
    for _, call in ipairs(driver:Calls()) do
      if call.name:find("^C4:Statsd") then
        reported[#reported + 1] = { call.name, call.arguments[2], call.arguments[3] }
      end
    end
    assert.same({ { "C4:StatsdCounter", "RX", 1 }, { "C4:StatsdString", "Error_RX", "timeout" } }, reported)
  end)

  it("says why a call it has no built-in mock for failed, and suggests a likely name", function()
    local driver = load(Harness.new())
    local messages = {}
    for _, command in ipairs({ "unmocked", "typo", "documentedUnmocked" }) do
      driver:ExpectError(".")
      driver:ExecuteCommand(command)
      local errors = driver:Errors()
      messages[command] = tostring(errors[#errors].message or errors[#errors])
    end
    assert.matches("Harness can't find C4:UnknownCall: it isn't in the DriverWorks reference", messages.unmocked, 1, true)
    assert.matches("Check the name.", messages.unmocked, 1, true)
    assert.matches("Did you mean C4:SetTimer?", messages.typo, 1, true)
    assert.matches("C4:GetZigbeeEUID is in the DriverWorks reference, but Harness doesn't have a built-in mock for it yet.",
      messages.documentedUnmocked, 1, true)
    for _, message in pairs(messages) do
      assert.matches("spec/harness_ext.lua with Harness.Mock: https://docs.driverforge.com/cli/harness#mocking-a-call",
        message, 1, true)
    end
    driver:Verify()
  end)

  it("installs extension mocks only for its own tests", function()
    local driver = load(Harness.new({
      extension = "spec/fixtures/extension.lua",
      fixtureValue = "my reply",
    }))
    assert.equals("my reply", driver:ExecuteCommand("extension"))
    local other = load(Harness.new())
    other:ExpectError("Harness can't find C4:FixtureExtension")
    other:ExecuteCommand("extension")
    other:Verify()
  end)

  it("can expose a specific API surface and override a method for one test", function()
    local harness = Harness.new({ startTime = 0, methods = { GetTime = true } })
    local driver = harness:Load({ driver = fixture, init = false })
    local c4 = driver:Global("C4")
    local getTime = c4.GetTime
    assert.is_nil(c4.GetVersionInfo)
    assert.equals(0, getTime(c4))
    harness:Mock("C4:GetTime", function() return 123 end)
    assert.equals(123, c4:GetTime())
    assert.equals(0, getTime(c4))
  end)

  it("keeps asynchronous work and timer deadlines independent of wall time", function()
    local harness = Harness.new()
    local driver = load(harness)
    driver:ExecuteCommand("timers")
    assert.equals(3, #harness:Timers())
    assert.equals(4, #harness:Pending())
    local first = harness:Timers()[2]
    first:Hold()
    harness:SetDateTime(946685800)
    assert.equals(2, #driver:Logs())
    harness:AdvanceClock(10)
    assert.equals("async", driver:Logs()[3].message)
    assert.equals("repeat\t0", driver:Logs()[4].message)
    assert.equals("second", driver:Logs()[5].message)
    first:Release()
    harness:AdvanceClock(10)
    assert.equals("next async", driver:Logs()[6].message)
    assert.equals("first", driver:Logs()[7].message)
    assert.same({}, harness:Pending())
    local time, _, tick = driver:ExecuteCommand("time")
    assert.equals(946685800020, time)
    assert.equals(20, tick)
  end)

  it("keeps immediate and explicitly saved state distinct across host restarts", function()
    local harness = Harness.new()
    local driver = load(harness)
    local peer = load(harness)
    driver:SetProperty("Status", "ready")
    driver:ExecuteCommand("save", { value = { flag = true } })
    harness:SaveState()
    driver:ExecuteCommand("save", { value = { flag = false } })
    driver:ExecuteCommand("timers")
    harness:RestartHost()

    local persisted, saved, registry = driver:ExecuteCommand("read")
    assert.same({ flag = false }, persisted)
    assert.same({ flag = "mutated" }, saved)
    assert.same({ flag = false }, registry)
    local peerPersisted, peerSaved, peerRegistry = peer:ExecuteCommand("read")
    assert.is_nil(peerPersisted)
    assert.is_nil(peerSaved)
    assert.same(registry, peerRegistry)
    assert.equals("ready", driver:Properties().Status)
    assert.equals("late\tDIT_STARTUP", driver:Logs()[#driver:Logs()].message)
    assert.same({}, harness:Pending())
  end)

  it("records the driver's sends on the proxy endpoint", function()
    local harness = Harness.new()
    local driver = load(harness)
    local proxy = harness:Proxy(5001)
    local params = { active = true }
    proxy:Send("POWER", params)
    params.active = false
    assert.same({ "POWER_DONE" }, proxy:ReceivedCommands())
    assert.same({ active = true }, proxy:Received()[1].params)
    assert.equals("NOTIFY", proxy:Received()[1].message)
    assert.equals("C4:SendToProxy", driver:Calls()[3].name)
  end)
end)
