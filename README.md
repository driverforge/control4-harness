# Control4 Harness

Control4 Harness supplies DriverWorks mocks for Control4 driver unit tests. It
runs inside plain busted without the Driverforge CLI.

Driverforge publishes the package under the `driverforge` namespace. Install
it with LuaRocks 3 or later.

```sh
luarocks install driverforge/control4-harness
```

Load the module with `require("driverforge.harness")`. CI exercises PUC Lua
5.1 and LuaJIT.

## Run the tests

From the repository root, install the dependencies, then run busted. The native
Lua dependencies need the system Expat, OpenSSL, and libzip development headers.

```sh
luarocks make --only-deps control4-harness-dev-1.rockspec
busted --lua=lua
busted --lua=luajit
```

Load a driver in each test with the properties the test needs.

```lua
local Harness = require("driverforge.harness")

local harness = Harness.new({ osVersion = "4.3.2" })
local driver = harness:Load({
  driver = "src/driver.lua",
  xml = "src/driver.xml",
  properties = { ["Polling Interval"] = "30" },
})

local proxy = harness:Proxy(5001)
proxy:Send("ON", {})
harness:AdvanceClock(30000)
assert.same({ "STATE_CHANGED" }, proxy:ReceivedCommands())
```

`driver:Calls()` returns a snapshot of the calls with their names, arguments,
argument counts and timestamps. `driver:Logs()` and `driver:Errors()` return
the captured logs and callback errors. An unexpected error that escapes a
driver callback fails the test. To test an expected error, call
`driver:ExpectError(pattern)` before the callback and `driver:Verify()` at the
end of the test. For failures handled inside the driver or its libraries,
assert the resulting behavior or check the captured logs.

The undocumented `C4:Statsd*` metrics calls that Snap One's
drivers-common-public library makes (`StatsdCounter`, `StatsdGauge`,
`StatsdAdjustGauge`, `StatsdTimer`, `StatsdString`, `StatsdJSONObject`,
`StatsdIncrementMeter`) do nothing but appear in `driver:Calls()`, so a test
can check what a driver reports.

A call Harness has no built-in mock for fails with a message saying which
case it is: a documented DriverWorks method Harness doesn't have a built-in
mock for yet, or a name that
isn't in the DriverWorks reference at all, which is either a typo (the message
suggests the closest known name) or a method that exists without
documentation. To mock one, add a local extension in `spec/harness_ext.lua`.

```lua
return function(Harness)
  Harness.Mock("C4:GetZigbeeEUID", function(harness)
    return harness.options.zigbeeEuid
  end)
end
```

For a single test, use `harness:Mock("C4:Method", function(harness, driver, ...) ... end)`.
The optional `methods` map exposes only the named C4 methods when testing how
a driver handles unavailable APIs.

Set `osVersion` to test against a specific Control4 OS. Otherwise Harness uses
the driver's `<minimum_os_version>` from `src/driver.xml` (`driverXml` names
another file), or 4.3.2 when the driver does not declare one. A C4 method is missing
on an OS older than the one the DriverWorks reference gives for it, so a driver
that calls it fails as it would on that controller. Those versions come from the
Driverforge CLI's table (`driverforge api-versions`), vendored in
`driverforge/harness/api_versions.lua`; regenerate it with
`lua bin/api-versions.lua versions.json`. `harness:Mock` takes an optional third
argument to set a different first version.

Pass `project` to `Harness.new` to seed `rooms`, `devices`, and project
`properties`. Devices and rooms are keyed by numeric ID. A device can supply
`name`, `fileName`, `room`, `bindings`, and its XML responses in `config`.
`harness:Device(id):Hide()` makes the device unavailable to lookups until
`Show()` is called. For filtered `GetProjectItems` responses, use `project.items`
keyed by the comma-separated filter arguments in call order.

`harness:Bind(provider, output, consumer, input, class)` and
`harness:Unbind(consumer, input)` change the connections between devices.
Select a specific driver with `harness:Proxy(binding, deviceId)` if multiple
drivers use the same binding ID.

