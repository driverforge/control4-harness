local Harness = require("driverforge.harness")
local fixture = "spec/fixtures/phase1-driver.lua"

local function call(driver, name, ...)
  return driver:ExecuteCommand(name, { n = select("#", ...), ... })
end

local function near(expected, value, tolerance)
  assert.is_true(math.abs(expected - value) <= tolerance, tostring(value))
end

describe("Light V2 color conversion mocks", function()
  it("converts HSV and RGB and evaluates the selected RGB gamut", function()
    local driver = Harness.new():Load({ driver = fixture })
    local r, g, b = call(driver, "ColorHSVtoRGB", 120, 100, 50, 100)
    assert.same({ 0, 50, 0 }, { r, g, b })
    assert.same({ 120, 100, 50 }, { call(driver, "ColorRGBtoHSV", r, g, b, 100) })
    local x, y = call(driver, "ColorRGBtoXY", 1, 0, 0, 1, "rec2020")
    near(.708, x, 1e-6)
    near(.292, y, 1e-6)
    local hue, sat = call(driver, "ColorXYtoHSV", x, y, "rec2020")
    near(0, hue, 1e-5)
    near(100, sat, 1e-5)
    x, y = call(driver, "ColorRGBtoXY", 255, 0, 0, "custom", "0.7,0.25,0.25,0.75,0.1,0.5")
    near(.7, x, 1e-6)
    near(.25, y, 1e-6)
  end)

  it("maps common color temperatures onto the Planckian locus", function()
    local driver = Harness.new():Load({ driver = fixture })
    local x, y = call(driver, "ColorCCTtoXY", 3000)
    near(.4366, x, .001)
    near(.4042, y, .001)
    near(3000, call(driver, "ColorXYtoCCT", x, y), 30)
  end)
end)
