import 'dart:async';
import 'dart:io';
import '../../../support/speculative_gguf_fixture.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:servllama/core/logging/app_logger.dart';
import 'package:servllama/core/models/engine_runtime_state.dart';
import 'package:servllama/core/models/model_descriptor.dart';
import 'package:servllama/core/models/server_launch_settings.dart';
import 'package:servllama/core/repositories/local_model_repository.dart';
import 'package:servllama/core/services/engines/inference_engine_adapter.dart';
import 'package:servllama/core/services/engines/llama_cpp_engine_adapter.dart';
import 'package:servllama/core/models/llama_cpp_backend.dart';
import 'package:servllama/core/services/llama_cpp_device_probe_service.dart';
import 'package:servllama/core/services/llama_server_control_client.dart';
import 'package:servllama/core/services/llama_server_service.dart';
import 'package:servllama/core/services/server_launch_settings_loader.dart';

void main() {
  group('LlamaCppEngineAdapter', () {
    test(
      'MTP uses validated target and stops if the slots did not enable it',
      () async {
        final dir = Directory.systemTemp.createTempSync('mtp-adapter');
        try {
          final target = specGgufFixture(
            dir,
            'target.gguf',
            arch: 'qwen4exp',
            nextn: 1,
            mtpTensor: true,
          );
          final model = ModelDescriptor(
            id: 'target',
            modelName: 'target',
            sizeBytes: target.lengthSync(),
            storedDirectoryPath: dir.path,
            storedFilePath: target.path,
            importedAt: DateTime(2026),
          );
          for (final actual in [true, false, null]) {
            final process = _FakeProcessService();
            final control = _FakeControlClient(speculativeState: actual);
            final adapter = _adapter(
              process: process,
              control: control,
              models: [model],
            );
            final future = adapter.start(
              modelId: 'target',
              settings: const ServerLaunchSettings(
                llamaSpeculativeMode: LlamaSpeculativeMode.mtp,
                llamaDraftMax: 5,
                apiKey: 'test-key',
              ),
              onPhase: (_) {},
            );
            if (actual == true) {
              await future;
              expect(adapter.isRunning, isTrue);
              await adapter.stop(onPhase: (_) {});
            } else {
              await expectLater(
                future,
                throwsA(
                  isA<EngineAdapterException>().having(
                    (e) => e.kind,
                    'kind',
                    EngineRuntimeErrorKind.speculativeUnavailable,
                  ),
                ),
              );
              expect(adapter.isRunning, isFalse);
              expect(process.stopCount, 1);
            }
            final args = process.startArguments.single;
            expect(
              args,
              containsAllInOrder([
                '--spec-type',
                'draft-mtp',
                '--spec-draft-n-max',
                '5',
              ]),
            );
            expect(control.specApiKey, 'test-key');
          }
        } finally {
          dir.deleteSync(recursive: true);
        }
      },
    );

    test(
      'one environment snapshot reaches probing and native or CPU startup',
      () async {
        for (final backend in [LlamaCppBackend.cpu, LlamaCppBackend.hexagon]) {
          final process = _FakeProcessService();
          final probe = _FakeProbe(
            const LlamaCppDeviceProbeResult(hexagonDeviceName: 'HTP0'),
          );
          final adapter = _adapter(
            process: process,
            control: _FakeControlClient(),
            probe: probe,
          );
          await adapter.start(
            modelId: 'alpha',
            settings: ServerLaunchSettings(
              llamaCppBackend: backend,
              customEnvironment: 'GGML_HEXAGON_POWER_MODE=balanced',
            ),
            onPhase: (_) {},
          );
          expect(process.startEnvironments.single, {
            'GGML_HEXAGON_POWER_MODE': 'balanced',
          });
          if (backend == LlamaCppBackend.hexagon) {
            expect(probe.environments.single, process.startEnvironments.single);
          } else {
            expect(probe.environments, isEmpty);
          }
        }
      },
    );
    test(
      'invalid environment is rejected before native probing or startup',
      () async {
        final process = _FakeProcessService();
        final probe = _FakeProbe(
          const LlamaCppDeviceProbeResult(hexagonDeviceName: 'HTP0'),
        );
        final adapter = _adapter(
          process: process,
          control: _FakeControlClient(),
          probe: probe,
        );
        await expectLater(
          adapter.start(
            modelId: 'alpha',
            settings: const ServerLaunchSettings(
              llamaCppBackend: LlamaCppBackend.hexagon,
              customEnvironment: 'INVALID',
            ),
            onPhase: (_) {},
          ),
          throwsA(
            isA<EngineAdapterException>().having(
              (e) => e.kind,
              'kind',
              EngineRuntimeErrorKind.invalidServerEnvironment,
            ),
          ),
        );
        expect(probe.calls, 0);
        expect(process.startBackends, isEmpty);
      },
    );
    test(
      'CPU starts without JNI probing or vendor library availability',
      () async {
        final process = _FakeProcessService();
        final probe = _FakeProbe(LlamaCppDeviceProbeResult.cpuOnly);
        final adapter = _adapter(
          process: process,
          control: _FakeControlClient(),
          probe: probe,
        );
        await adapter.start(modelId: 'alpha', onPhase: (_) {});
        expect(probe.calls, 0);
        expect(process.startBackends, [LlamaCppBackend.cpu]);
        expect(
          process.startArguments.single,
          containsAllInOrder(['--device', 'none']),
        );
      },
    );

    test(
      'partial CPU preload checks the executable without probing JNI',
      () async {
        for (final supported in [false, true]) {
          final process = _FakeProcessService();
          final probe = _FakeProbe(
            parseLlamaCppListDevices(
              'ServLlama: --preload-mib${supported ? ' --hot-experts' : ''}\n'
              'Available devices:\n  (none)',
            ),
          );
          final adapter = _adapter(
            process: process,
            control: _FakeControlClient(),
            probe: probe,
          );
          await adapter.start(
            modelId: 'alpha',
            settings: const ServerLaunchSettings(
              preloadWithLazyNgram: true,
              preloadBudgetMiB: 6144,
              customEnvironment: 'OMP_NUM_THREADS=4',
            ),
            onPhase: (_) {},
          );
          expect(probe.calls, 0);
          expect(probe.cpuEnvironments.single, {'OMP_NUM_THREADS': '4'});
          final args = process.startArguments.single;
          expect(args, containsAllInOrder(['--preload-mib', '6144']));
          expect(args.contains('--hot-experts'), supported);
        }
      },
    );
    test(
      'official Snapdragon builds dispatch the discovered accelerator via CLI',
      () async {
        final process = _FakeProcessService();
        final probe = _FakeProbe(
          const LlamaCppDeviceProbeResult(
            hexagonDeviceName: 'HTP0',
            useNativeRuntime: false,
          ),
        );
        final adapter = _adapter(
          process: process,
          control: _FakeControlClient(),
          probe: probe,
        );
        await adapter.start(
          modelId: 'alpha',
          settings: const ServerLaunchSettings(
            llamaCppBackend: LlamaCppBackend.hexagon,
            preloadWithLazyNgram: true,
            preloadBudgetMiB: 5120,
          ),
          onPhase: (_) {},
        );
        expect(process.startBackends.single, LlamaCppBackend.hexagon);
        expect(process.nativeDispatch.single, isFalse);
        expect(
          process.startArguments.single,
          containsAllInOrder([
            '--load-mode',
            'mmap',
            '--lazy-mode',
            'on',
            '--device',
            'HTP0',
          ]),
        );
        expect(process.startArguments.single, isNot(contains('--preload-mib')));
      },
    );

    test(
      'Hexagon uses the JNI dispatch and the discovered device name',
      () async {
        final process = _FakeProcessService();
        final probe = _FakeProbe(
          const LlamaCppDeviceProbeResult(
            openclDeviceName: 'GPUOpenCL',
            hexagonDeviceName: 'HTP0',
          ),
        );
        final adapter = _adapter(
          process: process,
          control: _FakeControlClient(),
          probe: probe,
        );
        await adapter.start(
          modelId: 'alpha',
          settings: const ServerLaunchSettings(
            llamaCppBackend: LlamaCppBackend.hexagon,
            llamaCppGpuLayers: 42,
            lazyMode: LlamaLazyMode.on,
            embeddingMode: true,
            embeddingPooling: EmbeddingPooling.last,
            cacheTypeK: KvCacheType.q8_0,
            customArgs: '--ctx-size 8192 --threads-batch 6',
          ),
          onPhase: (_) {},
        );
        expect(probe.calls, 1);
        expect(process.startBackends, [LlamaCppBackend.hexagon]);
        expect(process.nativeDispatch.single, isTrue);
        expect(
          process.startArguments.single,
          containsAllInOrder([
            '--cache-type-k',
            'q8_0',
            '--cache-type-v',
            'f16',
            '--embeddings',
            '--pooling',
            'last',
            '--load-mode',
            'mmap',
            '--lazy-mode',
            'on',
            '--override-tensor',
            'per_layer_token_embd=CPU',
            '--device',
            'HTP0',
            '-ngl',
            '42',
            '--ctx-size',
            '8192',
            '--threads-batch',
            '6',
          ]),
        );
      },
    );

    test(
      'combined runtime keeps n-grams lazy across OpenCL and CPU launches',
      () async {
        final process = _FakeProcessService();
        final probe = LlamaCppDeviceProbeService(
          readManifest: () async =>
              '{"distribution":"source-snapdragon","cpuCapabilities":["--preload-mib","--hot-experts"]}',
          runner: () async => 'Available devices:\n  GPUOpenCL: Adreno 840',
        );
        final adapter = _adapter(
          process: process,
          control: _FakeControlClient(),
          probe: probe,
        );
        const settings = ServerLaunchSettings(
          llamaCppBackend: LlamaCppBackend.opencl,
          preloadWithLazyNgram: true,
          preloadBudgetMiB: 5120,
          logLevel: ServerLogLevel.debug,
        );
        await adapter.start(
          modelId: 'alpha',
          settings: settings,
          onPhase: (_) {},
        );
        expect(process.startBackends.single, LlamaCppBackend.opencl);
        expect(process.nativeDispatch.single, isTrue);
        final gpuArgs = process.startArguments.single;
        expect(
          gpuArgs,
          containsAllInOrder([
            '--load-mode',
            'mmap',
            '--lazy-mode',
            'on',
            '--override-tensor',
            'per_layer_token_embd=CPU',
            '--device',
            'GPUOpenCL',
            '-ngl',
            '4',
          ]),
        );
        expect(gpuArgs, isNot(contains('--preload-mib')));
        expect(gpuArgs, isNot(contains('--hot-experts')));
        await adapter.stop(onPhase: (_) {});

        await adapter.start(
          modelId: 'alpha',
          settings: settings.copyWith(llamaCppBackend: LlamaCppBackend.cpu),
          onPhase: (_) {},
        );
        expect(process.startBackends.last, LlamaCppBackend.cpu);
        expect(
          process.startArguments.last,
          containsAllInOrder([
            '--load-mode',
            'mmap',
            '--preload-mib',
            '5120',
            '--hot-experts',
            '--lazy-mode',
            'on',
            '--override-tensor',
            'per_layer_token_embd=CPU',
            '--log-jsonl',
            '--device',
            'none',
          ]),
        );
      },
    );

    test('unavailable accelerator logs the CPU fallback', () async {
      final process = _FakeProcessService();
      final adapter = _adapter(process: process, control: _FakeControlClient());
      await adapter.start(
        modelId: 'alpha',
        settings: const ServerLaunchSettings(
          llamaCppBackend: LlamaCppBackend.hexagon,
        ),
        onPhase: (_) {},
      );
      expect(process.startBackends, [LlamaCppBackend.cpu]);
      final event = AppLogger.instance.entriesFor(LogChannel.engine).last;
      expect(event.level, LogLevel.warning);
      expect(event.message, contains('llama.backend_fallback'));
      expect(event.message, contains('requested="hexagon"'));
      expect(event.message, contains('backend="cpu"'));
      expect(
        process.startArguments.single,
        containsAllInOrder(['--device', 'none']),
      );
    });

    test(
      'failed stop retains adapter resources until a successful retry',
      () async {
        final process = _FakeProcessService();
        final adapter = _adapter(
          process: process,
          control: _FakeControlClient(),
        );
        await adapter.start(modelId: 'alpha', onPhase: (_) {});
        process.stopSucceeds = false;
        await expectLater(
          adapter.stop(onPhase: (_) {}),
          throwsA(isA<EngineAdapterException>()),
        );
        expect(adapter.hasResources, isTrue);
        process.stopSucceeds = true;
        await adapter.stop(onPhase: (_) {});
        expect(adapter.hasResources, isFalse);
      },
    );

    test('starts one model-specific process with alias and mmproj', () async {
      final process = _FakeProcessService();
      final control = _FakeControlClient();
      final adapter = _adapter(process: process, control: control);
      final phases = <RuntimePhase>[];

      final result = await adapter.start(modelId: 'alpha', onPhase: phases.add);

      expect(process.startArguments, hasLength(1));
      expect(
        process.startArguments.single,
        containsAllInOrder(<String>[
          '--model',
          '/models/alpha/model.gguf',
          '--alias',
          'alpha',
          '--mmproj',
          '/models/alpha/mmproj.gguf',
        ]),
      );
      expect(control.baseUrl, 'http://127.0.0.1:9000');
      expect(phases, <RuntimePhase>[
        RuntimePhase.startingServer,
        RuntimePhase.loadingModel,
      ]);
      expect(result.activeModelId, 'alpha');
      expect(result.activeModelName, 'alpha');
    });

    test('uses the configuration supplied by the runtime', () async {
      final process = _FakeProcessService();
      final control = _FakeControlClient();
      final adapter = _adapter(process: process, control: control);
      final result = await adapter.start(
        modelId: 'alpha',
        settings: const ServerLaunchSettings(
          listenMode: ServerListenMode.allInterfaces,
          port: 9091,
          apiKey: 'configured-key',
          contextSize: 8192,
          customArgs: '--threads-batch 6\n--ubatch-size 128',
        ),
        onPhase: (_) {},
      );
      expect(result.host, '0.0.0.0');
      expect(result.port, 9091);
      expect(control.baseUrl, 'http://127.0.0.1:9091');
      expect(
        process.startArguments.single,
        containsAllInOrder(['--host', '0.0.0.0', '--port', '9091']),
      );
      expect(process.startArguments.single, contains('configured-key'));
      expect(process.startArguments.single, contains('8192'));
      expect(
        process.startArguments.single.skip(
          process.startArguments.single.length - 4,
        ),
        ['--threads-batch', '6', '--ubatch-size', '128'],
      );
    });

    test(
      'applies the same custom options while changing the selected model',
      () async {
        final process = _FakeProcessService();
        final control = _FakeControlClient();
        final adapter = _adapter(process: process, control: control);
        const settings = ServerLaunchSettings(customArgs: '--ctx-size 16384');
        for (final modelId in ['alpha', 'beta']) {
          final result = await adapter.start(
            modelId: modelId,
            settings: settings,
            onPhase: (_) {},
          );
          expect(result.activeModelId, modelId);
          expect(result.activeModelName, modelId);
          expect(control.baseUrl, 'http://127.0.0.1:8080');
          final args = process.startArguments.last;
          expect(
            args,
            containsAllInOrder([
              '--model',
              '/models/$modelId/model.gguf',
              '--alias',
              modelId,
            ]),
          );
          expect(args.skip(args.length - 2), ['--ctx-size', '16384']);
          await adapter.stop(onPhase: (_) {});
        }
        expect(process.startArguments, hasLength(2));
      },
    );

    test(
      'reports invalid custom configuration without starting a model process',
      () async {
        final process = _FakeProcessService();
        final control = _FakeControlClient();
        final adapter = _adapter(process: process, control: control);
        for (final customArgs in [
          '--port 9001',
          '--model other.gguf',
          '--value "unfinished',
        ]) {
          await expectLater(
            adapter.start(
              modelId: 'alpha',
              settings: ServerLaunchSettings(customArgs: customArgs),
              onPhase: (_) {},
            ),
            throwsA(
              isA<EngineAdapterException>().having(
                (error) => error.kind,
                'kind',
                EngineRuntimeErrorKind.invalidServerArguments,
              ),
            ),
          );
        }
        expect(process.startArguments, isEmpty);
        expect(process.stopCount, 0);
        expect(control.baseUrl, isNull);
      },
    );

    test('stops the process when model readiness fails', () async {
      final process = _FakeProcessService();
      final adapter = _adapter(
        process: process,
        control: _FakeControlClient(ready: false),
      );

      await expectLater(
        adapter.start(modelId: 'alpha', onPhase: (_) {}),
        throwsA(
          isA<EngineAdapterException>().having(
            (error) => error.kind,
            'kind',
            EngineRuntimeErrorKind.modelLoadFailed,
          ),
        ),
      );
      expect(process.stopCount, 1);
      expect(process.isRunning, isFalse);
    });

    test('cancellation stops a partially started process', () async {
      final process = _FakeProcessService();
      final readiness = Completer<bool>();
      final adapter = _adapter(
        process: process,
        control: _FakeControlClient(readiness: readiness),
      );
      final startFuture = adapter.start(modelId: 'alpha', onPhase: (_) {});
      await Future<void>.delayed(Duration.zero);

      await adapter.cancel(onPhase: (_) {});
      readiness.complete(false);

      await expectLater(
        startFuture,
        throwsA(isA<EngineOperationCancelledException>()),
      );
      expect(process.stopCount, 1);
      expect(process.isRunning, isFalse);
    });
  });
}

