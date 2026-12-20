local Harness = require("driverforge.harness")
local fixture = "spec/fixtures/programming-driver.lua"

describe("driver programming mocks", function()
  local harness, driver, watcher, counter
  before_each(function()
    harness = Harness.new({ project = { devices = {
      [50] = { name = "Thermostat", variables = { [500] = 23 } },
    } } })
    driver = harness:Load({ driver = fixture, id = 25, events = { [8] = { name = "Static" } } })
    watcher = harness:Load({ driver = fixture, id = 26 })
    counter = driver:ExecuteCommand("counter")
  end)

  it("fires the initial notification and distinguishes own and external changes", function()
    assert.equals(1001, counter)
    watcher:ExecuteCommand("RegisterVariableListener", { 25, counter })
    driver:ExecuteCommand("SetVariable", { counter, 2 })
    assert.same({}, driver:ExecuteCommand("received"))
    watcher:ExecuteCommand("SetDeviceVariable", { 25, counter, 4 })
    assert.same({ { "own", "Count", "4" } }, driver:ExecuteCommand("received"))
    assert.same({
      { "watched", 25, counter, "0" },
      { "watched", 25, counter, "2" },
      { "watched", 25, counter, "4" },
    }, watcher:ExecuteCommand("received"))
    assert.same({ Count = "4" }, driver:Variables())
    assert.equals("4", watcher:ExecuteCommand("GetVariable", { 25, counter }))
    local record = watcher:ExecuteCommand("GetDeviceVariables", { 25 })[counter]
    assert.equals("INT", record.type)
    record.value = "mutated"
    assert.equals("4", watcher:ExecuteCommand("GetDeviceVariable", { 25, counter }))
  end)

  it("supports fixture variables and removes listeners after deletion and unregistration", function()
    watcher:ExecuteCommand("RegisterVariableListener", { 50, 500 })
    harness:SetDeviceVariable(50, 500, 24)
    watcher:ExecuteCommand("UnregisterVariableListener", { 50, 500 })
    harness:SetDeviceVariable(50, 500, 25)
    assert.same({
      { "watched", 50, 500, "23" },
      { "watched", 50, 500, "24" },
    }, watcher:ExecuteCommand("received"))
    driver:ExecuteCommand("SetVariableName", { counter, "Updated Count" })
    assert.same({ ["Updated Count"] = "0" }, driver:Variables())
    driver:ExecuteCommand("DeleteVariable", { counter })
    assert.is_nil(watcher:ExecuteCommand("GetDeviceVariable", { 25, counter }))
    assert.same({}, driver:Variables())
  end)

  it("names the device and variable when a listener's variable doesn't exist", function()
    local ok, err = pcall(watcher.ExecuteCommand, watcher, "RegisterVariableListener", { 50, 999 })
    assert.is_false(ok)
    assert.matches("variable 999 doesn't exist on device 50", err, 1, true)
  end)

  it("keeps variables across updates and resets them across host restarts", function()
    driver:ExecuteCommand("SetVariable", { counter, "7" })
    driver:Update()
    assert.same({ Count = "7" }, driver:Variables())
    assert.is_nil(driver:ExecuteCommand("counter"))
    harness:RestartHost()
    assert.same({ Count = "0" }, driver:Variables())
    assert.equals(1001, driver:ExecuteCommand("counter"))
  end)

  it("records declared events and dispatches device and system subscriptions", function()
    watcher:ExecuteCommand("RegisterDeviceEvent", { 25, 8 })
    watcher:ExecuteCommand("RegisterDeviceEvent", { 25, 9 })
    watcher:ExecuteCommand("RegisterDeviceEvent", { 50, 3 })
    watcher:ExecuteCommand("RegisterSystemEvent", { 48, 0 })
    watcher:ExecuteCommand("RegisterSystemEvent", { 48, 50 })
    driver:ExecuteCommand("DeleteEvent", { 8 })
    driver:ExecuteCommand("FireEvent", { "Static" })
    assert.is_true(driver:ExecuteCommand("AddEvent", { 9, "Dynamic", "Dynamic event" }))
    driver:ExecuteCommand("FireEventByID", { 9 })
    driver:ExecuteCommand("DeleteEvent", { 9 })
    driver:ExecuteCommand("FireEventByID", { 9 })
    harness:FireDeviceEvent(50, 3)
    harness:FireSystemEvent(48, 50, "online")
    watcher:ExecuteCommand("UnregisterAllDeviceEvents")
    watcher:ExecuteCommand("UnregisterAllSystemEvents")
    harness:FireDeviceEvent(50, 3)
    harness:FireSystemEvent(48, 50, "ignored")
    assert.same({
      { "device", 25, 8 }, { "device", 25, 9 }, { "device", 50, 3 }, { "system", "online" },
    }, watcher:ExecuteCommand("received"))
    assert.same({
      { id = 8, name = "Static", time = harness:Now() },
      { id = 9, name = "Dynamic", time = harness:Now() },
    }, driver:Events())
  end)
end)
