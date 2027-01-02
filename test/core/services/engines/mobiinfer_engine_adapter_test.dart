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

  Future<EngineStartResult> start({
    int context = 64000,
    MobiInferKvPrecision precision = MobiInferKvPrecision.auto,
    int budget = 10200,
    MobiInferSpeculativeMode speculative = MobiInferSpeculativeMode.auto,
    int draftMax = 0,
  }) => adapter.start(
    modelId: MobiInferModelStore.modelId,
    settings: ServerLaunchSettings(
      listenMode: ServerListenMode.allInterfaces,
      contextSize: context,
      mobiInferKvPrecision: precision,
      mobiInferMemoryBudgetMb: budget,
      mobiInferSpeculativeMode: speculative,
      mobiInferDraftMax: draftMax,
      cpuThreads: 8,
      port: 18080,
      apiKey: 'private-key',
    ),
    onPhase: (_) {},
  );

  setUp(() {
    calls = [];
    supported = serving = installed = true;
    launch = () async => {
      'port': 18080,
      'modelId': 'server-alias',
      'contextSize': calls.last.arguments['contextSize'],
      'startupBudgetMb': calls.last.arguments['memoryBudgetMb'],
      'kvPaged': true,
    };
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
    'preserves a 64000 context, loopback and the advertised model alias',
    () async {
      final result = await start();
      expect(result.host, '127.0.0.1');
      expect(result.activeModelId, MobiInferModelStore.modelId);
      expect(result.activeModelName, 'server-alias');
      expect(result.contextCapacityTokens, 64000);
      expect(calls.last.arguments, {
        'modelDir': '/test/hq2',
        'host': '127.0.0.1',
        'port': 18080,
        'contextSize': 64000,
        'kvPrecision': 'auto',
        'memoryBudgetMb': 10200,
        'speculativeMode': 'auto',
        'draftPath': '',
        'draftMax': 0,
        'cpuThreads': 8,
        'apiKey': 'private-key',
      });
      expect(adapter.hasResources && adapter.isRunning, isTrue);
      await adapter.stop(onPhase: (_) {});
      expect(calls.last.method, 'stop');
      expect(adapter.hasResources, isFalse);
    },
  );

  test(
    'explicit MobiInfer speculation is verified and mismatch releases the helper',
    () async {
      for (final (mode, family, depth) in [
        (MobiInferSpeculativeMode.disabled, '', 0),
        (MobiInferSpeculativeMode.bundledSpine, 'draft-dflashspine', 4),
      ]) {
        launch = () async => {
          'port': 18080,
          'modelId': 'server-alias',
          'contextSize': calls.last.arguments['contextSize'],
          'startupBudgetMb': 10200,
          'kvPaged': true,
          'activeDraftFamily': family,
        };
        await start(speculative: mode, draftMax: depth);
        final args = calls.last.arguments as Map;
        expect(args['speculativeMode'], mode.name);
        expect(args['draftMax'], depth);
        expect(args['draftPath'], '');
        await adapter.stop(onPhase: (_) {});
      }
      launch = () async => {
        'port': 18080,
        'modelId': 'server-alias',
        'contextSize': 64000,
        'startupBudgetMb': 10200,
        'kvPaged': true,
        'activeDraftFamily': '',
      };
      await expectLater(
        start(speculative: MobiInferSpeculativeMode.bundledSpine),
        throwsA(
          isA<EngineAdapterException>().having(
            (e) => e.kind,
            'kind',
            EngineRuntimeErrorKind.speculativeUnavailable,
          ),
        ),
      );
      expect(adapter.hasResources, isFalse);
      expect(calls.last.method, 'stop');
    },
  );

  test(
    'passes valid settings unchanged at the F16 and 256K boundaries',
    () async {
      for (final (tokens, precision) in [
        (512, MobiInferKvPrecision.auto),
        (32768, MobiInferKvPrecision.f16),
        (131072, MobiInferKvPrecision.q8_0),
        (262144, MobiInferKvPrecision.tq4_0),
      ]) {
        await start(context: tokens, precision: precision, budget: 7600);
        final args = calls.last.arguments as Map;
        expect(args['contextSize'], tokens);
        expect(args['kvPrecision'], precision.name);
        expect(args['memoryBudgetMb'], 7600);
        await adapter.stop(onPhase: (_) {});
      }
    },
  );

  test(
    'does not launch with F16 above 32K or an out-of-range context',
    () async {
      await expectLater(
        start(context: 32769, precision: MobiInferKvPrecision.f16),
        throwsA(
          isA<EngineAdapterException>().having(
            (e) => e.kind,
            'kind',
            EngineRuntimeErrorKind.mobiInferKvConflict,
          ),
        ),
      );
      for (final tokens in [511, 262145]) {
        await expectLater(
          start(context: tokens),
          throwsA(
            isA<EngineAdapterException>().having(
              (e) => e.kind,
              'kind',
              EngineRuntimeErrorKind.mobiInferContextLimit,
            ),
          ),
        );
      }
      expect(calls.map((c) => c.method), everyElement('supported'));
      expect(adapter.hasResources, isFalse);
    },
  );

  test(
    'rejects a clamped or missing native context and stops the helper',
    () async {
      for (final actual in [131072, null]) {
        launch = () async => {
          'port': 18080,
          'modelId': 'server-alias',
          'contextSize': actual,
          'startupBudgetMb': 10200,
          'kvPaged': true,
        };
        await expectLater(
          start(context: 262144),
          throwsA(
            isA<EngineAdapterException>().having(
              (e) => e.kind,
              'kind',
              EngineRuntimeErrorKind.mobiInferContextLimit,
            ),
          ),
        );
        expect(calls.last.method, 'stop');
        expect(adapter.isRunning || adapter.hasResources, isFalse);
      }
    },
  );

  test(
    'surfaces KV setup and memory gate errors without native details',
    () async {
      for (final entry in {
        'kv_setup_failed': EngineRuntimeErrorKind.mobiInferKvSetupFailed,
        'context_limit': EngineRuntimeErrorKind.mobiInferContextLimit,
      }.entries) {
        launch = () async =>
            throw PlatformException(code: entry.key, message: 'private/path');
        await expectLater(
          start(),
          throwsA(
            isA<EngineAdapterException>()
                .having((e) => e.kind, 'kind', entry.value)
                .having((e) => e.detail, 'detail', entry.key),
          ),
        );
        expect(calls.last.method, 'stop');
        expect(adapter.hasResources, isFalse);
      }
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
