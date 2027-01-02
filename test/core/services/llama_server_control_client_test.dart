import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:servllama/core/services/llama_server_control_client.dart';

void main() {
  test('slots verifies actual boolean state and authentication', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final client = LlamaServerControlClient();
    client.updateBaseUrl('http://127.0.0.1:${server.port}');
    Object body = <Object>[];
    var status = HttpStatus.ok;
    final requests = <(String, String?)>[];
    server.listen((request) async {
      requests.add((request.uri.path, request.headers.value('authorization')));
      request.response.statusCode = status;
      request.response.headers.contentType = ContentType.json;
      request.response.write(jsonEncode(body));
      await request.response.close();
    });
    Future<bool?> read() => client.fetchSpeculativeState(apiKey: 'fixture');
    body = [
      {'id': 0, 'speculative': true},
      {'id': 1, 'speculative': true},
    ];
    expect(await read(), isTrue);
    body = [
      {'id': 0, 'speculative': false},
    ];
    expect(await read(), isFalse);
    body = [
      {'id': 0, 'speculative': true},
      {'id': 1, 'speculative': false},
    ];
    expect(await read(), isNull);
    body = [
      {'id': 0, 'speculative': 'true'},
    ];
    expect(await read(), isNull);
    body = <Object>[];
    expect(await read(), isNull);
    body = [
      {'id': 0, 'speculative': true},
    ];
    status = HttpStatus.serviceUnavailable;
    expect(await read(), isNull);
    expect(requests, everyElement(('/slots', 'Bearer fixture')));
  });
}
