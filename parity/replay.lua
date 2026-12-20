local Harness = require("driverforge.harness")

local replay = {}

function replay.record(line)
  return line:match("(HARNESS_PARITY [%w.]+=[^\r\n]*)")
end

function replay.capture(lines)
  local groups, byPhase, unsequenced = {}, {}, {}
  for line in lines do
    local record = replay.record(line)
    if record then
      local phase, index = line:match("PARITY_SEQ ([%w_]+)/(%d+) HARNESS_PARITY ")
      if index then
        index = tonumber(index)
        local group = byPhase[phase]
        if not group then
          group = { phase = phase, records = {}, count = 0 }
          groups[#groups + 1], byPhase[phase] = group, group
        end
        assert(not group.records[index], ("duplicate parity record %s/%d"):format(phase, index))
        group.records[index], group.count = record, group.count + 1
      else
        unsequenced[#unsequenced + 1] = record
      end
    end
  end
  if #groups == 0 then
    assert(#unsequenced > 0, "no HARNESS_PARITY records in input")
    return unsequenced
  end
  assert(#unsequenced == 0, "cannot mix sequenced and unsequenced parity records")
  local records = {}
  for _, group in ipairs(groups) do
    for index = 1, group.count do
      records[#records + 1] = assert(group.records[index], ("missing parity record %s/%d"):format(group.phase, index))
    end
  end
  return records
end

function replay.callRecords(records)
  local calls = {}
  for _, record in ipairs(records) do
    if record:match("^HARNESS_PARITY call%.") then calls[#calls + 1] = record end
  end
  return calls
end

local function loadProbe(version)
  local osVersion = assert(version:match("^(%d+%.%d+%.%d+[.%d]*)"), "expected the Director version")
  local harness = Harness.new({
    osVersion = osVersion,
    versionInfo = { version = version },
    extension = false,
  })
  local driver = harness:Load({
    driver = "parity/probe/driver.lua",
    xml = "parity/probe/driver.xml",
  })
  return harness, driver
end

local function recordsFrom(driver, first)
  driver:Verify()
  local records = {}
  local logs = driver:Logs("print")
  for index = first, #logs do
    local record = replay.record(logs[index].message)
    if record then records[#records + 1] = record end
  end
  return records
end

function replay.calls(version)
  local harness, driver = loadProbe(version)
  driver:ExecuteCommand("LUA_ACTION", { ACTION = "PROBE_CALLS" })
  harness:AdvanceClock(100)
  return replay.callRecords(recordsFrom(driver, 1))
end

function replay.run(version, saveBeforeRestart, phase)
  local harness, driver = loadProbe(version)
  local function action(name)
    driver:ExecuteCommand("LUA_ACTION", { ACTION = name })
  end

  local beforeActions = #driver:Logs("print")
  action("OFFLINE_SEND")
  action("WRITE_STATE")
  action("READ_STATE")
  if phase == "actions" then return recordsFrom(driver, beforeActions + 1) end
  if saveBeforeRestart then harness:SaveState() end
  local first = phase == "restart" and #driver:Logs("print") + 1 or 1
  harness:RestartHost()
  action("READ_STATE")
  if phase ~= "restart" then
    action("WRITE_STATE")
    if phase == "update" then first = #driver:Logs("print") + 1 end
    driver:Update()
    action("READ_STATE")
  end
  return recordsFrom(driver, first)
end

return replay
