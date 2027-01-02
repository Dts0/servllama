import 'dart:async';

import 'package:flutter/material.dart';
import 'package:servllama/core/models/inference_engine.dart';
import 'package:servllama/core/providers/engine_runtime_provider.dart';
import 'package:servllama/features/chat/models/chat_context_usage.dart';
import 'package:servllama/features/chat/providers/chat_provider.dart';
import 'package:servllama/features/chat/services/context_capacity_client.dart';
import 'package:servllama/features/chat/widgets/chat_context_usage_ring.dart';

/// One prefix read per conversation revision and one capacity probe per
/// running model. Draft edits and stream fragments never issue backend I/O.
class ChatContextIndicator extends StatefulWidget {
  const ChatContextIndicator({
    super.key,
    required this.provider,
    required this.runtime,
    this.capacityClient,
  });

  final ChatProvider provider;
  final EngineRuntimeProvider? runtime;
  final ContextCapacityClient? capacityClient;

  @override
  State<ChatContextIndicator> createState() => _ChatContextIndicatorState();
}

class _ChatContextIndicatorState extends State<ChatContextIndicator> {
  late final ContextCapacityClient _client =
      widget.capacityClient ?? ContextCapacityClient();
  ChatContextUsage _usage = const ChatContextUsage();
  ChatContextUsage _history = const ChatContextUsage();
  String? _historyKey, _capacityKey;
  String? _capacityAttemptHistory;
  int? _capacity;
  bool _refreshQueued = false, _capacityPending = false;
  int _historyEpoch = 0, _capacityEpoch = 0;
  Timer? _liveTimer;

  @override
  void initState() {
    super.initState();
    widget.provider.addListener(_changed);
    widget.provider.liveContextUsage.addListener(_liveChanged);
    widget.runtime?.addListener(_changed);
    _changed();
  }

  @override
  void didUpdateWidget(ChatContextIndicator oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.provider != widget.provider) {
      oldWidget.provider.removeListener(_changed);
      oldWidget.provider.liveContextUsage.removeListener(_liveChanged);
      widget.provider.addListener(_changed);
      widget.provider.liveContextUsage.addListener(_liveChanged);
      _historyKey = null;
      ++_historyEpoch;
    }
    if (oldWidget.runtime != widget.runtime) {
      oldWidget.runtime?.removeListener(_changed);
      widget.runtime?.addListener(_changed);
      _capacityKey = null;
      _capacity = null;
      ++_capacityEpoch;
    }
    _changed();
  }

  void _changed() {
    if (_refreshQueued) return;
    _refreshQueued = true;
    scheduleMicrotask(() {
      _refreshQueued = false;
      if (mounted) _refresh();
    });
  }

  void _liveChanged() {
    final live = widget.provider.currentLiveContextUsage;
    if (live == null || !live.isEstimated) {
      _liveTimer?.cancel();
      _liveTimer = null;
      _changed();
      return;
    }
    _liveTimer ??= Timer(const Duration(milliseconds: 100), () {
      _liveTimer = null;
      _changed();
    });
  }

  String? get _runtimeCapacityKey {
    final p = widget.provider, r = widget.runtime;
    final asset = p.targetAsset;
    if (r == null ||
        !r.isRunning ||
        (r.activeEngine != InferenceEngine.llamaCpp &&
            r.activeEngine != InferenceEngine.mobiInfer) ||
        p.currentTarget?.isRemote != false ||
        asset == null ||
        asset.runtimeId != r.activeModelId ||
        asset.engine != r.activeEngine.storageValue) {
      return null;
    }
    return '${r.activeEngine.name}|${r.baseUrl}|${r.activeModelId}|'
        '${r.state.startedAt}|${r.state.contextCapacityTokens}';
  }

  void _refresh() {
    final provider = widget.provider;
    final historyKey = provider.contextHistoryKey;
    final live = provider.currentLiveContextUsage;
    if (_historyKey != historyKey) {
      _history = const ChatContextUsage();
      ++_historyEpoch;
      // A live round already owns its input and output summary, so don't
      // scan an in-flight history. Read it once the finished revision arrives.
      _historyKey = live == null ? historyKey : null;
      if (live == null) {
        unawaited(_readHistory(historyKey, _historyEpoch));
      }
    }

    final capacityKey = _runtimeCapacityKey;
    if (_capacityKey != capacityKey) {
      _capacityKey = capacityKey;
      _capacity = null;
      _capacityPending = false;
      _capacityAttemptHistory = null;
      ++_capacityEpoch;
    }
    if (capacityKey != null) {
      final runtime = widget.runtime!;
      if (runtime.activeEngine == InferenceEngine.mobiInfer) {
        // The isolated Android service confirmed this in nativeMoeStats()
        // after prepare. MobiInfer's HTTP API has no /props or /tokenize.
        final actual = runtime.state.contextCapacityTokens;
        _capacity = actual == null || actual <= 0 ? null : actual;
      } else if (_capacity == null &&
          !_capacityPending &&
          _capacityAttemptHistory != historyKey) {
        _capacityPending = true;
        _capacityAttemptHistory = historyKey;
        unawaited(_readCapacity(capacityKey, ++_capacityEpoch));
      }
    }

    final next =
        (live ??
                _history.withDraft(
                  provider.contextDraftEstimate,
                  hasImages: provider.pendingImageAttachments.isNotEmpty,
                ))
            .withCapacity(_capacity);
    if (next != _usage) setState(() => _usage = next);
  }

  Future<void> _readHistory(String key, int epoch) async {
    ChatContextUsage history;
    try {
      history = await widget.provider.loadContextHistory();
    } catch (_) {
      history = const ChatContextUsage();
    }
    if (!mounted ||
        epoch != _historyEpoch ||
        key != widget.provider.contextHistoryKey) {
      return;
    }
    _history = history;
    _changed();
  }

  Future<void> _readCapacity(String key, int epoch) async {
    final runtime = widget.runtime!;
    final capacity = await _client.fetchLlamaCapacity(
      baseUrl: runtime.baseUrl,
      apiKey: runtime.apiKey,
    );
    if (!mounted || epoch != _capacityEpoch || key != _runtimeCapacityKey) {
      return;
    }
    _capacityPending = false;
    _capacity = capacity;
    _changed();
  }

  @override
  void dispose() {
    ++_historyEpoch;
    ++_capacityEpoch;
    _liveTimer?.cancel();
    widget.provider.removeListener(_changed);
    widget.provider.liveContextUsage.removeListener(_liveChanged);
    widget.runtime?.removeListener(_changed);
    if (widget.capacityClient == null) _client.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ChatContextUsageRing(usage: _usage);
}
