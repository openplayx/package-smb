# Random-access SMB read tuning

The playback caller requests 256 KiB at a time, but the original dependency
filled an internal 65,535-byte buffer with serial SMB READ requests. Increasing
only the caller's read size did not increase the wire request size.

The tuned client advertises SMB 2.1 large-MTU support and uses a configurable
read buffer, defaulting to 1 MiB per open file. Requests respect the server's
negotiated maximum, receive-buffer capacity and currently granted credits.
Non-large-MTU servers and SMB 2.0.2 retain small requests. No request pipelining
is enabled; the existing transport serialization is preserved.

Large reads consume `ceil(length / 65536)` credits and consecutive MessageIds.
Compound request children receive their own IDs, and granted credits from all
compound responses are counted. This follows Microsoft's
[multi-credit request rules](https://learn.microsoft.com/en-us/openspecs/windows_protocols/ms-smb2/0edce9a0-766e-41aa-a3b7-2044defbbb8f)
and [credit-charge calculation](https://learn.microsoft.com/en-us/openspecs/windows_protocols/ms-smb2/18183100-026a-46e1-87a4-46013d534b9c).

Buffer copies use bulk typed-list operations. Random-access reads return only
actual data at EOF, handle short server responses and stop after close. Seeking
does not require speculative background reads to finish.

## Real-file measurements, 2026-11-12

A test media file was read from offset 1 GiB over a remote SMB connection.
The caller used `open()` / `setPosition()` / `read(256 KiB)`, matching the
playback gateway. The client and network were the same across tests, which
ran serially. Deployment details and media identifiers are omitted.

| Implementation / internal buffer cap | Read duration | Received bytes | MB/s |
| --- | ---: | ---: | ---: |
| Original published 0.0.9 | 30.105 s | 71,565,312 | 2.38 |
| Tuned, 256 KiB | 8.034 s | 49,020,928 | 6.10 |
| Tuned, 512 KiB | 15.001 s | 111,935,488 | 7.46 |
| Tuned, 1 MiB | 15.068 s | 135,528,448 | 8.99 |
| Playback client's pinned Git dependency and pointycastle 4, 1 MiB | 29.127 s | 268,435,456 | 9.22 |

All tests returned matching first-64-KiB checksums. Media fingerprints are
omitted from the published results.
The 1 MiB setting was selected for the default. Results are samples of a real
movie, not whole-file downloads or guarantees for all networks. They exclude
player decoding, the HTTP gateway and an actual phone's CPU/network.

A subsequent [256 KiB-step sweep](read_buffer_sweep.md) covered 256 KiB to
4 MiB and 28 samples. It retained the 1 MiB default after comparing throughput
against initial read latency and buffer overhead.

The later [six-preset comparison](read_presets.md) covers 64 KiB, 128 KiB,
256 KiB, 512 KiB, 1 MiB and 2 MiB with equal 32 MiB samples. It separates the
first SMB fetch from the first 256 KiB returned, excluding handle-open time.

The playback dependency combination also passed SHA-256 comparisons against
local reference reads for a continuous 16 MiB range, an unaligned seek and the
last 4 KiB, plus partial EOF and EOF-byte checks. Cached forward/backward seeks are
covered by regression tests so a larger buffer cannot return the wrong range.

## Reproduce

Create a private JSON file outside the repository with `host`, `username`,
`password`, `domain` and `file` (for example `/movie/example.mkv`). Do not commit
credentials. The optional `--port` redirects only the logical SMB connection
to a separately configured local proxy; no proxy credentials are logged.

```sh
dart run tool/read_benchmark.dart /private/path/config.json \
  --buffer-kib=1024 --seconds=30 --offset=1073741824 --port=19445
dart test
```

For integrity/seek checks, add `checks` entries with `offset`, `length` and
expected `sha256` to the private config, then pass `--verify-only`. This also
checks partial EOF and `readByte()` at EOF. Large reads and buffer changes must
not alter file bytes, SMB signing, TLS verification or authorization.
