local state = require("state")

function OnDriverInit(reason)
  print("init", reason)
end

function OnDriverLateInit(reason)
  print("late", reason)
end

function OnDriverDestroyed(reason)
  print("destroy", reason)
end

function OnPropertyChanged(name)
  print("property", name)
end

function ReceivedFromProxy(binding, command, params)
  C4:SendToProxy(binding, command .. "_DONE", params)
end

local commands = {
  version = function() return C4:GetVersionInfo().version end,
  time = function() return C4:GetTime(), nil, C4:GetTickCount(), os.time(), os.date("%F") end,
  hasTime = function() return C4.GetTime ~= nil end,
  state = function()
    state.count = state.count + 1
    return state.count
  end,
  timers = function()
    C4:SetTimer(10, function() print("first") end)
    C4:SetTimer(10, function() print("second") end)
    C4:SetTimer(5, function(timer, skips)
      print("repeat", skips)
      timer:Cancel()
    end, true)
    C4:CallAsync(function()
      print("async")
      C4:CallAsync(function() print("next async") end)
    end)
  end,
  save = function(params)
    C4:PersistSetValue("key", params.value, true)
    PersistData.key = params.value
    C4:RegistrySetValue(1, params.value)
    params.value.flag = "mutated"
  end,
  read = function()
    return C4:PersistGetValue("key", true), PersistData.key, C4:RegistryGetValue(1)
  end,
  extension = function() return C4:FixtureExtension() end,
  unmocked = function() C4:UnknownCall() end,
  typo = function() C4:SetTimeout(10, function() end) end,
  documentedUnmocked = function() return C4:GetZigbeeEUID() end,
  -- As drivers-common-public's metrics module reports: only if the call exists.
  metrics = function()
    if C4.StatsdCounter then C4:StatsdCounter("drivers.fixture", "RX", 1, 0) end
    if C4.StatsdString then C4:StatsdString("drivers.fixture", "Error_RX", "timeout") end
  end,
  readOnly = function() C4.Replace = true end,
}

function ExecuteCommand(command, params)
  return commands[command](params)
end
