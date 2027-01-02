import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:servllama/core/logging/app_logger.dart';
import 'package:servllama/core/models/engine_runtime_state.dart';
import 'package:servllama/core/models/inference_engine.dart';
import 'package:servllama/core/models/server_launch_settings.dart';
import 'package:servllama/core/services/engines/inference_engine_adapter.dart';
import 'package:servllama/core/services/mobiinfer_model_store.dart';
import 'package:servllama/core/services/server_launch_settings_loader.dart';
import 'package:servllama/core/services/speculative_launch_validator.dart';
import 'package:path/path.dart' as p;

/// The private Android service owns one HQ2 NPU model and its OpenAI listener.
/// The library id remains stable even if the server advertises a different alias.
class MobiInferEngineAdapter implements InferenceEngineAdapter {
  MobiInferEngineAdapter({
    required ServerLaunchSettingsLoader settingsLoader,
    Future<Directory?> Function()? installedDirectory,
  }) : _settings = settingsLoader,
       _directory =
           installedDirectory ??
           MobiInferModelStore.instance.installedDirectory;

  static const _channel = MethodChannel('servllama/mobiinfer');
  static const _host = '127.0.0.1';
  final ServerLaunchSettingsLoader _settings;
  final Future<Directory?> Function() _directory;
  final _changes = StreamController<bool>.broadcast();
  bool _owned = false;
  bool _running = false;
  bool _checking = false;
  int _generation = 0;
  Timer? _watchdog;
  Future<void>? _stopping;

