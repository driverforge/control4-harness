local propertyChanges = 0
local legacyCallbacks = 0
local key = "harness_parity"
local variableName = "Harness Probe Value"
local variableId
local phase, sequence = "beforeInit", 0

ParityLog = {}

function ParityLog.Info(message)
  print(message)
end

local function record(label, value)
  sequence = sequence + 1
  ParityLog.Info(("PARITY_SEQ %s/%d HARNESS_PARITY %s=%s"):format(phase, sequence, label, tostring(value)))
end

local function tuple(...)
  local parts = {}
  for index = 1, select("#", ...) do
    local value = select(index, ...)
    local kind = type(value)
    if kind == "string" then
      parts[index] = string.format("%q", value)
    elseif kind == "number" or kind == "boolean" or kind == "nil" then
      parts[index] = tostring(value)
    else
      parts[index] = "<" .. kind .. ">"
    end
  end
  return "(" .. table.concat(parts, ",") .. ")"
end

local function observe(case, method, ...)
  local label = "call." .. case
  record(label .. ".method", "C4:" .. method)
  record(label .. ".inputs", tuple(...))
  local function finish(ok, ...)
    if ok then
      record(label .. ".returns", tuple(...))
      return ...
    end
    local message = tostring((...)):gsub("^[^\n]-:%d+: ", "")
    record(label .. ".error", tuple(message))
  end
  return finish(pcall(C4[method], C4, ...))
end

local function probeCalls()
  record("call.director.version", C4:GetVersionInfo().version)

  -- DriverWorks #json-interface-jsondecode
  local input = '{"items":[7,null,"x"],"enabled":false}'
  local decoded = observe("json", "JsonDecode", input, true)
  if type(decoded) == "table" and type(decoded.items) == "table" then
    record("call.json.readback", tuple(decoded.items[1],
      c4json ~= nil and decoded.items[2] == c4json.null, decoded.items[3], decoded.enabled))
  end
  observe("invalidJson", "JsonDecode", "{")

  -- DriverWorks #helper-interface-callasync and #timer-interface-settimer
  local asyncReturned, timer = false
  observe("async", "CallAsync", function(...)
    record("call.async.callback", tuple(asyncReturned, select("#", ...)))
  end)
  asyncReturned = true
  timer = observe("timer", "SetTimer", 100, function(handle, ...)
    record("call.timer.callback", tuple(handle == timer, type(handle), select("#", ...)))
    record("call.timer.legacyCallbacks", legacyCallbacks)
  end, false)
  observe("zeroTimer", "SetTimer", 0, function()
    record("call.zeroTimer.callback", "fired")
  end, false)
end

local function readState(stage, late)
  -- DriverWorks #persistence-interface-persistgetvalue and
  -- #miscellaneous-interface-persistdata
  record(stage .. ".persisted", C4:PersistGetValue(key))
  record(stage .. ".persistData", PersistData[key])
  record(stage .. ".property", Properties["Probe Value"])
  if late then
    if type(variableId) == "number" then
      -- DriverWorks #variable-interface-getvariable
      record(stage .. ".variable", C4:GetVariable(C4:GetDeviceID(), variableId))
    else
      -- DriverWorks Variable Table. A retained variable cannot be added again.
      record(stage .. ".variable", Variables and Variables[variableName])
    end
  end
end

-- DriverWorks #miscellaneous-interface-ondriverinit
function OnDriverInit(reason)
  phase = tostring(reason)
  record("init.reason", reason)
  record("lua.version", _VERSION)
  record("lua.stringPack", type(string.pack))
  record("lua.stringUnpack", type(string.unpack))
  record("lua.tableUnpack", type(table.unpack))
  record("lua.jit", type(jit))
  record("lua.jitVersion", jit and jit.version)
  record("lua.c4Type", type(C4))
  -- DriverWorks #variable-interface-addvariable
  local first, second = C4:AddVariable(variableName, "initial", "STRING")
  record("init.addVariableReturns", tostring(first) .. "," .. tostring(second))
  local created = second
  variableId = first
  if type(first) == "boolean" then
    created, variableId = first, second
  end
  record("init.variableId", variableId)
  record("init.variableCreated", created)
  readState("init")
end

-- DriverWorks #miscellaneous-interface-ondriverlateinit
function OnDriverLateInit(reason)
  record("lateInit.reason", reason)
  record("director.version", C4:GetVersionInfo().version)
  readState("lateInit", true)
end

-- DriverWorks #properties-interface-onpropertychanged
function OnPropertyChanged(name)
  if name == "Probe Value" then
    propertyChanges = propertyChanges + 1
    record("property.callback", Properties[name])
  end
end

-- DriverWorks #timer-interface-settimer documents that SetTimer bypasses this.
function OnTimerExpired()
  legacyCallbacks = legacyCallbacks + 1
  record("call.legacyTimer.callback", legacyCallbacks)
end

-- DriverWorks #director-command-interface-executecommand
function ExecuteCommand(command, params)
  if command == "LUA_ACTION" then
    command = params.ACTION
  end
  if command == "READ_STATE" then
    readState("read", true)
    record("property.callbackCount", propertyChanges)
  elseif command == "WRITE_STATE" then
    local value = C4:PersistGetValue(key) == "written" and "written again" or "written"
    -- DriverWorks #persistence-interface-persistsetvalue
    observe("persistSet", "PersistSetValue", key, value)
    PersistData[key] = value
    -- DriverWorks #properties-interface-updateproperty
    observe("updateProperty", "UpdateProperty", "Probe Value", value)
    -- DriverWorks #variable-interface-setvariable
    observe("setVariable", "SetVariable", variableName, value)
    readState("write", true)
    record("property.callbackCount", propertyChanges)
  elseif command == "PROBE_CALLS" then
    probeCalls()
  elseif command == "OFFLINE_SEND" then
    -- DriverWorks #serial-and-network-interface-createnetworkconnection and
    -- #serial-and-network-interface-sendtonetwork. Never call NetConnect.
    C4:CreateNetworkConnection(6988, "127.0.0.1")
    local function result(ok, ...)
      record("offline.sendOk", ok)
      if ok then
        record("offline.returnCount", select("#", ...))
        record("offline.returnType", type((...)))
        record("offline.returnValue", (...))
      end
    end
    record("call.offline.method", "C4:SendToNetwork")
    record("call.offline.inputs", tuple(6988, 9, "harness parity"))
    result(pcall(C4.SendToNetwork, C4, 6988, 9, "harness parity"))
  end
end
