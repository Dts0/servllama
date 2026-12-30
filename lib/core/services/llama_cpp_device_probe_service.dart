import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:servllama/core/logging/app_logger.dart';
import 'package:servllama/core/models/llama_cpp_backend.dart';
import 'package:servllama/core/services/llama_server_environment.dart';
import 'package:servllama/core/services/llama_server_native_client.dart';
import 'package:servllama/core/services/native_library_dir_service.dart';

class LlamaCppDeviceProbeService {
  LlamaCppDeviceProbeService({
    LlamaServerNativeClient? nativeClient,
    AppLogger? logger,
    Future<String> Function()? runner,
    Future<String> Function()? readManifest,
    Future<String> Function(Map<String, String>)? cliRunner,
    LlamaCppDeviceProbeResult Function()? resultOverride,
  }) : _logger = logger ?? AppLogger.instance,
       _runner = runner,
       _readManifest = readManifest,
       _cliRunner = cliRunner ?? _runCli,
       _nativeClient = nativeClient ?? LlamaServerNativeClient.instance,
       _resultOverride = resultOverride;

  static const Duration _timeout = Duration(seconds: 20);

  final AppLogger _logger;
  final Future<String> Function()? _runner;
  final Future<String> Function()? _readManifest;
  final Future<String> Function(Map<String, String>) _cliRunner;
  final LlamaServerNativeClient _nativeClient;
  Map<String, String>? _cachedEnvironment;
  final LlamaCppDeviceProbeResult Function()? _resultOverride;

  LlamaCppDeviceProbeResult? _cached;

  LlamaCppDeviceProbeResult? get cached => _cached;

  // JNI lists accelerators. In the combined build the CPU flags are
  // separately attested so CPU startup never needs a vendor driver probe.
  Future<({bool useJni, Set<String> cpuCapabilities})> _runtime() async {
    if (_readManifest == null && (_runner != null || _resultOverride != null)) {
      return (useJni: true, cpuCapabilities: const <String>{});
    }
    final manifest =
        jsonDecode(
              await (_readManifest?.call() ??
                  rootBundle.loadString(
                    'assets/bin/llama_server_manifest.json',
                  )),
            )
            as Map<String, dynamic>;
    if (manifest['distribution'] == 'source-snapdragon') {
      final flags = manifest['cpuCapabilities'];
      return (
        useJni: true,
        cpuCapabilities: flags is List
            ? Set<String>.unmodifiable(flags.whereType<String>())
            : const <String>{},
      );
    }
    // The original JNI build carries just a version. CPU-only and
    // prebuilt distributions use the executable's --list-devices output.
    return (
      useJni: manifest.length == 1 && manifest['version'] is String,
      cpuCapabilities: const <String>{},
    );
  }

  static Future<String> _runCli(Map<String, String> environment) async {
    final lib = await NativeLibraryDirService().getNativeLibraryDir();
    final process = await Process.start(
      '$lib/libllama-server.so',
      const ['--list-devices'],
      environment: llamaServerLibraryEnvironment(lib, overrides: environment),
    );
    final output = Future.wait([
      process.stdout.transform(utf8.decoder).join(),
      process.stderr.transform(utf8.decoder).join(),
    ]);
    try {
      final (code, streams) = await (
        process.exitCode,
        output,
      ).wait.timeout(_timeout);
      if (code != 0) throw StateError('Device probe failed ($code)');
      return streams.join('\n');
    } catch (_) {
      process.kill(ProcessSignal.sigkill);
      rethrow;
    }
  }

  Future<LlamaCppDeviceProbeResult> probeCpu({
    Map<String, String> environment = const {},
  }) => _probe(environment: environment, force: false, cpuOnly: true);

  Future<LlamaCppDeviceProbeResult> probe({
    bool force = false,
    Map<String, String> environment = const {},
  }) => _probe(environment: environment, force: force, cpuOnly: false);

  Future<LlamaCppDeviceProbeResult> _probe({
    required Map<String, String> environment,
    required bool force,
    required bool cpuOnly,
  }) async {
    final override = _resultOverride;
    if (override != null) return _cached = override();
    var useJni = true;
    Set<String> cpuCapabilities = const {};
    LlamaCppDeviceProbeResult result;
    try {
      final runtime = await _runtime();
      useJni = runtime.useJni;
      cpuCapabilities = runtime.cpuCapabilities;
      if (cpuOnly && useJni) {
        return LlamaCppDeviceProbeResult(cpuCapabilities: cpuCapabilities);
      }
      final cached = _cached;
      if (!force &&
          cached != null &&
          mapEquals(environment, _cachedEnvironment)) {
        return cached;
      }
      final output = useJni
          ? await (_runner?.call() ??
                    _nativeClient.probe(environment: environment))
                .timeout(_timeout)
          : await _cliRunner(environment);
      result = parseLlamaCppListDevices(
        output,
        useNativeRuntime: useJni,
        cpuCapabilities: cpuCapabilities,
      );
      _logger.debug(
        useJni
            ? 'llama.cpp JNI device probe:\n$output'
            : 'llama-server CLI probe: partialPreload=${result.supportsPartialPreload}, hotExperts=${result.supportsHotExperts}',
        channel: LogChannel.engine,
        inMemory: true,
      );
    } catch (error) {
      _logger.event(
        useJni ? 'llama.jni.probe_failed' : 'llama.cli.probe_failed',
        channel: LogChannel.engine,
        level: LogLevel.warning,
        fields: AppLogger.errorFields(error),
      );
      result = LlamaCppDeviceProbeResult(
        useNativeRuntime: useJni,
        cpuCapabilities: cpuCapabilities,
        error: error is PlatformException
            ? error.code
            : error.runtimeType.toString(),
      );
    }
    _cachedEnvironment = Map<String, String>.of(environment);
    return _cached = result;
  }
}
