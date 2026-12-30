import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:servllama/core/logging/app_logger.dart';
import 'package:servllama/core/services/llama_cpp_device_probe_service.dart';
import 'package:servllama/core/services/llama_server_environment.dart';

void main() {
  const combinedManifest = '''
  {
    "distribution": "source-snapdragon",
    "version": "v1.2.0",
    "cpuCapabilities": ["--preload-mib", "--hot-experts"]
  }
  ''';

  test('only the CPU launch skips accelerator driver initialization', () {
    final cpu = llamaServerLibraryEnvironment(
      '/lib',
      cpuOnly: true,
      overrides: {'OMP_NUM_THREADS': '4'},
    );
    expect(cpu['SERVLLAMA_CPU_ONLY'], '1');
    expect(cpu['OMP_NUM_THREADS'], '4');
    expect(llamaServerLibraryEnvironment('/lib')['SERVLLAMA_CPU_ONLY'], isNull);
  });

  test('combined runtime keeps CPU capabilities independent of JNI', () async {
    var calls = 0;
    final probe = LlamaCppDeviceProbeService(
      readManifest: () async => combinedManifest,
      cliRunner: (_) async => fail('CLI device listing would load drivers'),
      runner: () async {
        calls++;
        return 'Available devices:\n  GPUOpenCL: Adreno 840\n  HTP0: Hexagon v81\n';
      },
    );
    final cpu = await probe.probeCpu();
    expect(cpu.supportsPartialPreload, isTrue);
    expect(cpu.supportsHotExperts, isTrue);
    expect(calls, 0);
    final devices = await probe.probe();
    expect(devices.useNativeRuntime, isTrue);
    expect(devices.openclDeviceName, 'GPUOpenCL');
    expect(devices.hexagonDeviceName, 'HTP0');
    expect(devices.supportsPartialPreload, isTrue);
    expect(devices.supportsHotExperts, isTrue);
    await probe.probeCpu();
    expect(await probe.probe(), same(devices));
    expect(calls, 1);
  });

  test('failed JNI probe cannot disable verified CPU options', () async {
    final probe = LlamaCppDeviceProbeService(
      readManifest: () async => combinedManifest,
      runner: () async => throw PlatformException(code: 'native_probe_failed'),
    );
    final devices = await probe.probe();
    expect(devices.error, 'native_probe_failed');
    expect(devices.hexagonAvailable, isFalse);
    expect(devices.openclAvailable, isFalse);
    expect(devices.supportsPartialPreload, isTrue);
    expect(devices.supportsHotExperts, isTrue);
  });

  test('only verified manifest CPU flags are enabled', () async {
    final probe = LlamaCppDeviceProbeService(
      readManifest: () async =>
          '{"distribution":"source-snapdragon","cpuCapabilities":["--preload-mib"]}',
    );
    final result = await probe.probeCpu();
    expect(result.supportsPartialPreload, isTrue);
    expect(result.supportsHotExperts, isFalse);
  });

  test('patched CPU reads CLI capabilities without loading JNI', () async {
    int calls = 0;
    final probe = LlamaCppDeviceProbeService(
      readManifest: () async =>
          '{"distribution":"source-cpu","version":"v1.2.0+expert-debug"}',
      runner: () async => fail('CPU build has no JNI bridge'),
      cliRunner: (environment) async {
        calls++;
        expect(environment['OMP_NUM_THREADS'], '4');
        return 'ServLlama: --preload-mib --hot-experts\nAvailable devices:\n  (none)\n';
      },
    );
    final result = await probe.probeCpu(environment: {'OMP_NUM_THREADS': '4'});
    expect(result.supportsPartialPreload, isTrue);
    expect(result.supportsHotExperts, isTrue);
    expect(result.useNativeRuntime, isFalse);
    expect(
      await probe.probe(environment: {'OMP_NUM_THREADS': '4'}),
      same(result),
    );
    expect(calls, 1);
  });

  test(
    'CPU startup with upstream JNI build does not probe accelerators',
    () async {
      var calls = 0;
      final probe = LlamaCppDeviceProbeService(
        readManifest: () async => '{"version":"v1.2.0"}',
        runner: () async {
          calls++;
          return 'Available devices:\n  HTP0: Hexagon';
        },
      );
      expect((await probe.probeCpu()).supportsPartialPreload, isFalse);
      expect(calls, 0);
      expect((await probe.probe()).hexagonAvailable, isTrue);
      expect(calls, 1);
    },
  );

  test('official Snapdragon accelerators stay on the CLI', () async {
    final probe = LlamaCppDeviceProbeService(
      readManifest: () async => '{"variant":"snapdragon","version":"v1.2.0"}',
      cliRunner: (environment) async => 'Available devices:\n  HTP0: Hexagon',
    );
    final result = await probe.probe();
    expect(result.hexagonAvailable, isTrue);
    expect(result.useNativeRuntime, isFalse);
    expect(result.supportsPartialPreload, isFalse);
  });

  test(
    'different environment overrides invalidate cached device metadata',
    () async {
      var calls = 0;
      final service = LlamaCppDeviceProbeService(
        runner: () async {
          calls++;
          return 'Available devices:\n  HTP0: Hexagon\n';
        },
      );
      final first = await service.probe(environment: {'MODE': 'one'});
      expect(await service.probe(environment: {'MODE': 'one'}), same(first));
      await service.probe(environment: {'MODE': 'two'});
      expect(calls, 2);
    },
  );
  test(
    'queries JNI registry, logs safe diagnostics and caches the result',
    () async {
      final logger = AppLogger();
      addTearDown(logger.dispose);
      const output = '''
JNI driver libraries:
  libOpenCL.so: loaded
  libcdsprpc.so: loaded
Available devices:
  GPUOpenCL: Adreno
  HTP0: Hexagon
''';
      var runs = 0;
      final service = LlamaCppDeviceProbeService(
        logger: logger,
        runner: () async {
          runs++;
          return output;
        },
      );
      final result = await service.probe();
      expect(result.openclDeviceName, 'GPUOpenCL');
      expect(result.hexagonDeviceName, 'HTP0');
      expect(result.rawOutput, output);
      expect(result.error, isNull);
      expect(
        logger.entriesFor(LogChannel.engine).single.message,
        'llama.cpp JNI device probe:\n$output'.trimRight(),
      );
      expect(await service.probe(), same(result));
      expect(runs, 1);
      await service.probe(force: true);
      expect(runs, 2);
    },
  );

  test(
    'missing JNI/vendor support returns CPU only without exporting exception paths',
    () async {
      final logger = AppLogger();
      addTearDown(logger.dispose);
      final service = LlamaCppDeviceProbeService(
        logger: logger,
        runner: () async => throw PlatformException(
          code: 'native_probe_failed',
          message: '/private/model/path secret',
        ),
      );
      final result = await service.probe();
      expect(result.error, 'native_probe_failed');
      expect(result.openclAvailable, isFalse);
      expect(result.hexagonAvailable, isFalse);
      expect(result.rawOutput, isEmpty);
      expect(
        logger.entriesFor(LogChannel.engine).single.message,
        isNot(contains('secret')),
      );
      expect(
        logger.entriesFor(LogChannel.engine).single.message,
        isNot(contains('/private')),
      );
    },
  );
}
