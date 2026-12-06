import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:smb_connect/smb_connect.dart';

/// Reads an existing file without writing it. Credentials stay in a private
/// local JSON file and are never logged. The optional port connects only to a
/// local proxy; host/username/path still identify the actual SMB source.
Future<void> main(List<String> args) async {
  if (args.isEmpty) {
    stderr
        .writeln('Usage: dart run tool/read_benchmark.dart PRIVATE_CONFIG.json '
            '[--buffer-kib=1024] [--seconds=30] [--offset=0] [--port=19445] '
            '[--bytes-mib=256] [--first-fetch] [--verify-only] [--ramp]');
    exitCode = 64;
    return;
  }
  int option(String key, int fallback) => int.parse(args
      .firstWhere((a) => a.startsWith('--$key='),
          orElse: () => '--$key=$fallback')
      .split('=')
      .last);
  final c =
      jsonDecode(await File(args.first).readAsString()) as Map<String, dynamic>;
  final buffer = option('buffer-kib', 1024) * 1024;
  final maxBytes = option('bytes-mib', 256) * 1024 * 1024;
  final isolateFirstFetch = args.contains('--first-fetch');
  final port = option('port', 0),
      offset = option('offset', 0),
      seconds = option('seconds', 30);
  Future<void> run() async {
    final connection = await SmbConnect.connectAuth(
        host: c['host'] as String,
        username: c['username'] as String,
        password: c['password'] as String,
        domain: c['domain'] as String? ?? '',
        readBufferSize: buffer);
    try {
      final file = await connection.file(c['file'] as String);
      if (!file.isExists) throw StateError('Test file unavailable');
      // --ramp opens the file as the App does for playback: a progressive
      // read ramp, which also enables READ pipelining on SMB2.
      final reader = await connection.open(file,
          readRamp: args.contains('--ramp') ? SmbReadRamp() : null);
      try {
        if (args.contains('--verify-only')) {
          for (final raw in c['checks'] as List<dynamic>) {
            final check = raw as Map<String, dynamic>;
            await reader.setPosition(check['offset'] as int);
            final bytes = await reader.read(check['length'] as int);
            if (sha256.convert(bytes).toString() != check['sha256']) {
              throw StateError('Read data checksum mismatch');
            }
            if (bytes.length >= 8192) {
              for (final distance in [8192, 4096, 6144]) {
                final at = bytes.length - distance;
                await reader.setPosition((check['offset'] as int) + at);
                final slice = await reader.read(1024);
                if (sha256.convert(slice) !=
                    sha256.convert(bytes.sublist(at, at + 1024))) {
                  throw StateError('Cached seek data mismatch');
                }
              }
            }
          }
          await reader.setPosition(file.size - 4096);
          if ((await reader.read(8192)).length != 4096 ||
              (await reader.read(1)).isNotEmpty ||
              await reader.readByte() != -1) {
            throw StateError('EOF validation failed');
          }
          stdout.writeln(jsonEncode({
            'verified': true,
            'checks': (c['checks'] as List).length,
            'eof': true
          }));
          return;
        }
        if (isolateFirstFetch) await reader.read(0);
        await reader.setPosition(offset);
        final watch = Stopwatch()..start();
        var total = 0, reads = 0;
        int? firstReadMicros;
        int? firstFetchMicros;
        // Startup: how long until the first 8 MiB (a few seconds of video).
        int? first8MiBMicros;
        String? firstHash;
        while (watch.elapsedMilliseconds < seconds * 1000 && total < maxBytes) {
          final count = min(
              256 * 1024, min(maxBytes - total, file.size - offset - total));
          Uint8List b;
          if (isolateFirstFetch && reads == 0) {
            final first = await reader.read(min(1, count));
            firstFetchMicros = watch.elapsedMicroseconds;
            final rest = await reader.read(count - first.length);
            b = Uint8List(first.length + rest.length)
              ..setRange(0, first.length, first)
              ..setRange(first.length, first.length + rest.length, rest);
          } else {
            b = await reader.read(count);
          }
          firstReadMicros ??= watch.elapsedMicroseconds;
          if (b.isEmpty) break;
          firstHash ??=
              sha256.convert(b.sublist(0, min(b.length, 65536))).toString();
          total += b.length;
          reads++;
          if (total >= 8 << 20) first8MiBMicros ??= watch.elapsedMicroseconds;
        }
        watch.stop();
        stdout.writeln(jsonEncode({
          'bufferBytes': buffer,
          'offset': offset,
          'bytes': total,
          'seconds': watch.elapsedMicroseconds / 1e6,
          'MBps': total / watch.elapsedMicroseconds,
          'Mbps': total * 8 / watch.elapsedMicroseconds,
          'reads': reads,
          'firstReadMs': (firstReadMicros ?? 0) / 1000,
          'firstFetchMs':
              firstFetchMicros == null ? null : firstFetchMicros / 1000,
          'first8MiBMs':
              first8MiBMicros == null ? null : first8MiBMicros / 1000,
          'fileOpenIncludedInTiming': !isolateFirstFetch,
          'processRssBytes': ProcessInfo.currentRss,
          'first64KiBSHA256': firstHash
        }));
      } finally {
        await reader.close();
      }
    } finally {
      await connection.close();
    }
  }

  if (port == 0) {
    await run();
  } else {
    await IOOverrides.runZoned(run, socketConnect: (host, number,
        {sourceAddress, int sourcePort = 0, Duration? timeout}) async {
      if (host != c['host'] || number != 445) {
        throw StateError('Unexpected connection target');
      }
      return (await Socket.startConnect('127.0.0.1', port)).socket;
    });
  }
}
