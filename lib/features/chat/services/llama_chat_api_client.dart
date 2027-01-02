import 'package:servllama/features/chat/models/generation_metrics.dart';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:servllama/core/services/server_launch_settings_loader.dart';
import 'package:servllama/features/chat/models/chat_message_record.dart';
import 'package:servllama/features/chat/models/stream_chunk.dart';
import 'package:servllama/features/chat/services/stream_chunk_emitter.dart';
import 'package:servllama/features/chat/services/image_attachment_service.dart';

/// Runs on a background isolate via [compute]. Returns null when the file
/// no longer exists (deleted attachments are skipped silently).
Future<String?> _encodeImageDataUrl(String filePath) async {
  final file = File(filePath);
  if (!await file.exists()) {
    return null;
  }
  final bytes = await file.readAsBytes();
  final mimeType = ImageAttachmentService.mimeTypeForPath(filePath);
  return 'data:$mimeType;base64,${base64Encode(bytes)}';
}

class LlamaChatApiException implements Exception {
  const LlamaChatApiException(this.message);

  final String message;

  @override
  String toString() => message;
}

class LlamaChatApiClient {
  static const Duration defaultChatReceiveTimeout = Duration(minutes: 2);

  LlamaChatApiClient({
    Dio? dio,
    ServerLaunchSettingsLoader? settingsLoader,
    Duration? chatReceiveTimeout,
  }) : _dio =
           dio ??
           Dio(
             BaseOptions(
               connectTimeout: const Duration(seconds: 10),
               receiveTimeout: chatReceiveTimeout ?? defaultChatReceiveTimeout,
               sendTimeout: const Duration(seconds: 30),
               validateStatus: (_) => true,
             ),
           ),
       _settingsLoader = settingsLoader ?? ServerLaunchSettingsLoader();

  final Dio _dio;
  final ServerLaunchSettingsLoader _settingsLoader;

  String _baseUrl = 'http://127.0.0.1:8080';

  @visibleForTesting
  Dio get dio => _dio;

  void updateBaseUrl(String baseUrl) {
    _baseUrl = baseUrl;
  }

  void updateReceiveTimeout(Duration timeout) {
    _dio.options.receiveTimeout = timeout;
  }