## Current coverage and parity

The [API coverage report](docs/coverage.md) lists indexed DriverWorks API and
Light V2 reference entries. CI checks the report and fails if a mock required
by Phases 1 or 2 is absent. The report distinguishes missing APIs from Harness's deliberate exclusions for Zigbee, firmware reflashing, SSH and Navigator.
Refresh the inventory with
`python3 bin/update-reference.py` and regenerate the report with
`lua bin/coverage.lua > docs/coverage.md`.

The Phase 1 mocks cover lifecycle and command callbacks, XML property defaults,
timers, virtual time, persistence, registry, proxies and bindings, project
lookups, logging, and encoding and decoding. Phase 2 adds network bindings,
device variables and events, project and UI requests, HTTP request mocks, and a
test-scoped file store, TCP client and server peers, and cryptographic
operations. Phase 3 adds serial and IR, ping, MQTT, the schedule agent, media,
certificate and notification callbacks, and Light V2 color conversions.

Use `harness:Network(binding, port)` to control when a network endpoint comes
online and inject input. `endpoint:Received()` reports the payloads the
driver sent while connected. Use `harness:SetDeviceVariable`,
`harness:FireDeviceEvent`, and `harness:FireSystemEvent` to drive subscriptions.

`harness:Http():Respond(match, response)` and `Fail(match, failure)` answer one
matching request. A match can be a URL, a table with `url` or `method`, or a
predicate receiving a request snapshot. Responses can include `code`,
`headers`, `body` or `chunks`, and a millisecond `delay`. Call
`harness:AdvanceClock(ms)` to deliver the reply. Use `harness:Pending()` to
find unresolved requests, including device additions. `DownloadFile` writes
into the test file store. Set `files` in the load options to seed files under
aliases such as `C4Z` and `SANDBOX`. Use `driver:ReadFile(alias, path)` to inspect
what was written.

Use `harness:TCPClient(host, port)` to resolve or accept a client's connection
request, send data, or drop the connection. Use `harness:TCPServer(port)` to
start a requested listener and inject accepted client connections. Both kinds
of peer expose the data the driver sent through `Received()`.
The legacy TLS server mock models socket events without a TLS handshake.

Use `harness:MQTT(clientId)` to accept or refuse a broker connection, send
messages, and inspect subscriptions and publishes. Use
`harness:FireScheduleEntry(deviceId, entryId)` to fire an enabled schedule entry.
Use `certificateReplies` in the load options to supply CSR outputs and
PKCS#12 fixture bytes for operations that require randomness on a controller.

Director 4.3.0.766029-res reported Lua 5.1 via LuaJIT 2.1.1700206165,
with `string.pack` and `string.unpack` present and `table.unpack` absent.
Harness runs in the test runner's Lua environment, where the LuaJIT build and
string extensions may differ. On the same Director build,
`C4:AddVariable` returned success first and the ID second on initial install.
On update it rejected the duplicate variable name. Harness follows both
observations. In the same build, sending while offline succeeded with no
return values, `PersistSetValue` read back immediately, and
`UpdateProperty` did not fire `OnPropertyChanged`.

On that Director build, the persisted value, `PersistData` and the property
survived a restart after a save. The probe's named variable was recreated
with ID 1001 and its default value. After another write and a driver update,
Director kept the newest persisted value and variable value and restored
the older saved `PersistData` and property. Harness models this update
behavior with `SaveState`. CI compares the
[offline send and immediate readback](parity/recordings/4.3.0.766029-res-actions.txt),
[restart](parity/recordings/4.3.0.766029-res-restart.txt) and
[update](parity/recordings/4.3.0.766029-res-update.txt) recordings with Harness,
allowing the four runtime-library differences documented above.

The [call recording](parity/recordings/4.3.0.766029-res-calls.log) for that
build also matches Harness for JSON null readback, `CallAsync` completion,
and one-shot `SetTimer` callback arguments and handle identity. For invalid
JSON, both return `nil` and an error string. For a zero-delay timer, both
raise and the callback never fires. Harness and Director use different
messages for those two errors. The replay checks the exact messages on
each side.