LlamaCppEngineAdapter _adapter({
  required _FakeProcessService process,
  required _FakeControlClient control,
  List<ModelDescriptor>? models,
  LlamaCppDeviceProbeService? probe,
}) {
  return LlamaCppEngineAdapter(
    serverService: process,
    settingsLoader: _FixedSettingsLoader(),
    modelRepository: _FakeModelRepository(
      models ??
          <ModelDescriptor>[_model('alpha', vision: true), _model('beta')],
    ),
    controlClient: control,
    deviceProbeService:
        probe ??
        LlamaCppDeviceProbeService(
          resultOverride: () => LlamaCppDeviceProbeResult.cpuOnly,
        ),
  );
}

ModelDescriptor _model(String name, {bool vision = false}) => ModelDescriptor(
  id: name,
  modelName: name,
  sizeBytes: 1,
  storedDirectoryPath: '/models/$name',
  storedFilePath: '/models/$name/model.gguf',
  importedAt: DateTime(2026),
  mmprojFilePath: vision ? '/models/$name/mmproj.gguf' : null,
);

class _FakeModelRepository extends LocalModelRepository {
  _FakeModelRepository(this.models);

  final List<ModelDescriptor> models;

  @override
  Future<List<ModelDescriptor>> listModels() async => models;
}

