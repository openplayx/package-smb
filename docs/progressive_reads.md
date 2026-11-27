# Simple progressive playback reads

`open(file, readRamp: SmbReadRamp())` opts a reader into the 64 KiB → 256 KiB →
1 MiB progression. The first 64 KiB of consumed data enables the medium stage;
320 KiB total enables the large stage. Actual delivered bytes, including short
server replies, drive progress. The existing per-file memory cap is unchanged;
only the requested read length changes, with server/credit limits still applied.

## Caller integration

The caller must request and forward the first 64 KiB promptly. Calling
`read(256 KiB)` immediately still waits for multiple small reads to complete.
A playback gateway can start with a 64 KiB output, then use up to 256 KiB
outputs while the SMB reader fetches and caches up to 1 MiB internally.

## Seeking and lifecycle

The initial position does not discard a seeded ramp. Later uncached position
changes reset the ramp; cached seeks preserve existing data. Closing stops
further reads as before. There is no background prefetch queue or bandwidth
estimator, and no changes to authentication, TLS or SMB signing.

## HTTP range continuity

HTTP Range continuity belongs to the playback session, not the connection:
adjacent ranges can seed a cloned ramp, while a jump to a new offset starts
cold. Concurrent readers must own separate ramp objects so a metadata probe
cannot reset another reader. Retaining counters does not retain media bytes.

See [read tuning](read_tuning.md) for configuration and benchmark instructions.
