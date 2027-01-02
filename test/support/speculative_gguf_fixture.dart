import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Minimal GGUF v3 directory fixture for metadata preflight; dummy tensor
/// payloads exercise format checking only, never inference.
File specGgufFixture(
  Directory directory,
  String name, {
  required String arch,
  int width = 2048,
  int layers = 40,
  int? nextn,
  int? block,
  List<int>? targetLayers,
  bool selector = false,
  bool markov = false,
  bool rnn = false,
  bool? anchor,
  bool mtpTensor = false,
  List<String> tokens = const ['a', 'b', '中'],
  int? splitCount,
}) {
  final b = BytesBuilder();
  void u32(int n) =>
      b.add((ByteData(4)..setUint32(0, n, Endian.little)).buffer.asUint8List());
  void u64(int n) =>
      b.add((ByteData(8)..setUint64(0, n, Endian.little)).buffer.asUint8List());
  void str(String s) {
    final bytes = utf8.encode(s);
    u64(bytes.length);
    b.add(bytes);
  }

  final kv = <String, Object>{
    'general.architecture': arch,
    '$arch.embedding_length': width,
    '$arch.block_count': layers,
    'tokenizer.ggml.model': 'gpt2',
    'tokenizer.ggml.pre': 'qwen4',
    'tokenizer.ggml.tokens': tokens,
    if (nextn != null) '$arch.nextn_predict_layers': nextn,
    if (block != null) '$arch.block_size': block,
    if (targetLayers != null) '$arch.target_layers': targetLayers,
    if (selector) ...{'$arch.selector_rank': 256, '$arch.selector_top_k': 32},
    if (rnn) '$arch.has_markov_context': true,
    if (anchor != null) '$arch.sample_from_anchor': anchor,
    if (splitCount != null) 'split.count': splitCount,
  };
  final names = [
    'token_embd.weight',
    if (mtpTensor) 'blk.${layers - 1}.nextn.eh_proj.weight',
    if (selector) ...[
      'selector_hidden.weight',
      'selector_predecessor.weight',
      'selector_successor.weight',
    ],
    if (markov) ...['markov_w1.weight', 'markov_w2.weight'],
    if (rnn) 'markov_ctx_norm.weight',
  ];
  b.add(ascii.encode('GGUF'));
  u32(3);
  u64(names.length);
  u64(kv.length);
  for (final e in kv.entries) {
    str(e.key);
    switch (e.value) {
      case final String v:
        u32(8);
        str(v);
      case final int v:
        u32(4);
        u32(v);
      case final bool v:
        u32(7);
        b.addByte(v ? 1 : 0);
      case final List<String> v:
        u32(9);
        u32(8);
        u64(v.length);
        for (final t in v) {
          str(t);
        }
      case final List<int> v:
        u32(9);
        u32(4);
        u64(v.length);
        for (final t in v) {
          u32(t);
        }
      default:
        throw StateError('invalid fixture');
    }
  }
  for (var i = 0; i < names.length; i++) {
    str(names[i]);
    u32(1);
    u64(8);
    u32(0);
    u64(i * 32);
  }
  b.add(Uint8List((32 - b.length % 32) % 32 + 32 * names.length));
  return File('${directory.path}/$name')..writeAsBytesSync(b.toBytes());
}
