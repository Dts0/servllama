import 'package:mnn_engine/mnn_engine.dart'
    show MnnBackend, MnnLoadOptions, MnnPrecision;
import 'package:servllama/core/models/llama_cpp_backend.dart';
import 'package:servllama/core/models/speculative_settings.dart';
export 'package:servllama/core/models/speculative_settings.dart';

enum ServerListenMode { localhost, allInterfaces }

enum FlashAttentionMode { auto, enabled, disabled }

/// llama.cpp lazy reads apply only to supported tensors, such as Qwen4 PLE.
enum LlamaLazyMode { auto, on, off }

enum EmbeddingPooling { auto, last, mean, cls }

enum KvCacheType { f32, f16, bf16, q8_0, q4_0, q4_1, iq4Nl, q5_0, q5_1 }

/// MobiInfer v0.5.15's app preference controls the target K and V together.
/// Its experimental TurboQuant format is not llama.cpp's q4_0.
enum MobiInferKvPrecision {
  auto,
  f16,
  q8_0,
  tq4_0;

  // The MoE runtime overrides F16 above 32K. Reject rather than downgrade.
  bool supportsContext(int tokens) => this != f16 || tokens <= 32768;
}

enum ServerLogLevel { error, warning, info, debug }

class ServerLaunchSettings {
  const ServerLaunchSettings({
    this.listenMode = ServerListenMode.localhost,
    this.port = defaultPort,
    this.apiKey = '',
    this.contextSize = defaultContextSize,
    this.cpuThreads = defaultCpuThreads,
    this.batchSize = defaultBatchSize,
    this.parallelSlots = defaultParallelSlots,
    this.imageMaxTokens = defaultImageMaxTokens,
    this.embeddingMode = false,
    this.embeddingPooling = EmbeddingPooling.auto,
    this.flashAttentionMode = defaultFlashAttentionMode,
    this.cacheTypeK = KvCacheType.f16,
    this.cacheTypeV = KvCacheType.f16,
    this.mobiInferKvPrecision = MobiInferKvPrecision.auto,
    this.mobiInferMemoryBudgetMb = defaultMobiInferMemoryBudgetMb,
    this.llamaSpeculativeMode = LlamaSpeculativeMode.manual,
    this.llamaDraftPath = '',
    this.llamaDraftMax = 3,
    this.mobiInferSpeculativeMode = MobiInferSpeculativeMode.auto,
    this.mobiInferDraftPath = '',
    this.mobiInferDraftMax = 0,
    this.useMmap = true,
    this.preloadWithLazyNgram = false,
    this.preloadBudgetMiB = 0,
    this.hotExperts = true,
    this.lazyMode = LlamaLazyMode.auto,
    this.customArgs = '',
    this.customEnvironment = '',
    this.logEnabled = true,
    this.logLevel = defaultLogLevel,
    this.llamaCppBackend = defaultLlamaCppBackend,
    this.llamaCppGpuLayers = defaultLlamaCppGpuLayers,
    this.mnnBackend = MnnBackend.cpu,
    this.mnnUseMmap = defaultMnnUseMmap,
    this.mnnPrecision = defaultMnnPrecision,
    this.mnnThreadNum = defaultMnnThreadNum,
  });

  static const int defaultPort = 8080;
  static const int minPort = 1;
  static const int maxPort = 65535;

  static const int defaultContextSize = 4096;
  static const int minContextSize = 512;
  static const int maxContextSize = 262144;

  // Decimal MB, matching the existing Android bridge and pinned runtime.
  static const int defaultMobiInferMemoryBudgetMb = 10200;
  static const int minMobiInferMemoryBudgetMb = 3800;
  static const int maxMobiInferMemoryBudgetMb = 10200;
  static const int mobiInferMemoryStepMb = 100;

  static int normalizeMobiInferBudget(int value) {
    final bounded = value.clamp(
      minMobiInferMemoryBudgetMb,
      maxMobiInferMemoryBudgetMb,
    );
    return (bounded / mobiInferMemoryStepMb).round() * mobiInferMemoryStepMb;
  }

  static const int defaultCpuThreads = 4;
  static const int minCpuThreads = 1;
  static const int maxCpuThreads = 8;

  static const int defaultBatchSize = 2048;
  static const int minBatchSize = 32;
  static const int maxBatchSize = 4096;

  static const int defaultParallelSlots = 1;
  static const int minParallelSlots = 1;
  static const int maxParallelSlots = 8;

  static const int defaultImageMaxTokens = 256;
  static const int minImageMaxTokens = 128;
  static const int maxImageMaxTokens = 4096;