class _FixedSettingsLoader extends ServerLaunchSettingsLoader {
  @override
  Future<ServerLaunchSettings> load() async =>
      const ServerLaunchSettings(port: 9000);
}

class _FakeProcessService implements LlamaServerProcessService {
  final StreamController<bool> _running = StreamController<bool>.broadcast();
  final List<List<String>> startArguments = <List<String>>[];
  final List<LlamaCppBackend> startBackends = [];
  final List<bool> nativeDispatch = [];
  final List<Map<String, String>> startEnvironments = [];
  bool stopSucceeds = true;
  bool _isRunning = false;
  int stopCount = 0;

  @override
  bool get isRunning => _isRunning;

  @override
  Stream<bool> get runningStateStream => _running.stream;

  @override
  void initForegroundTask() {}

  @override
  Future<bool> startServer({
    List<String>? args,
    LlamaCppBackend backend = LlamaCppBackend.cpu,
    bool useNativeRuntime = true,
    Map<String, String> environment = const {},
  }) async {
    startBackends.add(backend);
    nativeDispatch.add(useNativeRuntime);
    startEnvironments.add(Map.of(environment));
    startArguments.add(List<String>.of(args ?? const <String>[]));
    _isRunning = true;
    _running.add(true);
    return true;
  }

  @override
  Future<bool> stopServer() async {
    stopCount += 1;
    if (!stopSucceeds) return false;
    _isRunning = false;
    _running.add(false);
    return true;
  }
}

