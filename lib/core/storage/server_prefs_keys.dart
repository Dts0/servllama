class ServerPrefsKeys {
  const ServerPrefsKeys._();

  static const String listenMode = 'server.listen_mode';
  static const String port = 'server.port';
  static const String apiKey = 'server.api_key';
  static const String contextSize = 'server.context_size';
  static const String cpuThreads = 'server.cpu_threads';
  static const String batchSize = 'server.batch_size';
  static const String parallelSlots = 'server.parallel_slots';
  static const String imageMaxTokens = 'server.image_max_tokens';
  static const String embeddingMode = 'server.embedding_mode';
  static const String embeddingPooling = 'server.embedding_pooling';
  static const String flashAttentionMode = 'server.flash_attention_mode';
  static const String cacheTypeK = 'server.cache_type_k';
  static const String cacheTypeV = 'server.cache_type_v';
  static const String mobiInferKvPrecision = 'server.mobiinfer.kv_precision';
  static const String mobiInferMemoryBudgetMb =
      'server.mobiinfer.memory_budget_mb';
  static const String llamaSpeculativeMode =
      'server.llama_cpp_speculative_mode';
  static const String llamaDraftPath = 'server.llama_cpp_draft_path';
  static const String llamaDraftMax = 'server.llama_cpp_draft_max';
  static const String mobiInferSpeculativeMode =
      'server.mobiinfer.speculative_mode';
  static const String mobiInferDraftPath = 'server.mobiinfer.draft_path';
  static const String mobiInferDraftMax = 'server.mobiinfer.draft_max';
  static const String preloadWithLazyNgram =
      'server.llama_cpp_preload_with_lazy_ngram';
  static const String preloadBudgetMiB = 'server.llama_cpp_preload_budget_mib';
  static const String hotExperts = 'server.llama_cpp_hot_experts';
  static const String useMmap = 'server.use_mmap';
  static const String lazyMode = 'server.llama_cpp_lazy_mode';
  static const String customArgs = 'server.custom_args';
  static const String customEnvironment = 'server.custom_environment';
  static const String logEnabled = 'server.log_enabled';
  static const String logLevel = 'server.log_level';
  static const String llamaCppBackend = 'server.llama_cpp_backend';
  static const String llamaCppGpuLayers = 'server.llama_cpp_gpu_layers';
  static const String mnnBackend = 'server.mnn_backend';
  static const String mnnUseMmap = 'server.mnn_use_mmap';
  static const String mnnPrecision = 'server.mnn_precision';
  static const String mnnThreadNum = 'server.mnn_thread_num';
  static const String foregroundNotificationPermissionPrompted =
      'server.foreground_notification_permission_prompted';
}
