local current
local received = {}

function ReceivedAsync(id, data, status, headers, err)
  received[#received + 1] = { id = id, data = data, status = status, headers = headers, error = err }
end

function ExecuteCommand(command, params)
  if command == "request" then
    current = C4:url():SetOptions(params.options or {})
    if params.chunks then
      current:OnHeaders(function(_, response)
        received[#received + 1] = { "headers", response.code }
        response.checked = true
      end)
      current:OnBodyChunk(function(_, response, data)
        received[#received + 1] = { "chunk", data, response.checked }
        return params.abort and true or false
      end)
      current:OnBody(function(_, response)
        received[#received + 1] = { "body", response.body, response.checked }
      end)
    end
    current:OnDone(function(transfer, responses, code, message)
      received[#received + 1] = {
        code = code, message = message, responses = responses, ticket = transfer:TicketId(),
      }
    end)
    current:Get(params.url or "http://device.test/feed")
    return current:TicketId()
  elseif command == "cancel" then
    return current:Cancel()
  elseif command == "received" then
    return received
  end
  return C4[command](C4, unpack(params))
end
