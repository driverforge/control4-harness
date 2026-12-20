# Controller parity recordings

The `4.3.0.766029-res-*.txt` recordings cover the offline send and
immediate write readback, the first read after a saved restart, and the
first read after an update following a second write. The parity spec
compares each portion and checks the observed runtime-library differences.
The actions recording predates the probe's explicit method and input
records. Its inputs are fixed in the **Probe Offline Send** and **Write
Probe State** actions.

Store the normalized probe output as `<director-version>-saved.log` when the
host has saved driver state after the first write, or
`<director-version>-unsaved.log` when the recording uses a restart without
that save. Use the full `director.version` value from the probe. Each log
is replayed by the Harness test suite. Store output from **Probe Call Results**
as `<director-version>-calls.log`. The recording procedure is in the
[Harness README](../../README.md).
