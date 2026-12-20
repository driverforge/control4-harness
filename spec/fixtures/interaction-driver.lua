local commands, additions = {}, {}

function UIRequest(command)
  return "<request>" .. command .. "</request>"
end

function TestCondition(_, params)
  return C4:EvaluateExpression(params.LOGIC, 10, params.VALUE)
end

function GetCommands()
  return { ["100"] = { name = "TEST" } }
end

function GetConditionals()
  return { ["100"] = { name = "IS_TEST" } }
end

function ExecuteCommand(command, params)
  if command == "start" then
    C4:AddDevice("device.c4z", params.room, params.name, function(id, info)
      additions[#additions + 1] = { id, info }
    end)
  elseif command == "additions" then
    return additions
  elseif command == "commands" then
    return commands
  elseif command == "TEST" then
    commands[#commands + 1] = params
  else
    return C4[command](C4, unpack(params))
  end
end
