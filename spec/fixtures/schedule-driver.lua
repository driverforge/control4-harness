local events = {}

function OnDeviceEvent(device, entry)
  events[#events + 1] = { device, entry }
end

function ExecuteCommand(command, params)
  if command == "available" then return C4Scheduler ~= nil end
  if command == "events" then return events end
  if command == "watch" then return C4:RegisterDeviceEvent(params[1], params[2]) end
  return C4Scheduler[command](C4Scheduler, unpack(params, 1, params.n or #params))
end
