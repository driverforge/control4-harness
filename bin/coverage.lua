local Harness = require("driverforge.harness")
local Scheduler = require("driverforge.harness.scheduler")
local harness = Harness.new({ extension = false, osVersion = "4.3.2" })
local driver = harness:Load({ driver = "spec/fixtures/phase1-driver.lua" })
local c4 = driver:Global("C4")
local objects = {
  TCPClient = c4:CreateTCPClient(),
  TCPServer = c4:CreateTCPServer(),
  URL = c4:url(),
  Ping = c4:CreatePingClient(),
  MQTT = c4:MQTT(),
  Timer = c4:SetTimer(1, function() end),
}

-- Director entry points invoked by the Harness APIs and environment globals.
local host = {}
for name in ([[
  OnDriverInit OnDriverLateInit OnDriverDestroyed OnDriverRemovedFromProject
  ExecuteCommand OnPropertyChanged OnTimerExpired OnBindingChanged OnBindingValidate
  ReceivedFromProxy ReceivedFromNetwork OnConnectionStatusChanged OnNetworkBindingChanged
  OnVariableChanged OnWatchedVariableChanged OnDeviceEvent OnSystemEvent
  UIRequest TestCondition GetCommands GetConditionals OnServerConnectionStatusChanged
  OnServerStatusChanged OnServerDataIn ReceivedAsync ReceivedFromSerial
  GetPrivateKeyPassword GetNotificationAttachmentBytes GetNotificationAttachmentFile
  GetNotificationAttachmentURL FinishedWithNotificationAttachment Properties PersistData
  Variables c4json
]]):gmatch("%S+") do host[name] = true end

local function implemented(api)
  local namespace, method = api:match("^([^:]+):(.+)$")
  if namespace == "C4" then return harness.mocks[method] ~= nil or host[method] == true end
  if namespace == "C4Scheduler" then return Scheduler.supports(method) end
  if namespace == "Ping" and method == "OnResult" then return true end
  local object = objects[namespace]
  return object ~= nil and type(object[method]) == "function"
end

local missing = {}
for api in io.lines("docs/required.txt") do
  if api ~= "" and not implemented(api) then missing[#missing + 1] = api end
end

local function excluded(api, url)
  return api:match("^SSH:") or url:find("#zigbee%-") or url:find("reflashlock") or
    api == "C4:RoomSelectNav"
end

local count, mocked, outOfScope = 0, 0, 0
local rows = {}
for line in io.lines("docs/reference.tsv") do
  local api, url = line:match("^(.-)\t(.+)$")
  assert(api and url, "malformed API inventory")
  local covered = implemented(api)
  local status = "Missing"
  count = count + 1
  if covered then
    status = "Mocked"
    mocked = mocked + 1
  elseif excluded(api, url) then
    status = "Out of scope"
    outOfScope = outOfScope + 1
  end
  rows[count] = ("| [`%s`](%s) | %s |"):format(api, url, status)
end
print("# DriverWorks API coverage\n")
print(("%d of %d indexed reference entries are available in Harness."):format(mocked, count))
print(("%d are out of scope and %d are missing."):format(outOfScope, count - mocked - outOfScope))
print("\n| Reference entry | Harness |\n| --- | --- |")
print(table.concat(rows, "\n"))
if #missing > 0 then
  io.stderr:write("Missing required Phase 1 or 2 APIs: ", table.concat(missing, ", "), "\n")
  os.exit(1)
end
