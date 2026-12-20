local Harness = require("driverforge.harness")

local source = "spec/fixtures/phase1-driver.lua"
local driverXML = "spec/fixtures/phase1-driver.xml"

local function call(driver, method, ...)
  return driver:ExecuteCommand(method, { n = select("#", ...), ... })
end

local function project()
  return {
    rooms = { [7] = "Theater" },
    devices = {
      [30] = {
        fileName = "screen.c4z", name = "Screen", room = 7,
        bindings = { [1001] = { consumer = true, classes = { "HDMI" } } },
        config = { version = "10" },
        capabilities = { fixture = false },
        nonBindingProviders = { [50] = { 60 } },
        nonBindingConsumers = { [51] = { 70, 71 } },
      },
      [31] = { fileName = "screen.c4z", name = "Office Screen", protocol = 30 },
    },
    locale = "en_AU",
    systemType = "XDT_CORE1",
    properties = { TemperatureScale = "C", CityName = "Brisbane" },
    geo = { countryCode = "AU", countryName = "Australia" },
    hierarchy = { [1] = { name = "House", children = { [7] = { name = "Theater", type = "ROOM" } } } },
    items = { ["LOCATIONS,NO_ROOT_TAGS"] = "<locations/>" },
    pushSettings = true,
    historyAgent = true,
    codeItems = { event_mgr = { { deviceid = 30, eventid = 7, codeitem = { enabled = true } } } },
  }
end