Hardware parity claims apply to the exact Director build recorded. A
DriverWorks version annotation gates a mock when the reference provides
one. A missing annotation leaves the minimum OS unverified.

| Remaining observation | Director build |
| --- | --- |
| `PersistData`, `PersistSetValue` and properties after a restart before save | 4.3.0.766029-res |
| JSON encoding byte order, project lookup return shapes, Light V2 color rounding, and scheduler XML | No controller recording |

The clock models UTC, or a fixed offset in seconds supplied in `utcOffset`.
Device IDs and UUIDs are deterministic test values. Color temperature
conversion uses a Planckian approximation for 1667–25000 K.
The legacy Blowfish helpers require a test-supplied `blowfishKey`. The
published reference does not identify the firmware key. PBKDF2 derived keys
are limited to 64 bytes by the OpenSSL binding. OS annotations come from the
[DriverWorks reference][reference].

[reference]: https://snap-one.github.io/docs-driverworks-api/

The [parity probe](parity/probe/driver.lua) emits ordered `HARNESS_PARITY`
records for Lua capabilities, lifecycle, saved state, variables, property
callbacks and an offline send to a loopback binding. Capture them through
Anvil so they remain available across Director restarts and driver updates.

1. Copy the files in `parity/probe` into a scratch directory. In that
   directory, link an Anvil test project and add the SDK with
   `driverforge --no-tui init --project "$PROJECT" --versioning date --no-build-configs --logger ParityLog --no-branch --yes`.
   Build with `driverforge --no-tui build` and install a fresh instance on a
   development controller that has a signed-in Anvil Agent. Note the start
   time before the install.
2. Run **Probe Offline Send**, **Write Probe State**, then **Read Probe State**.
3. For a saved run, arrange for Director to save driver state before the
   restart. For an unsaved run, restart before that save. After Director starts,
   run **Read Probe State**, then **Write Probe State**.
4. Update the installed driver, preserving the instance, and run **Read Probe
   State**. Use the same Anvil project and a higher driver version for the
   update.
5. Collect the project's log messages from before the install through the
   final read. For example, from the linked scratch project:

   ```sh
   driverforge --no-tui logs --device "$CONTROLLER" --since "$STARTED_AT" \
     --field driver=df_harness_parity_probe.c4z --grep HARNESS_PARITY \
     --tail 1000 --output json > director-output.json
   jq -r '.entries[].message' director-output.json > director-output.log
   ```

From the repository root, use the probe's full `director.version` and the save mode
in the filename. For example:

```sh
lua bin/parity.lua capture < director-output.log > parity/recordings/4.3.2.123-saved.log
lua bin/parity.lua replay 4.3.2.123 saved > harness-output.log
diff -u parity/recordings/4.3.2.123-saved.log harness-output.log
```

The capture command uses the probe's sequence numbers to restore the original
order within each lifecycle phase when Anvil returns tied timestamps out of
order. If both versions report the same initial lifecycle reason, query and
normalize each driver version separately, then concatenate the results in
installation order. Busted replays recordings checked into `parity/recordings/`.

For targeted call parity, run **Probe Call Results** once. The probe logs
the method, inputs, return values or errors, and the readback or callback
that shows the result. Query Anvil for that driver version from installation
onward so the sequence numbers are complete. Save only the call records:

```sh
lua bin/parity.lua capture calls < director-output.log > parity/recordings/4.3.0.766029-res-calls.log
lua bin/parity.lua calls 4.3.0.766029-res > harness-output.log
diff -u parity/recordings/4.3.0.766029-res-calls.log harness-output.log
```

The raw diff includes the documented error-message differences. Use busted
to compare with the version-specific expectations.

## License

[MIT](LICENSE).

## Contributing

Bug reports and pull requests are welcome — see [CONTRIBUTING.md](CONTRIBUTING.md).
To report a security issue, see [SECURITY.md](SECURITY.md).
