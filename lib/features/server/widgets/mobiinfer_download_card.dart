import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:servllama/core/models/inference_engine.dart';
import 'package:servllama/core/services/engines/mobiinfer_engine_adapter.dart';
import 'package:servllama/core/services/mobiinfer_model_store.dart';
import 'package:servllama/features/downloads/models/download_task_view.dart';
import 'package:servllama/features/downloads/providers/download_provider.dart';
import 'package:servllama/features/downloads/services/model_download_service.dart';
import 'package:servllama/features/downloads/widgets/download_task_card.dart';
import 'package:servllama/features/downloads/widgets/download_wifi_only_gate.dart';
import 'package:servllama/l10n/l10n.dart';
import 'package:servllama/shared/l10n/runtime_labels.dart';
import 'package:servllama/shared/widgets/app_message.dart';
import 'package:servllama/shared/widgets/settings_section.dart';

/// Offers the verified, text-only NPU package when the library has none.
/// The app-scoped download queue continues working after this card unmounts.
class MobiInferDownloadCard extends StatefulWidget {
  const MobiInferDownloadCard({
    super.key,
    this.supportsDevice = MobiInferEngineAdapter.supportsDevice,
  });

  final Future<bool> Function() supportsDevice;

  @override
  State<MobiInferDownloadCard> createState() => _MobiInferDownloadCardState();
}

class _MobiInferDownloadCardState extends State<MobiInferDownloadCard> {
  late final Future<bool> _supported = widget.supportsDevice();
  bool _starting = false;

  Future<void> _start(DownloadProvider provider, [String? taskId]) async {
    if (_starting) return;
    setState(() => _starting = true);
    try {
      await provider.load();
      if (!mounted || !await confirmDownloadOnMeteredNetwork(context)) return;
      if (!mounted) return;
      if (taskId == null) {
        await provider.enqueueMobiInfer();
      } else {
        await provider.resume(taskId);
      }
    } on DownloadException catch (error) {
      if (!mounted) return;
      AppMessage.show(
        context,
        RuntimeLabels.downloadError(context.l10n, error.kind.name),
      );
    } catch (_) {
      if (mounted) {
        AppMessage.show(context, context.l10n.mobiInferDownloadFailed);
      }
    } finally {
      if (mounted) setState(() => _starting = false);
    }
  }

  Future<void> _cancel(DownloadProvider provider, DownloadTaskView task) async {
    final l10n = context.l10n;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(l10n.downloadCancelDialogTitle),
        content: Text(l10n.downloadCancelDialogContent(task.modelName)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: Text(l10n.commonCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(l10n.commonDelete),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) await provider.cancel(task.id);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final downloads = context.watch<DownloadProvider?>();
    final task = downloads?.libraryTasks
        .where((t) => t.engine == InferenceEngine.mobiInfer)
        .firstOrNull;
    if (downloads != null && task != null) {
      return DownloadTaskCard(
        task: task,
        onPause: () => downloads.pause(task.id),
        onResume: () => _start(downloads, task.id),
        onCancel: () => _cancel(downloads, task),
      );
    }
    return FutureBuilder<bool>(
      future: _supported,
      builder: (context, snapshot) {
        final pending = snapshot.connectionState != ConnectionState.done;
        return SettingsSection.form(
          key: const Key('mobiinfer_download_offer'),
          title: l10n.mobiInferNpu,
          children: [
            Text(
              MobiInferModelStore.displayName,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            if (pending)
              const LinearProgressIndicator()
            else if (snapshot.data != true)
              Text(l10n.mobiInferUnsupported)
            else ...[
              Text(l10n.mobiInferPackage),
              FilledButton.icon(
                key: const Key('mobiinfer_download_button'),
                onPressed: downloads == null || _starting || downloads.isLoading
                    ? null
                    : () => _start(downloads),
                icon: const Icon(Icons.download_outlined),
                label: Text(l10n.mobiInferDownload),
              ),
            ],
          ],
        );
      },
    );
  }
}
