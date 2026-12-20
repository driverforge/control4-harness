local received, statuses, addresses = {}, {}, {}

function OnDriverLateInit()
  C4:CreateNetworkConnection(6001, "192.0.2.10", "IP")
  C4:NetPortOptions(6001, 8080, "TCP", { DELIMITER = "\r\n" })
  C4:NetConnect(6001, 8080)
end

function ReceivedFromNetwork(binding, port, data, ...)
  received[#received + 1] = { binding, port, data, ... }
end

function OnConnectionStatusChanged(binding, port, status)
  statuses[#statuses + 1] = { binding, port, status }
end

function OnNetworkBindingChanged(binding, bound)
  addresses[#addresses + 1] = { binding, bound }
end

function ExecuteCommand(command, params)
  if command == "received" then
    return received
  elseif command == "statuses" then
    return statuses
  elseif command == "addresses" then
    return addresses
  end
  return C4[command](C4, unpack(params))
end
