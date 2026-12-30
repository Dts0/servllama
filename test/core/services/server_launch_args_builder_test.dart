import 'package:flutter_test/flutter_test.dart';
import 'package:servllama/core/models/llama_cpp_backend.dart';
import 'package:servllama/core/models/server_launch_settings.dart';
import 'package:servllama/core/services/server_launch_args_builder.dart';

void main() {
  group('ServerLaunchArgsBuilder', () {
    const builder = ServerLaunchArgsBuilder();
    const modelPath = '/app/models/qwen/model.gguf';
    const modelAlias = 'qwen';

    test('builds default args without optional flags', () {
      expect(
        builder.build(
          const ServerLaunchSettings(),
          modelPath: modelPath,
          modelAlias: modelAlias,
        ),
        <String>[
          '--host',
          '127.0.0.1',
          '--port',
          '8080',
          '--model',
          modelPath,
          '--alias',
          modelAlias,
          '--ctx-size',
          '4096',
          '--batch-size',
          '2048',
          '--threads',
          ServerLaunchSettings.defaultCpuThreads.toString(),
          '--parallel',
          '1',
          '--image-max-tokens',
          '${ServerLaunchSettings.defaultImageMaxTokens}',
          '--flash-attn',
          'off',
          '--log-verbosity',
          '3',
          '--device',
          'none',
        ],
      );
    });

    test('reads the embedding table on demand alongside device offload', () {
      final args = builder.build(
        const ServerLaunchSettings(lazyMode: LlamaLazyMode.on),
        modelPath: modelPath,
        modelAlias: modelAlias,
        offloadBackend: LlamaCppBackend.hexagon,
      );
      expect(
        args,
        containsAllInOrder([
          '--load-mode',
          'mmap',
          '--lazy-mode',
          'on',
          '--override-tensor',
          'per_layer_token_embd=CPU',
          '--device',
          'HTP0',
        ]),
      );
    });

    test(
      'preload keeps only lazy tensors mapped regardless of saved modes',
      () {
        for (final mmap in [false, true]) {
          for (final mode in LlamaLazyMode.values) {
            final settings = ServerLaunchSettings(
              useMmap: mmap,
              lazyMode: mode,
            );
            final args = builder.build(
              settings.copyWith(preloadWithLazyNgram: true),
              supportsPartialPreload: true,
              supportsHotExperts: true,
              modelPath: modelPath,
              modelAlias: modelAlias,
            );
            expect(
              args.sublist(
                args.indexOf('--load-mode'),
                args.indexOf('--log-verbosity'),
              ),
              [
                '--load-mode',
                'none',
                '--lazy-mode',
                'on',
                '--override-tensor',
                'per_layer_token_embd=CPU',
              ],
            );
          }
        }
      },
    );

    test(
      'partial preload always maps the remainder and keeps n-grams lazy',
      () {
        for (final mmap in [false, true]) {
          for (final mode in LlamaLazyMode.values) {
            final args = builder.build(
              ServerLaunchSettings(
                useMmap: mmap,
                lazyMode: mode,
                preloadWithLazyNgram: true,
                preloadBudgetMiB: 5632,
              ),
              supportsPartialPreload: true,
              modelPath: modelPath,
              modelAlias: modelAlias,
            );
            expect(
              args.sublist(
                args.indexOf('--load-mode'),
                args.indexOf('--log-verbosity'),
              ),
              [
                '--load-mode',
                'mmap',
                '--preload-mib',
                '5632',
                '--lazy-mode',
                'on',
                '--override-tensor',
                'per_layer_token_embd=CPU',
              ],
            );
            expect(args.sublist(args.length - 2), ['--device', 'none']);
          }
        }
      },
    );

    test(
      'hot experts default on and can be disabled without changing the budget',
      () {
        const settings = ServerLaunchSettings(
          preloadWithLazyNgram: true,
          preloadBudgetMiB: 5120,
        );
        List<String> args(ServerLaunchSettings value) => builder.build(
          value,
          modelPath: modelPath,
          modelAlias: modelAlias,
          supportsPartialPreload: true,
          supportsHotExperts: true,
        );
        final enabled = args(settings);
        expect(
          enabled,
          containsAllInOrder([
            '--preload-mib',
            '5120',
            '--hot-experts',
            '--lazy-mode',
            'on',
          ]),
        );
        expect(
          args(settings.copyWith(hotExperts: false)),
          enabled..remove('--hot-experts'),
        );
      },
    );

    test(
      'disabling preload ignores a saved budget and restores the old settings',
      () {
        const settings = ServerLaunchSettings(
          preloadBudgetMiB: 6144,
          lazyMode: LlamaLazyMode.off,
        );
        final args = builder.build(
          settings,
          modelPath: modelPath,
          modelAlias: modelAlias,
          supportsPartialPreload: true,
          supportsHotExperts: true,
        );
        expect(args, isNot(contains('--preload-mib')));
        expect(args, isNot(contains('--hot-experts')));
        expect(args, isNot(contains('--load-mode')));
        expect(args, containsAllInOrder(['--lazy-mode', 'off']));
      },
    );

    test(
      'a saved budget safely falls back to mmap on unpatched or non-CPU builds',
      () {
        const settings = ServerLaunchSettings(
          preloadWithLazyNgram: true,
          preloadBudgetMiB: 1,
          useMmap: false,
        );
        for (final patched in [true, false]) {
          for (final backend in LlamaCppBackend.values) {
            final args = builder.build(
              settings,
              modelPath: modelPath,
              modelAlias: modelAlias,
              supportsPartialPreload: patched,
              supportsHotExperts: true,
              offloadBackend: backend,
            );
            expect(
              args,
              containsAllInOrder(['--load-mode', 'mmap', '--lazy-mode', 'on']),
            );
            if (patched && backend == LlamaCppBackend.cpu) {
              expect(args, containsAllInOrder(['--preload-mib', '512']));
            } else {
              expect(args, isNot(contains('--preload-mib')));
              expect(args, isNot(contains('--hot-experts')));
            }
          }
        }
      },
    );

    test('disabling mmap takes priority over a saved lazy mode', () {
      const settings = ServerLaunchSettings(lazyMode: LlamaLazyMode.on);
      final args = builder.build(
        settings.copyWith(useMmap: false),
        modelPath: modelPath,
        modelAlias: modelAlias,
      );
      expect(
        args,
        containsAllInOrder(['--load-mode', 'none', '--lazy-mode', 'off']),
      );
      expect(args, isNot(contains('--override-tensor')));
      expect(args, isNot(contains('on')));
    });

    test('can keep embeddings resident with mmap still enabled', () {
      final args = builder.build(
        const ServerLaunchSettings(lazyMode: LlamaLazyMode.off),
        modelPath: modelPath,
        modelAlias: modelAlias,
      );
      expect(args, containsAllInOrder(['--lazy-mode', 'off']));
      expect(args, isNot(contains('--load-mode')));
      expect(args, isNot(contains('--override-tensor')));
    });

    test('includes optional flags when configured', () {
      final settings = ServerLaunchSettings(
        listenMode: ServerListenMode.allInterfaces,
        port: 11434,
        apiKey: 'secret',
        contextSize: 8192,
        cpuThreads: 8,
        batchSize: 1024,
        parallelSlots: 4,
        imageMaxTokens: 2048,
        flashAttentionMode: FlashAttentionMode.enabled,
        useMmap: false,
        logLevel: ServerLogLevel.debug,
      );

      expect(
        builder.build(
          settings,
          modelPath: modelPath,
          modelAlias: modelAlias,
          mmprojPath: '/app/models/qwen/mmproj.gguf',
        ),
        <String>[
          '--host',
          '0.0.0.0',
          '--port',
          '11434',
          '--model',
          modelPath,
          '--alias',
          modelAlias,
          '--ctx-size',
          '8192',
          '--batch-size',
          '1024',
          '--threads',
          '8',
          '--parallel',
          '4',
          '--image-max-tokens',
          '2048',
          '--flash-attn',
          'on',
          '--mmproj',
          '/app/models/qwen/mmproj.gguf',
          '--load-mode',
          'none',
          '--lazy-mode',
          'off',
          '--api-key',
          'secret',
          '--log-verbosity',
          '4',
          '--device',
          'none',
        ],
      );
    });

    test(
      'disables llama-server logs without passing a verbosity threshold',
      () {
        const settings = ServerLaunchSettings(logEnabled: false);

        expect(
          builder.build(settings, modelPath: modelPath, modelAlias: modelAlias),
          <String>[
            '--host',
            '127.0.0.1',
            '--port',
            '8080',
            '--model',
            modelPath,
            '--alias',
            modelAlias,
            '--ctx-size',
            '4096',
            '--batch-size',
            '2048',
            '--threads',
            ServerLaunchSettings.defaultCpuThreads.toString(),
            '--parallel',
            '1',
            '--image-max-tokens',
            '${ServerLaunchSettings.defaultImageMaxTokens}',
            '--flash-attn',
            'off',
            '--log-disable',
            '--device',
            'none',
          ],
        );
      },
    );
    test('offloads to OpenCL and Hexagon with gpu layers', () {
      expect(
        builder.build(
          const ServerLaunchSettings(),
          modelPath: modelPath,
          modelAlias: modelAlias,
          offloadBackend: LlamaCppBackend.opencl,
          offloadDeviceName: 'GPUOpenCL',
        ),
        containsAllInOrder(<String>['--device', 'GPUOpenCL', '-ngl', '99']),
      );
      expect(
        builder.build(
          const ServerLaunchSettings(llamaCppGpuLayers: 24),
          modelPath: modelPath,
          modelAlias: modelAlias,
          offloadBackend: LlamaCppBackend.hexagon,
        ),
        containsAllInOrder(<String>['--device', 'HTP0', '-ngl', '24']),
      );
    });
  });
}
