import 'dart:convert';
import 'package:servllama/features/chat/models/ai_turn.dart';
import 'package:servllama/features/chat/models/chat_context_usage.dart';
import 'package:servllama/features/chat/models/chat_message_record.dart';
import 'package:servllama/features/chat/models/message_part.dart';
import 'package:servllama/features/chat/models/stream_chunk.dart';

/// A fast, deliberately approximate text estimate, never a tokenizer result.
///
/// Bound the work for a large paste/stream fragment, count multilingual text
/// differently from ASCII, and do not read image files or guess visual tokens.
class ChatContextEstimator {
  static const _messageOverhead = 4;
  static const _sampleLimit = 16384;

  static double textWeight(String text) {
    double count = 0;
    final step = (text.length / _sampleLimit).ceil().clamp(1, text.length + 1);
    for (var i = 0; i < text.length; i += step) {
      final c = text.codeUnitAt(i);
      if (c >= 0xd800 && c <= 0xdbff) {
        count += 2;
      } else if (c >= 0xdc00 && c <= 0xdfff) {
        // The high surrogate accounts for the full character.
      } else if (c < 128) {
        count +=
            (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 32 || c == 10
            ? .25
            : .5;
      } else {
        count += 1;
      }
    }
    return count * step;
  }

  static int draft(String value, {bool hasImages = false}) =>
      value.trim().isEmpty && !hasImages
      ? 0
      : textWeight(value).ceil() + _messageOverhead;

  static ChatContextUsage historySnapshot(
    (List<ChatMessageRecord>, String) snapshot,
  ) => history(snapshot.$1, snapshot.$2);

  /// Completed history may be larger than the displayed (paginated) window.
  /// The caller caches this result by conversation revision, not by keystroke.
  static ChatContextUsage history(
    List<ChatMessageRecord> messages,
    String system,
  ) {
    double count = system.isEmpty ? 0 : _messageOverhead + textWeight(system);
    var images = false;
    for (final message in messages) {
      count += _messageOverhead + textWeight(message.content);
      images = images || message.imageFilePaths.isNotEmpty;
      for (final part in message.parts.whereType<ToolPart>()) {
        count +=
            _messageOverhead +
            textWeight(part.name) +
            textWeight(part.input) +
            textWeight(part.result ?? '');
      }
      // Stored reasoning is not necessarily replayed by the chat template.
    }
    return ChatContextUsage(
      usedTokens: count.ceil(),
      isEstimated: true,
      omitsImages: images,
    );
  }

  /// The real outgoing round, including tool definitions and skill text.
  static ChatContextUsage round(
    List<AiTurn> turns,
    String system,
    List<AiTool> tools,
  ) {
    double count = system.isEmpty ? 0 : _messageOverhead + textWeight(system);
    var images = false;
    for (final turn in turns) {
      count += _messageOverhead + textWeight(turn.text);
      images = images || turn.images.isNotEmpty;
      for (final call in turn.calls) {
        count +=
            _messageOverhead +
            textWeight(call.name) +
            textWeight(jsonEncode(call.arguments));
      }
    }
    for (final tool in tools) {
      count +=
          _messageOverhead +
          textWeight(tool.name) +
          textWeight(tool.description) +
          textWeight(jsonEncode(tool.schema));
    }
    return ChatContextUsage(
      usedTokens: count.ceil(),
      isEstimated: true,
      omitsImages: images,
    );
  }
}

/// One model round's live usage. Estimate only the not-yet-counted text;
/// cumulative usage packets replace previous counters rather than being added.
/// Rounding after accumulation avoids treating each SSE fragment as one token.
class ChatContextProgress {
  ChatContextProgress(this.promptEstimate);
  final ChatContextUsage promptEstimate;
  int? _input, _output;
  double _sinceOutput = 0;
  ChatContextUsage? _finished;

  ChatContextUsage get usage {
    if (_finished != null) return _finished!;
    final input = _input ?? promptEstimate.usedTokens;
    if (input == null) return const ChatContextUsage();
    final output = (_output ?? 0) + _sinceOutput.ceil();
    return ChatContextUsage(
      usedTokens: input + output,
      isEstimated: _input == null || _output == null || _sinceOutput > 0,
      omitsImages: _input == null && promptEstimate.omitsImages,
    );
  }

  void accept(StreamChunk event) {
    switch (event) {
      case Usage():
        _input = event.inputTokens ?? _input;
        if (event.outputTokens != null) {
          _output = event.outputTokens;
          _sinceOutput = 0;
        }
      case Finish():
        final metrics = event.generationMetrics;
        if (metrics != null) {
          _input = metrics.inputTokens ?? _input;
          if (metrics.contextTokens != null) {
            _finished = ChatContextUsage(usedTokens: metrics.contextTokens);
          } else if (metrics.outputTokens != null) {
            _output = metrics.outputTokens;
            _sinceOutput = 0;
          }
        }
      case TextDelta(:final text) || ReasoningDelta(:final text):
        _sinceOutput += ChatContextEstimator.textWeight(text);
      case ToolCallDelta(:final toolNameDelta, :final inputDelta):
        _sinceOutput +=
            ChatContextEstimator.textWeight(toolNameDelta) +
            ChatContextEstimator.textWeight(inputDelta);
      default:
        break;
    }
  }
}
