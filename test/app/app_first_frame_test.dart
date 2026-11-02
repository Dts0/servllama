import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:servllama/app/app.dart';
import 'package:servllama/app/main_scaffold.dart';
import 'package:servllama/app/bootstrap/bootstrap_gate.dart';
import 'package:servllama/app/bootstrap/migration_flow_view.dart';
import 'package:servllama/l10n/generated/app_localizations.dart';
import 'package:servllama/features/chat/providers/chat_provider.dart';

import '../support/app_startup_fixture.dart';

void main() {
  void expectNoStartupLoader(WidgetTester tester) {
    // The context meter is intentional, determinate UI, not a startup spinner.
    const meterKey = Key('chat_context_usage_progress');
    final meter = find.byKey(meterKey);
    expect(meter, findsOneWidget);
    expect(tester.widget<CircularProgressIndicator>(meter).value, 0.0);
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is CircularProgressIndicator && widget.key != meterKey,
      ),
      findsNothing,
    );
  }

  Widget host({
    required Future<bool> Function() pendingMigration,
    required BootstrapInitializer bootstrap,
  }) => BootstrapGate(
    hasPendingMigration: pendingMigration,
    initialize: bootstrap,
    child: MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: const Text('Business ready'),
    ),
  );

  testWidgets('homepage paints while assistant restoration is blocked', (
    tester,
  ) async {
    final fixture = AppStartupFixture();
    final pending = Completer<void>();
    fixture.assistants.pending = pending;
    await tester.pumpWidget(ServLlamaApp(scope: fixture.scope));
    expect(tester.binding.sendFramesToEngine, isTrue);
    expect(find.byType(MainScaffold), findsOneWidget);
    expect(
      tester.element(find.byType(MainScaffold)).read<ChatProvider>(),
      same(fixture.chat),
    );
    expect(find.byType(MigrationFlowView), findsNothing);
    expectNoStartupLoader(tester);
    expect(fixture.assistants.loaded, isFalse);
    expect(fixture.assistants.loadCount, 1);
    await tester.pump();
    expect(fixture.downloads.transferModes, [true]);
    expect(fixture.chat.historyLoads, 1);
    fixture.chat.updateInputText('typed before restoration');
    pending.complete();
    await tester.pumpAndSettle();
    expect(fixture.chat.currentAssistantId, 'a');
    expect(fixture.chat.inputText, 'typed before restoration');
    expect(fixture.chat.canManageSessions, isTrue);
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets('homepage paints while chat display restoration is blocked', (
    tester,
  ) async {
    final fixture = AppStartupFixture();
    final pending = Completer<void>();
    fixture.chatDisplay.pending = pending;
    await tester.pumpWidget(ServLlamaApp(scope: fixture.scope));
    await tester.pump();
    expect(tester.binding.sendFramesToEngine, isTrue);
    expect(find.byType(MainScaffold), findsOneWidget);
    expectNoStartupLoader(tester);
    expect(fixture.assistants.loaded, isTrue);
    pending.complete();
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets('migration choice is visible before admission', (tester) async {
    var initialized = false;
    await tester.pumpWidget(
      host(
        pendingMigration: () async => true,
        bootstrap: (_, {required skipLegacyImport}) async {
          initialized = true;
        },
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.binding.sendFramesToEngine, isTrue);
    expect(find.byKey(const Key('migration_start')), findsOneWidget);
    expect(find.text('Business ready'), findsNothing);
    expect(initialized, isFalse);
  });

  testWidgets('explicit startup retry keeps progress visible', (tester) async {
    final retry = Completer<void>();
    var attempts = 0;
    await tester.pumpWidget(
      host(
        pendingMigration: () async => false,
        bootstrap: (_, {required skipLegacyImport}) {
          if (++attempts == 1) return Future.error(StateError('fixture'));
          return retry.future;
        },
      ),
    );
    await tester.pumpAndSettle();
    final l = AppLocalizations.of(
      tester.element(find.byType(MigrationFlowView)),
    )!;
    await tester.tap(find.text(l.v2RetryStartup));
    await tester.pump();
    expect(tester.binding.sendFramesToEngine, isTrue);
    expect(find.byType(MigrationFlowView), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    retry.complete();
    await tester.pumpAndSettle();
    expect(find.text('Business ready'), findsOneWidget);
  });
}
