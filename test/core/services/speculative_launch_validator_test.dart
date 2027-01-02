import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:servllama/core/models/server_launch_settings.dart';
import 'package:servllama/core/services/gguf_spec_metadata.dart';
import 'package:servllama/core/services/server_launch_args_builder.dart';
import 'package:servllama/core/services/speculative_launch_validator.dart';
import '../../support/speculative_gguf_fixture.dart';

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('spec-gguf'));
  tearDown(() => dir.deleteSync(recursive: true));
  File target({bool mtp = false}) => specGgufFixture(
    dir,
    'target.gguf',
    arch: 'qwen4exp',
    nextn: mtp ? 1 : null,
    mtpTensor: mtp,
  );
  File draft({
    bool selector = false,
    bool markov = false,
    bool rnn = false,
    bool? anchor,
    List<String> tokens = const ['a', 'b', '中'],
  }) => specGgufFixture(
    dir,
    'draft-DSpark2-name.gguf',
    arch: 'dflash',
    layers: 5,
    block: 8,
    targetLayers: [20, 24, 36],
    selector: selector,
    markov: markov,
    rnn: rnn,
    anchor: anchor,
    tokens: tokens,
  );
  ServerLaunchSettings settings(
    LlamaSpeculativeMode mode, {
    String path = '',
    int max = 3,
  }) => ServerLaunchSettings(
    llamaSpeculativeMode: mode,
    llamaDraftPath: path,
    llamaDraftMax: max,
  );
  test(
    'real v1.2.0 CLI names, Manual preserves custom args, no fictitious DSpark2',
    () {
      for (final (mode, name) in [
        (LlamaSpeculativeMode.mtp, 'draft-mtp'),
        (LlamaSpeculativeMode.dflash2, 'draft-dflash2'),
        (LlamaSpeculativeMode.dspark, 'draft-dspark'),
        (LlamaSpeculativeMode.draftSimple, 'draft-simple'),
        (LlamaSpeculativeMode.dflash, 'draft-dflash'),
        (LlamaSpeculativeMode.ngramMod, 'ngram-mod'),
        (LlamaSpeculativeMode.disabled, 'none'),
      ]) {
        final s = settings(
          mode,
          path: mode.usesDraft ? '/storage/My paired draft.gguf' : '',
        );
        final args = const ServerLaunchArgsBuilder().build(
          s,
          modelPath: '/main.gguf',
          modelAlias: 'm',
        );
        expect(args[args.indexOf('--spec-type') + 1], name);
        expect(args.contains('--spec-draft-model'), mode.usesDraft);
        if (mode.usesDraft) {
          expect(
            args[args.indexOf('--spec-draft-model') + 1],
            '/storage/My paired draft.gguf',
          );
        }
      }
      const manual = ServerLaunchSettings(
        customArgs: '--spec-type draft-mtp --spec-draft-n-max 2',
      );
      expect(SpeculativeLaunchValidator.llamaArguments(manual), isEmpty);
      final args = const ServerLaunchArgsBuilder().build(
        manual,
        modelPath: '/main.gguf',
        modelAlias: 'm',
      );
      expect(args.where((v) => v == '--spec-type'), hasLength(1));
    },
  );
  test('structured mode cannot be overridden by aliases or environment', () {
    for (final s in [
      const ServerLaunchSettings(
        llamaSpeculativeMode: LlamaSpeculativeMode.mtp,
        customArgs: '--spec_type none',
      ),
      const ServerLaunchSettings(
        llamaSpeculativeMode: LlamaSpeculativeMode.mtp,
        customArgs: '-md x.gguf',
      ),
      const ServerLaunchSettings(
        llamaSpeculativeMode: LlamaSpeculativeMode.disabled,
        customEnvironment: 'LLAMA_ARG_SPEC_TYPE=draft-mtp',
      ),
      const ServerLaunchSettings(
        llamaSpeculativeMode: LlamaSpeculativeMode.mtp,
        customArgs: '--no-slots',
      ),
      const ServerLaunchSettings(
        llamaSpeculativeMode: LlamaSpeculativeMode.mtp,
        embeddingMode: true,
      ),
    ]) {
      expect(
        () => SpeculativeLaunchValidator.llamaArguments(s),
        throwsA(isA<SpeculativeSettingsException>()),
      );
    }
  });
  test(
    'self and sidecar MTP require real NextN metadata and tensors',
    () async {
      final without = target();
      await expectLater(
        SpeculativeLaunchValidator.validateLlama(
          settings(LlamaSpeculativeMode.mtp),
          without.path,
        ),
        throwsA(isA<SpeculativeSettingsException>()),
      );
      final withMtp = target(mtp: true);
      await SpeculativeLaunchValidator.validateLlama(
        settings(LlamaSpeculativeMode.mtp),
        withMtp.path,
      );
      final head = specGgufFixture(
        dir,
        'mtp.gguf',
        arch: 'qwen4exp',
        nextn: 1,
        mtpTensor: true,
      );
      await SpeculativeLaunchValidator.validateLlama(
        settings(LlamaSpeculativeMode.mtp, path: head.path),
        withMtp.path,
      );
      await expectLater(
        SpeculativeLaunchValidator.validateLlama(
          settings(LlamaSpeculativeMode.mtp, path: withMtp.path),
          withMtp.path,
        ),
        throwsA(isA<SpeculativeSettingsException>()),
      );
    },
  );
  test(
    'DFlash2 and DSpark require the actual selector / Markov head, not a filename',
    () async {
      final main = target();
      final d = draft(selector: true);
      final metadata = GgufSpecMetadata.read(d.path);
      expect(metadata.hasSelector, isTrue);
      expect(metadata.hasMarkovHead, isFalse);
      await SpeculativeLaunchValidator.validateLlama(
        settings(LlamaSpeculativeMode.dflash2, path: d.path),
        main.path,
      );
      await expectLater(
        SpeculativeLaunchValidator.validateLlama(
          settings(LlamaSpeculativeMode.dspark, path: d.path),
          main.path,
        ),
        throwsA(isA<SpeculativeSettingsException>()),
      );
      await expectLater(
        SpeculativeLaunchValidator.validateLlama(
          settings(LlamaSpeculativeMode.dflash2, path: d.path, max: 8),
          main.path,
        ),
        throwsA(isA<SpeculativeSettingsException>()),
      );
      final m = draft(markov: true);
      await SpeculativeLaunchValidator.validateLlama(
        settings(LlamaSpeculativeMode.dspark, path: m.path),
        main.path,
      );
      await SpeculativeLaunchValidator.validateLlama(
        settings(LlamaSpeculativeMode.dspark, path: m.path, max: 8),
        main.path,
      );
      final noAnchor = draft(markov: true, anchor: false);
      await expectLater(
        SpeculativeLaunchValidator.validateLlama(
          settings(LlamaSpeculativeMode.dspark, path: noAnchor.path, max: 8),
          main.path,
        ),
        throwsA(isA<SpeculativeSettingsException>()),
      );
      final wrong = draft(markov: true, tokens: ['b', 'a', '中']);
      await expectLater(
        SpeculativeLaunchValidator.validateLlama(
          settings(LlamaSpeculativeMode.dspark, path: wrong.path),
          main.path,
        ),
        throwsA(isA<SpeculativeSettingsException>()),
      );
    },
  );
  test(
    'MobiInfer only accepts external Qwen4-compatible draft variants',
    () async {
      final main = target();
      final m = draft(markov: true);
      ServerLaunchSettings opts(MobiInferSpeculativeMode mode, String path) =>
          ServerLaunchSettings(
            mobiInferSpeculativeMode: mode,
            mobiInferDraftPath: path,
            mobiInferDraftMax: 4,
          );
      await SpeculativeLaunchValidator.validateMobi(
        opts(MobiInferSpeculativeMode.dspark, m.path),
        main.path,
      );
      await expectLater(
        SpeculativeLaunchValidator.validateMobi(
          opts(MobiInferSpeculativeMode.dflash2, m.path),
          main.path,
        ),
        throwsA(isA<SpeculativeSettingsException>()),
      );
      final rnn = draft(markov: true, rnn: true);
      await SpeculativeLaunchValidator.validateLlama(
        settings(LlamaSpeculativeMode.dspark, path: rnn.path),
        main.path,
      );
      await expectLater(
        SpeculativeLaunchValidator.validateMobi(
          opts(MobiInferSpeculativeMode.dspark, rnn.path),
          main.path,
        ),
        throwsA(isA<SpeculativeSettingsException>()),
      );
      final anchorless = draft(markov: true, anchor: false);
      await expectLater(
        SpeculativeLaunchValidator.validateMobi(
          opts(MobiInferSpeculativeMode.dspark, anchorless.path),
          main.path,
        ),
        throwsA(isA<SpeculativeSettingsException>()),
      );
      final df = draft(selector: true);
      await SpeculativeLaunchValidator.validateMobi(
        opts(MobiInferSpeculativeMode.dflash2, df.path),
        main.path,
      );
    },
  );
  test('bad or missing GGUF and header bounds fail before loading', () async {
    final targetFile = target();
    final bad = File('${dir.path}/bad.gguf')..writeAsStringSync('BAD');
    expect(() => GgufSpecMetadata.read(bad.path), throwsFormatException);
    await expectLater(
      SpeculativeLaunchValidator.validateLlama(
        settings(LlamaSpeculativeMode.dspark, path: bad.path),
        targetFile.path,
      ),
      throwsA(isA<SpeculativeSettingsException>()),
    );
  });
}
