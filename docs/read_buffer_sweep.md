# Read-buffer sweep in 256 KiB steps

The 2026-11-12 follow-up measured all 16 buffer caps from 256 KiB to 4 MiB,
then repeated six candidates twice. All 28 samples passed the same movie
prefix checksum. The client used revision `da98f439` and
pointycastle 4 over the same remote SMB connection as the original benchmark.
Tests ran serially in shuffled order, with the final candidate order reversed.

**Keep the 1 MiB default.** This is a balanced playback setting, not the absolute
maximum-throughput setting. Larger buffers gave modest throughput gains but
increased the time before the first caller read completed and the memory/data
committed to each fetch. The existing 4 MiB API limit remains unchanged.

| Buffer cap (KiB) | Samples | Median MB/s | Median first 256 KiB return (ms) |
| ---: | ---: | ---: | ---: |
| 256 | 1 | 6.111 | 84.4 |
| 512 | 1 | 7.631 | 165.1 |
| 768 | 1 | 8.586 | 131.0 |
| 1024 | 3 | 8.957 | 221.4 |
| 1280 | 3 | 9.206 | 173.7 |
| 1536 | 3 | 8.909 | 257.8 |
| 1792 | 3 | 9.321 | 278.8 |
| 2048 | 3 | 9.565 | 330.9 |
| 2304 | 1 | 9.444 | 251.0 |
| 2560 | 1 | 9.365 | 442.0 |
| 2816 | 1 | 9.672 | 305.4 |
| 3072 | 3 | 9.790 | 487.0 |
| 3328 | 1 | 9.336 | 411.9 |
| 3584 | 1 | 9.783 | 534.3 |
| 3840 | 1 | 9.238 | 397.9 |
| 4096 | 1 | 9.695 | 416.0 |

The 2 MiB candidate improved delivered throughput by about 6.8% over 1 MiB,
with roughly 50% more initial wait in these samples. The 3 MiB candidate
improved throughput by about 9.3%, with about 2.2 times the initial wait.
The 1280 KiB point is another reasonable configurable choice, but its small
throughput difference from 1 MiB is insufficient to justify a new default.

## Interpretation and limits

The cap influences the amount fetched by one serial SMB READ. In a simplified
model, throughput is `B / (RTT + B / linkRate + processingTime)`. Increasing B
amortizes fixed latency, then approaches a plateau. It does not improve the
physical link, the server's limits or CPU throughput.

This implementation waits for a read response before returning bytes to the
caller. Large speculative fetches therefore affect probing and seeking as well
as sequential playback. Every open file owns its read buffer; the transport
also has receive/decode buffers. Larger values are not a free reservation for
future bandwidth. Future pipelining or adaptive sizing would be separate work.

Each sample targeted 12 seconds and counted bytes delivered through
`read(256 KiB)` from offset 1 GiB. A final large fetch can leave unused bytes in
the internal buffer, slightly understating its sustained delivered throughput;
short windows, network variation and VM warm-up also affect small differences.
The measurements support the observed tradeoff, not a universal ranking or
phone first-frame guarantees. Process RSS in the raw data includes the whole
Dart VM and must not be interpreted as per-file buffer memory.

Published samples omit media fingerprints. See the
[measurements](benchmarks/read_buffer_sweep_20261112.json). Credentials were
local-only and were removed after testing. No media file or service
configuration was modified.