  static const int preloadBudgetStepMiB = 512;
  static const int maxPreloadBudgetMiB = 24 * 1024;

  static int normalizePreloadBudgetMiB(int value) {
    // Only an explicit zero means full preload. A malformed partial budget
    // must never turn into a request to preload every weight.
    if (value == 0) return 0;
    final bounded = value.clamp(preloadBudgetStepMiB, maxPreloadBudgetMiB);
    return bounded - bounded % preloadBudgetStepMiB;
  }

  static const FlashAttentionMode defaultFlashAttentionMode =
      FlashAttentionMode.disabled;
  static const ServerLogLevel defaultLogLevel = ServerLogLevel.info;
  static const LlamaCppBackend defaultLlamaCppBackend = LlamaCppBackend.cpu;
  // Start small on phones where GPU/NPU buffers share RAM with the CPU.
  static const int defaultLlamaCppGpuLayers = 4;
  static const int minLlamaCppGpuLayers = 0;
  static const int maxLlamaCppGpuLayers = 99;
  static const bool defaultMnnUseMmap = MnnLoadOptions.defaultUseMmap;
  static const MnnPrecision defaultMnnPrecision =
      MnnLoadOptions.defaultPrecision;
  static const int defaultMnnThreadNum = MnnLoadOptions.defaultThreadNum;
  static const int minMnnThreadNum = MnnLoadOptions.minThreadNum;
  static const int maxMnnThreadNum = MnnLoadOptions.maxThreadNum;

  // Hexagon remains in the plugin for development, but is not offered by
  // ServLlama until its model compatibility and device support are ready.
  static const supportedMnnBackends = [
    MnnBackend.cpu,
    MnnBackend.opencl,
    MnnBackend.vulkan,
  ];

  // Shown and launched backends. A compiled backend can stay in
  // [LlamaCppBackend] and still be reported by the device probe; remove it
  // from this list to hide it. CPU stays first and is the fallback.
  static const List<LlamaCppBackend> supportedLlamaCppBackends = [
    LlamaCppBackend.cpu,
    LlamaCppBackend.opencl,
    LlamaCppBackend.hexagon,
  ];

  final ServerListenMode listenMode;
  final int port;
  final String apiKey;
  final int contextSize;
  final int cpuThreads;
  final int batchSize;
  final int parallelSlots;
  final int imageMaxTokens;
  final bool embeddingMode;
  final EmbeddingPooling embeddingPooling;
  final FlashAttentionMode flashAttentionMode;
  final KvCacheType cacheTypeK;
  final KvCacheType cacheTypeV;
  final MobiInferKvPrecision mobiInferKvPrecision;
  final int mobiInferMemoryBudgetMb;
  final LlamaSpeculativeMode llamaSpeculativeMode;
  final String llamaDraftPath;
  final int llamaDraftMax;
  final MobiInferSpeculativeMode mobiInferSpeculativeMode;
  final String mobiInferDraftPath;
  final int mobiInferDraftMax;
  final bool useMmap;
  final bool preloadWithLazyNgram;

  /// With preloading enabled, zero preserves the original full preload.
  final int preloadBudgetMiB;
  final bool hotExperts;
  final LlamaLazyMode lazyMode;
  final String customArgs;
  final String customEnvironment;
  final bool logEnabled;
  final ServerLogLevel logLevel;
  final LlamaCppBackend llamaCppBackend;
  final int llamaCppGpuLayers;
  final MnnBackend mnnBackend;
  final bool mnnUseMmap;
  final MnnPrecision mnnPrecision;
  final int mnnThreadNum;

  String get host =>
      listenMode == ServerListenMode.localhost ? '127.0.0.1' : '0.0.0.0';

