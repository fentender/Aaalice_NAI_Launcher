import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nai_launcher/l10n/app_localizations.dart';
import 'package:nai_launcher/features/agent/agent_chat/widgets/agent_chat_approval.dart';
import 'package:nai_launcher/features/agent/agent/permissions/permissions.dart';
import 'package:nai_launcher/features/agent/agent_chat/providers/agent_chat_state.dart';
import 'package:nai_launcher/design_system/theme/core/layered_surface_style.dart';
import 'package:nai_launcher/design_system/theme/modules/color/palettes/grunge_palette.dart';

void main() {
  Widget app({
    required double width,
    required Widget child,
    TextScaler textScaler = TextScaler.noScaling,
    ThemeData? theme,
  }) {
    return MaterialApp(
      theme: theme,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: true, textScaler: textScaler),
        child: Scaffold(
          body: SingleChildScrollView(
            child: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(width: width, child: child),
            ),
          ),
        ),
      ),
    );
  }

  AgentChatApprovalCard approval({
    Key? key,
    String requestId = 'request-1',
    Map<String, dynamic>? args,
    int? estimatedAnlas = 12,
    List<String> fileTargets = const [],
    ValueChanged<bool>? onResolve,
  }) {
    return AgentChatApprovalCard(
      key: key ?? ValueKey(requestId),
      request: AgentToolApprovalRequest(
        toolCallId: requestId,
        toolName: 'submit_generation',
        args:
            args ??
            {
              'prompt': 'A detailed three-day weather chart',
              'model': 'nai-diffusion-4-full',
              'images': 1,
            },
        estimatedAnlas: estimatedAnlas,
        fileTargets: fileTargets,
      ),
      onResolve: onResolve ?? (_) {},
    );
  }

  testWidgets(
    'approval text and actions keep readable contrast in both themes',
    (tester) async {
      double contrast(Color foreground, Color background) {
        final a = Color.alphaBlend(foreground, background).computeLuminance();
        final b = background.computeLuminance();
        return a > b ? (a + 0.05) / (b + 0.05) : (b + 0.05) / (a + 0.05);
      }

      for (final palette in [
        const GrungePalette().lightScheme,
        const GrungePalette().darkScheme,
      ]) {
        final scheme = resolveLayeredSurfaceColors(palette);
        await tester.pumpWidget(
          app(
            width: 600,
            theme: ThemeData(colorScheme: scheme),
            child: approval(),
          ),
        );
        final surface = tester.widget<Container>(
          find.byKey(const ValueKey('agent-chat-approval-surface')),
        );
        final background = (surface.decoration! as BoxDecoration).color!;
        expect(background.a, 1);
        for (final text
            in find
                .descendant(
                  of: find.byKey(const ValueKey('agent-chat-approval-surface')),
                  matching: find.byType(Text),
                )
                .evaluate()
                .map((element) => element.widget as Text)) {
          if (text.style?.color case final color?) {
            expect(
              contrast(color, background),
              greaterThanOrEqualTo(4.5),
              reason: text.data,
            );
          }
        }
        for (final button in [
          find.byType(OutlinedButton),
          find.byType(FilledButton),
        ]) {
          final material = tester.widget<Material>(
            find.descendant(of: button, matching: find.byType(Material)).first,
          );
          final label = tester.element(
            find.descendant(of: button, matching: find.byType(Text)),
          );
          expect(
            contrast(
              DefaultTextStyle.of(label).style.color!,
              Color.alphaBlend(
                material.color ?? Colors.transparent,
                background,
              ),
            ),
            greaterThanOrEqualTo(4.5),
          );
        }
      }
    },
  );

  testWidgets('is bounded at required widths with TextScaler 3', (
    tester,
  ) async {
    const target = r'C:\Users\Alice\Pictures\novelai\render-final.png';
    for (final width in [320.0, 360.0, 412.0, 600.0, 840.0, 1180.0, 1600.0]) {
      await tester.binding.setSurfaceSize(Size(width, 800));
      await tester.pumpWidget(
        app(
          width: width,
          textScaler: const TextScaler.linear(3),
          child: approval(fileTargets: const [target]),
        ),
      );
      await tester.pump();

      expect(
        find.byKey(const ValueKey('agent-chat-approval-surface')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull, reason: 'width $width');

      final buttonFinder = find.byWidgetPredicate(
        (widget) => widget is ButtonStyleButton,
      );
      expect(buttonFinder, findsNWidgets(2));
      for (final element in buttonFinder.evaluate()) {
        expect(
          tester.getSize(find.byWidget(element.widget)).height,
          greaterThanOrEqualTo(48),
        );
      }
    }
    await tester.binding.setSurfaceSize(null);
  });

  testWidgets('shows an estimate only when authoritative estimate exists', (
    tester,
  ) async {
    await tester.pumpWidget(app(width: 360, child: approval()));
    expect(find.textContaining('12 Anlas'), findsOneWidget);

    await tester.pumpWidget(
      app(width: 360, child: approval(estimatedAnlas: null)),
    );
    expect(find.textContaining('Anlas'), findsNothing);
  });

  testWidgets('expands sanitized parameters without credentials or paths', (
    tester,
  ) async {
    await tester.pumpWidget(
      app(
        width: 360,
        child: approval(
          args: {
            'api_token': 'pst-super-secret-token-value',
            'password': 'hunter2',
            'output_path': r'C:\Users\Alice\private\result.png',
            'image': Uint8List.fromList([1, 2, 3]),
            'prompt': 'safe prompt',
          },
        ),
      ),
    );

    await tester.tap(find.byKey(const ValueKey('agent-chat-approval-details')));
    await tester.pumpAndSettle();

    expect(find.textContaining('[redacted]'), findsWidgets);
    expect(find.textContaining('[local path]'), findsWidgets);
    expect(find.textContaining('[binary omitted]'), findsWidgets);
    expect(find.textContaining('safe prompt'), findsWidgets);
    expect(find.textContaining('pst-super-secret-token-value'), findsNothing);
    expect(find.textContaining(r'C:\Users\Alice'), findsNothing);
  });

  testWidgets('shows the write target while path arguments stay redacted', (
    tester,
  ) async {
    await tester.pumpWidget(
      app(
        width: 360,
        child: approval(
          args: const {'destination_path': r'C:\Users\Alice\art\out.png'},
          fileTargets: const [r'C:\Users\Alice\art\out.png'],
        ),
      ),
    );

    expect(find.textContaining(r'C:\Users\Alice\art\out.png'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('agent-chat-approval-details')));
    await tester.pumpAndSettle();

    expect(find.textContaining('[local path]'), findsWidgets);
    expect(find.textContaining(r'C:\Users\Alice\art\out.png'), findsOneWidget);
  });

  testWidgets('prepared review shows the frozen conditions and approval impact', (
    tester,
  ) async {
    final decisions = <bool>[];
    const request = AgentToolApprovalRequest(
      toolCallId: 'generation',
      toolName: 'submit_local_generation',
      hasPreparedArguments: true,
      estimatedAnlas: 12,
      fileTargets: ['/exports/approved.png'],
      args: {
        'target': 'current_canvas',
        'computer': 'approved-computer',
        'model': 'approved-model',
        'workflow': 'approved-workflow',
        'operation_revision': 'approved-version',
        'definition_revision': 'approved-definition',
        'version': {
          'model': 'approved-model',
          'operation': 'txt2img',
          'revision': 'queued-approval-revision',
        },
        'inputs': {'batch_size': 3, 'steps': 27},
        'conditions': {
          'references': [
            {'id': 'r1', 'role': 'style', 'strength': .6},
            {'id': 'r2', 'role': 'subject', 'strength': .8},
          ],
          'loras': [
            {'id': 'lora-first', 'strength_model': .7},
            {'id': 'lora-second', 'strength_model': .4, 'strength_clip': .5},
          ],
          'upscaler': 'upscale-approved',
          'upscale_inputs': {'scale': 2},
        },
        'locked_changes': {'seed': 13579},
        'operation': 'switch_to_text_generation_and_keep_source_image',
      },
    );
    await tester.pumpWidget(
      app(
        width: 390,
        child: AgentChatApprovalCard(
          request: request,
          onResolve: decisions.add,
        ),
      ),
    );
    final l = AppLocalizations.of(
      tester.element(find.byType(AgentChatApprovalCard)),
    )!;
    expect(find.text(l.agentChat_approvalKeepSource), findsOneWidget);
    expect(find.text(l.agentChat_approvalLockedChanges), findsOneWidget);
    expect(find.textContaining('12 Anlas'), findsOneWidget);
    expect(find.textContaining('/exports/approved.png'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('agent-chat-approval-details')));
    await tester.pumpAndSettle();
    expect(find.text(l.nav_canvas), findsOneWidget);
    expect(
      find.text('${l.localImage_pc} · approved-computer', findRichText: true),
      findsOneWidget,
    );
    expect(find.text('approved-computer', findRichText: true), findsNothing);
    for (final value in [
      'approved-computer',
      'approved-model',
      'style · ${l.composition_strength} 0.6',
      'subject · ${l.composition_strength} 0.8',
      'lora-first · ${l.composition_modelStrength} 0.7',
      'lora-second · ${l.composition_modelStrength} 0.4 · ${l.composition_clipStrength} 0.5',
      'upscale-approved',
      'seed · 13579',
      '${l.batchSize_title} · 3',
    ]) {
      expect(find.textContaining(value, findRichText: true), findsWidgets);
    }
    for (final hidden in [
      'approved-workflow',
      'approved-version',
      'approved-definition',
      'queued-approval-revision',
    ]) {
      expect(find.textContaining(hidden, findRichText: true), findsNothing);
    }
    final firstLora = find.textContaining('lora-first ·', findRichText: true);
    final secondLora = find.textContaining('lora-second ·', findRichText: true);
    expect(
      tester.getTopLeft(firstLora).dy,
      lessThan(tester.getTopLeft(secondLora).dy),
    );
    await tester.ensureVisible(find.text(l.agentChat_approvalDeny));
    await tester.tap(find.text(l.agentChat_approvalDeny));
    await tester.pump();
    expect(decisions, [false]);
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNull,
    );
  });

  testWidgets('独立方案审批区分总张数、实际分批与只保存', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 360));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      app(
        width: 320,
        textScaler: const TextScaler.linear(3),
        child: AgentChatApprovalCard(
          request: const AgentToolApprovalRequest(
            toolCallId: 'plans',
            toolName: 'submit_generation_target',
            hasPreparedArguments: true,
            args: {
              'image_count': 11,
              'task_count': 4,
              'batches': [4, 4, 2, 1],
              'defer': true,
            },
          ),
          onResolve: (_) {},
        ),
      ),
    );
    final l = AppLocalizations.of(
      tester.element(find.byType(AgentChatApprovalCard)),
    )!;
    expect(
      find.text(
        '${l.onlineGallery_imageCount(11)} · 4 + 4 + 2 + 1 · ${l.generation_defer}',
      ),
      findsOneWidget,
    );
    await tester.ensureVisible(find.text(l.agentChat_approvalAllow));
    await tester.pumpAndSettle();
    expect(find.text(l.agentChat_approvalAllow).hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('多张入队审批折叠时仍显示任务数和总张数', (tester) async {
    for (final width in [320.0, 600.0, 840.0, 1180.0, 1600.0]) {
      await tester.binding.setSurfaceSize(Size(width, 360));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        app(
          width: width,
          textScaler: const TextScaler.linear(3),
          child: AgentChatApprovalCard(
            request: AgentToolApprovalRequest(
              toolCallId: 'four',
              toolName: 'enqueue_current_canvas',
              hasPreparedArguments: true,
              args: {
                'task_count': 4,
                'batch_size': 1,
                'start_if_empty': width != 600,
              },
            ),
            onResolve: (_) {},
          ),
        ),
      );
      final l = AppLocalizations.of(
        tester.element(find.byType(AgentChatApprovalCard)),
      )!;
      expect(find.text(l.batchSize_formula(4, 1, 4)), findsOneWidget);
      expect(
        find.textContaining(l.queue_startExecution),
        width != 600 ? findsOneWidget : findsNothing,
      );
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(find.text(l.agentChat_approvalAllow));
      await tester.pumpAndSettle();
      expect(
        find.text(l.agentChat_approvalAllow).hitTestable(),
        findsOneWidget,
      );
    }
  });

  testWidgets('prepared review distinguishes the artwork from its computer', (
    tester,
  ) async {
    for (final (target, computer) in [
      ('artwork:version-source-42', 'paired-computer'),
      ({'image': 'version-source-42'}, null),
    ]) {
      await tester.pumpWidget(
        app(
          width: 390,
          child: AgentChatApprovalCard(
            key: ValueKey(computer),
            request: AgentToolApprovalRequest(
              toolCallId: 'edit-artwork',
              toolName: 'set_generation_parameters',
              hasPreparedArguments: true,
              args: {
                'target': target,
                if (computer != null) 'computer': computer,
                'workflow': 'artwork-workflow',
                'locked_changes': {'seed': 21},
              },
            ),
            onResolve: (_) {},
          ),
        ),
      );
      final l = AppLocalizations.of(
        tester.element(find.byType(AgentChatApprovalCard)),
      )!;
      await tester.tap(
        find.byKey(const ValueKey('agent-chat-approval-details')),
      );
      await tester.pumpAndSettle();
      expect(
        find.text('artwork:version-source-42', findRichText: true),
        findsOneWidget,
      );
      expect(
        find.text('${l.localImage_pc} · paired-computer', findRichText: true),
        computer == null ? findsNothing : findsOneWidget,
      );
    }
  });

  testWidgets(
    'same tool and arguments become actionable for a new request id',
    (tester) async {
      final decisions = <bool>[];
      await tester.pumpWidget(
        app(width: 360, child: approval(onResolve: decisions.add)),
      );

      final allow = find.byType(FilledButton);
      await tester.tap(allow);
      await tester.tap(allow);
      await tester.pump();
      expect(decisions, [isTrue]);

      await tester.pumpWidget(
        app(
          width: 360,
          child: approval(requestId: 'request-2', onResolve: decisions.add),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byType(OutlinedButton));
      expect(decisions, [isTrue, isFalse]);
    },
  );

  testWidgets('delete approvals retain irreversible-risk wording', (
    tester,
  ) async {
    await tester.pumpWidget(
      app(
        width: 360,
        child: AgentChatApprovalCard(
          request: AgentToolApprovalRequest(
            toolCallId: 'delete-tag',
            toolName: 'delete_tag_library_entry',
            args: const {'id': 'entry-1'},
            permission: describeAgentToolPermission('delete_tag_library_entry'),
          ),
          onResolve: (_) {},
        ),
      ),
    );

    expect(find.textContaining('cannot be undone'), findsOneWidget);
    expect(find.textContaining('Anlas'), findsNothing);
  });
}
