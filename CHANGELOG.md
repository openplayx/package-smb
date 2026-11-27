# Changelog

## Unreleased

### Added

- Configurable random-access read buffers, with a 1 MiB default.
- Opt-in progressive reads through `SmbReadRamp`.
- Read benchmarks, reproduction instructions and regression coverage.

### Changed

- Respect SMB 2.1 large-MTU limits and multi-credit request accounting.
- Improve buffer copying, cached seeks, short reads and EOF handling.
- Standardize public documentation and remove deployment details and media
  fingerprints from published benchmark results.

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
