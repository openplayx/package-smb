# Changelog

## Unreleased

### Added

- Configurable random-access read buffers, with a 1 MiB default.
- Opt-in progressive reads through `SmbReadRamp`.
- Read benchmarks, reproduction instructions and regression coverage.
- SMB2 READ pipelining for files opened with a `SmbReadRamp`: after the first
  probe read, up to 4 READs stay in flight ahead of the reader. Local Samba at
  230 ms RTT / 100 Mbps: 24.5 -> 92.6 Mbps, first 8 MiB 3.1 s -> 1.7 s.
- A `SmbReadRamp` measures the connection and requests no more ahead than it
  delivers in a second, so that a seek on a slow line is answered soon.

### Changed

- The socket reader waits for data events instead of polling every 1 ms, and
  fails only after `soTimeout` without any bytes (was ~3 s per message).
- Writes made while another send flushes are queued instead of throwing, and
  a single receive loop reads the socket; unclaimed responses are skipped.

- Respect SMB 2.1 large-MTU limits and multi-credit request accounting.
- Improve buffer copying, cached seeks, short reads and EOF handling.
- Standardize public documentation and remove deployment details and media
  fingerprints from published benchmark results.

### Fixed

- A connection that ends in the middle of an answer fails the waiting request
  at once. It used to wait for `responseTimeout` (30 s).
- A transfer that goes silent between two answers is given up after `soTimeout`
  (10 s) like one that goes silent in the middle of an answer, and the
  connection is closed, so that every other request on it fails too. A server
  that was quiet before still has `responseTimeout` to answer.

## 0.0.9

### Fixed

- Check authentication when connecting.

## 0.0.8

### Added

- Support for `createFolder`.

### Fixed

- Close folder handles after `listFiles`.
- Minor bugs.

## 0.0.7

### Fixed

- SMB1 authentication issues.

## 0.0.6

### Fixed

- Connection authentication issues reported in upstream issue #1.

## 0.0.5

Initial package release, tested with SMB1 and SMB2.

- List shares, folders and files.
- Create files.
- Read and write streams.
- Access files asynchronously at arbitrary positions.
- Rename and delete files and folders.
