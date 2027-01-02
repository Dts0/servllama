import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// Header-only GGUF information used before loading mutually dependent models.
/// No tensors are mmap'd or decoded. Bounded reads also reject truncated files.
class GgufSpecMetadata {
  GgufSpecMetadata._(this.values, this.tensors, this.tokenizerDigest);
  final Map<String, Object> values;
  final Set<String> tensors;
  final String? tokenizerDigest;

  String? get architecture => values['general.architecture'] as String?;
  int? field(String name) {
    final value = values['$architecture.$name'];
    return value is int ? value : null;
  }

  int? get layers => field('block_count');
  int? get width => field('embedding_length');
  int? get mtpLayers => field('nextn_predict_layers');
  int? get blockSize => field('block_size');
  int? get splitCount => values['split.count'] as int?;
  bool get hasMtpTensor =>
      tensors.any((s) => s.endsWith('.nextn.eh_proj.weight'));
  bool get hasMarkovHead =>
      tensors.contains('markov_w1.weight') &&
      tensors.contains('markov_w2.weight');
  bool get hasSelector =>
      tensors.containsAll(const {
        'selector_hidden.weight',
        'selector_predecessor.weight',
        'selector_successor.weight',
      }) &&
      (field('selector_rank') ?? 0) > 0 &&
      (field('selector_top_k') ?? 0) > 0;
  bool get samplesFromAnchor => values['dflash.sample_from_anchor'] != false;
  bool get hasRnnMarkovContext =>
      values['dflash.has_markov_context'] == true ||
      tensors.contains('markov_ctx_norm.weight');
  bool get hasPartialMarkov =>
      tensors.contains('markov_w1.weight') ||
      tensors.contains('markov_w2.weight');
  bool get hasPartialSelector => tensors.any((s) => s.startsWith('selector_'));

  List<int>? get targetLayers {
    final value = values['$architecture.target_layers'];
    return value is List<int> ? value : null;
  }

  bool sameTokenizer(GgufSpecMetadata other) =>
      tokenizerDigest != null &&
      tokenizerDigest == other.tokenizerDigest &&
      values['tokenizer.ggml.model'] == other.values['tokenizer.ggml.model'] &&
      values['tokenizer.ggml.pre'] == other.values['tokenizer.ggml.pre'];

  static GgufSpecMetadata read(String path) {
    final file = File(path).openSync();
    try {
      final r = _HeaderReader(file);
      if (r.u32() != 0x46554747) throw const FormatException('GGUF magic');
      final version = r.u32();
      if (version != 2 && version != 3) {
        throw const FormatException('GGUF version');
      }
      final tensorCount = r.u64(), metaCount = r.u64();
      if (tensorCount < 1 ||
          tensorCount > 250000 ||
          metaCount < 1 ||
          metaCount > 32768) {
        throw const FormatException('GGUF directory count');
      }
      final values = <String, Object>{};
      String? tokenDigest;
      final seen = <String>{};
      for (var i = 0; i < metaCount; i++) {
        final key = r.string();
        if (!seen.add(key)) throw const FormatException('Duplicate GGUF key');
        final type = r.u32();
        final start = r.position;
        final retain =
            key == 'general.architecture' ||
            key == 'tokenizer.ggml.model' ||
            key == 'tokenizer.ggml.pre' ||
            key == 'split.count' ||
            const [
              '.block_count',
              '.embedding_length',
              '.nextn_predict_layers',
              '.block_size',
              '.selector_rank',
              '.selector_top_k',
              '.has_markov_context',
              '.sample_from_anchor',
              '.target_layers',
            ].any(key.endsWith);
        final value = r.value(type, retain);
        if (retain && value != null) values[key] = value;
        if (key == 'tokenizer.ggml.tokens') {
          if (type != 9) throw const FormatException('GGUF tokenizer');
          tokenDigest = r.hashRange(start, r.position);
        }
      }
      final names = <String>{};
      for (var i = 0; i < tensorCount; i++) {
        final name = r.string();
        final dimensions = r.u32();
        if (dimensions < 1 || dimensions > 4) {
          throw const FormatException('GGUF tensor shape');
        }
        r.skip(dimensions * 8 + 4 + 8);
        if (!names.add(name)) {
          throw const FormatException('Duplicate GGUF tensor');
        }
      }
      return GgufSpecMetadata._(values, names, tokenDigest);
    } finally {
      file.closeSync();
    }
  }
}

