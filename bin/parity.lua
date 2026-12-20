local replay = require("parity.replay")
local mode = arg[1]

if mode == "capture" and (#arg == 1 or (#arg == 2 and arg[2] == "calls")) then
  local records = replay.capture(io.lines())
  if arg[2] == "calls" then
    records = replay.callRecords(records)
    assert(#records > 0, "no probe call records in input")
  end
  for _, record in ipairs(records) do print(record) end
elseif mode == "calls" and #arg == 2 then
  for _, record in ipairs(replay.calls(arg[2])) do print(record) end
elseif mode == "replay" and #arg == 3 then
  local version, save = arg[2], arg[3]
  assert(save == "saved" or save == "unsaved", "expected saved or unsaved")
  for _, record in ipairs(replay.run(version, save == "saved")) do print(record) end
else
  error("usage: lua bin/parity.lua capture [calls] | calls <director-version> | replay <director-version> <saved|unsaved>", 0)
end
