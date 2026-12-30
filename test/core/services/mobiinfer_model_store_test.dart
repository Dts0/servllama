import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:servllama/core/database/app_database.dart';
import 'package:servllama/core/errors/model_operation_exception.dart';
import 'package:servllama/core/models/inference_engine.dart';
import 'package:servllama/core/models/mobiinfer_hq2.dart';
import 'package:servllama/core/repositories/unified_model_repository.dart';
import 'package:servllama/core/services/mobiinfer_model_store.dart';
import 'package:servllama/features/downloads/services/download_environment_service.dart';
import 'package:servllama/features/downloads/services/model_download_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _model = 'models/qwen4-les-hexagon.gguf';
const _layer = 'experts-htp-tiled/layer_000.bin';
const _data = <String, List<int>>{
  _model: [1, 2, 3, 4],
  _layer: [7, 8, 9],
};

class _Network extends DownloadEnvironmentService {
  int available = 1024 * 1024 * 1024;
  DownloadNetworkTransport transport = DownloadNetworkTransport.wifi;
  @override
  Future<int?> availableStorageBytes() async => available;
  @override
  Future<DownloadNetworkTransport> networkTransport() async => transport;
}

class _Adapter implements HttpClientAdapter {
  final requests = <RequestOptions>[];
  bool corrupt = false;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    final name = _data.keys.singleWhere(options.path.endsWith);
    final bytes = _data[name]!;
    final range = options.headers['Range'] as String?;
    final first = range == null
        ? 0
        : int.parse(range.split('=').last.split('-').first);
    return ResponseBody.fromBytes(
      corrupt && name == _layer ? [0, 0, 0] : bytes.sublist(first),
      range == null ? 200 : 206,
      headers: {
        'content-length': ['${bytes.length - first}'],
        if (range != null)
          'content-range': ['bytes $first-${bytes.length - 1}/${bytes.length}'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});
  late Directory root;
  late MobiInferModelStore store;
  late _Network environment;
  late _Adapter adapter;
  final errors = <MobiInferDownloadError, Matcher>{
    for (final error in MobiInferDownloadError.values)
      error: throwsA(
        isA<MobiInferDownloadException>().having((e) => e.code, 'code', error),
      ),
  };

  setUp(() async {
    root = await Directory.systemTemp.createTemp('mobi-infer-test-');
    environment = _Network();
    adapter = _Adapter();
    store = MobiInferModelStore.forTesting(
      root: root,
      files: {
        for (final file in _data.entries)
          file.key: (
            bytes: file.value.length,
            sha256: sha256.convert(file.value).toString(),
          ),
      },
      downloader: ModelDownloadService(dio: Dio()..httpClientAdapter = adapter),
      environment: environment,
    );
  });

  tearDown(() => root.delete(recursive: true));

  test(
    'pinned HQ2 text package has exactly 40 layers, main, draft and manifest',
    () {
      final files = MobiInferHq2.files;
      expect(files, hasLength(43));
      expect(
        files.keys,
        containsAll([
          _model,
          'models/Qwen4-35B-A3B-DFlashSpine-IQ2.gguf',
          'experts-htp-tiled/manifest.json',
          for (var i = 0; i < 40; i++)
            'experts-htp-tiled/layer_${i.toString().padLeft(3, '0')}.bin',
        ]),
      );
      expect(
        files.values.map((f) => f.sha256),
        everyElement(matches(RegExp(r'^[0-9a-f]{64}$'))),
      );
      expect(
        files.values.fold<int>(0, (sum, f) => sum + f.bytes),
        MobiInferModelStore.totalBytes,
      );
    },
  );

  test(
    'publishes only after checksums pass and keeps the runtime ID on rename',
    () async {
      final db = AppDatabase.memory();
      addTearDown(db.close);
      final repo = UnifiedModelRepository(database: db, mobiInferStore: store);
      const engine = InferenceEngine.mobiInfer;
      expect(InferenceEngine.fromStorageValue('mobiinfer'), engine);
      expect(engine.usesDirectoryModels, isTrue);
      expect(await repo.listModelsFor(engine), isEmpty);
      final progress = <int>[];
      await store.download(
        name: 'HQ2 (2)',
        onProgress: (n, total) {
          expect(total, 7);
          progress.add(n);
        },
      );
      expect(progress.first, 0);
      expect(progress.last, 7);
      expect(adapter.requests, hasLength(2));
      for (final request in adapter.requests) {
        expect(
          request.path,
          startsWith(
            'https://www.modelscope.cn/models/${MobiInferModelStore.repoId}/resolve/${MobiInferModelStore.revision}/',
          ),
        );
        expect(request.headers.containsKey('Authorization'), isFalse);
      }
      expect(await repo.listModelsFor(engine), isEmpty);
      await repo.registerLegacyMobiInferInventory();
      final model = (await repo.listModelsFor(engine)).single;
      expect(model.runtimeId, MobiInferModelStore.modelId);
      await repo.registerInstalledMobiInfer();
      expect((await repo.listModelsFor(engine)).single.id, model.id);
      expect(model.name, 'HQ2 (2)');
      expect(model.supportsVision, isFalse);
      expect(model.storagePath, (await store.installedDirectory())!.path);
      await repo.renameModel(model, 'Demo');
      expect(await store.currentName(), 'Demo');
      final renamed = (await repo.listModelsFor(engine)).single;
      expect(renamed.name, 'Demo');
      expect(renamed.runtimeId, model.runtimeId);
      await store.download(onProgress: (_, _) {});
      expect(adapter.requests, hasLength(2));
      await expectLater(
        store.delete(model.runtimeId, root.path),
        throwsA(isA<ModelOperationException>()),
      );
      expect(await root.exists(), isTrue);
      await repo.deleteModel(model);
      expect(await store.installedDirectory(), isNull);
      expect(await repo.listModelsFor(engine), isEmpty);
    },
  );

  test(
    'checksum failure hides the package and preserves verified files for retry',
    () async {
      adapter.corrupt = true;
      await expectLater(
        store.download(onProgress: (_, _) {}),
        errors[MobiInferDownloadError.checksum]!,
      );
      expect(await store.installedDirectory(), isNull);
      expect(await store.hasPartialDownload(), isTrue);
      adapter.corrupt = false;
      await store.download(onProgress: (_, _) {});
      expect(adapter.requests, hasLength(3));
      expect(adapter.requests.last.path, endsWith(_layer));
      final dir = await store.installedDirectory();
      expect(dir, isNotNull);
      await File('${dir!.path}/$_layer').writeAsBytes([1]);
      expect(await store.installedDirectory(), isNull);
    },
  );

  test(
    'resumes exact bytes and never exposes a partially downloaded package',
    () async {
      final partial = File(
        '${root.path}/mobiinfer/.${MobiInferModelStore.modelId}.partial/$_model.part',
      );
      await partial.parent.create(recursive: true);
      await partial.writeAsBytes([1, 2]);
      expect(await store.installedDirectory(), isNull);
      final progress = <int>[];
      await store.download(onProgress: (n, _) => progress.add(n));
      expect(progress.first, 2);
      expect(progress.last, 7);
      expect(adapter.requests.first.headers['Range'], 'bytes=2-');
      expect(await store.hasPartialDownload(), isFalse);
    },
  );

  test(
    'cancellation preserves a resumable staging area until discarded',
    () async {
      await expectLater(
        store.download(
          onProgress: (n, _) {
            if (n == 4) store.cancel();
          },
        ),
        errors[MobiInferDownloadError.cancelled]!,
      );
      expect(store.isDownloading, isFalse);
      expect(await store.installedDirectory(), isNull);
      expect(await store.hasPartialDownload(), isTrue);
      await store.discardPartial();
      expect(await store.hasPartialDownload(), isFalse);
    },
  );

  test('checks storage and Wi-Fi policy before writing bytes', () async {
    environment.available = 1;
    await expectLater(
      store.download(onProgress: (_, _) {}),
      errors[MobiInferDownloadError.insufficientSpace]!,
    );
    environment.available = 1024 * 1024 * 1024;
    environment.transport = DownloadNetworkTransport.cellular;
    await expectLater(
      store.download(onProgress: (_, _) {}),
      errors[MobiInferDownloadError.wifiOnly]!,
    );
    expect(adapter.requests, isEmpty);
  });

  test('rejects links masquerading as private model directories', () async {
    final victim = await Directory('${root.path}/victim').create();
    await Link('${root.path}/mobiinfer').create(victim.path);
    await expectLater(
      store.download(onProgress: (_, _) {}),
      errors[MobiInferDownloadError.storage]!,
    );
    expect(await victim.list().isEmpty, isTrue);
  });
  test('resumes between the last write and checksum verification', () async {
    final part = File(
      '${root.path}/mobiinfer/.${MobiInferModelStore.modelId}.partial/$_model.part',
    );
    await part.parent.create(recursive: true);
    await part.writeAsBytes(_data[_model]!);
    await store.download(onProgress: (_, _) {});
    expect(adapter.requests.single.path, endsWith(_layer));
    expect(await store.installedDirectory(), isNotNull);
  });

  test(
    'rejects unexpected sidecar files before native model discovery',
    () async {
      final sidecar = File(
        '${root.path}/mobiinfer/.${MobiInferModelStore.modelId}.partial/runtime.json',
      );
      await sidecar.parent.create(recursive: true);
      await sidecar.writeAsString('{}');
      await expectLater(
        store.download(onProgress: (_, _) {}),
        errors[MobiInferDownloadError.checksum]!,
      );
      expect(await store.installedDirectory(), isNull);
      expect(await store.hasPartialDownload(), isTrue);
    },
  );

  test(
    'allows only one transfer and cannot discard an active transfer',
    () async {
      final first = store.download(onProgress: (_, _) {});
      await expectLater(
        store.download(onProgress: (_, _) {}),
        errors[MobiInferDownloadError.busy]!,
      );
      await expectLater(
        store.discardPartial(),
        errors[MobiInferDownloadError.busy]!,
      );
      await first;
      expect(await store.installedDirectory(), isNotNull);
    },
  );
  test('runtime diagnostics do not hide a loaded package on refresh', () async {
    await store.download(onProgress: (_, _) {});
    final folder = (await store.installedDirectory())!;
    await File('${folder.path}/models/runtime.log').writeAsString('ready');
    await File('${folder.path}/models/benchmark.jsonl').writeAsString('{}');
    expect((await store.installedDirectory())!.path, folder.path);
    await File('${folder.path}/models/runtime.json').writeAsString('{}');
    expect(await store.installedDirectory(), isNull);
  });
}