describe("Phase 1 DriverWorks mocks", function()
  local harness, driver
  before_each(function()
    harness = Harness.new({ project = project() })
    driver = harness:Load({
      driver = source, xml = driverXML, id = 10, room = 7,
      properties = { Other = "override" }, fileName = "receiver.c4z",
    })
  end)

  it("loads XML defaults and returns only actual XML configuration", function()
    assert.equals("Up & Away", driver:ExecuteCommand("Property", { name = "Label" }))
    assert.same({ Label = "Up & Away", Other = "override" }, driver:Properties())
    assert.equals("15", call(driver, "GetDriverConfigInfo", "version"))
    assert.equals('<item a="x &gt; y">a &amp; b</item>', call(driver, "GetDriverConfigInfo", "marker"))
    assert.equals("", call(driver, "GetDriverConfigInfo", "minimum_os_version"))
    assert.equals("10", call(driver, "GetDriverConfigInfoById", 30, "version"))
    assert.equals("15", call(driver, "GetDeviceData", 10, "version"))
    assert.matches("^<devicedata>", call(driver, "GetDeviceData", 10))
    assert.equals("receiver.c4z", call(driver, "GetDriverFileName"))
    assert.equals("False", call(driver, "GetCapability", "has_discrete_volume_control"))
  end)

  it("returns controller and project metadata without consulting the host", function()
    assert.equals("000FFF000001", call(driver, "GetUniqueMAC"))
    assert.equals("control4-harness", call(driver, "GetHostname"))
    local bootID = call(driver, "GetBootID")
    harness:AdvanceClock(1750)
    harness:RestartHost()
    assert.equals(bootID, call(driver, "GetBootID"))
    assert.equals(1.75, call(driver, "GetUptime"))
    assert.is_false(call(driver, "GetCapabilityById", 30, "fixture"))
    assert.equals(30, call(driver, "GetProtocolDeviceById", 31))
    assert.is_true(call(driver, "getPushSettings"))
    assert.same(project().codeItems, call(driver, "GetAllCodeItems"))
    assert.same({ codeitems = { { enabled = true } } }, call(driver, "GetCodeItems", 30, 7))
    assert.same({ codeitems = {} }, call(driver, "GetCodeItems", 30, 8))
    assert.is_true(call(driver, "RegisterEvents", "<events/>"))
    assert.matches("^[a-f0-9%-]+$", call(driver, "RecordHistory", "Info", "Motion", "Cameras"))
  end)

  it("filters project devices, follows names, and models transient hiding", function()
    assert.same({ [30] = {
      driverFileName = "screen.c4z", deviceName = "Screen", roomId = "7", roomName = "Theater",
    } }, call(driver, "GetDevices", { C4iNames = "other.c4z, screen.c4z" }, "7"))
    -- Director takes the location as a number as well as a string.
    assert.same({ 30 }, (function()
      local ids = {}
      for id in pairs(call(driver, "GetDevices", { C4iNames = "screen.c4z" }, 7)) do ids[#ids + 1] = id end
      return ids
    end)())
    assert.same({ [30] = 7 }, call(driver, "GetDevicesByName", "Screen", "Theater"))
    assert.same({ [30] = "Screen", [31] = "Office Screen" }, call(driver, "GetDevicesByC4iName", "screen.c4z"))
    call(driver, "RenameDevice", 30, "Cinema Screen")
    assert.equals("Cinema Screen", call(driver, "GetDeviceDisplayName", 30))
    harness:Device(30):Hide()
    assert.is_nil(call(driver, "GetDeviceDisplayName", 30))
    assert.equals("", call(driver, "GetDriverConfigInfoById", 30, "version"))
    assert.same({ [31] = "Office Screen" }, call(driver, "GetDevicesByC4iName", "screen.c4z"))
    harness:Device(30):Show()
    assert.same({ [30] = 7 }, call(driver, "GetDevicesByName", "Cinema Screen"))
  end)

  it("serves project settings, location fixtures and detached hierarchy copies", function()
    assert.equals("en_AU", call(driver, "GetLocale"))
    assert.equals("XDT_CORE1", call(driver, "GetSystemType"))
    assert.equals("Brisbane", call(driver, "GetProjectProperty", "CityName"))
    assert.equals("C", call(driver, "GetTemperatureScale"))
    assert.same({ "AU", "Australia" }, { call(driver, "GetGeoSettings") })
    assert.equals(7, call(driver, "RoomGetId"))
    assert.equals(7, call(driver, "GetRoomID", 30))
    assert.equals("<locations/>", call(driver, "GetProjectItems", "LOCATIONS", "NO_ROOT_TAGS"))
    assert.matches("<version>15</version>", call(driver, "GetProjectItems"))
    local hierarchy = call(driver, "GetProjectHierarchy", "Theater")
    assert.same({ [7] = { name = "Theater", type = "ROOM" } }, hierarchy)
    hierarchy[7].name = "mutated"
    assert.equals("Theater", call(driver, "GetProjectHierarchy")[1].children[7].name)
  end)

  it("assigns stable proxy IDs and routes commands to the selected owner", function()
    local first, second = call(driver, "GetProxyDevices")
    assert.is_number(first)
    assert.is_number(second)
    assert.are_not.equal(first, second)
    assert.same({ first, second }, { call(driver, "GetProxyDevicesById", 10) })
    assert.same({ [first] = "Receiver" }, call(driver, "GetProxyDevicesByName", "receiver.c4i"))
    assert.equals("receiver.c4z", call(driver, "GetDevices", { DeviceIds = tostring(first) })[first].protocol[10].driverFileName)
    harness:Load({ driver = source, bindings = { [5001] = { kind = "PROXY" } } })
    assert.has_error(function() harness:Proxy(5001) end)
    local endpoint = harness:Proxy(5001, 10)
    endpoint:Send("ON", { Empty = "" })
    assert.same({ "ON_DONE" }, endpoint:ReceivedCommands())
    assert.same({}, endpoint:Received()[1].params)
    call(driver, "SendToProxy", 5001, "WITH_EMPTY", { Empty = "" }, "NOTIFY", true)
    assert.same({ Empty = "" }, endpoint:Received()[2].params)
    harness:RestartHost()
    assert.same({ first, second }, { call(driver, "GetProxyDevices") })
  end)

  it("tracks static and dynamic connections and runs validation and change callbacks", function()
    driver:ExecuteCommand("RejectClass", { class = "HDMI" })
    harness:Bind(10, 202, 30, 1001, "HDMI")
    assert.is_nil(call(driver, "GetBoundProviderDevice", 30, 1001))
    driver:ExecuteCommand("RejectClass")
    call(driver, "Bind", 0, 202, 30, 1001, "HDMI")
    assert.equals(10, call(driver, "GetBoundProviderDevice", 30, 1001))
    assert.same({ [30] = "Screen" }, call(driver, "GetBoundConsumerDevices", 0, 202))
    assert.same({ 30, 1001 }, { call(driver, "GetBoundPartner", 0, 202, "HDMI") })
    assert.same({ { 202, "HDMI", true, 30, 1001 } }, driver:ExecuteCommand("BindingChanges"))
    harness:RestartHost()
    assert.equals(10, call(driver, "GetBoundProviderDevice", 30, 1001))
    call(driver, "Unbind", 30, 1001)
    assert.same({ { 202, "HDMI", false, 30, 1001 } }, driver:ExecuteCommand("BindingChanges"))

    call(driver, "AddDynamicBinding", 201, "CONTROL", true, "Added", "HDMI", false, false)
    harness:Bind(10, 201, 30, 1001, "HDMI")
    call(driver, "RemoveDynamicBinding", 201)
    assert.is_nil(call(driver, "GetBoundProviderDevice", 30, 1001))
    assert.same({ 201, "HDMI", false, 30, 1001 }, driver:ExecuteCommand("BindingChanges")[3])
    assert.equals(60, call(driver, "GetNonBindingProviderDevices", 30, 50))
    assert.same({ 70, 71 }, { call(driver, "GetNonBindingConsumerDevices", 30, 51) })
  end)

  it("tracks network binding addresses and statuses", function()
    assert.equals("192.0.2.1", call(driver, "GetBindingAddress", 6001))
    call(driver, "SetBindingAddress", 6001, "192.0.2.25")
    call(driver, "SetBindingStatus", 6001, "online")
    assert.same({
      addr = "192.0.2.25", status = "online", networkbindingid = 6001, deviceid = 10,
    }, call(driver, "GetBindingsByDevice", 0)[6001])
    call(driver, "SetBindingStatus", 6001, "inactive")
    assert.equals("unknown", call(driver, "GetBindingsByDevice", 0)[6001].status)
  end)

  it("encodes and decodes JSON, including symmetric indices and null", function()
    assert.equals('{"1":"one","2":"two"}', call(driver, "JsonEncode", { "one", "two" }))
    assert.equals('["one","two"]', call(driver, "JsonEncode", { "one", "two" }, false, true))
    assert.equals('{":string:":"plain"}', call(driver, "JsonEncode", "plain"))
    assert.equals(false, call(driver, "JsonDecode", '{":boolean:":false}'))
    local data = { [4] = { title = "café" }, name = "receiver" }
    assert.same(data, call(driver, "JsonDecode", call(driver, "JsonEncode", data, false, false, true)))
    assert.same({ true, "userdata", '{"value":null}' }, { driver:ExecuteCommand("JSONNull") })
    assert.same({ value = {} }, call(driver, "JsonDecode", '{"value":null}'))
    local value, message = call(driver, "JsonDecode", '{} garbage')
    assert.is_nil(value)
    assert.is_string(message)
    local cycle = {}; cycle.self = cycle
    assert.is_nil((call(driver, "JsonEncode", cycle)))
  end)

  it("swaps a number's byte order into hex as a controller does", function()
    for value, hex in pairs({ [0x34120000] = "00001234", [0x12345678] = "78563412", [1] = "01000000", [0] = "00000000", [-1] = "ffffffff" }) do
      assert.equals(hex, call(driver, "hton_l", value))
      assert.equals(hex, call(driver, "ntoh_l", value))
    end
    local ok, message = pcall(call, driver, "hton_l", "abcd")
    assert.is_false(ok)
    assert.matches("val should be a number", tostring(message), 1, true)
  end)

  it("handles binary Base64 and hex, XML escaping and XML parser shapes", function()
    local bytes = string.char(0, 255, 28, 65, 0)
    assert.equals("AP8cQQA=", call(driver, "Base64Encode", bytes))
    assert.equals(bytes, call(driver, "Base64Decode", "AP8cQQA="))
    assert.equals("A\000\255", driver:ExecuteCommand("HexGlobals"))
    assert.matches("00000000  41 00 FF", driver:Logs("print")[1].message, 1, true)
    assert.equals("&lt;&amp;&gt;\"", call(driver, "XmlEscapeString", "<&>\""))
    local parsed = call(driver, "ParseXml", '<args><!--comment--><arg name="x">A&amp;B<![CDATA[>]]></arg></args>')
    assert.same({ Name = "arg", Value = "A&B>", Attributes = { name = "x" }, ChildNodes = {} }, parsed.ChildNodes[1])
    local invalid, message = call(driver, "ParseXml", "<args><arg></args>")
    assert.is_nil(invalid)
    assert.matches("mismatched tag", message)
  end)

  it("uses a deterministic clock and implements ISO 8601 and decimal helpers", function()
    local date, epoch, micros = call(driver, "ParseIso8601DateTime", " 2014-01-01T12:01:00.750+01:00 ")
    assert.equals(11, date.hour)
    assert.is_nil(date.isdst)
    assert.equals(1388574060, epoch)
    assert.equals(750000, micros)
    assert.is_nil((call(driver, "ParseIso8601DateTime", " 2014-01-01T12:01:00Z ", true)))
    assert.is_nil((call(driver, "ParseIso8601DateTime", "2019-02-29T12:01:00Z")))
    local shifted = Harness.new({ utcOffset = 3600 }):Load({ driver = source })
    assert.equals(epoch, shifted:ExecuteCommand("DateRoundTrip", { epoch = epoch }))
    assert.equals(1.25, call(driver, "tonumber_loc", "1,25"))
    assert.equals("1.25", call(driver, "ToStringLocaleC", 1.25))
  end)

  it("supports all documented UUID modes and repeats random suites by seed", function()
    assert.equals("00000000-0000-0000-0000-000000000000", call(driver, "UUID", "NIL"))
    assert.equals("6ba7b810-9dad-11d1-80b4-00c04fd430c8",
      call(driver, "UUID", "STRING", "{6BA7B8109DAD11D180B400C04FD430C8}"))
    assert.equals("3d813cbb-47fb-32ba-91df-831e1593ac29", call(driver, "UUID", "NAME", "MD5", "DNS", "www.widgets.com"))
    assert.equals("21f7f8de-8051-5b89-8680-0195ef798b6a", call(driver, "UUID", "NAME", "SHA1", "DNS", "www.widgets.com"))
    local other = Harness.new():Load({ driver = source })
    local random = call(driver, "UUID", "RANDOM")
    assert.equals(random, call(other, "UUID", "RANDOM"))
    assert.equals("4", random:sub(15, 15))
    assert.matches("[89ab]", random:sub(20, 20))
    assert.are_not.equal(random, call(driver, "UUID", "RANDOM"))
  end)
end)
