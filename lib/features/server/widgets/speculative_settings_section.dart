import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:servllama/core/models/server_launch_settings.dart';
import 'package:servllama/core/providers/server_config_provider.dart';
import 'package:servllama/features/server/pages/model_file_picker_page.dart';
import 'package:servllama/l10n/l10n.dart';
import 'package:servllama/shared/widgets/app_message.dart';
import 'package:servllama/shared/widgets/settings_section.dart';
import 'package:servllama/shared/widgets/slider_number_setting.dart';

/// One engine-specific set of settings, with a real GGUF path selector.
/// The user may select downloaded/imported assets or browse a stable external
/// path. No cached copy or implicit remote download is made.
class SpeculativeSettingsSection extends StatelessWidget {
  const SpeculativeSettingsSection({
    super.key,
    required this.provider,
    required this.mobiInfer,
  });
  final ServerConfigProvider provider;
  final bool mobiInfer;

  Future<void> _chooseLibrary(BuildContext context) async {
    try {
      final models = await provider.draftModels();
      if (!context.mounted) return;
      if (models.isEmpty) {
        AppMessage.show(context, context.l10n.speculativeNoLibraryDraft);
        return;
      }
      final selected = await showDialog<String>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: Text(context.l10n.speculativeSelectDraft),
          content: SizedBox(
            width: 340,
            height: 260,
            child: ListView.builder(
              itemCount: models.length,
              itemBuilder: (context, i) => ListTile(
                title: Text(models[i].modelName),
                subtitle: Text(p.basename(models[i].storedFilePath)),
                onTap: () => Navigator.pop(dialog, models[i].storedFilePath),
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: Text(context.l10n.commonCancel),
            ),
          ],
        ),
      );
      if (selected != null && context.mounted) await _savePath(selected);
    } catch (_) {
      if (context.mounted) {
        AppMessage.show(context, context.l10n.speculativeInvalidConfig);
      }
    }
  }

  Future<void> _chooseFile(BuildContext context) async {
    try {
      final selection = await ModelFilePickerPage.pick(
        context,
        directoriesOnly: false,
      );
      if (selection != null && context.mounted) await _savePath(selection.path);
    } catch (_) {
      if (context.mounted) {
        AppMessage.show(context, context.l10n.speculativeInvalidConfig);
      }
    }
  }

  Future<void> _savePath(String path) => mobiInfer
      ? provider.updateMobiInferDraftPath(path)
      : provider.updateLlamaDraftPath(path);

  Widget _draftPath(BuildContext context) {
    final l = context.l10n;
    final path = mobiInfer
        ? provider.mobiInferDraftPath
        : provider.llamaDraftPath;
    return Column(
      key: const Key('speculative_draft_path'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          l.speculativeDraftFile,
          style: Theme.of(context).textTheme.titleSmall,
        ),
        const SizedBox(height: 4),
        Text(path.isEmpty ? l.speculativeNoDraft : p.basename(path)),
        const SizedBox(height: 4),
        Text(
          l.speculativeDraftHint,
          style: Theme.of(context).textTheme.bodySmall,
        ),
        Wrap(
          spacing: 8,
          children: [
            TextButton.icon(
              key: const Key('speculative_draft_library'),
              onPressed: () => _chooseLibrary(context),
              icon: const Icon(Icons.folder_copy_outlined),
              label: Text(l.speculativeFromLibrary),
            ),
            TextButton.icon(
              key: const Key('speculative_draft_browse'),
              onPressed: () => _chooseFile(context),
              icon: const Icon(Icons.folder_open_outlined),
              label: Text(l.speculativeBrowse),
            ),
            if (path.isNotEmpty)
              TextButton(
                key: const Key('speculative_draft_clear'),
                onPressed: () => _savePath(''),
                child: Text(l.speculativeClearDraft),
              ),
          ],
        ),
      ],
    );
  }

  Widget _dropdown<T>(
    BuildContext context, {
    required String keyName,
    required T value,
    required List<T> values,
    required String Function(T) label,
    required Future<void> Function(T) change,
  }) => KeyedSubtree(
    key: Key(keyName),
    child: DropdownButtonFormField<T>(
      key: ValueKey(value),
      initialValue: value,
      isExpanded: true,
      decoration: InputDecoration(
        labelText: context.l10n.speculativeMode,
        border: const OutlineInputBorder(),
      ),
      items: [
        for (final mode in values)
          DropdownMenuItem(
            value: mode,
            child: Text(label(mode), overflow: TextOverflow.ellipsis),
          ),
      ],
      onChanged: (next) {
        if (next != null) change(next);
      },
    ),
  );

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final llama = provider.llamaSpeculativeMode;
    final mobi = provider.mobiInferSpeculativeMode;
    return SettingsSection.form(
      title: l.speculativeTitle,
      subtitle: l.speculativeRestart,
      children: [
        if (mobiInfer) ...[
          _dropdown<MobiInferSpeculativeMode>(
            context,
            keyName: 'mobiinfer_speculative_mode',
            value: mobi,
            values: MobiInferSpeculativeMode.values,
            label: (value) => switch (value) {
              MobiInferSpeculativeMode.auto => l.speculativeMobiAuto,
              MobiInferSpeculativeMode.disabled => l.speculativeDisabled,
              MobiInferSpeculativeMode.bundledSpine => 'DFlashSpine (HQ2)',
              MobiInferSpeculativeMode.dflash2 => 'DFlash2',
              MobiInferSpeculativeMode.dspark => 'DSpark',
            },
            change: provider.updateMobiInferSpeculativeMode,
          ),
          if (mobi.usesExternalDraft) _draftPath(context),
          if (mobi != MobiInferSpeculativeMode.disabled)
            SliderNumberSetting(
              key: const Key('mobiinfer_draft_max'),
              label: l.speculativeMaxDraft,
              description: l.speculativeMobiDepth,
              min: 0,
              max: 6,
              divisions: 6,
              value: provider.mobiInferDraftMax,
              onChanged: provider.updateMobiInferDraftMax,
            ),
          Text(l.speculativeMobiHint),
        ] else ...[
          _dropdown<LlamaSpeculativeMode>(
            context,
            keyName: 'llama_speculative_mode',
            value: llama,
            values: LlamaSpeculativeMode.values,
            label: (value) => switch (value) {
              LlamaSpeculativeMode.manual => l.speculativeManual,
              LlamaSpeculativeMode.disabled => l.speculativeDisabled,
              LlamaSpeculativeMode.mtp => 'MTP',
              LlamaSpeculativeMode.draftSimple => l.speculativeSimple,
              LlamaSpeculativeMode.dflash => l.speculativeDflashAuto,
              LlamaSpeculativeMode.dflash2 => 'DFlash2',
              LlamaSpeculativeMode.dspark => 'DSpark',
              LlamaSpeculativeMode.ngramMod => 'N-gram Mod',
            },
            change: provider.updateLlamaSpeculativeMode,
          ),
          if (llama.canSelectDraft) _draftPath(context),
          if (llama == LlamaSpeculativeMode.mtp) Text(l.speculativeMtpHint),
          if (llama.hasDraftDepth)
            SliderNumberSetting(
              key: const Key('llama_draft_max'),
              label: l.speculativeMaxDraft,
              description: l.speculativeLlamaDepth,
              min: 1,
              max: 16,
              divisions: 15,
              value: provider.llamaDraftMax,
              onChanged: provider.updateLlamaDraftMax,
            ),
          Text(l.speculativeLlamaHint),
        ],
        Text(
          l.speculativeDsparkNote,
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ],
    );
  }
}
