import 'dart:io';
import 'dart:isolate';

import 'package:path/path.dart' as p;
import 'package:servllama/core/models/server_launch_settings.dart';
import 'package:servllama/core/services/gguf_spec_metadata.dart';
import 'package:servllama/core/services/server_custom_args_parser.dart';
import 'package:servllama/core/services/server_environment_parser.dart';
import 'package:servllama/core/utils/gguf_file_name.dart';

enum SpeculativeSettingsError {
  conflictingOverrides,
  missingDraft,
  invalidGguf,
  missingMtp,
  incompatibleDraft,
  draftDepth,
  embeddingMode,
}

class SpeculativeSettingsException implements Exception {
  const SpeculativeSettingsException(this.reason);
  final SpeculativeSettingsError reason;
  @override
  String toString() => reason.name;
}

/// Preflight obvious model/format mismatches, then verify actual enablement
/// in the runtime adapter. Metadata cannot prove a draft was trained against
/// these exact weights; the user must select a paired checkpoint.
class SpeculativeLaunchValidator {
  static Never _fail(SpeculativeSettingsError reason) =>
      throw SpeculativeSettingsException(reason);

  static List<String> llamaArguments(ServerLaunchSettings settings) {
    final mode = settings.llamaSpeculativeMode;
    if (mode == LlamaSpeculativeMode.manual) return const [];
    final overrides = const ServerCustomArgsParser().parse(settings.customArgs);
    final environment = const ServerEnvironmentParser().parse(
      settings.customEnvironment,
    );
    for (var arg in overrides) {
      arg = arg.split('=').first.replaceAll('_', '-');
      if (arg.startsWith('--spec-') ||
          arg.startsWith('--draft-') ||
          arg.startsWith('--no-spec-') ||
          arg.endsWith('-draft') ||
          const {
            '--draft',
            '--mtp',
            '--dflash',
            '--model-draft',
            '-md',
            '-hfd',
            '-hfrd',
            '--hf-repo-draft',
            '-devd',
            '--device-draft',
            '-ngld',
            '--gpu-layers-draft',
            '--n-gpu-layers-draft',
            '--no-slots',
          }.contains(arg)) {
        _fail(SpeculativeSettingsError.conflictingOverrides);
      }
      if (mode.enabled &&
          const {'--embedding', '--embeddings', '--pooling'}.contains(arg)) {
        _fail(SpeculativeSettingsError.embeddingMode);
      }
    }
    if (environment.keys.any(
      (name) =>
          name.startsWith('LLAMA_ARG_SPEC_') ||
          name.startsWith('LLAMA_ARG_DRAFT') ||
          name.endsWith('_DRAFT') ||
          name == 'LLAMA_ARG_NO_SLOTS' ||
          name == 'LLAMA_ARG_SLOTS',
    )) {
      _fail(SpeculativeSettingsError.conflictingOverrides);
    }
    if (mode.enabled && settings.embeddingMode) {
      _fail(SpeculativeSettingsError.embeddingMode);
    }
    final path = settings.llamaDraftPath;
    if (mode.usesDraft && path.isEmpty) {
      _fail(SpeculativeSettingsError.missingDraft);
    }
    if (mode.hasDraftDepth &&
        (settings.llamaDraftMax < 1 || settings.llamaDraftMax > 16)) {
      _fail(SpeculativeSettingsError.draftDepth);
    }
    return [
      '--spec-type',
      mode.cliValue!,
      if (mode.canSelectDraft && path.isNotEmpty) ...[
        '--spec-draft-model',
        path,
      ],
      if (mode.hasDraftDepth) ...[
        '--spec-draft-n-max',
        '${settings.llamaDraftMax}',
      ],
    ];
  }

  static Future<void> validateLlama(
    ServerLaunchSettings settings,
    String targetPath,
  ) async {
    final mode = settings.llamaSpeculativeMode;
    llamaArguments(settings);
    if (!mode.enabled || !mode.canSelectDraft) return;
    await Isolate.run(() {
      final target = _readTarget(targetPath);
      final path = settings.llamaDraftPath;
      if (mode == LlamaSpeculativeMode.mtp && path.isEmpty) {
        if ((target.mtpLayers ?? 0) < 1 || !_targetHasMtp(target, targetPath)) {
          _fail(SpeculativeSettingsError.missingMtp);
        }
        return;
      }
      final draft = _readDraft(path, targetPath);
      if (!target.sameTokenizer(draft)) {
        _fail(SpeculativeSettingsError.incompatibleDraft);
      }
      if (mode == LlamaSpeculativeMode.mtp) {
        if (draft.architecture != target.architecture ||
            draft.width != target.width ||
            (draft.mtpLayers ?? 0) < 1 ||
            !draft.hasMtpTensor) {
          _fail(SpeculativeSettingsError.missingMtp);
        }
      } else if (mode == LlamaSpeculativeMode.draftSimple) {
        // A regular, separately trained causal model with the same tokenizer;
        // special hidden-state heads are not ordinary draft-simple models.
        if (const {'dflash', 'dspine', 'eagle3'}.contains(draft.architecture)) {
          _fail(SpeculativeSettingsError.incompatibleDraft);
        }
      } else {
        _validateDflash(
          target,
          draft,
          selector: mode == LlamaSpeculativeMode.dflash2,
          markov: mode == LlamaSpeculativeMode.dspark,
          max: settings.llamaDraftMax,
          mobi: false,
        );
      }
    });
  }

