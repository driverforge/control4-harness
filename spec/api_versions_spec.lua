local Harness = require("driverforge.harness")
local apiVersions = require("driverforge.harness.api_versions")

local function text(parts)
  return parts and table.concat(parts, ".")
end

describe("DriverWorks API versions", function()
  it("agrees with the CLI's table for every mock the reference dates", function()
    local harness = Harness.new({ extension = false })
    local mismatched = {}
    for method, mock in pairs(harness.mocks) do
      local documented = apiVersions.versions["C4:" .. method]
      if documented and text(mock.version) ~= documented then
        mismatched[#mismatched + 1] = ("C4:%s is %s here, %s in the table"):format(method, tostring(text(mock.version)), documented)
      end
    end
    table.sort(mismatched)
    assert.same({}, mismatched)
  end)

  it("hides an extension mock on an OS older than the reference gives", function()
    local function load(osVersion)
      local harness = Harness.new({ osVersion = osVersion, extension = false })
      harness:Mock("C4:GetDriverConfigInfoById", function() return "mocked" end)
      return harness:Load({ driver = "spec/fixtures/driver.lua" }):Global("C4")
    end
    assert.equals("4.2.0", apiVersions.versions["C4:GetDriverConfigInfoById"])
    assert.is_nil(load("4.1.0").GetDriverConfigInfoById)
    assert.equals("mocked", load("4.2.0"):GetDriverConfigInfoById())
  end)
end)
