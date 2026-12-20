local client
local events = {}

function ExecuteCommand(command, args)
  if command == "start" then
    client = C4:MQTT(args.id, args.clean)
    client:OnConnect(function(connection, status)
      events[#events + 1] = { "connection", status }
      if status == 0 then connection:Subscribe("device/+/state", 1) end
    end)
    client:OnMessage(function(_, _, topic, payload)
      events[#events + 1] = { topic, payload }
    end)
    client:OnDisconnect(function(_, status)
      events[#events + 1] = { "disconnect", status }
    end)
    client:ForceMqttVersion(5)
    return client:Connect("mqtt.test", 8883)
  elseif command == "events" then
    return events
  elseif command == "available" then
    return C4.MQTT ~= nil
  end
  return client[command](client, unpack(args))
end
