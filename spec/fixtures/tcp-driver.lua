local client, server, received = nil, nil, {}
local closeLegacy

function OnServerConnectionStatusChanged(handle, _, status, address, identifier)
  received[#received + 1] = { status, address, identifier }
  closeLegacy = handle
end

function OnServerDataIn(handle, data, _, _, identifier)
  received[#received + 1] = { data, identifier }
  C4:ServerSend(handle, "echo " .. data)
end

function ExecuteCommand(command, params)
  if command == "connect" then
    client = C4:CreateTCPClient()
      :Option("nodelay", true)
      :OnResolve(function(_, endpoints, choose)
        received[#received + 1] = { "resolve", endpoints[2].ip }
        choose(2)
      end)
      :OnConnect(function(socket)
        received[#received + 1] = { "connect", socket:GetRemoteAddress().ip }
        socket:Write("request")
        socket:ReadUntil("\n")
      end)
      :OnRead(function(socket, data)
        received[#received + 1] = data
        if data == "first\n" then
          socket:ReadAtLeast(5)
        end
      end)
      :OnDisconnect(function(_, code) received[#received + 1] = { "disconnect", code } end)
      :OnError(function(_, code) received[#received + 1] = { "error", code } end)
      :Connect("peer.test", 4000)
  elseif command == "listen" then
    server = C4:CreateTCPServer()
      :OnListen(function(_, endpoint) received[#received + 1] = { "listening", endpoint.port } end)
      :OnAccept(function(_, socket)
        socket:OnRead(function(peer, data)
          received[#received + 1] = data
          peer:Write("reply")
        end):ReadUpTo(10)
      end):Listen("!local", 8080)
  elseif command == "close" then
    return server:Close()
  elseif command == "readUntilOne" then
    return client:ReadUntilOneOf("?!")
  elseif command == "readUntilOther" then
    return client:ReadUntilOneNotOf("ab")
  elseif command == "customRead" then
    return client:ReadUntil(function(data)
      if #data < 2 then return false end
      return true, 2, { parsed = data:sub(1, 2) }
    end)
  elseif command == "legacyClose" then
    return C4:ServerCloseClient(closeLegacy)
  elseif command == "received" then
    return received
  else
    return C4[command](C4, unpack(params))
  end
end
