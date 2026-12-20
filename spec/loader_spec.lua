local Harness = require("driverforge.harness")

describe("driver loading", function()
  it("resolves modules from the squishy file and package.preload, as a squished build does", function()
    local driver = Harness.new():Load({ driver = "spec/fixtures/squished/driver.lua" })
    assert.equals("helper,registered", driver:ExecuteCommand("MODULES"))
  end)

  it("defines C4SystemEvents with Director's documented IDs and a stable one for any other name", function()
    local driver = Harness.new():Load({ driver = "spec/fixtures/squished/driver.lua" })
    assert.equals("6,true", driver:ExecuteCommand("EVENTS"))
  end)
end)
