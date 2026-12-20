package.preload["registered"] = function() return { name = "registered" } end

local helper = require("vendor.helper")
local registered = require("registered")

function ExecuteCommand(command)
  if command == "MODULES" then
    return helper.name .. "," .. registered.name
  elseif command == "EVENTS" then
    C4:RegisterSystemEvent(C4SystemEvents.OnPIP, 0)
    return C4SystemEvents.OnPIP .. "," .. tostring(C4SystemEvents.OnSomethingNew == C4SystemEvents.OnSomethingNew)
  end
end
