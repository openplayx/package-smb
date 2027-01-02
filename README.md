# package-smb

A native SMB/CIFS client library for Dart, with streaming and asynchronous
random-access file operations. Supported dialects are SMB 1.0/CIFS, SMB 2.0,
SMB 2.1 and SMB 3, including SMB 3 encryption.

The repository is named `package-smb`; the Dart package and import namespace
remain `smb_connect` for compatibility.

## Requirements and installation

Requires Dart 3.3 or later, within the Dart 3.x release series. The library uses
`dart:io` and requires a platform with socket and file support.

To use this repository's changes, add the Git dependency:

```yaml
dependencies:
  smb_connect:
    git:
      url: https://github.com/openplayx/package-smb.git
      ref: main
```

Pin `ref` to a commit for reproducible builds. The read-tuning changes described
below are repository changes beyond the upstream 0.0.9 release.

## Quick start

Provide credentials through your application's configuration. This command-line
example reads them from environment variables:

```dart
import 'dart:io';

import 'package:smb_connect/smb_connect.dart';

Future<void> main() async {
  final env = Platform.environment;
  final connect = await SmbConnect.connectAuth(
    host: env['SMB_HOST']!,
    domain: env['SMB_DOMAIN'] ?? '',
    username: env['SMB_USERNAME']!,
    password: env['SMB_PASSWORD']!,
  );

  try {
    final shares = await connect.listShares();
    for (final share in shares) {
      print(share.path);
    }
  } finally {
    await connect.close();
  }
}
```

Paths below use `/public` as an example share. Replace it with a share available
on your server. The snippets assume an open `connect` connection.

## File operations

### List files and folders

```dart
final folder = await connect.file('/public');
final files = await connect.listFiles(folder);
for (final file in files) {
  print(file.path);
}
```

### Create files and folders

```dart
final folder = await connect.createFolder('/public/example');
final file = await connect.createFile('/public/example/message.txt');
```

### Read a stream

```dart
final file = await connect.file('/public/example/message.txt');
final stream = await connect.openRead(file);
await for (final bytes in stream) {
  print('Read ${bytes.length} bytes');
}
```

### Write a stream

Import `dart:convert` for `utf8` in this example.

```dart
final file = await connect.createFile('/public/example/message.txt');
final writer = await connect.openWrite(file);
try {
  writer.add(utf8.encode('Hello from Dart.'));
  await writer.flush();
} finally {
  await writer.close();
}
```

### Read at a specific position

```dart
final file = await connect.file('/public/example/message.txt');
final reader = await connect.open(file);
try {
  await reader.setPosition(0);
  final bytes = await reader.read(10);
  print('Read ${bytes.length} bytes');
} finally {
  await reader.close();
}
```

### Rename and delete

```dart
final file = await connect.file('/public/example/message.txt');
final renamed = await connect.rename(file, '/public/example/renamed.txt');
await connect.delete(renamed);
```

See the [complete example](example/smb_connect_example.dart) for more operations.

## Read performance

Random-access reads use a **1 MiB buffer per open file** by default. Set
`readBufferSize` on `SmbConnect.connectAuth()` to configure a cap between 4 KiB
and 4 MiB. SMB 2.1 large-MTU reads respect the server's negotiated limits and
available credits. Older servers use smaller requests. Reads remain serial.

For playback startup and seeks, opt into progressive reads:

```dart
final reader = await connect.open(file, readRamp: SmbReadRamp());
try {
  final firstChunk = await reader.read(64 * 1024);
  // Forward firstChunk promptly, then read subsequent chunks as needed.
} finally {
  await reader.close();
}
```

The ramp progresses from 64 KiB to 256 KiB after 64 KiB has been consumed, then
to 1 MiB after 320 KiB total. It requests no more ahead than the connection
delivers in a second, with smaller reads on a slow one: requests cannot be
taken back, and after a seek they arrive first. Each reader needs its own ramp. Uncached seeks
reset progress; cached seeks reuse existing data. Omitting `readRamp` keeps
fixed-size reads.

## Documentation

- [Read tuning and benchmark reproduction](docs/read_tuning.md)
- [Read-buffer sweep](docs/read_buffer_sweep.md)
- [Read-buffer preset comparison](docs/read_presets.md)
- [Progressive playback reads](docs/progressive_reads.md)

## Development

```sh
dart pub get
dart analyze
dart test
```

Keep real server credentials and benchmark configuration outside the repository.
Use placeholder values in examples and remove media fingerprints from benchmark
results before sharing them.

## Compatibility notes

Earlier upstream notes reported iOS release-build issues with Flutter 3.22.x
and suggested Flutter 3.27.x as a workaround. This is a historical report;
compatibility with your Flutter version should be verified in your application.

## Origin and license

Maintained by [OpenPlayX](https://github.com/openplayx). This repository derives
from [vadia/smb_connect](https://github.com/vadia/smb_connect) by
[Vadim Babin](https://github.com/vadia), with the original attribution preserved. The public repository starts from a
clean source snapshot.

Licensed under the Apache License, Version 2.0. See [LICENSE](LICENSE) for the
full license text and original copyright notice.
