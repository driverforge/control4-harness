local bindingChanges = {}
local rejectedClass

function OnBindingValidate(_, class)
  return class ~= rejectedClass
end

function OnBindingChanged(binding, class, bound, device, peer)
  bindingChanges[#bindingChanges + 1] = { binding, class, bound, device, peer }
end

function ReceivedFromProxy(binding, command, params)
  C4:SendToProxy(binding, command .. "_DONE", params)
end

function ExecuteCommand(command, params)
  if command == "BindingChanges" then
    return bindingChanges
  elseif command == "RejectClass" then
    rejectedClass = params.class
  elseif command == "Property" then
    return Properties[params.name]
  elseif command == "DateRoundTrip" then
    return os.time(os.date("*t", params.epoch))
  elseif command == "JSONNull" then
    local value = C4:JsonDecode('{"value":null}', true)
    return value.value == c4json.null, type(value.value), C4:JsonEncode(value)
  elseif command == "HexGlobals" then
    local bytes = tohex("41 00 FF")
    hexdump(bytes)
    return bytes
  else
    return C4[command](C4, unpack(params, 1, params.n or #params))
  end
end
