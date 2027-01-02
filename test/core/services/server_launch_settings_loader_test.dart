import 'package:flutter_test/flutter_test.dart';
import 'package:mnn_engine/mnn_engine.dart';
import 'package:servllama/core/models/llama_cpp_backend.dart';
import 'package:servllama/core/models/server_launch_settings.dart';
import 'package:servllama/core/services/server_launch_settings_loader.dart';
import 'package:servllama/core/storage/kv_storage.dart';
import 'package:servllama/core/storage/server_prefs_keys.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late KvStorage storage;
  late ServerLaunchSettingsLoader loader;
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    storage = KvStorage();
    loader = ServerLaunchSettingsLoader(kvStorage: storage);
  });

  test(
    'speculative settings are independently persisted and reset for both engines',
    () async {
      final before = await loader.load();
      expect(before.llamaSpeculativeMode, LlamaSpeculativeMode.manual);
      expect(before.mobiInferSpeculativeMode, MobiInferSpeculativeMode.auto);
      await loader.save(
        before.copyWith(
          llamaSpeculativeMode: LlamaSpeculativeMode.dflash2,
          llamaDraftPath: '/llama/draft.gguf',
          llamaDraftMax: 7,
          mobiInferSpeculativeMode: MobiInferSpeculativeMode.dspark,
          mobiInferDraftPath: '/mobi/draft.gguf',
          mobiInferDraftMax: 4,
        ),
      );
      final after = await loader.load();
      expect(after.llamaSpeculativeMode, LlamaSpeculativeMode.dflash2);
      expect(after.llamaDraftPath, '/llama/draft.gguf');
      expect(after.llamaDraftMax, 7);
      expect(after.mobiInferSpeculativeMode, MobiInferSpeculativeMode.dspark);
      expect(after.mobiInferDraftPath, '/mobi/draft.gguf');
      expect(after.mobiInferDraftMax, 4);
      await loader.save(const ServerLaunchSettings());
      final reset = await loader.load();
      expect(reset.llamaSpeculativeMode, LlamaSpeculativeMode.manual);
      expect(reset.mobiInferSpeculativeMode, MobiInferSpeculativeMode.auto);
      expect(reset.llamaDraftPath, isEmpty);
      expect(reset.mobiInferDraftPath, isEmpty);
    },
  );
  test(
    'preserves lazy mode and defaults unknown preferences to auto',
    () async {
      expect((await loader.load()).lazyMode, LlamaLazyMode.auto);
      for (final mode in LlamaLazyMode.values) {
        await loader.save(ServerLaunchSettings(lazyMode: mode, useMmap: false));
        final restored = await loader.load();
        expect(restored.lazyMode, mode);
        expect(restored.useMmap, isFalse);
      }
      await storage.setString(ServerPrefsKeys.lazyMode, 'invalid');
      expect((await loader.load()).lazyMode, LlamaLazyMode.auto);
    },
  );

  test(
    'preloading defaults off and persists separately from saved modes',
    () async {
      await storage.setString(ServerPrefsKeys.lazyMode, 'off');
      final previous = await loader.load();
      expect(previous.preloadWithLazyNgram, isFalse);
      await loader.save(previous.copyWith(preloadWithLazyNgram: true));
      final restored = await loader.load();
      expect(restored.preloadWithLazyNgram, isTrue);
      expect(restored.lazyMode, LlamaLazyMode.off);
      expect(restored.useMmap, isTrue);
      await loader.save(restored.copyWith(preloadWithLazyNgram: false));
      expect((await loader.load()).preloadWithLazyNgram, isFalse);
    },
  );

  test(
    'keeps legacy full preload and remembers a disabled partial budget',
    () async {
      await storage.setBool(ServerPrefsKeys.preloadWithLazyNgram, true);
      final legacy = await loader.load();
      expect(legacy.preloadWithLazyNgram, isTrue);
      expect(legacy.preloadBudgetMiB, 0);

      await loader.save(legacy.copyWith(preloadBudgetMiB: 5632));
      final restored = await loader.load();
      expect(restored.preloadBudgetMiB, 5632);
      await loader.save(restored.copyWith(preloadWithLazyNgram: false));
      final disabled = await loader.load();
      expect(disabled.preloadWithLazyNgram, isFalse);
      expect(disabled.preloadBudgetMiB, 5632);
    },
  );

  test(
    'hot experts default on for legacy budgets and persist an opt-out',
    () async {
      await storage.setInt(ServerPrefsKeys.preloadBudgetMiB, 5120);
      final previous = await loader.load();
      expect(previous.hotExperts, isTrue);
      await loader.save(previous.copyWith(hotExperts: false));
      final restored = await loader.load();
      expect(restored.hotExperts, isFalse);
      expect(restored.copyWith(preloadWithLazyNgram: true).hotExperts, isFalse);
    },
  );

  test(
    'bounds invalid partial budgets without requesting full preload',
    () async {
      for (final entry in {-1: 512, 1: 512, 6000: 5632, 65535: 24576}.entries) {
        await storage.setInt(ServerPrefsKeys.preloadBudgetMiB, entry.key);
        expect((await loader.load()).preloadBudgetMiB, entry.value);
      }
    },
  );

  test(
    'MobiInfer round trips independently of llama.cpp KV and preload',
    () async {
      await storage.setString(ServerPrefsKeys.cacheTypeK, 'q4_0');
      await storage.setString(ServerPrefsKeys.cacheTypeV, 'q5_1');
      await storage.setInt(ServerPrefsKeys.preloadBudgetMiB, 5632);
      final legacy = await loader.load();
      expect(legacy.mobiInferKvPrecision, MobiInferKvPrecision.auto);
      expect(legacy.mobiInferMemoryBudgetMb, 10200);
      for (final mode in MobiInferKvPrecision.values) {
        await loader.save(
          legacy
              .copyWith(
                mobiInferKvPrecision: mode,
                mobiInferMemoryBudgetMb: 7600,
              )
              .copyWith(cpuThreads: 7),
        );
        final restored = await loader.load();
        expect(restored.mobiInferKvPrecision, mode);
        expect(restored.mobiInferMemoryBudgetMb, 7600);
        expect(restored.cacheTypeK, KvCacheType.q4_0);
        expect(restored.cacheTypeV, KvCacheType.q5_1);
        expect(restored.preloadBudgetMiB, 5632);
      }
      await storage.setString(ServerPrefsKeys.mobiInferKvPrecision, 'q4_0');
      expect(
        (await loader.load()).mobiInferKvPrecision,
        MobiInferKvPrecision.auto,
      );
      for (final entry in {0: 3800, 7151: 7200, 20000: 10200}.entries) {
        await storage.setInt(
          ServerPrefsKeys.mobiInferMemoryBudgetMb,
          entry.key,
        );
        expect((await loader.load()).mobiInferMemoryBudgetMb, entry.value);
      }
    },
  );

  test('persists 256K without changing GPU', () async {
    await loader.save(
      const ServerLaunchSettings(
        contextSize: 262144,
        llamaCppBackend: LlamaCppBackend.hexagon,
      ),
    );
    final settings = await loader.load();
    expect(settings.contextSize, 262144);
    expect(settings.llamaCppBackend, LlamaCppBackend.hexagon);
  });

  test('fresh configuration uses the application defaults', () async {
    final settings = await loader.load();
    expect(settings.host, '127.0.0.1');
    expect(settings.port, ServerLaunchSettings.defaultPort);
    expect(settings.apiKey, isEmpty);
    expect(settings.contextSize, ServerLaunchSettings.defaultContextSize);
    expect(settings.cpuThreads, ServerLaunchSettings.defaultCpuThreads);
    expect(settings.embeddingMode, isFalse);
    expect(settings.embeddingPooling, EmbeddingPooling.auto);
    expect(settings.cacheTypeK, KvCacheType.f16);
    expect(settings.cacheTypeV, KvCacheType.f16);
    expect(settings.customArgs, isEmpty);
    expect(settings.customEnvironment, isEmpty);
    expect(settings.mnnBackend, MnnBackend.cpu);
    expect(settings.llamaCppBackend, LlamaCppBackend.cpu);
  });

  test(
    'environment drafts persist verbatim and clearing removes overrides',
    () async {
      const draft =
          'GGML_HEXAGON_POWER_MODE=balanced\nPATH_HINT= /data/my libraries ';
      await loader.save(const ServerLaunchSettings(customEnvironment: draft));
      final restored = await loader.load();
      expect(restored.customEnvironment, draft);
      expect(await storage.getString(ServerPrefsKeys.customEnvironment), draft);
      await loader.save(restored.copyWith(customEnvironment: ''));
      expect((await loader.load()).customEnvironment, isEmpty);
    },
  );

  test(
    'one settings snapshot restores endpoint, inference and logging options',
    () async {
      await loader.save(
        const ServerLaunchSettings(
          listenMode: ServerListenMode.allInterfaces,
          port: 9091,
          apiKey: 'configured-key',
          contextSize: 8192,
          cpuThreads: 6,
          batchSize: 512,
          parallelSlots: 2,
          imageMaxTokens: 768,
          embeddingMode: true,
          embeddingPooling: EmbeddingPooling.last,
          flashAttentionMode: FlashAttentionMode.enabled,
          cacheTypeK: KvCacheType.iq4Nl,
          cacheTypeV: KvCacheType.q4_0,
          useMmap: false,
          customArgs: '--threads-batch 4\n--ubatch-size 128',
          logEnabled: false,
          logLevel: ServerLogLevel.debug,
          llamaCppBackend: LlamaCppBackend.hexagon,
          llamaCppGpuLayers: 32,
          mnnBackend: MnnBackend.opencl,
          mnnUseMmap: true,
          mnnPrecision: MnnPrecision.high,
          mnnThreadNum: 7,
        ),
      );
      final restored = await ServerLaunchSettingsLoader(
        kvStorage: storage,
      ).load();
      expect(restored.host, '0.0.0.0');
      expect(restored.port, 9091);
      expect(restored.apiKey, 'configured-key');
      expect(restored.contextSize, 8192);
      expect(restored.cpuThreads, 6);
      expect(restored.batchSize, 512);
      expect(restored.parallelSlots, 2);
      expect(restored.imageMaxTokens, 768);
      expect(restored.embeddingMode, isTrue);
      expect(restored.embeddingPooling, EmbeddingPooling.last);
      expect(restored.flashAttentionMode, FlashAttentionMode.enabled);
      expect(restored.cacheTypeK, KvCacheType.iq4Nl);
      expect(restored.cacheTypeV, KvCacheType.q4_0);
      expect(restored.useMmap, isFalse);
      expect(restored.customArgs, '--threads-batch 4\n--ubatch-size 128');
      expect(restored.logEnabled, isFalse);
      expect(restored.logLevel, ServerLogLevel.debug);
      expect(restored.llamaCppBackend, LlamaCppBackend.hexagon);
      expect(restored.llamaCppGpuLayers, 32);
      expect(restored.mnnBackend, MnnBackend.opencl);
      expect(restored.mnnUseMmap, isTrue);
      expect(restored.mnnPrecision, MnnPrecision.high);
      expect(restored.mnnThreadNum, 7);
    },
  );

  test('stored configuration is normalized to supported values', () async {
    SharedPreferences.setMockInitialValues({
      ServerPrefsKeys.port: 70000,
      ServerPrefsKeys.apiKey: '  key  ',
      ServerPrefsKeys.contextSize: 1,
      ServerPrefsKeys.cpuThreads: -1,
      ServerPrefsKeys.embeddingPooling: 'none',
      ServerPrefsKeys.cacheTypeK: 'unknown',
      ServerPrefsKeys.cacheTypeV: 'q2_k',
      ServerPrefsKeys.mnnBackend: 'withdrawn',
      ServerPrefsKeys.llamaCppBackend: 'withdrawn',
    });
    final storage = KvStorage();
    final settings = await ServerLaunchSettingsLoader(
      kvStorage: storage,
    ).load();
    expect(settings.port, ServerLaunchSettings.maxPort);
    expect(settings.apiKey, 'key');
    expect(settings.contextSize, ServerLaunchSettings.minContextSize);
    expect(settings.cpuThreads, ServerLaunchSettings.defaultCpuThreads);
    expect(settings.embeddingMode, isFalse);
    expect(settings.embeddingPooling, EmbeddingPooling.auto);
    expect(settings.cacheTypeK, KvCacheType.f16);
    expect(settings.cacheTypeV, KvCacheType.f16);
    expect(settings.mnnBackend, MnnBackend.cpu);
    expect(settings.llamaCppBackend, LlamaCppBackend.cpu);
    expect(await storage.getString(ServerPrefsKeys.mnnBackend), 'cpu');
    expect(await storage.getString(ServerPrefsKeys.llamaCppBackend), 'cpu');
  });

  test('disabling embedding mode preserves pooling across reloads', () async {
    await loader.save(
      const ServerLaunchSettings(
        embeddingMode: true,
        embeddingPooling: EmbeddingPooling.mean,
      ),
    );
    final enabled = await loader.load();
    await loader.save(enabled.copyWith(embeddingMode: false));

    final restored = await ServerLaunchSettingsLoader(
      kvStorage: storage,
    ).load();
    expect(restored.embeddingMode, isFalse);
    expect(restored.embeddingPooling, EmbeddingPooling.mean);
  });

  test(
    'preserves raw input, including an unfinished edit, across reloads',
    () async {
      const draft = '  --chat-template-file "unfinished path\n';
      await loader.save(const ServerLaunchSettings(customArgs: draft));
      final restored = await ServerLaunchSettingsLoader(
        kvStorage: storage,
      ).load();
      expect(restored.customArgs, draft);
      await loader.save(restored.copyWith(customArgs: ''));
      expect((await loader.load()).customArgs, isEmpty);
    },
  );

  test('restores llama.cpp OpenCL separately from MNN', () async {
    SharedPreferences.setMockInitialValues({
      ServerPrefsKeys.llamaCppBackend: 'opencl',
      ServerPrefsKeys.llamaCppGpuLayers: 32,
      ServerPrefsKeys.contextSize: 8192,
      ServerPrefsKeys.mnnBackend: 'opencl',
    });
    final storage = KvStorage();
    final settings = await ServerLaunchSettingsLoader(
      kvStorage: storage,
    ).load();

    expect(settings.llamaCppBackend, LlamaCppBackend.opencl);
    expect(await storage.getString(ServerPrefsKeys.llamaCppBackend), 'opencl');
    expect(settings.llamaCppGpuLayers, 32);
    expect(settings.contextSize, 8192);
    expect(settings.mnnBackend, MnnBackend.opencl);
    expect(await storage.getString(ServerPrefsKeys.mnnBackend), 'opencl');
  });
}
