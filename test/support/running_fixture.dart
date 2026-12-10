import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sharkduck/robot_api.dart';

typedef JsonObject = Map<String, dynamic>;

class RunningFixture {
  RunningFixture._(this.port, this._http);

  final int port;
  final HttpClient _http;

  RobotEndpoint get endpoint => RobotEndpoint.parse('127.0.0.1:$port');

  static Future<RunningFixture> start() async {
    final python =
        Platform.environment['SHARKDUCK_TEST_PYTHON'] ??
        (Platform.isWindows ? 'python' : 'python3');
    final fixture = Platform.script.resolve('');
    final path = File('integration_test/fixtures/v340_fixture.py');
    if (!path.existsSync()) {
      throw StateError('Fixture must be run from the project root ($fixture).');
    }
    final process = await Process.start(python, ['-B', path.absolute.path]);
    final errors = process.stderr.transform(utf8.decoder).join();
    final http = HttpClient()..findProxy = (_) => 'DIRECT';
    addTearDown(() async {
      http.close(force: true);
      process.kill();
      await process.exitCode.timeout(const Duration(seconds: 5));
      final message = await errors;
      if (message.isNotEmpty) {
        fail('Protocol fixture logged an unexpected error:\n$message');
      }
    });
    final line = await process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .first
        .timeout(const Duration(seconds: 5));
    return RunningFixture._(
      (jsonDecode(line) as JsonObject)['port'] as int,
      http,
    );
  }

  Future<JsonObject> _request(String path, {JsonObject? body}) async {
    final uri = Uri.http('127.0.0.1:$port', path);
    final request = await _http.openUrl(body == null ? 'GET' : 'POST', uri);
    if (body != null) {
      request.headers.contentType = ContentType.json;
      final payload = utf8.encode(jsonEncode(body));
      request.contentLength = payload.length;
      request.add(payload);
    }
    final response = await request.close().timeout(const Duration(seconds: 3));
    final text = await response.transform(utf8.decoder).join();
    expect(response.statusCode, HttpStatus.ok, reason: '$path returned $text');
    return jsonDecode(text) as JsonObject;
  }

  Future<void> scenario(JsonObject body) async {
    await _request('/_fixture/scenario', body: body);
  }

  Future<JsonObject> observations() => _request('/_fixture/observations');

  Future<List<JsonObject>> rows(String key) async {
    return List<JsonObject>.from((await observations())[key] as List<dynamic>);
  }

  Future<void> waitForRequest(String path) async {
    await waitUntil(() async {
      final data = await observations();
      return (data['requests'] as List<dynamic>).contains(path);
    });
  }
}

Future<void> waitUntil(
  FutureOr<bool> Function() predicate, {
  Duration timeout = const Duration(seconds: 3),
}) async {
  final stopwatch = Stopwatch()..start();
  while (stopwatch.elapsed < timeout) {
    if (await predicate()) return;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  fail('Expected a condition within $timeout.');
}
