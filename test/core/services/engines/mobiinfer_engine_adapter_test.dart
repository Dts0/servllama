import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:servllama/core/models/engine_runtime_state.dart';
import 'package:servllama/core/models/server_launch_settings.dart';
import 'package:servllama/core/services/engines/inference_engine_adapter.dart';
import 'package:servllama/core/services/engines/mobiinfer_engine_adapter.dart';
import 'package:servllama/core/services/mobiinfer_model_store.dart';
import 'package:servllama/core/services/server_launch_settings_loader.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('servllama/mobiinfer');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late MobiInferEngineAdapter adapter;
  late List<MethodCall> calls;
  late bool supported;
  late Future<Object?> Function() launch;
  late bool serving;
  late bool installed;

  Future<EngineStartResult> start() => adapter.start(
    modelId: MobiInferModelStore.modelId,
    settings: const ServerLaunchSettings(
      listenMode: ServerListenMode.allInterfaces,
      contextSize: 64000,
      cpuThreads: 8,
      port: 18080,
      apiKey: 'private-key',
    ),
    onPhase: (_) {},
  );

  setUp(() {
    calls = [];
    supported = serving = installed = true;
    launch = () async => {'port': 18080, 'modelId': 'server-alias'};
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'supported':
          return supported;
        case 'start':
          return launch();
        case 'stop':
          return null;
        case 'isRunning':
          return serving;
        default:
          throw MissingPluginException();
      }
    });
    adapter = MobiInferEngineAdapter(
      settingsLoader: ServerLaunchSettingsLoader(),
      installedDirectory: () async => installed ? Directory('/test/hq2') : null,
    );
  });

  tearDown(() {
    adapter.dispose();
    messenger.setMockMethodCallHandler(channel, null);
  });

  test(
    'clamps context, keeps loopback and uses the advertised model alias',
    () async {
      final result = await start();
      expect(result.host, '127.0.0.1');
      expect(result.activeModelId, MobiInferModelStore.modelId);
      expect(result.activeModelName, 'server-alias');
      expect(calls.last.arguments, {
        'modelDir': '/test/hq2',
        'host': '127.0.0.1',
        'port': 18080,
        'contextSize': 8192,
        'cpuThreads': 8,
        'apiKey': 'private-key',
      });
      expect(adapter.hasResources && adapter.isRunning, isTrue);
      await adapter.stop(onPhase: (_) {});
      expect(calls.last.method, 'stop');
      expect(adapter.hasResources, isFalse);
    },
  );

  test('missing package and unsupported hardware do not launch', () async {
    installed = false;
    await expectLater(
      start(),
      throwsA(
        isA<EngineAdapterException>().having(
          (e) => e.kind,
          'kind',
          EngineRuntimeErrorKind.modelRequired,
        ),
      ),
    );
    supported = false;
    await expectLater(
      start(),
      throwsA(
        isA<EngineAdapterException>().having(
          (e) => e.kind,
          'kind',
          EngineRuntimeErrorKind.backendUnavailable,
        ),
      ),
    );
    expect(calls.map((c) => c.method), everyElement('supported'));
  });

  test('non-NPU response releases resources and redacts native text', () async {
    launch = () async => throw PlatformException(
      code: 'npu_unavailable',
      message: 'sensitive text',
    );
    await expectLater(
      start(),
      throwsA(
        isA<EngineAdapterException>()
            .having(
              (e) => e.kind,
              'kind',
              EngineRuntimeErrorKind.backendUnavailable,
            )
            .having((e) => e.detail, 'detail', 'npu_unavailable'),
      ),
    );
    expect(calls.last.method, 'stop');
    expect(adapter.hasResources, isFalse);
  });

  test('cancel during load ignores a late native reply', () async {
    final began = Completer<void>();
    final pending = Completer<Object?>();
    launch = () {
      began.complete();
      return pending.future;
    };
    final finished = expectLater(
      start(),
      throwsA(isA<EngineOperationCancelledException>()),
    );
    await began.future;
    await adapter.cancel(onPhase: (_) {});
    pending.complete({'port': 18080, 'modelId': 'late'});
    await finished;
    expect(adapter.isRunning || adapter.hasResources, isFalse);
  });

  testWidgets('reports process death while serving', (tester) async {
    await start();
    serving = false;
    await tester.pump(const Duration(seconds: 4));
    expect(adapter.hasResources || adapter.isRunning, isFalse);
  });
}
