local Harness = require("driverforge.harness")
local zip = require("brimworks.zip")
local fixture = "spec/fixtures/files-driver.lua"

local function call(driver, method, ...)
  return driver:ExecuteCommand(method, { ... })
end

local function archiveFixture()
  local tmp = os.tmpname()
  os.remove(tmp)
  local archive = assert(zip.open(tmp, zip.CREATE))
  assert(archive:add("one/two.lua", "string", "return 2"))
  assert(archive:add("skip.txt", "string", "skip"))
  archive:close()
  local file = assert(io.open(tmp, "rb"))
  local contents = file:read("*a")
  file:close()
  os.remove(tmp)
  return contents
end

describe("DriverWorks file mocks", function()
  local harness, driver
  before_each(function()
    harness = Harness.new()
    driver = harness:Load({ driver = fixture, files = {
      C4Z = { ["my_driver/www/index.html"] = "<html/>" },
      SANDBOX = { ["initial.txt"] = "a" },
    } })
  end)

  it("seeds packaged files and uses real byte positions inside its own file store", function()
    local asset = call(driver, "GetC4zDir") .. "/my_driver/www/index.html"
    assert.is_true(call(driver, "FileExists", asset))
    assert.is_false(call(driver, "FileExists", call(driver, "GetC4zDir") .. "/my_driver/absent.lua"))
    local handle = call(driver, "FileOpen", "data.bin")
    assert.same({ [handle] = "data.bin" }, call(driver, "FileGetOpenedHandles"))
    assert.equals("data.bin", call(driver, "FileGetName", handle))
    assert.equals(3, call(driver, "FileWrite", handle, 3, "A\000Btail"))
    assert.equals(1, call(driver, "FileWriteString", handle, "C"))
    assert.equals(4, call(driver, "FileGetSize", handle))
    assert.equals(4, call(driver, "FileGetPos", handle))
    call(driver, "FileSetPos", handle, 1)
    assert.equals("\000BC", call(driver, "FileRead", handle, 4))
    assert.is_false(call(driver, "FileIsValid", handle))
    call(driver, "FileSetPos", handle, 0)
    assert.is_true(call(driver, "FileIsValid", handle))
    call(driver, "FileClose", handle)
    assert.is_nil(call(driver, "FileGetOpenedHandles"))
    assert.equals(-1, call(driver, "FileWriteString", handle, "closed"))
  end)

  it("allows aliases and directories while confining files to the test", function()
    assert.same({ "initial.txt" }, call(driver, "FileList"))
    assert.is_true(call(driver, "FileCreateDir", "SANDBOX", "folder"))
    assert.is_true(call(driver, "FileMove", "SANDBOX", "initial.txt", "SANDBOX", "folder/moved.txt"))
    assert.is_true(call(driver, "FileSetDir", "SANDBOX", "folder"))
    assert.same({ "moved.txt" }, call(driver, "FileList"))
    local nextDriver = harness:Load({ driver = fixture })
    local ownSandbox = call(driver, "GetSandboxDir")
    assert.equals(-1, call(nextDriver, "FileOpen", ownSandbox .. "/folder/moved.txt"))
    assert.equals(-1, call(driver, "FileOpen", "../other.txt"))
    assert.is_false(call(driver, "FileSetDir", "/outside"))
    assert.is_true(call(driver, "FileDelete", "SANDBOX", "folder/moved.txt"))
    assert.is_nil(call(driver, "FileList"))
  end)

  it("extracts matching files and handles invalid archives", function()
    assert(driver:WriteFile("SANDBOX", "sample.zip", archiveFixture()))
    local success, entries, errors = call(driver, "Unzip", "sample.zip", "*.lua", "out")
    assert.is_true(success)
    assert.same({ "one/two.lua" }, entries)
    assert.same({}, errors)
    assert.equals("return 2", driver:ReadFile("SANDBOX", "out/one/two.lua"))
    assert.is_nil(driver:ReadFile("SANDBOX", "out/skip.txt"))
    assert.is_false((call(driver, "Unzip", "missing.zip", "*", "out")))
  end)

  it("downloads onto the file store without exposing a response body to OnDone", function()
    local url = "https://device.test/binary"
    harness:Http():Respond(url, { code = 200, chunks = { "a", "\000b" } })
    driver:ExecuteCommand("download", { url = url, filename = "download.bin", alias = "SANDBOX" })
    assert.is_nil(driver:ReadFile("SANDBOX", "download.bin"))
    harness:AdvanceClock(0)
    assert.equals("a\000b", driver:ReadFile("SANDBOX", "download.bin"))
    assert.same({ code = 0, responses = { { code = 200, headers = {} } } },
      driver:ExecuteCommand("downloadResult"))
  end)

  it("keeps files and closes handles across host restarts", function()
    local handle = call(driver, "FileOpen", "initial.txt")
    assert.is_true(call(driver, "FileIsValid", handle))
    harness:RestartHost()
    assert.is_false(call(driver, "FileIsValid", handle))
    assert.equals("a", driver:ReadFile("SANDBOX", "initial.txt"))
  end)
end)