class _FakeProbe extends LlamaCppDeviceProbeService {
  _FakeProbe(this.result);
  final LlamaCppDeviceProbeResult result;
  final List<Map<String, String>> cpuEnvironments = [];
  @override
  Future<LlamaCppDeviceProbeResult> probeCpu({
    Map<String, String> environment = const {},
  }) async {
    cpuEnvironments.add(Map.of(environment));
    return result;
  }

  int calls = 0;
  final List<Map<String, String>> environments = [];
  @override
  Future<LlamaCppDeviceProbeResult> probe({
    bool force = false,
    Map<String, String> environment = const {},
  }) async {
    calls++;
    environments.add(Map.of(environment));
    return result;
  }
}

class _FakeControlClient implements LlamaServerControlClient {
  _FakeControlClient({
    this.ready = true,
    this.readiness,
    this.speculativeState,
  });

  final bool ready;
  final Completer<bool>? readiness;
  final bool? speculativeState;
  String? baseUrl;
  String? specApiKey;
  @override
  Future<bool?> fetchSpeculativeState({required String apiKey}) async {
    specApiKey = apiKey;
    return speculativeState;
  }

  @override
  void updateBaseUrl(String value) {
    baseUrl = value;
  }

  @override
  Future<bool> waitUntilReady({
    Duration timeout = LlamaServerControlClient.serverReadyTimeout,
    bool Function()? shouldContinue,
  }) async {
    final result = await (readiness?.future ?? Future<bool>.value(ready));
    return result && (shouldContinue?.call() ?? true);
  }
}
