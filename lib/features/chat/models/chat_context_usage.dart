import 'package:servllama/features/chat/models/chat_message_record.dart';

/// A backend usage snapshot or an explicitly labelled estimate of the text
/// sent to the model. Neither claims to measure physically resident KV pages.
class ChatContextUsage {
  const ChatContextUsage({
    int? usedTokens,
    this.capacityTokens,
    this.isEstimated = false,
    this.omitsImages = false,
    this.partialEstimate = false,
  }) : _usedTokens = usedTokens;

  final bool isEstimated;
  final bool omitsImages;
  final bool partialEstimate;

  ChatContextUsage withCapacity(int? capacity) => ChatContextUsage(
    usedTokens: _usedTokens,
    capacityTokens: capacity,
    isEstimated: isEstimated,
    omitsImages: omitsImages,
    partialEstimate: partialEstimate,
  );

  ChatContextUsage withDraft(int tokens, {required bool hasImages}) {
    if (tokens == 0 && !hasImages) return this;
    return ChatContextUsage(
      usedTokens: (usedTokens ?? 0) + tokens,
      capacityTokens: capacityTokens,
      isEstimated: true,
      omitsImages: hasImages || omitsImages,
      partialEstimate: partialEstimate || usedTokens == null,
    );
  }

  final int? _usedTokens;

  // Prompt+output usage beyond the active capacity can indicate context shift
  // or truncation. It does not prove retained occupancy, so show unknown.
  int? get usedTokens =>
      _usedTokens == null ||
          _usedTokens < 0 ||
          (!isEstimated &&
              capacityTokens != null &&
              capacityTokens! > 0 &&
              _usedTokens > capacityTokens!)
      ? null
      : _usedTokens;
  final int? capacityTokens;

  bool get hasPercentage =>
      usedTokens != null &&
      usedTokens! >= 0 &&
      capacityTokens != null &&
      capacityTokens! > 0;

  double? get fraction => hasPercentage ? usedTokens! / capacityTokens! : null;

  /// Estimates can exceed capacity to warn before sending. A measured
  /// response above capacity cannot prove retained occupancy.
  double get progress => fraction?.clamp(0.0, 1.0) ?? 0;
  String get percentageLabel => hasPercentage
      ? '${isEstimated ? "~" : ""}${(fraction! * 100).round()}%'
      : '-';

  /// If a cloud/third-party backend does not expose its limit, show tokens
  /// instead of inventing a percentage.
  String get compactLabel {
    if (hasPercentage) return percentageLabel;
    final used = usedTokens;
    if (used == null) return '-';
    final count = used >= 1000
        ? '${(used / 1000).toStringAsFixed(1)}k'
        : '$used';
    return '${isEstimated ? "~" : ""}${count}t';
  }

  @override
  bool operator ==(Object other) =>
      other is ChatContextUsage &&
      other._usedTokens == _usedTokens &&
      other.capacityTokens == capacityTokens &&
      other.isEstimated == isEstimated &&
      other.omitsImages == omitsImages &&
      other.partialEstimate == partialEstimate;

  @override
  int get hashCode => Object.hash(
    _usedTokens,
    capacityTokens,
    isEstimated,
    omitsImages,
    partialEstimate,
  );

  /// A measurement belongs to the latest response and its exact input prefix.
  /// Earlier responses cannot stand in for an edited/retried/new conversation.
  static int? currentTokens({
    required List<ChatMessageRecord> messages,
    required String modelId,
    required String connectionId,
    required String expectedContextKey,
    bool hasDraft = false,
    bool isSending = false,
  }) {
    if (hasDraft || isSending || messages.isEmpty) return null;
    final last = messages.last;
    final metrics = last.generationMetrics;
    if (last.role != ChatRole.assistant ||
        metrics == null ||
        metrics.modelId != modelId ||
        metrics.connectionId != connectionId ||
        metrics.contextKey == null ||
        metrics.contextKey != expectedContextKey) {
      return null;
    }
    return metrics.contextTokens;
  }
}
