import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:servllama/core/models/inference_engine.dart';
import 'package:servllama/core/models/llama_cpp_backend.dart';
import 'package:servllama/core/providers/engine_runtime_provider.dart';
import 'package:servllama/core/providers/server_config_provider.dart';
import 'package:servllama/core/services/llama_cpp_device_probe_service.dart';
import 'package:servllama/core/storage/kv_storage.dart';
import 'package:servllama/core/storage/server_prefs_keys.dart';
import 'package:servllama/features/server/widgets/llama_cpp_backend_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../support/stub_engine_adapter.dart';

void main() {
  late ServerConfigProvider provider;
  late EngineRuntimeProvider runtime;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    provider = ServerConfigProvider(
      kvStorage: KvStorage(),
      llamaCppDeviceProbeService: LlamaCppDeviceProbeService(
        resultOverride: () => const LlamaCppDeviceProbeResult(
          openclDeviceName: 'GPUOpenCL',
          hexagonDeviceName: 'HTP0',
        ),
      ),
    );
    runtime = EngineRuntimeProvider(
      llamaCppAdapter: StubEngineAdapter(engine: InferenceEngine.llamaCpp),
      mnnAdapter: StubEngineAdapter(),
    );
  });

  tearDown(() {
    provider.dispose();
    runtime.dispose();
  });

  Future<void> showSettings(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: MultiProvider(
          providers: [
            ChangeNotifierProvider<EngineRuntimeProvider>.value(value: runtime),
            ChangeNotifierProvider<ServerConfigProvider>.value(value: provider),
          ],
          child: const Scaffold(
            body: SingleChildScrollView(child: LlamaCppBackendSettings()),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('disables accelerators the probe did not find', (tester) async {
    provider.dispose();
    provider = ServerConfigProvider(
      kvStorage: KvStorage(),
      llamaCppDeviceProbeService: LlamaCppDeviceProbeService(
        resultOverride: () => LlamaCppDeviceProbeResult.cpuOnly,
      ),
    );
    await showSettings(tester);

    expect(
      tester
          .widget<ListTile>(find.byKey(const Key('llama_cpp_backend_cpu')))
          .onTap,
      isNotNull,
    );
    expect(
      tester
          .widget<ListTile>(find.byKey(const Key('llama_cpp_backend_opencl')))
          .onTap,
      isNull,
    );
    expect(
      tester
          .widget<ListTile>(find.byKey(const Key('llama_cpp_backend_hexagon')))
          .onTap,
      isNull,
    );
    expect(find.byKey(const Key('llama_cpp_gpu_layers')), findsNothing);
  });

  testWidgets(
    'switches between detected accelerators and CPU without losing the CPU budget',
    (tester) async {
      SharedPreferences.setMockInitialValues({
        ServerPrefsKeys.preloadWithLazyNgram: true,
        ServerPrefsKeys.preloadBudgetMiB: 5120,
        ServerPrefsKeys.hotExperts: false,
      });
      await provider.load();
      await showSettings(tester);
      await tester.tap(find.byKey(const Key('llama_cpp_backend_opencl')));
      await tester.pumpAndSettle();
      expect(provider.llamaCppBackend, LlamaCppBackend.opencl);
      expect(find.textContaining('IQ1_S'), findsOneWidget);
      expect(provider.llamaCppGpuLayers, 4);
      final layers = find.descendant(
        of: find.byKey(const Key('llama_cpp_gpu_layers')),
        matching: find.byType(TextField),
      );
      await tester.enterText(layers, '8');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(provider.llamaCppGpuLayers, 8);
      final tile = find.byKey(const Key('llama_cpp_backend_hexagon'));
      await tester.ensureVisible(tile);
      expect(tester.widget<ListTile>(tile).onTap, isNotNull);
      await tester.tap(tile);
      await tester.pumpAndSettle();
      expect(provider.llamaCppBackend, LlamaCppBackend.hexagon);
      expect(
        await KvStorage().getString(ServerPrefsKeys.llamaCppBackend),
        'hexagon',
      );
      expect(find.byKey(const Key('llama_cpp_gpu_layers')), findsOneWidget);

      final cpu = find.byKey(const Key('llama_cpp_backend_cpu'));
      await tester.ensureVisible(cpu);
      await tester.tap(cpu);
      await tester.pumpAndSettle();
      expect(provider.llamaCppBackend, LlamaCppBackend.cpu);
      expect(find.byKey(const Key('llama_cpp_gpu_layers')), findsNothing);
      await provider.load();
      expect(provider.llamaCppGpuLayers, 8);
      expect(provider.preloadWithLazyNgram, isTrue);
      expect(provider.preloadBudgetMiB, 5120);
      expect(provider.hotExperts, isFalse);
    },
  );

  testWidgets('restores OpenCL as the selected backend', (tester) async {
    SharedPreferences.setMockInitialValues({
      ServerPrefsKeys.llamaCppBackend: 'opencl',
    });
    await provider.load();
    await showSettings(tester);

    expect(provider.llamaCppBackend, LlamaCppBackend.opencl);
    expect(
      await KvStorage().getString(ServerPrefsKeys.llamaCppBackend),
      'opencl',
    );
    expect(find.byKey(const Key('llama_cpp_backend_opencl')), findsOneWidget);
    expect(find.byKey(const Key('llama_cpp_gpu_layers')), findsOneWidget);
  });
  const savedUnavailableText = '已保存的后端当前不可用。启动时若仍不可用，将使用 CPU。';

  testWidgets(
    'does not probe while an unresolved runtime still holds resources',
    (tester) async {
      runtime.dispose();
      runtime = EngineRuntimeProvider(
        llamaCppAdapter: _ResourceHeldAdapter(),
        mnnAdapter: StubEngineAdapter(),
      );
      provider.dispose();
      var probes = 0;
      provider = ServerConfigProvider(
        kvStorage: KvStorage(),
        llamaCppDeviceProbeService: LlamaCppDeviceProbeService(
          resultOverride: () {
            probes++;
            return LlamaCppDeviceProbeResult.cpuOnly;
          },
        ),
      );
      await showSettings(tester);
      expect(probes, 0);
      expect(
        tester
            .widget<IconButton>(
              find.byKey(const Key('llama_cpp_backend_refresh')),
            )
            .onPressed,
        isNull,
      );
    },
  );

  testWidgets('warns after probing when the saved accelerator is unavailable', (
    tester,
  ) async {
    provider.dispose();
    SharedPreferences.setMockInitialValues({
      ServerPrefsKeys.llamaCppBackend: LlamaCppBackend.hexagon.name,
    });
    provider = ServerConfigProvider(
      kvStorage: KvStorage(),
      llamaCppDeviceProbeService: LlamaCppDeviceProbeService(
        resultOverride: () => LlamaCppDeviceProbeResult.cpuOnly,
      ),
    );
    await provider.load();
    await showSettings(tester);

    expect(find.text(savedUnavailableText), findsOneWidget);
    expect(
      tester
          .widget<ListTile>(find.byKey(const Key('llama_cpp_backend_hexagon')))
          .subtitle,
      isA<Text>().having((text) => text.data, 'data', '此设备不可用。'),
    );
  });
}

class _ResourceHeldAdapter extends StubEngineAdapter {
  _ResourceHeldAdapter() : super(engine: InferenceEngine.llamaCpp);
  @override
  bool get hasResources => true;
}
