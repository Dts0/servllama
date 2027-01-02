import 'package:servllama/core/models/llama_cpp_backend.dart';
import 'package:servllama/core/models/server_launch_settings.dart';
import 'package:servllama/core/services/server_custom_args_parser.dart';
import 'package:servllama/core/services/speculative_launch_validator.dart';

class ServerLaunchArgsBuilder {
  const ServerLaunchArgsBuilder();

  /// Formats argv for display/copy while preserving spaces and literal quotes.
  static String formatCommand(
    String executable,
    List<String> arguments, {
    Map<String, String> environment = const {},
  }) {
    final plainArgument = RegExp(r'^[a-zA-Z0-9_./:@%+=,-]+$');
    String quote(String value) => plainArgument.hasMatch(value)
        ? value
        : "'${value.replaceAll("'", r"'\''")}'";
    return [
      ...environment.entries.map(
        (entry) => '${entry.key}=${quote(entry.value)}',
      ),
      ...[executable, ...arguments].map(quote),
    ].join(' ');
  }

  List<String> build(
    ServerLaunchSettings settings, {
    required String modelPath,
    required String modelAlias,
    String? mmprojPath,
    LlamaCppBackend offloadBackend = LlamaCppBackend.cpu,
    String? offloadDeviceName,
    bool supportsPartialPreload = false,
    bool supportsHotExperts = false,
  }) {
    final args = <String>[
      '--host',
      settings.host,
      '--port',
      '${settings.port}',
      '--model',
      modelPath,
      '--alias',
      modelAlias,
      '--ctx-size',
      '${settings.contextSize}',
      '--batch-size',
      '${settings.batchSize}',
      '--threads',
      '${settings.cpuThreads}',
      '--parallel',
      '${settings.parallelSlots}',
      '--image-max-tokens',
      '${settings.imageMaxTokens}',
      '--flash-attn',
      settings.flashAttentionMode.cliValue,
      '--cache-type-k',
      settings.cacheTypeK.cliValue,
      '--cache-type-v',
      settings.cacheTypeV.cliValue,
    ];
    if (settings.embeddingMode) {
      args.add('--embeddings');
      if (settings.embeddingPooling != EmbeddingPooling.auto) {
        args
          ..add('--pooling')
          ..add(settings.embeddingPooling.name);
      }
    }
    if (mmprojPath != null && mmprojPath.isNotEmpty) {
      args
        ..add('--mmproj')
        ..add(mmprojPath);
    }
    final budget = settings.preloadWithLazyNgram
        ? ServerLaunchSettings.normalizePreloadBudgetMiB(
            settings.preloadBudgetMiB,
          )
        : 0;
    // A preference can outlive the patched runtime. Keep mmap + lazy
    // reads on stock builds without passing an unsupported flag.
    final partial =
        budget > 0 &&
        supportsPartialPreload &&
        offloadBackend == LlamaCppBackend.cpu;
    final hotExperts = partial && supportsHotExperts && settings.hotExperts;
    // A budget keeps the unselected weights mapped. Only full preload
    // disables weight mapping, and both modes keep the n-gram table lazy.
    if (settings.preloadWithLazyNgram ||
        (settings.useMmap && settings.lazyMode == LlamaLazyMode.on)) {
      // Keep the n-gram table file-backed even when layers run on a device.
      args.addAll([
        '--load-mode',
        settings.preloadWithLazyNgram && budget == 0 ? 'none' : 'mmap',
        if (partial) ...[
          '--preload-mib',
          '$budget',
          if (hotExperts) '--hot-experts',
        ],
        '--lazy-mode',
        'on',
        '--override-tensor',
        'per_layer_token_embd=CPU',
      ]);
    } else if (!settings.useMmap) {
      args.addAll(['--load-mode', 'none', '--lazy-mode', 'off']);
    } else if (settings.lazyMode == LlamaLazyMode.off) {
      args.addAll(['--lazy-mode', 'off']);
    }
    if (settings.apiKey.isNotEmpty) {
      args
        ..add('--api-key')
        ..add(settings.apiKey);
    }
    if (settings.logEnabled) {
      // v1.2.0 emits expert metrics at 5 (debug), above 4 (trace).
      // Frame messages separately so we can exclude other debug payloads.
      final debugExperts =
          hotExperts && settings.logLevel == ServerLogLevel.debug;
      args.addAll([
        '--log-verbosity',
        '${settings.logLevel.cliValue}',
        if (debugExperts) '--log-jsonl',
      ]);
    } else {
      args.add('--log-disable');
    }
    args.addAll(_offloadArgs(settings, offloadBackend, offloadDeviceName));
    args.addAll(SpeculativeLaunchValidator.llamaArguments(settings));
    args.addAll(const ServerCustomArgsParser().parse(settings.customArgs));

    return args;
  }

  List<String> _offloadArgs(
    ServerLaunchSettings settings,
    LlamaCppBackend backend,
    String? deviceName,
  ) {
    switch (backend) {
      case LlamaCppBackend.cpu:
        return const <String>['--device', 'none'];
      case LlamaCppBackend.opencl:
      case LlamaCppBackend.hexagon:
        final fallback = backend == LlamaCppBackend.opencl
            ? 'GPUOpenCL'
            : 'HTP0';
        return <String>[
          '--device',
          (deviceName == null || deviceName.isEmpty) ? fallback : deviceName,
          '-ngl',
          '${settings.llamaCppGpuLayers}',
        ];
    }
  }
}
