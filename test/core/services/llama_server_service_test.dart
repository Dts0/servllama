import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:servllama/core/logging/app_logger.dart';
import 'package:servllama/core/logging/file_log_sink.dart';
import 'package:servllama/core/services/llama_server_log_redactor.dart';
import 'package:servllama/core/services/llama_server_service.dart';
import 'package:servllama/features/logs/providers/app_logs_provider.dart';

String _record(String level, String message) =>
    jsonEncode({'type': 'log', 'time': 1234, 'level': level, 'msg': message});

void main() {
  test(
    'structured server logs redact escaped launch values after decoding',
    () async {
      final logger = AppLogger();
      addTearDown(logger.dispose);
      final redactor = LlamaServerLogRedactor([
        '--grammar',
        'hidden "grammar"',
        '--api-key',
        'private',
      ]);
      await logLlamaServerJsonLines(
        Stream.value(
          'plain private\n${_record('info', 'loading hidden "grammar"')}',
        ),
        logger,
        redactor: redactor,
      );
      final messages = logger
          .entriesFor(LogChannel.server)
          .map((e) => e.message);
      expect(messages, ['plain [REDACTED]', 'loading [REDACTED]']);
    },
  );

  test(
    'expert metrics keep their debug level through filtering and export',
    () async {
      final logger = AppLogger();
      addTearDown(logger.dispose);
      final logs = AppLogsProvider(logger: logger);
      addTearDown(logs.dispose);
      const metric =
          'hot experts: slot=0 request=17 layer=3 prompt=9/10(90.00%) '
          'decode=1/2(50.00%) first32=1/2(50.00%) later=n/a';
      final line = _record('debug', '$metric\n');
      final split = line.indexOf('experts');
      await logLlamaServerJsonLines(
        Stream.fromIterable([
          '${_record('info', 'hot experts: selected 2/8')}\n${line.substring(0, split)}',
          '${line.substring(split)}\r\n${_record('warn', 'warning')}\n',
          _record('error', 'error'),
        ]),
        logger,
      );
      expect(logs.logs.map((entry) => entry.level), [
        LogLevel.info,
        LogLevel.debug,
        LogLevel.warning,
        LogLevel.error,
      ]);
      final result = logs.query(channel: LogChannel.server, text: 'layer=3');
      expect(
        logs.formatEntry(result.single),
        endsWith('[DEBUG] [server] $metric'),
      );
      expect(logs.query(minimumLevel: LogLevel.info, text: 'layer=3'), isEmpty);
    },
  );

  test('private debug payloads and damaged records stay out of logs', () async {
    final directory = await Directory.systemTemp.createTemp('servllama_logs_');
    addTearDown(() => directory.delete(recursive: true));
    final sink = FileLogSink(logsDirectory: directory);
    final logger = AppLogger()..attachSink(sink);
    addTearDown(logger.dispose);
    const preload =
        'hot experts: preload layer=0 experts=2/8 MiB=1.25 whole_banks=0/3';
    final records = [
      'startup diagnostic',
      _record('info', 'srv          init: api_keys: ****1234'),
      _record(
        'debug',
        'srv   log_server_r: request: private\nhot experts: injected',
      ),
      _record('debug', 'slot process_toke: next token: private'),
      '{"type":"log","level":"debug","msg":"private',
      '{"type":"other","level":"info","msg":"private"}',
      'backend diagnostic${_record('debug', preload)}',
    ];
    await logLlamaServerJsonLines(Stream.value(records.join('\n')), logger);
    const expected = ['startup diagnostic', 'backend diagnostic', preload];
    expect(
      logger.entriesFor(LogChannel.server).map((entry) => entry.message),
      expected,
    );
    final saved = await sink.loadRecent(10);
    expect(saved.map((entry) => entry.message), expected);
    expect(saved.last.level, LogLevel.debug);
  });
}
