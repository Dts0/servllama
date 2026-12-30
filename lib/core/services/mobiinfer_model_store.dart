import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:servllama/core/errors/model_operation_exception.dart';
import 'package:servllama/core/models/mobiinfer_hq2.dart';
import 'package:servllama/core/storage/download_prefs_keys.dart';
import 'package:servllama/core/storage/kv_storage.dart';
import 'package:servllama/features/downloads/models/download_task.dart';
import 'package:servllama/features/downloads/services/download_environment_service.dart';
import 'package:servllama/features/downloads/services/model_download_service.dart';

enum MobiInferDownloadError {
  cancelled,
  insufficientSpace,
  checksum,
  network,
  storage,
  busy,
  wifiOnly,
}

class MobiInferDownloadException implements Exception {
  const MobiInferDownloadException(this.code);
  final MobiInferDownloadError code;
}

/// One engine-owned, checksum-pinned package. The app's DownloadProvider
/// schedules transfers. Only a fully verified directory is visible to the engine.
class MobiInferModelStore {
  MobiInferModelStore._()
    : _root = getApplicationSupportDirectory,
      _files = MobiInferHq2.files,
      _downloader = ModelDownloadService(),
      _environment = const DownloadEnvironmentService();

  @visibleForTesting
  MobiInferModelStore.forTesting({
    required Directory root,
    required Map<String, ({int bytes, String sha256})> files,
    required ModelDownloadService downloader,
    required DownloadEnvironmentService environment,
  }) : _root = (() async => root),
       _files = files,
       _downloader = downloader,
       _environment = environment;

  static final instance = MobiInferModelStore._();
  static const modelId = 'qwen4-35b-a3b-iq2-nl-g16';
  static const displayName = 'Qwen4-35B-A3B HQ2';
  static const repoId = MobiInferHq2.repo;
  static const revision = MobiInferHq2.revision;
  static const totalBytes = MobiInferHq2.totalBytes;
  static const _reserve = 512 * 1024 * 1024;
  static const _error = MobiInferDownloadException.new;
  final Future<Directory> Function() _root;
  final Map<String, ({int bytes, String sha256})> _files;
  final ModelDownloadService _downloader;
  final DownloadEnvironmentService _environment;

  CancelToken? _token;
  bool _modifying = false;
  bool get isDownloading => _token != null;

  void cancel() => _token?.cancel(MobiInferDownloadError.cancelled);

  Future<Directory> _base() async {
    final dir = Directory(p.join((await _root()).path, 'mobiinfer'));
    await _rejectLink(dir);
    return dir;
  }

  Future<void> _rejectLink(FileSystemEntity entry) async {
    if (await FileSystemEntity.isLink(entry.path)) {
      throw _error(MobiInferDownloadError.storage);
    }
  }

  Future<Directory> _directory({bool partial = false}) async {
    final dir = Directory(
      p.join((await _base()).path, partial ? '.$modelId.partial' : modelId),
    );
    await _rejectLink(dir);
    return dir;
  }

  Future<Directory?> installedDirectory() async {
    if (!Platform.isAndroid && identical(this, instance)) return null;
    final dir = await _directory();
    return await _hasExactLayout(dir) ? dir : null;
  }

  // MobiInfer discovers optional drafts and runtime.json inside a model folder.
  // Do not let unverified extra files or links influence native configuration.
  Future<bool> _hasExactLayout(Directory dir) async {
    if (!await dir.exists()) return false;
    var count = 0;
    await for (final item in dir.list(recursive: true, followLinks: false)) {
      final key = p.relative(item.path, from: dir.path);
      if (item is Directory &&
          (key == 'models' || key == 'experts-htp-tiled')) {
        continue;
      }
      // The pinned runtime writes diagnostics beside the main GGUF.
      if (item is File &&
          (key == 'models/runtime.log' || key == 'models/benchmark.jsonl')) {
        continue;
      }
      final expected = _files[key];
      if (item is! File ||
          expected == null ||
          await item.length() != expected.bytes) {
        return false;
      }
      count++;
    }
    return count == _files.length;
  }

  Future<bool> hasPartialDownload() async =>
      (await _directory(partial: true)).exists();

  Future<void> discardPartial() async {
    await _modify(() async {
      final dir = await _directory(partial: true);
      if (await dir.exists()) await dir.delete(recursive: true);
    });
  }

  Future<File> _alias() async {
    final alias = File(p.join((await _base()).path, '.$modelId.name'));
    await _rejectLink(alias);
    return alias;
  }

  Future<String> currentName() async {
    final alias = await _alias();
    if (!await alias.exists()) return displayName;
    final name = (await alias.readAsString()).trim();
    return name.isEmpty ? displayName : name;
  }

  Future<void> _modify(Future<void> Function() operation) async {
    if (_modifying || isDownloading) throw _error(MobiInferDownloadError.busy);
    _modifying = true;
    try {
      await operation();
    } finally {
      _modifying = false;
    }
  }

  // Library records are untrusted input. Resolve all paths from our private
  // store and refuse stale identities instead of deleting a user-supplied path.
  Future<Directory> _owned(String runtimeId, String path) async {
    final dir = await _directory();
    if (runtimeId != modelId || path != dir.path || !await dir.exists()) {
      throw const ModelOperationException(
        ModelOperationErrorCode.modelNotFoundOrDeleted,
      );
    }
    return dir;
  }