  Stream<StreamChunk> streamChatCompletion({
    required String modelId,
    required List<ChatMessageRecord> messages,
    required CancelToken cancelToken,
  }) async* {
    final watch = Stopwatch()..start();
    int? firstOutputUs;
    Response<ResponseBody> response;
    try {
      response = await _dio.post<ResponseBody>(
        '$_baseUrl/v1/chat/completions',
        data: <String, dynamic>{
          'model': modelId,
          'stream': true,
          'stream_options': {'include_usage': true},
          'messages': await _serializeMessages(messages),
        },
        cancelToken: cancelToken,
        options: Options(
          responseType: ResponseType.stream,
          headers: await _headers(),
        ),
      );
    } on DioException catch (error) {
      if (CancelToken.isCancel(error)) {
        return;
      }
      throw _exceptionFromDio(error);
    }

    final body = response.data;
    if (response.statusCode != 200 || body == null) {
      throw await _exceptionFromResponse(
        statusCode: response.statusCode,
        body: body == null ? null : await _readResponseBody(body),
      );
    }

    if (response.headers
            .value('content-type')
            ?.toLowerCase()
            .contains('application/json') ??
        false) {
      final decoded = jsonDecode(await _readResponseBody(body));
      if (cancelToken.isCancelled) return;
      if (decoded is! Map<String, dynamic>) {
        throw const LlamaChatApiException('Invalid completion response');
      }
      final error = _messageFromBody(decoded);
      if (decoded['error'] != null) {
        throw LlamaChatApiException(error ?? 'Request failed');
      }
      final parsed = _parseSseLine('data: ${jsonEncode(decoded)}');
      if (parsed == null || cancelToken.isCancelled) return;
      final emitter = StreamChunkEmitter();
      for (final chunk in [
        ...emitter.reasoning(parsed.reasoning),
        ...emitter.text(parsed.content),
        ...emitter.close(),
      ]) {
        yield chunk;
      }
      if (!cancelToken.isCancelled) {
        yield Finish(
          stopReason: parsed.stopReason ?? 'stop',
          generationMetrics: parsed.unsuccessfulFinish ? null : parsed.metrics,
        );
      }
      return;
    }

    GenerationMetrics? metrics;
    var unsuccessfulFinish = false;
    GenerationMetrics? completedMetrics() {
      final first = firstOutputUs;
      return unsuccessfulFinish
          ? null
          : metrics?.withEstimates(
              firstTokenMilliseconds: first == null ? null : first / 1000,
              outputMilliseconds: first == null
                  ? null
                  : (watch.elapsedMicroseconds - first) / 1000,
            );
    }

    // A stateful decoder is required: multi-byte UTF-8 sequences can be
    // split across network chunks. LineSplitter also emits a trailing line
    // that lacks a final newline when the stream closes.
    final lines = body.stream
        .cast<List<int>>()
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter());
    final emitter = StreamChunkEmitter();
    String? stopReason;
    try {
      await for (final line in lines) {
        final parsed = _parseSseLine(line);
        if (parsed == null) {
          continue;
        }
        if (cancelToken.isCancelled) return;
        if (parsed.isDone) {
          for (final chunk in emitter.close()) {
            yield chunk;
          }
          yield Finish(
            stopReason: stopReason ?? 'stop',
            generationMetrics: completedMetrics(),
          );
          return;
        }
        final usage = parsed.metrics;
        if (parsed.hasTimings) {
          metrics = (usage ?? const GenerationMetrics()).withUsage(
            inputTokens: usage?.inputTokens ?? metrics?.inputTokens,
            outputTokens: usage?.outputTokens ?? metrics?.outputTokens,
            cachedInputTokens:
                usage?.cachedInputTokens ?? metrics?.cachedInputTokens,
          );
        }
        if (usage != null) {
          metrics = (metrics ?? const GenerationMetrics()).withUsage(
            inputTokens: usage.inputTokens,
            outputTokens: usage.outputTokens,
            cachedInputTokens: usage.cachedInputTokens,
          );
        }
        if (parsed.unsuccessfulFinish) unsuccessfulFinish = true;
        if (parsed.content.isNotEmpty || parsed.reasoning.isNotEmpty) {
          firstOutputUs ??= watch.elapsedMicroseconds;
        }
        for (final chunk in emitter.reasoning(parsed.reasoning)) {
          yield chunk;
        }
        for (final chunk in emitter.text(parsed.content)) {
          yield chunk;
        }
        if (usage != null &&
            (metrics?.inputTokens != null || metrics?.outputTokens != null)) {
          yield Usage(
            inputTokens: metrics?.inputTokens,
            outputTokens: metrics?.outputTokens,
          );
        }
        stopReason = parsed.stopReason ?? stopReason;
      }
      if (!cancelToken.isCancelled) {
        if (stopReason == null) {
          throw StateError('Local stream interrupted before completion');
        }
        for (final chunk in emitter.close()) {
          yield chunk;
        }
        yield Finish(
          stopReason: stopReason,
          generationMetrics: completedMetrics(),
        );
      }
    } on DioException catch (error) {
      if (CancelToken.isCancel(error)) {
        return;
      }
      throw _exceptionFromDio(error);
    }
  }

  _ParsedSseLine? _parseSseLine(String rawLine) {
    final line = rawLine.trim();
    if (!line.startsWith('data:')) {
      return null;
    }

    final payload = line.substring(5).trim();
    if (payload.isEmpty) {
      return null;
    }
    if (payload == '[DONE]') {
      return const _ParsedSseLine(isDone: true);
    }

    final Object? decoded;
    try {
      decoded = jsonDecode(payload);
    } on FormatException {
      // Tolerate malformed lines (server error text, truncated tail on a
      // dropped connection) instead of aborting the whole generation.
      return null;
    }
    if (decoded is! Map<String, dynamic>) {
      return null;
    }

    if (decoded['error'] != null) {
      throw LlamaChatApiException(
        _messageFromBody(decoded) ?? 'Request failed',
      );
    }
    final hasTimings = decoded.containsKey('timings');
    final metrics = GenerationMetrics.fromResponse(
      timings: decoded['timings'],
      usage: decoded['usage'],
    );
    final choices = decoded['choices'];
    if (choices is! List || choices.isEmpty) {
      return metrics != null
          ? _ParsedSseLine(metrics: metrics, hasTimings: hasTimings)
          : null;
    }

    final choice = choices.first;
    if (choice is! Map) {
      return null;
    }

    final normalized = Map<String, dynamic>.from(
      choice.cast<Object?, Object?>(),
    );
    var content = '';
    var reasoningContent = '';

    final delta = normalized['delta'];
    if (delta is Map) {
      content = _coerceContent(delta['content']);
      reasoningContent = _coerceContent(delta['reasoning_content']);
    }

    if (content.isEmpty) {
      content = _coerceContent(normalized['text']);
    }

    final message = normalized['message'];
    if (message is Map) {
      if (content.isEmpty) {
        content = _coerceContent(message['content']);
      }
      if (reasoningContent.isEmpty) {
        reasoningContent = _coerceContent(message['reasoning_content']);
      }
    }

    final stopReason = normalized['finish_reason'] as String?;
    if (content.isEmpty &&
        reasoningContent.isEmpty &&
        stopReason == null &&
        metrics == null) {
      return null;
    }

    return _ParsedSseLine(
      content: content,
      reasoning: reasoningContent,
      stopReason: stopReason,
      metrics: metrics,
      hasTimings: hasTimings,
    );
  }

  String _coerceContent(Object? value) {
    if (value is String) {
      return value;
    }
    if (value is List) {
      final buffer = StringBuffer();
      for (final item in value) {
        if (item is String) {
          buffer.write(item);
        } else if (item is Map && item['text'] is String) {
          buffer.write(item['text'] as String);
        }
      }
      return buffer.toString();
    }
    return '';
  }

  Future<Map<String, String>> _headers() async {
    final headers = <String, String>{'Content-Type': 'application/json'};
    final settings = await _settingsLoader.load();
    if (settings.apiKey.isNotEmpty) {
      headers['Authorization'] = 'Bearer ${settings.apiKey}';
    }
    return headers;
  }

  Future<List<Map<String, dynamic>>> _serializeMessages(
    List<ChatMessageRecord> messages,
  ) async {
    final serialized = <Map<String, dynamic>>[];
    for (final message in messages) {
      final content = await _buildMessageContent(message);
      serialized.add({'role': message.role.name, 'content': content});
    }
    return serialized;
  }

  Future<dynamic> _buildMessageContent(ChatMessageRecord message) async {
    if (message.imageFilePaths.isEmpty) {
      return message.content;
    }

    final parts = <Map<String, dynamic>>[
      {'type': 'text', 'text': message.content},
    ];

    for (final filePath in message.imageFilePaths) {
      // Multi-MB reads and base64 encoding would jank the UI isolate —
      // every send re-serializes all images in the prompt history.
      final dataUrl = await compute(_encodeImageDataUrl, filePath);
      if (dataUrl == null) {
        continue;
      }
      parts.add({
        'type': 'image_url',
        'image_url': {'url': dataUrl},
      });
    }

    return parts;
  }

  LlamaChatApiException _exceptionFromDio(DioException error) {
    final responseData = error.response?.data;
    if (responseData is Map<String, dynamic>) {
      final message = _messageFromBody(responseData);
      if (message != null) {
        return LlamaChatApiException(message);
      }
    }
    final message = error.message?.trim();
    if (message != null && message.isNotEmpty) {
      return LlamaChatApiException(message);
    }
    return const LlamaChatApiException('请求失败，请稍后重试。');
  }

  Future<LlamaChatApiException> _exceptionFromResponse({
    required int? statusCode,
    required Object? body,
  }) async {
    if (body is String) {
      final decoded = _tryDecodeJson(body);
      final message = _messageFromBody(decoded);
      if (message != null) {
        return LlamaChatApiException(message);
      }
      if (body.trim().isNotEmpty) {
        return LlamaChatApiException(body.trim());
      }
    }
    if (body is Map<String, dynamic>) {
      final message = _messageFromBody(body);
      if (message != null) {
        return LlamaChatApiException(message);
      }
    }

    final codeText = statusCode == null ? '' : '($statusCode)';
    return LlamaChatApiException('请求失败$codeText');
  }

  Map<String, dynamic>? _tryDecodeJson(String text) {
    try {
      final decoded = jsonDecode(text);
      if (decoded is Map<String, dynamic>) {
        return decoded;
      }
    } catch (_) {}
    return null;
  }

  String? _messageFromBody(Map<String, dynamic>? body) {
    if (body == null) {
      return null;
    }
    final error = body['error'];
    if (error is Map && error['message'] is String) {
      return (error['message'] as String).trim();
    }
    if (body['message'] is String) {
      return (body['message'] as String).trim();
    }
    return null;
  }

  Future<String> _readResponseBody(ResponseBody body) async {
    final chunks = <int>[];
    await for (final chunk in body.stream) {
      chunks.addAll(chunk);
    }
    return const Utf8Decoder(allowMalformed: true).convert(chunks);
  }
}

class _ParsedSseLine {
  const _ParsedSseLine({
    this.content = '',
    this.reasoning = '',
    this.stopReason,
    this.metrics,
    this.hasTimings = false,
    this.isDone = false,
  });
  final String content, reasoning;
  final String? stopReason;
  final bool isDone, hasTimings;
  final GenerationMetrics? metrics;
  bool get unsuccessfulFinish =>
      stopReason != null && !const {'stop', 'length'}.contains(stopReason);
}