  ServerLaunchSettings copyWith({
    ServerListenMode? listenMode,
    int? port,
    String? apiKey,
    int? contextSize,
    int? cpuThreads,
    int? batchSize,
    int? parallelSlots,
    int? imageMaxTokens,
    bool? embeddingMode,
    EmbeddingPooling? embeddingPooling,
    FlashAttentionMode? flashAttentionMode,
    KvCacheType? cacheTypeK,
    KvCacheType? cacheTypeV,
    MobiInferKvPrecision? mobiInferKvPrecision,
    int? mobiInferMemoryBudgetMb,
    LlamaSpeculativeMode? llamaSpeculativeMode,
    String? llamaDraftPath,
    int? llamaDraftMax,
    MobiInferSpeculativeMode? mobiInferSpeculativeMode,
    String? mobiInferDraftPath,
    int? mobiInferDraftMax,
    bool? useMmap,
    bool? preloadWithLazyNgram,
    int? preloadBudgetMiB,
    bool? hotExperts,
    LlamaLazyMode? lazyMode,
    String? customArgs,
    String? customEnvironment,
    bool? logEnabled,
    ServerLogLevel? logLevel,
    LlamaCppBackend? llamaCppBackend,
    int? llamaCppGpuLayers,
    MnnBackend? mnnBackend,
    bool? mnnUseMmap,
    MnnPrecision? mnnPrecision,
    int? mnnThreadNum,
  }) {
    return ServerLaunchSettings(
      listenMode: listenMode ?? this.listenMode,
      port: port ?? this.port,
      apiKey: apiKey ?? this.apiKey,
      contextSize: contextSize ?? this.contextSize,
      cpuThreads: cpuThreads ?? this.cpuThreads,
      batchSize: batchSize ?? this.batchSize,
      parallelSlots: parallelSlots ?? this.parallelSlots,
      imageMaxTokens: imageMaxTokens ?? this.imageMaxTokens,
      embeddingMode: embeddingMode ?? this.embeddingMode,
      embeddingPooling: embeddingPooling ?? this.embeddingPooling,
      flashAttentionMode: flashAttentionMode ?? this.flashAttentionMode,
      cacheTypeK: cacheTypeK ?? this.cacheTypeK,
      cacheTypeV: cacheTypeV ?? this.cacheTypeV,
      mobiInferKvPrecision: mobiInferKvPrecision ?? this.mobiInferKvPrecision,
      mobiInferMemoryBudgetMb:
          mobiInferMemoryBudgetMb ?? this.mobiInferMemoryBudgetMb,
      llamaSpeculativeMode: llamaSpeculativeMode ?? this.llamaSpeculativeMode,
      llamaDraftPath: llamaDraftPath ?? this.llamaDraftPath,
      llamaDraftMax: llamaDraftMax ?? this.llamaDraftMax,
      mobiInferSpeculativeMode:
          mobiInferSpeculativeMode ?? this.mobiInferSpeculativeMode,
      mobiInferDraftPath: mobiInferDraftPath ?? this.mobiInferDraftPath,
      mobiInferDraftMax: mobiInferDraftMax ?? this.mobiInferDraftMax,
      useMmap: useMmap ?? this.useMmap,
      preloadWithLazyNgram: preloadWithLazyNgram ?? this.preloadWithLazyNgram,
      preloadBudgetMiB: preloadBudgetMiB ?? this.preloadBudgetMiB,
      hotExperts: hotExperts ?? this.hotExperts,
      lazyMode: lazyMode ?? this.lazyMode,
      customArgs: customArgs ?? this.customArgs,
      customEnvironment: customEnvironment ?? this.customEnvironment,
      logEnabled: logEnabled ?? this.logEnabled,
      logLevel: logLevel ?? this.logLevel,
      llamaCppBackend: llamaCppBackend ?? this.llamaCppBackend,
      llamaCppGpuLayers: llamaCppGpuLayers ?? this.llamaCppGpuLayers,
      mnnBackend: mnnBackend ?? this.mnnBackend,
      mnnUseMmap: mnnUseMmap ?? this.mnnUseMmap,
      mnnPrecision: mnnPrecision ?? this.mnnPrecision,
      mnnThreadNum: mnnThreadNum ?? this.mnnThreadNum,
    );
  }

  /// Maps a stored name onto [offered]. Legacy auto and unknown names
  /// become [defaultLlamaCppBackend].
  static LlamaCppBackend llamaCppBackendFromStorage(
    String? value, {
    List<LlamaCppBackend> offered = supportedLlamaCppBackends,
  }) {
    if (value == null || value == 'auto') return defaultLlamaCppBackend;
    for (final backend in offered) {
      if (backend.name == value) return backend;
    }
    return defaultLlamaCppBackend;
  }
}

extension ServerLogLevelX on ServerLogLevel {
  int get cliValue {
    switch (this) {
      case ServerLogLevel.error:
        return 1;
      case ServerLogLevel.warning:
        return 2;
      case ServerLogLevel.info:
        return 3;
      case ServerLogLevel.debug:
        return 5;
    }
  }
}

extension FlashAttentionModeX on FlashAttentionMode {
  String get cliValue {
    switch (this) {
      case FlashAttentionMode.auto:
        return 'auto';
      case FlashAttentionMode.enabled:
        return 'on';
      case FlashAttentionMode.disabled:
        return 'off';
    }
  }
}

extension KvCacheTypeX on KvCacheType {
  String get cliValue => this == KvCacheType.iq4Nl ? 'iq4_nl' : name;
}