  static Future<void> validateMobi(
    ServerLaunchSettings settings,
    String targetPath,
  ) async {
    final mode = settings.mobiInferSpeculativeMode;
    if (settings.mobiInferDraftMax < 0 || settings.mobiInferDraftMax > 6) {
      _fail(SpeculativeSettingsError.draftDepth);
    }
    if (!mode.usesExternalDraft) return;
    if (settings.mobiInferDraftPath.isEmpty) {
      _fail(SpeculativeSettingsError.missingDraft);
    }
    await Isolate.run(() {
      final target = _readTarget(targetPath);
      final draft = _readDraft(settings.mobiInferDraftPath, targetPath);
      if (target.architecture != 'qwen4exp' || !target.sameTokenizer(draft)) {
        _fail(SpeculativeSettingsError.incompatibleDraft);
      }
      _validateDflash(
        target,
        draft,
        selector: mode == MobiInferSpeculativeMode.dflash2,
        markov: mode == MobiInferSpeculativeMode.dspark,
        max: settings.mobiInferDraftMax,
        mobi: true,
      );
    });
  }

  static GgufSpecMetadata _readTarget(String path) {
    try {
      final metadata = GgufSpecMetadata.read(path);
      if (metadata.architecture == null ||
          (metadata.width ?? 0) <= 0 ||
          (metadata.layers ?? 0) <= 0) {
        _fail(SpeculativeSettingsError.invalidGguf);
      }
      return metadata;
    } on SpeculativeSettingsException {
      rethrow;
    } catch (_) {
      _fail(SpeculativeSettingsError.invalidGguf);
    }
  }

  static GgufSpecMetadata _readDraft(String path, String target) {
    if (path.isEmpty) _fail(SpeculativeSettingsError.missingDraft);
    try {
      if (!p.isAbsolute(path) ||
          !isGgufFileName(path) ||
          isMmprojFileName(path) ||
          GgufShard.parse(path) != null ||
          FileSystemEntity.identicalSync(path, target)) {
        _fail(SpeculativeSettingsError.incompatibleDraft);
      }
      final metadata = _readTarget(path);
      if ((metadata.splitCount ?? 1) > 1) {
        _fail(SpeculativeSettingsError.incompatibleDraft);
      }
      return metadata;
    } on SpeculativeSettingsException {
      rethrow;
    } catch (_) {
      _fail(SpeculativeSettingsError.invalidGguf);
    }
  }

  // MTP tensors can be in the tail of an ordinary split target. The first
  // shard owns model metadata; inspect its matching final shard if needed.
  static bool _targetHasMtp(GgufSpecMetadata target, String path) {
    if (target.hasMtpTensor) return true;
    final split = GgufShard.parse(path);
    if (split == null ||
        split.count < 2 ||
        split.count > 256 ||
        target.splitCount != split.count) {
      return false;
    }
    try {
      final last = GgufSpecMetadata.read(
        p.join(p.dirname(path), split.fileNameFor(split.count)),
      );
      return last.splitCount == split.count && last.hasMtpTensor;
    } catch (_) {
      return false;
    }
  }

  static void _validateDflash(
    GgufSpecMetadata target,
    GgufSpecMetadata draft, {
    required bool selector,
    required bool markov,
    required int max,
    required bool mobi,
  }) {
    final layers = draft.targetLayers, blockSize = draft.blockSize ?? 0;
    if (draft.architecture != 'dflash' ||
        target.width != draft.width ||
        layers == null ||
        layers.isEmpty ||
        layers.any((i) => i < 0 || i >= target.layers!) ||
        blockSize < 2 ||
        (draft.hasPartialMarkov && !draft.hasMarkovHead) ||
        (draft.hasPartialSelector && !draft.hasSelector) ||
        (draft.hasSelector && draft.hasMarkovHead) ||
        (selector && !draft.hasSelector) ||
        (markov && !draft.hasMarkovHead) ||
        // Pinned MobiInfer DSpark is anchor-first and lacks the newer RNN
        // Markov-context head. Do not silently change a newer draft graph.
        (mobi &&
            (draft.hasRnnMarkovContext ||
                (draft.hasMarkovHead && !draft.samplesFromAnchor)))) {
      _fail(SpeculativeSettingsError.incompatibleDraft);
    }
    // Anchor-first DSpark in both runtimes emits a full trained block;
    // other variants reserve the anchor position. Native policies may clamp.
    final trainedMax = draft.hasMarkovHead && draft.samplesFromAnchor
        ? blockSize
        : blockSize - 1;
    if (max > trainedMax) _fail(SpeculativeSettingsError.draftDepth);
  }
}
