return function(Harness)
  Harness.Mock("C4:FixtureExtension", function(harness)
    return harness.options.fixtureValue
  end)
end
