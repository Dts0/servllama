import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:servllama/features/downloads/models/download_task_view.dart';
import 'package:servllama/features/downloads/providers/download_provider.dart';
import 'package:servllama/features/downloads/services/model_download_service.dart';
import 'package:servllama/features/server/widgets/mobiinfer_download_card.dart';

void main() {
  for (final supported in [true, false]) {
    testWidgets(
      'checks Hexagon before offering the package (supported=$supported)',
      (tester) async {
        final downloads = _TestDownloads();
        addTearDown(downloads.dispose);
        await tester.pumpWidget(
          ChangeNotifierProvider<DownloadProvider>.value(
            value: downloads,
            child: MaterialApp(
              home: Scaffold(
                body: MobiInferDownloadCard(
                  supportsDevice: () async => supported,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(downloads.calls, 0);
        final button = find.byKey(const Key('mobiinfer_download_button'));
        if (supported) {
          expect(find.textContaining('25 GB'), findsOneWidget);
          expect(find.textContaining('23.79 GB'), findsOneWidget);
          await tester.tap(button);
          await tester.pumpAndSettle();
          expect(downloads.calls, 1);
        } else {
          expect(button, findsNothing);
          expect(find.textContaining('SM8850'), findsOneWidget);
        }
      },
    );
  }
}

class _TestDownloads extends DownloadProvider {
  int calls = 0;

  @override
  Future<void> load({bool startTransfers = true}) async {}

  @override
  Future<bool> isBlockedByWifiOnlyPolicy() async => false;

  @override
  Future<DownloadTaskView> enqueueMobiInfer() async {
    calls++;
    throw const DownloadException(DownloadErrorKind.diskFull);
  }
}