  Future<void> delete(String runtimeId, String path) => _modify(() async {
    final dir = await _owned(runtimeId, path);
    final alias = await _alias();
    if (await alias.exists()) await alias.delete();
    await dir.delete(recursive: true);
  });

  Future<void> rename(String runtimeId, String path, String name) =>
      _modify(() async {
        await _owned(runtimeId, path);
        await (await _alias()).writeAsString(name, flush: true);
      });

  Future<void> _networkCheck(CancelToken token) async {
    final wifiOnly =
        await KvStorage.instance.getBool(DownloadPrefsKeys.wifiOnly) ?? true;
    if (!wifiOnly || token.isCancelled) return;
    final transport = await _environment.networkTransport();
    if (!token.isCancelled &&
        !_environment.allowsDownload(wifiOnly: true, transport: transport)) {
      token.cancel(
        transport == DownloadNetworkTransport.none
            ? MobiInferDownloadError.network
            : MobiInferDownloadError.wifiOnly,
      );
    }
  }

  void _checkCancelled(CancelToken token) {
    if (token.isCancelled) {
      throw _error(token.cancelError!.error as MobiInferDownloadError);
    }
  }

  Future<void> download({
    required void Function(int received, int total) onProgress,
    String name = displayName,
  }) async {
    if (_modifying || isDownloading) throw _error(MobiInferDownloadError.busy);
    final token = _token = CancelToken();
    Timer? timer;
    try {
      final total = _files.values.fold<int>(0, (sum, f) => sum + f.bytes);
      if (await installedDirectory() != null) {
        onProgress(total, total);
        return;
      }
      final target = await _directory();
      final staging = await _directory(partial: true);
      if (await target.exists() && !await staging.exists()) {
        await target.rename(staging.path);
      }
      final downloaded = <String, int>{};
      for (final entry in _files.entries) {
        final dest = File(p.join(staging.path, entry.key));
        final part = File('${dest.path}${ModelDownloadService.partSuffix}');
        await _rejectLink(dest.parent);
        await _rejectLink(dest);
        await _rejectLink(part);
        final bytes = entry.value.bytes;
        if (await dest.exists() && await dest.length() == bytes) {
          downloaded[entry.key] = bytes;
        } else if (await part.exists()) {
          final length = await part.length();
          if (length <= bytes) downloaded[entry.key] = length;
          // A process may exit between the final write and the verification.
          // Move only inside staging. downloadFile hashes the candidate again
          // before accepting it and avoids a Range request beyond EOF.
          if (length == bytes) await part.rename(dest.path);
        }
      }
      var received = downloaded.values.fold<int>(0, (sum, n) => sum + n);
      final available = await _environment.availableStorageBytes();
      if (available != null && available < total - received + _reserve) {
        throw _error(MobiInferDownloadError.insufficientSpace);
      }
      onProgress(received, total);
      await _networkCheck(token);
      _checkCancelled(token);
      // Re-check the global Wi-Fi policy even during the 13 GB GGUF transfer.
      timer = Timer.periodic(const Duration(seconds: 3), (_) {
        unawaited(
          _networkCheck(token).catchError((Object _) {
            token.cancel(MobiInferDownloadError.network);
          }),
        );
      });
      for (final entry in _files.entries) {
        _checkCancelled(token);
        final file = DownloadFileRecord(
          remotePath: entry.key,
          fileName: entry.key,
          totalBytes: entry.value.bytes,
          sha256: entry.value.sha256,
        );
        final previous = received - (downloaded[entry.key] ?? 0);
        try {
          final result = await _downloader.downloadFile(
            url:
                'https://www.modelscope.cn/models/$repoId/resolve/$revision/${entry.key}',
            file: file,
            targetDirectory: staging,
            cancelToken: token,
            onProgress: (f, _) {
              if (f.receivedBytes > entry.value.bytes) {
                token.cancel(MobiInferDownloadError.checksum);
              } else {
                onProgress(previous + f.receivedBytes, total);
              }
            },
          );
          if (await result.length() != entry.value.bytes) {
            throw _error(MobiInferDownloadError.checksum);
          }
        } on DownloadException catch (error) {
          if (error.restartRequired) {
            await _downloader.discardPartial(
              file: file,
              targetDirectory: staging,
            );
          }
          _checkCancelled(token);
          throw _error(switch (error.kind) {
            DownloadErrorKind.integrity => MobiInferDownloadError.checksum,
            DownloadErrorKind.diskFull =>
              MobiInferDownloadError.insufficientSpace,
            DownloadErrorKind.cancelled => MobiInferDownloadError.cancelled,
            _ => MobiInferDownloadError.network,
          });
        }
        received = previous + entry.value.bytes;
        onProgress(received, total);
      }
      _checkCancelled(token);
      if (!await _hasExactLayout(staging)) {
        throw _error(MobiInferDownloadError.checksum);
      }
      await (await _alias()).writeAsString(name, flush: true);
      _checkCancelled(token);
      await staging.rename(target.path);
    } on FileSystemException catch (e) {
      throw _error(
        e.osError?.errorCode == 28
            ? MobiInferDownloadError.insufficientSpace
            : MobiInferDownloadError.storage,
      );
    } finally {
      timer?.cancel();
      _token = null;
    }
  }
}
