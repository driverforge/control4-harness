local Harness = require("driverforge.harness")
local lfs = require("lfs")
local replay = require("parity.replay")
local values = require("driverforge.harness.values")
local xml = require("driverforge.harness.xml")

describe("the parity probe driver package", function()
  it("declares a room-addable Combo Driver with its own proxy name", function()
    local driver = assert(xml.parse(assert(values.read("parity/probe/driver.xml"))))
    local manifest = assert(xml.parse(assert(values.read("parity/probe/manifest.c4zproj"))))
    local name = manifest.Attributes.name
    local proxies = xml.child(driver, "proxies")
    local proxy = xml.child(proxies, "proxy")
    assert.equals("devicedata", driver.Name)
    assert.equals(name, xml.text(driver, "name"))
    assert.equals("false", xml.text(driver, "agent"))
    assert.equals("true", xml.text(driver, "combo"))
    assert.equals("1", proxies.Attributes.qty)
    assert.equals(1, #proxies.ChildNodes)
    assert.equals(name, proxy.Attributes.name)
    assert.equals(name, proxy.Value)
    assert.equals("driver.lua", xml.child(xml.child(driver, "config"), "script").Attributes.file)
  end)
end)

describe("the parity probe under Harness", function()
  it("records runtime observations, writes and the state seen after restart", function()
    local harness = Harness.new({ osVersion = "4.3.2" })
    local probe = harness:Load({
      driver = "parity/probe/driver.lua",
      xml = "parity/probe/driver.xml",
    })
    probe:ExecuteCommand("LUA_ACTION", { ACTION = "WRITE_STATE" })
    harness:SaveState()
    probe:ExecuteCommand("WRITE_STATE")
    harness:RestartHost()
    local records = {}
    for _, log in ipairs(probe:Logs("print")) do
      records[replay.record(log.message)] = true
    end
    assert.is_true(records["HARNESS_PARITY lua.version=Lua 5.1"])
    assert.is_true(records["HARNESS_PARITY lua.tableUnpack=nil"])
    assert.is_true(records["HARNESS_PARITY lua.c4Type=userdata"])
    assert.is_true(records["HARNESS_PARITY init.reason=DIT_STARTUP"])
    assert.is_true(records["HARNESS_PARITY init.property=initial"])
    assert.is_true(records["HARNESS_PARITY init.persisted=written again"])
    assert.is_true(records["HARNESS_PARITY init.persistData=written"])
    assert.is_true(records["HARNESS_PARITY init.property=written again"])
    assert.is_true(records["HARNESS_PARITY property.callbackCount=0"])
  end)

  it("reconstructs parity record order when Anvil returns equal timestamps out of order", function()
    local lines = {
      "t0 PARITY_SEQ DIT_ADDING/2 HARNESS_PARITY lua.version=Lua 5.1",
      "t0 PARITY_SEQ DIT_ADDING/1 HARNESS_PARITY init.reason=DIT_ADDING",
      "t1 PARITY_SEQ DIT_STARTUP/1 HARNESS_PARITY init.reason=DIT_STARTUP",
    }
    local function capture()
      local i = 0
      return replay.capture(function()
        i = i + 1
        return lines[i]
      end)
    end
    assert.same({
      "HARNESS_PARITY init.reason=DIT_ADDING",
      "HARNESS_PARITY lua.version=Lua 5.1",
      "HARNESS_PARITY init.reason=DIT_STARTUP",
    }, capture())
    table.remove(lines, 2)
    assert.has_error(capture, "missing parity record DIT_ADDING/1")
  end)

  it("records offline return arity and exercises the update path", function()
    local records = table.concat(replay.run("4.3.0.766029-res", true), "\n")
    assert.truthy(records:find("HARNESS_PARITY director.version=4.3.0.766029-res", 1, true))
    assert.truthy(records:find("HARNESS_PARITY offline.sendOk=true", 1, true))
    assert.truthy(records:find("HARNESS_PARITY offline.returnCount=0", 1, true))
    assert.truthy(records:find("HARNESS_PARITY init.variableId=1001", 1, true))
    assert.truthy(records:find("HARNESS_PARITY init.reason=DIT_UPDATING", 1, true))
    assert.truthy(records:find("HARNESS_PARITY lateInit.persisted=written again", 1, true))
  end)

  local recordings = "parity/recordings"
  local function readRecords(filename)
    local records = {}
    for line in io.lines(recordings .. "/" .. filename) do
      assert.equals(line, replay.record(line))
      records[#records + 1] = line
    end
    return records
  end

  local function compare(expected, actual)
    for index = 1, math.max(#expected, #actual) do
      assert.equals(expected[index], actual[index], ("first difference at line %d"):format(index))
    end
  end

  local directorRuntime = {
    ["lua.stringPack"] = "function",
    ["lua.stringUnpack"] = "function",
    ["lua.jit"] = "table",
    ["lua.jitVersion"] = "LuaJIT 2.1.1700206165",
  }
  local version = "4.3.0.766029-res"

  it("matches the real offline send and write readback before the restart", function()
    local actions = {}
    for _, record in ipairs(replay.run(version, true, "actions")) do
      local key = record:match("^HARNESS_PARITY ([%w.]+)=")
      -- The original build lacked the explicit call records and variable readback.
      if not key:match("^call%.") and key ~= "write.variable" and key ~= "read.variable" then
        actions[#actions + 1] = record
      end
    end
    compare(readRecords(version .. "-actions.txt"), actions)
  end)

  it("records call inputs, errors and asynchronous completion", function()
    local records = table.concat(replay.calls(version), "\n")
    assert.truthy(records:find('call.json.readback=(7,true,"x",false)', 1, true))
    assert.truthy(records:find('call.zeroTimer.error=', 1, true))
    assert.truthy(records:find('call.async.callback=(true,0)', 1, true))
    assert.truthy(records:find('call.timer.callback=(true,"userdata",0)', 1, true))
    assert.truthy(records:find('call.timer.legacyCallbacks=0', 1, true))
  end)

  local function withoutRuntimeDifferences(records, observed)
    local result = {}
    for _, record in ipairs(records) do
      local key, value = record:match("^HARNESS_PARITY ([%w.]+)=(.*)$")
      if not directorRuntime[key] then
        result[#result + 1] = record
      elseif observed then
        assert.equals(directorRuntime[key], value, key)
        observed[key] = value
      end
    end
    return result
  end

  for _, phase in ipairs({ "restart", "update" }) do
    it("matches real Director state after a driver " .. phase, function()
      local recorded = readRecords(version .. "-" .. phase .. ".txt")
      local observed = {}
      compare(
        withoutRuntimeDifferences(recorded, observed),
        withoutRuntimeDifferences(replay.run(version, true, phase))
      )
      assert.same(directorRuntime, observed)
    end)
  end

  local function expectedCalls(recordingVersion, records)
    if recordingVersion ~= version then return records end
    local messages = {
      ['HARNESS_PARITY call.invalidJson.returns=(nil,"Failed to parse: Missing a name for object member.")'] =
        'HARNESS_PARITY call.invalidJson.returns=(nil,"unterminated object at line 1, column 1")',
      ['HARNESS_PARITY call.zeroTimer.error=("Invalid argument value")'] =
        'HARNESS_PARITY call.zeroTimer.error=("timer delay must be positive and finite")',
    }
    for index, record in ipairs(records) do
      if messages[record] then
        records[index] = messages[record]
        messages[record] = nil
      end
    end
    assert.same({}, messages, "missing a documented Director error message")
    return records
  end

  for filename in lfs.dir(recordings) do
    local recordingVersion, save = filename:match("^(%d[%w.%-]*)%-(%l+)%.log$")
    if filename:match("%.log$") then
      assert(recordingVersion and (save == "saved" or save == "unsaved" or save == "calls"),
        "invalid recording name: " .. filename)
      it("matches the controller recording " .. filename, function()
        local records = readRecords(filename)
        if save == "calls" then
          compare(expectedCalls(recordingVersion, records), replay.calls(recordingVersion))
        else
          compare(records, replay.run(recordingVersion, save == "saved"))
        end
      end)
    end
  end
end)
