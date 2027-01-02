import 'package:flutter_test/flutter_test.dart';
import 'package:servllama/features/assistants/models/assistant.dart';
import 'package:servllama/features/chat/services/chat_stream_decoder.dart';
import 'package:servllama/features/chat/models/chat_context_usage.dart';
import 'package:servllama/features/chat/models/chat_message_record.dart';
import 'package:servllama/features/chat/models/generation_metrics.dart';
import 'package:servllama/features/chat/models/stream_chunk.dart';
import 'package:servllama/features/chat/services/chat_context_estimator.dart';

void main() {
  test(
    'text estimate handles Chinese and ASCII without guessing image tokens',
    () {
      expect(ChatContextEstimator.textWeight('abcdefgh'), 2);
      expect(ChatContextEstimator.textWeight('上下文使用量呀'), 7);
      expect(ChatContextEstimator.textWeight('😀'), 2);
      expect(
        ChatContextEstimator.textWeight('你' * 1000000),
        closeTo(1000000, 100),
      );
      expect(ChatContextEstimator.draft('  '), 0);
      final estimate = ChatContextEstimator.history([
        ChatMessageRecord(
          id: 'm',
          role: ChatRole.user,
          content: '你好',
          createdAt: DateTime(2026),
          imageFilePaths: ['/never-read'],
        ),
      ], '');
      expect(estimate.isEstimated && estimate.omitsImages, isTrue);
      expect(estimate.usedTokens, 6);
    },
  );

  test('stream estimates add fractions, not one token per fragment', () {
    final tracker = ChatContextProgress(
      const ChatContextUsage(usedTokens: 100, isEstimated: true),
    );
    for (var i = 0; i < 8; i++) {
      tracker.accept(const TextDelta(id: 'r', text: 'a'));
    }
    expect(tracker.usage.usedTokens, 102);
    expect(tracker.usage.isEstimated, isTrue);
    tracker.accept(const Usage(inputTokens: 200));
    expect(tracker.usage.usedTokens, 202);
    expect(tracker.usage.isEstimated, isTrue);
    tracker.accept(const Usage(outputTokens: 20));
    expect(tracker.usage.usedTokens, 220);
    expect(tracker.usage.isEstimated, isFalse);
    tracker.accept(const ReasoningDelta(id: 'x', text: '后续'));
    expect(tracker.usage.usedTokens, 222);
    expect(tracker.usage.isEstimated, isTrue);
    tracker.accept(
      const Finish(
        stopReason: 'stop',
        generationMetrics: GenerationMetrics(
          inputTokens: 200,
          outputTokens: 25,
        ),
      ),
    );
    expect(tracker.usage.usedTokens, 225);
    expect(tracker.usage.isEstimated, isFalse);
  });
  test('prompt-only packets do not erase later streamed text estimates', () {
    final decoder = ChatStreamDecoder(AiProtocol.openai);
    final progress = ChatContextProgress(
      const ChatContextUsage(usedTokens: 10, isEstimated: true),
    );
    for (final event in decoder.accept({
      'choices': [
        {
          'delta': {'content': 'abc'},
        },
      ],
      'usage': {'prompt_tokens': 100, 'completion_tokens': 2},
    })) {
      progress.accept(event);
    }
    expect(progress.usage.usedTokens, 102);
    expect(progress.usage.isEstimated, isFalse);
    for (final event in decoder.accept({
      'choices': [
        {
          'delta': {'content': '后续'},
        },
      ],
      'usage': {'prompt_tokens': 100},
    })) {
      progress.accept(event);
    }
    expect(progress.usage.usedTokens, 104);
    expect(progress.usage.isEstimated, isTrue);
    final finished = decoder
        .finish(doneMarker: true)
        .whereType<Finish>()
        .single;
    expect(finished.generationMetrics?.contextTokens, isNull);
    expect(finished.generationMetrics?.inputTokens, 100);
  });

  test('latest terminal timings replace stale intermediate usage', () {
    final decoder = ChatStreamDecoder(AiProtocol.openai);
    final progress = ChatContextProgress(
      const ChatContextUsage(usedTokens: 10, isEstimated: true),
    );
    void accept(Map<String, dynamic> data) {
      for (final event in decoder.accept(data)) {
        progress.accept(event);
      }
    }

    accept({
      'usage': {'prompt_tokens': 100, 'completion_tokens': 2},
    });
    accept({
      'choices': [
        {
          'delta': {'content': '后续'},
        },
      ],
    });
    expect(progress.usage.isEstimated, isTrue);
    accept({
      'choices': [
        {'finish_reason': 'stop'},
      ],
      'timings': {'prompt_n': 20, 'cache_n': 80, 'predicted_n': 7},
    });
    expect(progress.usage.usedTokens, 107);
    expect(progress.usage.isEstimated, isFalse);
    final finish = decoder.finish().whereType<Finish>().single;
    expect(finish.generationMetrics?.contextTokens, 107);
    expect(finish.generationMetrics?.cachedInputTokens, 80);
  });

  test('draft additions never relabel a new prompt as measured', () {
    const base = ChatContextUsage(usedTokens: 3000);
    final draft = base.withDraft(2000, hasImages: false).withCapacity(4000);
    expect(draft.percentageLabel, '~125%');
    expect(draft.progress, 1);
    expect(draft.isEstimated, isTrue);
    expect(base.compactLabel, '3.0kt');
    expect(
      const ChatContextUsage(usedTokens: 4001, capacityTokens: 4000).usedTokens,
      isNull,
    );
  });
}
