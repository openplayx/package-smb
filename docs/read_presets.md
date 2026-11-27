# Six read-buffer presets: throughput and first-fetch latency

2026-11-12: each preset read the same 32 MiB movie range, starting at offset
1 GiB, three times in shuffled order. The table contains medians. The Mac
client used revision `da98f439` over the same remote SMB connection for all
samples. Deployment details and media identifiers are omitted.
All 18 movie-prefix checksums matched. The 32 MiB sample is an exact multiple
of all six buffer sizes, so the final fetch has no unconsumed buffer tail.

Connection, authentication and opening the file handle happened before timing.
The first one-byte read fills the internal buffer and measures the first
complete SMB read response. The remaining bytes of the first 256 KiB then
measure the amount requested by the playback caller. These are application
read timings, not single TCP-packet timings or player first-frame timings.

| Internal buffer | MB/s | First SMB fetch (ms) | First 256 KiB returned (ms) |
| --- | ---: | ---: | ---: |
| 64 KiB | 2.391 | 45.0 | 134.6 |
| 128 KiB | 4.042 | 138.5 | 217.0 |
| 256 KiB | 5.987 | 65.3 | 65.5 |
| 512 KiB | 7.538 | 189.2 | 189.5 |
| 1 MiB | 8.733 | 139.6 | 139.8 |
| 2 MiB | 8.943 | 276.9 | 277.4 |

Observed first-fetch ranges were 43.9–81.9, 116.9–153.2, 63.1–164.4,
171.4–190.0, 124.9–152.4 and 274.6–406.5 ms, respectively. The small sample
count and network/VM variation mean latency does not increase monotonically;
small differences must not be treated as a universal ordering. These fixed
32 MiB samples also have a different timing scope from the earlier 12-second
sweep, which included lazy handle opening in its first-read metric.

The default remains 1 MiB: 2 MiB improved throughput by about 2.4% in this run,
but doubled the median initial fetch wait. No library behavior or application
default was changed for this measurement.

Reproduce with a private local config as described in
[read tuning](read_tuning.md):

```sh
dart run tool/read_benchmark.dart /private/path/config.json \
  --buffer-kib=1024 --seconds=60 --bytes-mib=32 \
  --offset=1073741824 --port=19445 --first-fetch
```

Published samples omit media fingerprints. See
[all samples](benchmarks/read_presets_20261112.json).
