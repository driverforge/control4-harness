local outcome
local notificationFinished = false

function ReceivedFromSerial(binding, data)
  C4:SendToSerial(binding, data)
end

function GetPrivateKeyPassword(binding, port)
  return tostring(binding) .. ":" .. tostring(port)
end

function GetNotificationAttachmentBytes()
  return C4:Base64Encode("image data")
end

function GetNotificationAttachmentFile()
  return "snapshot.jpg"
end

function GetNotificationAttachmentURL()
  return "https://device.test/snapshot"
end

function FinishedWithNotificationAttachment()
  notificationFinished = true
end

function ExecuteCommand(command, params)
  if command == "ping" then
    local ping = C4:CreatePingClient():SetOnResult(function(_, success, message)
      outcome = { success, message }
    end)
    return ping:Ping(params.endpoint, params.rounds)
  elseif command == "outcome" then
    return outcome
  elseif command == "finished" then
    return notificationFinished
  end
  return C4[command](C4, unpack(params))
end