class _DigestSink implements Sink<Digest> {
  Digest? result;
  @override
  void add(Digest data) => result = data;
  @override
  void close() {}
}

class _HeaderReader {
  _HeaderReader(this.file)
    : limit = math.min(file.lengthSync(), 64 * 1024 * 1024);
  final RandomAccessFile file;
  final int limit;
  int position = 0, _offset = -1;
  Uint8List _buffer = Uint8List(0);

  void _ensure(int n) {
    if (n < 0 || position > limit - n) {
      throw const FormatException('GGUF header bound');
    }
  }

  void skip(int n) {
    _ensure(n);
    position += n;
  }

  ByteData bytes(int n) {
    _ensure(n);
    if (_offset < 0 ||
        position < _offset ||
        position + n > _offset + _buffer.length) {
      _offset = position;
      file.setPositionSync(position);
      _buffer = file.readSync(math.min(limit - position, math.max(65536, n)));
    }
    final begin = position - _offset;
    if (begin + n > _buffer.length) {
      throw const FormatException('Truncated GGUF');
    }
    position += n;
    return ByteData.sublistView(_buffer, begin, begin + n);
  }

  int u32() => bytes(4).getUint32(0, Endian.little);
  int u64() => bytes(8).getUint64(0, Endian.little);

  String string() {
    final length = u64();
    if (length < 0 || length > 4096) {
      throw const FormatException('GGUF key bound');
    }
    final data = bytes(length);
    return utf8.decode(
      data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
    );
  }

  static const _sizes = <int, int>{
    0: 1,
    1: 1,
    2: 2,
    3: 2,
    4: 4,
    5: 4,
    6: 4,
    7: 1,
    10: 8,
    11: 8,
    12: 8,
  };
  Object? value(int type, bool retain) {
    if (type == 8) {
      if (retain) return string();
      skip(u64());
      return null;
    }
    if (type == 9) {
      final element = u32(), count = u64();
      if (count < 0 || count > limit || element == 9) {
        throw const FormatException('GGUF array bound');
      }
      final size = _sizes[element];
      if (!retain && size != null) {
        skip(size * count);
        return null;
      }
      if (!retain && element == 8) {
        for (var i = 0; i < count; i++) {
          skip(u64());
        }
        return null;
      }
      if (retain &&
          count <= 4096 &&
          const [0, 1, 2, 3, 4, 5, 10, 11].contains(element)) {
        return List<int>.generate(count, (_) => value(element, true) as int);
      }
      throw const FormatException('Invalid GGUF array');
    }
    final size = _sizes[type];
    if (size == null) throw const FormatException('Unknown GGUF type');
    if (!retain) {
      skip(size);
      return null;
    }
    final b = bytes(size);
    return switch (type) {
      0 => b.getUint8(0),
      1 => b.getInt8(0),
      2 => b.getUint16(0, Endian.little),
      3 => b.getInt16(0, Endian.little),
      4 => b.getUint32(0, Endian.little),
      5 => b.getInt32(0, Endian.little),
      6 => b.getFloat32(0, Endian.little),
      7 => b.getUint8(0) != 0,
      10 => b.getUint64(0, Endian.little),
      11 => b.getInt64(0, Endian.little),
      12 => b.getFloat64(0, Endian.little),
      _ => throw const FormatException('GGUF scalar'),
    };
  }

  String hashRange(int start, int end) {
    final collector = _DigestSink();
    final sink = sha256.startChunkedConversion(collector);
    file.setPositionSync(start);
    for (var remaining = end - start; remaining > 0;) {
      final data = file.readSync(math.min(remaining, 64 * 1024));
      if (data.isEmpty) throw const FormatException('Truncated GGUF tokenizer');
      sink.add(data);
      remaining -= data.length;
    }
    sink.close();
    return collector.result!.toString();
  }
}
