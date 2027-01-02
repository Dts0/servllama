import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:servllama/core/models/engine_runtime_state.dart';
import 'package:servllama/core/models/inference_engine.dart';
import 'package:servllama/core/models/model_asset.dart';
import 'package:servllama/core/providers/engine_runtime_provider.dart';
import 'package:servllama/features/assistants/models/assistant.dart';
import 'package:servllama/features/chat/providers/chat_provider.dart';
import 'package:servllama/features/chat/models/chat_context_usage.dart';
import 'package:servllama/features/chat/services/context_capacity_client.dart';
import 'package:servllama/features/chat/widgets/chat_context_indicator.dart';
import 'package:servllama/l10n/generated/app_localizations.dart';

class _Chat extends ChangeNotifier implements ChatProvider {
  String revision = 'session-a';
  int? tokens = 1000;
  Completer<int?>? pending;
  @override
  ChatTarget? currentTarget = const ChatTarget.local('asset');
  String model = 'a';
  InferenceEngine engine = InferenceEngine.llamaCpp;
  int reads = 0;
  @override
  String get contextHistoryKey => revision;
  @override
  int contextDraftEstimate = 0;
  @override
  List<String> get pendingImageAttachments => const [];
  @override
  final ValueNotifier<ChatContextUsage?> liveContextUsage =
      ValueNotifier<ChatContextUsage?>(null);
  @override
  ChatContextUsage? get currentLiveContextUsage => liveContextUsage.value;
  @override
  ModelAsset? get targetAsset => ModelAsset(
    id: 'asset',
    kind: AssetKind.llm,
    engine: engine.storageValue,
    runtimeId: model,
    storageOwner: 'app',
    path: '/model',
    name: model,
    revision: '1',
  );
  @override
  Future<ChatContextUsage> loadContextHistory() async {
    reads++;
    return ChatContextUsage(
      usedTokens: await (pending?.future ?? Future.value(tokens)),
    );
  }

  void typed(int draftTokens) {
    contextDraftEstimate = draftTokens;
    notifyListeners();
  }

  @override
  void dispose() {
    liveContextUsage.dispose();
    super.dispose();
  }

  void changed(String key) {
    revision = key;
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Runtime extends ChangeNotifier implements EngineRuntimeProvider {
  String model = 'a';
  InferenceEngine engine = InferenceEngine.llamaCpp;
  @override
  bool get isRunning => true;
  @override
  InferenceEngine get activeEngine => engine;
  @override
  String get activeModelId => model;
  @override
  String get baseUrl => 'http://127.0.0.1:8080';
  @override
  String get apiKey => '';
  @override
  EngineRuntimeState get state => EngineRuntimeState(
    engine: engine,
    activeModelId: model,
    status: EngineRuntimeStatus.ready,
    startedAt: DateTime(2026),
    contextCapacityTokens: engine == InferenceEngine.mobiInfer ? 65536 : null,
  );
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Capacity extends ContextCapacityClient {
  final requests = <Completer<int?>>[];
  @override
  Future<int?> fetchLlamaCapacity({
    required String baseUrl,
    required String apiKey,
  }) {
    final request = Completer<int?>();
    requests.add(request);
    return request.future;
  }
}

void main() {
  late _Chat chat;
  late _Runtime runtime;
  late _Capacity capacity;
  setUp(() {
    chat = _Chat();
    runtime = _Runtime();
    capacity = _Capacity();
  });
  tearDown(() {
    chat.dispose();
    runtime.dispose();
    capacity.dispose();
  });
  Widget app() => MaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(
      body: ChatContextIndicator(
        provider: chat,
        runtime: runtime,
        capacityClient: capacity,
      ),
    ),
  );
  testWidgets('late model capacity cannot revive a previous model percentage', (
    tester,
  ) async {
    await tester.pumpWidget(app());
    await tester.pump();
    expect(capacity.requests, hasLength(1));
    chat.model = runtime.model = 'b';
    chat.tokens = 500;
    chat.changed('model-b');
    await tester.pump();
    expect(capacity.requests, hasLength(2));
    capacity.requests[1].complete(2000);
    await tester.pumpAndSettle();
    expect(find.text('25%'), findsOneWidget);
    capacity.requests[0].complete(1000);
    await tester.pumpAndSettle();
    expect(find.text('25%'), findsOneWidget);
    expect(find.text('100%'), findsNothing);
  });
  testWidgets(
    'session switch discards delayed usage; draft adds estimate to cached history',
    (tester) async {
      final old = chat.pending = Completer<int?>();
      await tester.pumpWidget(app());
      await tester.pump();
      capacity.requests.single.complete(4000);
      chat.pending = null;
      chat.tokens = 2000;
      chat.changed('session-b');
      await tester.pumpAndSettle();
      expect(find.text('50%'), findsOneWidget);
      old.complete(1000);
      await tester.pumpAndSettle();
      expect(find.text('50%'), findsOneWidget);
      final reads = chat.reads;
      for (var i = 1; i <= 10; i++) {
        chat.typed(i * 40);
        await tester.pump();
      }
      await tester.pumpAndSettle();
      expect(find.text('~60%'), findsOneWidget);
      expect(chat.reads, reads);
      expect(capacity.requests, hasLength(1));
      chat.typed(0);
      await tester.pumpAndSettle();
      expect(find.text('50%'), findsOneWidget);
    },
  );
  testWidgets('MNN and cloud never use llama capacity or invented defaults', (
    tester,
  ) async {
    chat.engine = runtime.engine = InferenceEngine.mnn;
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    expect(capacity.requests, isEmpty);
    expect(find.text('1.0kt'), findsOneWidget);
    chat.currentTarget = const ChatTarget.remote('provider', 'model');
    chat.engine = runtime.engine = InferenceEngine.llamaCpp;
    chat.changed('remote');
    await tester.pumpAndSettle();
    expect(capacity.requests, isEmpty);
    expect(find.text('1.0kt'), findsOneWidget);
  });

  testWidgets(
    'MobiInfer uses the JNI startup context; stream and completion switch cleanly',
    (tester) async {
      chat.engine = runtime.engine = InferenceEngine.mobiInfer;
      chat.tokens = 16384;
      await tester.pumpWidget(app());
      await tester.pumpAndSettle();
      expect(capacity.requests, isEmpty);
      expect(find.text('25%'), findsOneWidget);
      chat.typed(16384);
      await tester.pumpAndSettle();
      expect(find.text('~50%'), findsOneWidget);
      chat.liveContextUsage.value = const ChatContextUsage(
        usedTokens: 40000,
        isEstimated: true,
      );
      await tester.pump(const Duration(milliseconds: 110));
      await tester.pumpAndSettle();
      expect(find.text('~61%'), findsOneWidget);
      chat.liveContextUsage.value = const ChatContextUsage(usedTokens: 49152);
      await tester.pumpAndSettle();
      expect(find.text('75%'), findsOneWidget);
      chat.typed(0);
      chat.tokens = 49152;
      chat.changed('finished');
      chat.liveContextUsage.value = null;
      await tester.pumpAndSettle();
      expect(find.text('75%'), findsOneWidget);
      chat.model = 'other';
      chat.tokens = 100;
      chat.changed('other-model');
      await tester.pumpAndSettle();
      expect(find.text('100t'), findsOneWidget);
      expect(capacity.requests, isEmpty);
    },
  );
}
