local received = {}
local counter

function OnDriverInit()
  local created
  created, counter = C4:AddVariable("Count", "0", "INT")
  assert(type(created) == "boolean")
end

function OnVariableChanged(name)
  received[#received + 1] = { "own", name, Variables[name] }
end

function OnWatchedVariableChanged(device, id, value)
  received[#received + 1] = { "watched", device, id, value }
end

function OnDeviceEvent(device, id)
  received[#received + 1] = { "device", device, id }
end

function OnSystemEvent(data)
  received[#received + 1] = { "system", data }
end

function ExecuteCommand(command, params)
  if command == "received" then
    return received
  elseif command == "counter" then
    return counter
  end
  return C4[command](C4, unpack(params))
end