  static Future<bool> supportsDevice() async {
    try {
      return await _channel.invokeMethod<bool>('supported') ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  InferenceEngine get engine => InferenceEngine.mobiInfer;

  @override
  bool get hasResources => _owned;

  @override
  bool get isRunning => _running;

  @override
  Stream<bool> get runningStateStream => _changes.stream;

  @override
  Future<void> prepare() async {}

  @override
  Future<EngineStartResult> start({
    ServerLaunchSettings? settings,
    required String modelId,
    required RuntimePhaseCallback onPhase,
  }) async {
    if (modelId != MobiInferModelStore.modelId) {
      throw const EngineAdapterException(
        EngineRuntimeErrorKind.modelBackendIncompatible,
      );
    }
    if (_owned || _stopping != null || _changes.isClosed) {
      throw const EngineAdapterException(
        EngineRuntimeErrorKind.engineUnavailable,
      );
    }
    final run = ++_generation;
    void check() {
      if (run != _generation) throw const EngineOperationCancelledException();
    }

    try {
      final supported = await supportsDevice();
      check();
      if (!supported) {
        throw const EngineAdapterException(
          EngineRuntimeErrorKind.backendUnavailable,
        );
      }
      final directory = await _directory();
      check();
      if (directory == null) {
        throw const EngineAdapterException(
          EngineRuntimeErrorKind.modelRequired,
        );
      }
      settings ??= await _settings.load();
      check();
      final context = settings.contextSize;
      final precision = settings.mobiInferKvPrecision;
      final budget = settings.mobiInferMemoryBudgetMb;
      if (context < ServerLaunchSettings.minContextSize ||
          context > ServerLaunchSettings.maxContextSize) {
        throw const EngineAdapterException(
          EngineRuntimeErrorKind.mobiInferContextLimit,
        );
      }
      if (!precision.supportsContext(context)) {
        throw const EngineAdapterException(
          EngineRuntimeErrorKind.mobiInferKvConflict,
        );
      }
      final speculative = settings.mobiInferSpeculativeMode;
      try {
        await SpeculativeLaunchValidator.validateMobi(
          settings,
          p.join(directory.path, 'models', 'qwen4-les-hexagon.gguf'),
        );
      } on SpeculativeSettingsException catch (error) {
        throw EngineAdapterException(
          EngineRuntimeErrorKind.speculativeConfiguration,
          detail: error.reason.name,
        );
      }
      check();
      onPhase(RuntimePhase.loadingModel);
      check();
      _owned = true;
      AppLogger.instance.info(
        'MobiInfer HQ2 Hexagon v81 loading, ctx=$context, '
        'requestedKV=${precision.name}, requestedBudgetMB=$budget',
        channel: LogChannel.engine,
        inMemory: true,
      );
      final ready = await _channel.invokeMapMethod<String, dynamic>('start', {
        'modelDir': directory.path,
        'host': _host,
        'port': settings.port,
        'contextSize': context,
        'kvPrecision': precision.name,
        'memoryBudgetMb': budget,
        'speculativeMode': speculative.name,
        'draftPath': speculative.usesExternalDraft
            ? settings.mobiInferDraftPath
            : '',
        'draftMax': settings.mobiInferDraftMax,
        'cpuThreads': settings.cpuThreads,
        'apiKey': settings.apiKey,
      });
      check();
      final alias = ready?['modelId'];
      if (alias is! String ||
          alias.trim().isEmpty ||
          ready?['port'] != settings.port) {
        throw const EngineAdapterException(
          EngineRuntimeErrorKind.serverStartFailed,
        );
      }
      final actualContext = ready?['contextSize'];
      final actualBudget = ready?['startupBudgetMb'];
      final paged = ready?['kvPaged'];
      // The pinned llama_context rounds legacy unaligned sizes up to 256.
      // Never claim readiness for a smaller, silently clamped context.
      if (actualContext is! int ||
          (actualContext != context &&
              actualContext != (context + 255) ~/ 256 * 256)) {
        throw const EngineAdapterException(
          EngineRuntimeErrorKind.mobiInferContextLimit,
        );
      }
      if (actualBudget is! int || actualBudget <= 0 || paged is! bool) {
        throw const EngineAdapterException(
          EngineRuntimeErrorKind.serverStartFailed,
        );
      }
      final actualDraft = ready?['activeDraftFamily'];
      final expectedDraft = switch (speculative) {
        MobiInferSpeculativeMode.auto =>
          settings.mobiInferDraftMax > 0 ? 'draft-dflashspine' : null,
        MobiInferSpeculativeMode.disabled => '',
        MobiInferSpeculativeMode.bundledSpine => 'draft-dflashspine',
        MobiInferSpeculativeMode.dflash2 => 'draft-dflash',
        MobiInferSpeculativeMode.dspark => 'draft-dspark',
      };
      if (expectedDraft != null && expectedDraft != actualDraft) {
        throw const EngineAdapterException(
          EngineRuntimeErrorKind.speculativeUnavailable,
        );
      }
      _running = true;
      _changes.add(true);
      _watchdog = Timer.periodic(const Duration(seconds: 3), (_) => _poll(run));
      AppLogger.instance.info(
        'MobiInfer v0.5.15 HQ2 ready, backend=NPU_HEXAGON, '
        'ctx=$actualContext, requestedKV=${precision.name}, '
        'kvPaged=$paged, startupBudgetMB=$actualBudget, '
        'speculative=${speculative.name}, activeDraft=${actualDraft is String && const {"", "draft-dflashspine", "draft-dspine", "draft-dflash", "draft-dspark"}.contains(actualDraft) ? actualDraft : "unknown"}',
        channel: LogChannel.engine,
        inMemory: true,
      );
      return EngineStartResult(
        host: _host,
        port: settings.port,
        activeModelId: modelId,
        activeModelName: alias,
        contextCapacityTokens: actualContext,
      );
    } catch (error) {
      check();
      if (_owned) await _release();
      if (error is EngineAdapterException) rethrow;
      if (error is PlatformException) {
        final kind = switch (error.code) {
          'unsupported_soc' ||
          'npu_unavailable' ||
          'native_link_error' => EngineRuntimeErrorKind.backendUnavailable,
          'port_in_use' => EngineRuntimeErrorKind.portInUse,
          'context_limit' => EngineRuntimeErrorKind.mobiInferContextLimit,
          'kv_setup_failed' => EngineRuntimeErrorKind.mobiInferKvSetupFailed,
          'spec_setup_failed' =>
            EngineRuntimeErrorKind.speculativeConfiguration,
          'spec_unavailable' => EngineRuntimeErrorKind.speculativeUnavailable,
          'invalid_args' || 'busy' => EngineRuntimeErrorKind.serverStartFailed,
          _ => EngineRuntimeErrorKind.modelLoadFailed,
        };
        // Only our private Android service constructs these stage labels.
        // Do not forward arbitrary platform exception messages or model paths.
        final stage = error.message;
        final safeStage =
            stage != null &&
            RegExp(
              r'^MobiInfer failed at stage \[[A-Za-z0-9 ()-]{1,90}\]$',
            ).hasMatch(stage);
        throw EngineAdapterException(
          kind,
          detail: safeStage ? '${error.code} $stage' : error.code,
        );
      }
      throw const EngineAdapterException(
        EngineRuntimeErrorKind.modelLoadFailed,
      );
    }
  }

  Future<void> _poll(int run) async {
    if (_checking || run != _generation) return;
    _checking = true;
    try {
      final running = await _channel.invokeMethod<bool>('isRunning');
      if (run == _generation && running == false) {
        _clear();
        AppLogger.instance.warning(
          'MobiInfer process exited',
          channel: LogChannel.engine,
          inMemory: true,
        );
      }
    } on PlatformException {
      // A transient channel error does not confirm native memory release.
    } finally {
      _checking = false;
    }
  }

  void _clear() {
    _watchdog?.cancel();
    _owned = false;
    _running = false;
    if (!_changes.isClosed) _changes.add(false);
  }

  Future<void> _release() =>
      _stopping ??= _shutdown().whenComplete(() => _stopping = null);

  Future<void> _shutdown() async {
    _watchdog?.cancel();
    try {
      await _channel.invokeMethod<void>('stop');
      _clear();
    } catch (_) {
      throw const EngineAdapterException(
        EngineRuntimeErrorKind.serverStopFailed,
      );
    }
  }

  @override
  Future<void> stop({required RuntimePhaseCallback onPhase}) async {
    ++_generation;
    if (!_owned) return;
    onPhase(RuntimePhase.unloadingModel);
    await _release();
  }

  @override
  Future<void> cancel({required RuntimePhaseCallback onPhase}) =>
      stop(onPhase: onPhase);

  @override
  void dispose() {
    unawaited(stop(onPhase: (_) {}).catchError((Object _) {}));
    unawaited(_changes.close());
  }
}
