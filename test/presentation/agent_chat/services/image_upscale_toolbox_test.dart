import 'dart:async';
import 'dart:convert';
import 'package:nai_launcher/infrastructure/storage/secure_storage_service.dart';
import 'package:nai_launcher/features/generation/providers/generation/local_generation_controller.dart';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce_flutter/hive_flutter.dart';
import 'package:image/image.dart' as img;
import 'package:nai_launcher/features/agent/agent/agent_types.dart';
import 'package:nai_launcher/features/agent/agent/permissions/permissions.dart';
import 'package:nai_launcher/features/agent/agent_chat/providers/agent_chat_state.dart';
import 'package:nai_launcher/features/agent/agent/resources/agent_chat_resource_reference.dart';
import 'package:nai_launcher/features/agent/agent/resources/agent_chat_resource_reference_codec.dart';
import 'package:nai_launcher/infrastructure/gateway/local_image_api.dart';
import 'package:nai_launcher/features/generation/data/models/image/image_params.dart';
import 'package:nai_launcher/features/creation/application/image_workflow_controller.dart';
import 'package:nai_launcher/features/library/data/services/metadata/unified_metadata_parser.dart';
import 'package:nai_launcher/features/agent/agent_chat/services/agent_image_source_loader.dart';
import 'package:nai_launcher/features/agent/agent_chat/services/defined_agent_tool.dart';
import 'package:nai_launcher/features/agent/agent_chat/services/agent_resource_resolver.dart';
import 'package:nai_launcher/features/agent/agent_chat/services/generated_image_export_writer.dart';
import 'package:nai_launcher/features/agent/agent_chat/services/generation_image_read_contract.dart';
import 'package:nai_launcher/features/agent/agent_chat/services/generation_image_resource.dart';
import 'package:nai_launcher/features/agent/agent_chat/services/generation_save_path_exporter.dart';
import 'package:nai_launcher/features/agent/agent_chat/services/generation_save_path_validator.dart';
import 'package:nai_launcher/features/agent/agent_chat/services/generation_workspace_path_resolver.dart';
import 'package:nai_launcher/features/agent/agent_chat/services/image_resource_action_service.dart';
import 'package:nai_launcher/features/generation/agent_chat/services/image_upscale_toolbox.dart';
import 'package:nai_launcher/features/generation/agent_chat/services/local_generation_toolbox.dart';
import 'package:nai_launcher/features/generation/providers/image_generation_provider.dart';
import 'package:nai_launcher/infrastructure/storage/local_storage_service.dart';

import '../../../helpers/memory_local_storage.dart';
import '../../../helpers/approve_agent_tool.dart';

final _refProvider = Provider<Ref>((ref) => ref);

Map<String, dynamic> _json(AgentToolResult result) =>
    jsonDecode(result.content.whereType<ToolResultTextContent>().first.text)
        as Map<String, dynamic>;

Uint8List _png(int width, int height) =>
    Uint8List.fromList(img.encodePng(img.Image(width: width, height: height)));

final _sourceRef = AgentChatResourceReferenceCodec.encodeJsonMap(
  generationImageResourceReference('source'),
);

const _sourceComment = '{"prompt":"1girl, smile","seed":42}';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('upscale_image is a local tool in the generation domain', () {
    final descriptor = describeAgentToolPermission('upscale_image');

    expect(descriptor.domain, AgentPermissionDomain.generation);
    expect(descriptor.operation, AgentPermissionOperation.update);
    expect(descriptor.mayConsumeAnlas, isFalse);
    expect(descriptor.deletesStoredData, isFalse);
  });

  test('invalid arguments are rejected before any request', () async {
    final harness = await _Harness.create(source: _png(832, 1216));
    addTearDown(harness.dispose);

    final cases = <String, Map<String, dynamic>>{
      'invalid_source': {'resource_ref': _sourceRef, 'image_path': 'a.png'},
      'invalid_backend': {'resource_ref': _sourceRef, 'backend': 'other'},
      'invalid_scale': {
        'resource_ref': _sourceRef,
        'backend': 'comfyui',
        'scale': -1,
      },
      'invalid_save_path': {
        'resource_ref': _sourceRef,
        'save_path': 'up-{seed}.png',
      },
      'invalid_generation_request': {
        'resource_ref': _sourceRef,
        'inputs': {512: 'tile'},
      },
    };
    for (final MapEntry(key: code, value: args) in cases.entries) {
      expect(
        _json(await harness.upscale(args, useGate: false))['code'],
        code,
        reason: code,
      );
    }
  });

  test(
    'published computer upscale retries delivery and export without another request',
    () => HttpOverrides.runWithHttpOverrides(() async {
      var exports = 0;
      final h = await _Harness.create(
        source: _png(32, 32),
        prepareExport: (source) async {
          if (exports++ == 0) throw StateError('Simulated export failure');
          return source;
        },
      );
      addTearDown(h.dispose);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final submitted = <Map>[];
      const canvas = {
        'model': 'anime',
        'name': 'Anime',
        'operation': 'upscale',
        'bindings': {'image': 'original'},
      };
      final model = {
        'id': 'anime:upscale',
        'model_id': 'anime',
        'operation': 'upscale',
        'name': 'Anime',
        'description': '',
        'canvas': canvas,
        'composition': {
          'revision': 'v1',
          'model_id': 'anime',
          'operation': 'upscale',
          'family': 'sdxl',
          'references': {'max_count': 0, 'roles': []},
          'loras': {'max_count': 0, 'items': []},
        },
        'inputs': [
          {
            'id': 'original',
            'name': 'Image',
            'type': 'image',
            'required': true,
            'agent': true,
          },
          {'id': 'scale', 'name': 'Scale', 'type': 'number', 'agent': true},
          {'id': 'tile', 'name': 'Tile', 'type': 'integer', 'agent': true},
          {
            'id': 'manual_tile',
            'name': 'Manual tile',
            'type': 'integer',
            'agent': false,
          },
        ],
        'outputs': [
          {'id': 'result', 'name': 'Result', 'type': 'image', 'default': true},
        ],
      };
      var polls = 0;
      server.listen((request) async {
        final response = request.response;
        response.headers.contentType = ContentType.json;
        switch (request.uri.path) {
          case '/models':
            response.write(
              jsonEncode({
                'models': [model],
              }),
            );
          case '/generate':
            submitted.add(
              jsonDecode(await utf8.decoder.bind(request).join()) as Map,
            );
            response.write(jsonEncode({'id': 'job'}));
          case '/tasks/job':
            response.write(
              jsonEncode(
                polls++ == 0
                    ? {
                        'status': 'in_progress',
                        'progress': {
                          'stage': 'upscaling',
                          'step': 1,
                          'total': 3,
                        },
                      }
                    : {
                        'status': 'completed',
                        'canvas': canvas,
                        'workflow': 'anime',
                        'workflow_name': 'Anime',
                        'inputs': {'scale': 2},
                        'output_names': {'result': 'Result'},
                        'outputs': {
                          'result': [
                            {'type': 'image', 'resource': 'r1'},
                          ],
                        },
                      },
              ),
            );
          case '/images/r1':
            response.headers.contentType = ContentType('image', 'png');
            response.add(_png(64, 64));
          default:
            response.statusCode = 404;
        }
        await response.close();
      });
      final pc = h.container.read(localGenerationProvider);
      await pc.connect('http://127.0.0.1:${server.port}', 'test');
      final args = {
        'resource_ref': _sourceRef,
        'backend': 'computer',
        'model_id': 'anime',
        'scale': 2,
        'save_path': 'out/pc.png',
        'inputs': {'tile': 512},
      };
      final targetPath =
          '${h.workspace.absolute.path.replaceAll(r'\', '/')}/out/pc.png';
      final denied = await h.upscale({
        ...args,
        'inputs': {'manual_tile': 512},
      });
      expect(_json(denied)['code'], 'invalid_generation_request');
      expect(submitted, isEmpty);
      expect(h.sourceResolver.reads, 0);

      final pendingTarget = pc.pairingTarget;
      var staleApprovals = 0;
      final stale = await h.upscale(
        args,
        fullAccess: false,
        onApproval: (request) async {
          staleApprovals++;
          expect(request.args['computer'], pendingTarget);
          expect(request.fileTargets, [targetPath]);
          expect(h.sourceResolver.reads, 0);
          await pc.connect(
            'http://127.0.0.1:${server.port}',
            'new-pairing-before-approval',
          );
        },
      );
      expect(staleApprovals, 1);
      expect(pc.pairingTarget, isNot(pendingTarget));
      expect(_json(stale)['code'], 'permission_denied');
      expect(submitted, isEmpty);
      expect(h.sourceResolver.reads, 0);

      final reading = Completer<void>();
      final finishRead = Completer<void>();
      h.sourceResolver.beforeResolve = () {
        reading.complete();
        return finishRead.future;
      };
      final readingTarget = pc.pairingTarget;
      var readApprovals = 0;
      final pendingRead = h.upscale(
        args,
        fullAccess: false,
        onApproval: (request) {
          readApprovals++;
          expect(request.args['computer'], readingTarget);
          expect(h.sourceResolver.reads, 0);
        },
      );
      try {
        await Future.any([
          reading.future,
          pendingRead.then(
            (result) => throw StateError(
              'Upscale returned before reading the source: ${_json(result)}',
            ),
          ),
        ]);
        expect(readApprovals, 1);
        expect(h.sourceResolver.reads, 1);
        await pc.connect(
          'http://127.0.0.1:${server.port}',
          'new-pairing-during-read',
        );
        expect(pc.pairingTarget, isNot(readingTarget));
      } finally {
        h.sourceResolver.beforeResolve = null;
        finishRead.complete();
      }
      expect(_json(await pendingRead)['code'], 'target_changed');
      expect(h.sourceResolver.reads, 1);
      expect(submitted, isEmpty);

      h.registrar.failNextRegistration = true;
      var approvals = 0;
      final failed = _json(
        await h.upscale(
          args,
          fullAccess: false,
          onApproval: (request) {
            approvals++;
            expect(request.args['computer'], pc.pairingTarget);
            expect(request.args['model_id'], 'anime');
            expect(request.args['inputs'], {'tile': 512});
            expect(request.fileTargets, [targetPath]);
            expect(h.sourceResolver.reads, 1);
          },
        ),
      );
      expect(approvals, 1);
      expect(h.sourceResolver.reads, 2);
      expect(failed['code'], 'image_save_failed');
      expect(failed['resources'], ['r1']);
      final retry = {'retry_delivery_id': failed['retry_delivery_id']};
      expect(retry['retry_delivery_id'], isA<String>());
      await Hive.close();
      h.reconfigure();
      h.setSessionId('other-session');
      expect(
        _json(await h.upscale(retry))['code'],
        'delivery_retry_unavailable',
      );
      h.setSessionId('upscale-test');
      final prepared = h.toolbox.tools().single.prepareArguments(retry);
      final planned = await (h.toolbox.tools().single as DefinedAgentTool)
          .plan!('preview', prepared, null);
      expect(planned!.fileTargets, [targetPath]);
      expect(
        _json(await h.upscale({...retry, 'resource_ref': _sourceRef}))['code'],
        'invalid_delivery_retry',
      );
      final exportFailed = _json(await h.upscale(retry));
      expect(exportFailed['ok'], isFalse);
      expect(exportFailed['retry_delivery_id'], retry['retry_delivery_id']);
      expect((exportFailed['images'] as List).single, contains('save_error'));
      final result = await h.upscale(retry);
      final payload = _json(result);
      expect(payload['ok'], isTrue);
      expect(payload['task_id'], 'job', reason: payload.toString());
      expect(submitted.single['mode'], 'agent');
      expect(submitted.single['inputs']['original'], contains('base64'));
      expect(submitted.single['inputs']['tile'], 512);
      expect(h.registrar.receipts.single?.inputs['scale'], 2);
      expect(h.registrar.receipts.single?.source?['prompt'], '1girl, smile');
      expect(h.registrar.receipts.single?.source?['seed'], 42);
      expect(h.registrar.attemptedBatches, hasLength(3));
      expect(h.registrar.attemptedBatches.toSet(), hasLength(1));
      expect(
        _json(await h.upscale(retry))['code'],
        'delivery_retry_unavailable',
      );
      final catalog = await pc.agentCatalog();
      final published = catalog.models.single;
      expect(published.toJson()['canvas']['operation'], 'upscale');
      expect(
        published.agentInputs.keys,
        unorderedEquals(['original', 'scale', 'tile']),
      );
      await pc.agentSubmit(
        published,
        {'original': h.registrar.output!.bytes},
        expectedTarget: catalog.target,
        expectedConnection: catalog.connection,
      );
      expect(submitted.last['inputs']['original'], {'resource': 'r1'});
      expect(
        File(
          (payload['images'] as List).single['saved_path'] as String,
        ).existsSync(),
        isTrue,
      );
      expect(pc.watching, isEmpty);
      h.registrar.failNextRegistration = true;
      final second = _json(
        await h.upscale({...args, 'save_path': 'out/second-pc.png'}),
      );
      expect(second['code'], 'image_save_failed');
      expect(second['retry_delivery_id'], isNot(retry['retry_delivery_id']));
      expect(
        h.registrar.attemptedBatches.last,
        isNot(h.registrar.attemptedBatches.first),
      );
      final originalTarget = pc.pairingTarget;
      await pc.connect('http://127.0.0.1:${server.port}', 'different-pairing');
      expect(pc.pairingTarget, isNot(originalTarget));
      expect(
        _json(
          await h.upscale({'retry_delivery_id': second['retry_delivery_id']}),
        )['code'],
        'delivery_retry_unavailable',
      );
    }, _Loopback()),
  );

  test(
    '助手按版本显式绑定参考图，越权和过期拒绝，结果显式交付',
    () => HttpOverrides.runWithHttpOverrides(() async {
      final source = _png(32, 32);
      final h = await _Harness.create(source: source);
      addTearDown(h.dispose);
      final ref = h.container.read(_refProvider);
      final toolbox = LocalGenerationToolbox(
        ref,
        activeSessionId: () => 'composition',
        onPairingRejected: (target) async =>
            h.toolbox.forgetDeliveryTarget(target),
        resolver: _BytesResolver(ref, source),
        readAttachedImage: (index) => index == 2 ? source : null,
        readContract: GenerationImageReadContract(
          GenerationWorkspacePathResolver(workspaceDir: h.workspace.path),
        ),
      );
      final tools = {for (final tool in toolbox.tools()) tool.name: tool};
      Future<Map<String, dynamic>> call(
        String name,
        Map<String, dynamic> args,
      ) async => _json(await tools[name]!.execute(name, args));
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final requests = <Map>[];
      var publishedRevision = 'v2';
      const canvas = {
        'model': 'illustration',
        'name': 'Illustration',
        'operation': 'txt2img',
        'bindings': {'prompt': 'prompt'},
      };
      const range = {'min': 0.05, 'max': 1.5, 'default': 0.7};
      const selected = {
        'model_id': 'illustration',
        'operation': 'txt2img',
        'revision': 'v2',
      };
      const reference = {'id': '画风-1', 'role': 'style', 'strength': 0.6};
      const lora = {'id': 'detail', 'strength_model': 0, 'strength_clip': 0.5};
      const secondReference = {
        'id': 'a-subject',
        'role': 'style',
        'strength': 0.8,
      };
      const secondLora = {'id': 'contrast', 'strength_model': 0.4};
      const upscaleCanvas = {
        'model': 'anime',
        'operation': 'upscale',
        'bindings': {'image': 'image'},
        'name': 'Anime',
      };
      const resultReceipt = {
        'workflow': 'workflow',
        'canvas': canvas,
        'inputs': {'prompt': 'finished prompt'},
        'output_names': {'result': 'Result'},
        'composition': {
          'revision': 'v2',
          'references': [reference],
          'loras': [lora],
        },
        'upscale': {
          'canvas': upscaleCanvas,
          'inputs': {'scale': 3},
        },
      };
      server.listen((request) async {
        final response = request.response;
        response.headers.contentType = ContentType.json;
        switch (request.uri.path) {
          case '/models':
            response.write(
              jsonEncode({
                'models': [
                  {
                    'id': 'workflow',
                    'name': 'Workflow',
                    'description': '',
                    'canvas': canvas,
                    'inputs': [
                      {
                        'id': 'prompt',
                        'name': 'Prompt',
                        'type': 'text',
                        'required': true,
                        'agent': true,
                      },
                      {
                        'id': 'post_upscale',
                        'name': 'Upscale',
                        'type': 'choice',
                        'agent': true,
                        'choices': ['不放大（原尺寸）', 'anime'],
                        'default': '不放大（原尺寸）',
                      },
                    ],
                    'outputs': [
                      {
                        'id': 'result',
                        'name': 'Result',
                        'type': 'image',
                        'default': true,
                      },
                    ],
                    'composition': {
                      'revision': publishedRevision,
                      'family': 'sdxl',
                      'references': {
                        'max_count': 2,
                        'roles': [
                          {
                            'id': 'style',
                            'name': 'Style',
                            ...range,
                            'max_count': 2,
                            'agent': true,
                          },
                          {
                            'id': 'private',
                            'name': 'Private',
                            ...range,
                            'max_count': 1,
                            'agent': false,
                          },
                        ],
                      },
                      'loras': {
                        'max_count': 2,
                        'items': [
                          {
                            'id': 'detail',
                            'name': 'Detail',
                            ...range,
                            'min': -2,
                            'max': 2,
                            'clip': true,
                            'agent': true,
                          },
                          {
                            'id': 'contrast',
                            'name': 'Contrast',
                            ...range,
                            'agent': true,
                          },
                        ],
                      },
                    },
                  },
                  {
                    'id': 'upscale',
                    'model_id': 'anime',
                    'operation': 'upscale',
                    'name': 'Anime',
                    'description': '',
                    'canvas': upscaleCanvas,
                    'composition': {
                      'revision': 'v2',
                      'model_id': 'anime',
                      'operation': 'upscale',
                      'family': 'sdxl',
                      'references': {'max_count': 0, 'roles': []},
                      'loras': {'max_count': 0, 'items': []},
                    },
                    'inputs': [
                      {
                        'id': 'image',
                        'name': 'Image',
                        'type': 'image',
                        'required': true,
                        'agent': true,
                      },
                      {
                        'id': 'scale',
                        'name': 'Scale',
                        'type': 'integer',
                        'agent': true,
                        'min': 1,
                        'max': 4,
                      },
                      {
                        'id': 'tile',
                        'name': 'Tile',
                        'type': 'integer',
                        'agent': false,
                      },
                    ],
                    'outputs': [
                      {
                        'id': 'result',
                        'name': 'Result',
                        'type': 'image',
                        'default': true,
                      },
                    ],
                  },
                  for (var index = 0; index < 12; index++)
                    {
                      'id': 'workflow-$index:txt2img',
                      'model_id': 'workflow-$index',
                      'operation': 'txt2img',
                      'name': 'Workflow $index',
                      'description': '',
                      'composition': {
                        'revision': 'v1',
                        'model_id': 'workflow-$index',
                        'operation': 'txt2img',
                        'family': 'sdxl',
                        'references': {'max_count': 0, 'roles': []},
                        'loras': {'max_count': 0, 'items': []},
                      },
                      'inputs': [],
                      'outputs': [],
                    },
                ],
                'registry': [
                  {
                    'id': 'owned-adapter',
                    'name': 'Private installed resource',
                    'kind': 'lora',
                    'family': 'sdxl',
                    'state': 'component',
                    'reason': '',
                    'models': ['illustration'],
                  },
                ],
              }),
            );
          case '/generate':
            requests.add(
              jsonDecode(await utf8.decoder.bind(request).join()) as Map,
            );
            response.statusCode = 202;
            response.write(jsonEncode({'id': 'job'}));
          case '/tasks/job':
            response.write(
              jsonEncode({
                'status': 'completed',
                ...resultReceipt,
                'outputs': {
                  'result': [
                    {'resource': 'image', 'type': 'image'},
                  ],
                },
              }),
            );
          case '/images/image':
            response.headers.contentType = ContentType('image', 'png');
            response.add(source);
          default:
            response.statusCode = 404;
        }
        await response.close();
      });
      final pc = h.container.read(localGenerationProvider);
      await pc.connect('http://127.0.0.1:${server.port}', 'test');
      final summary = await call('list_local_generation_capabilities', {});
      expect(summary['total'], 14);
      expect(summary['next_offset'], 12);
      expect(summary['models'], hasLength(12));
      expect((summary['models'] as List).first, isNot(contains('composition')));
      expect(summary, isNot(contains('registry')));
      final catalog = await call('list_local_generation_capabilities', {
        'model_id': 'illustration',
      });
      final models = catalog['models'] as List;
      final publicModel = models.first as Map;
      expect(publicModel, containsPair('revision', 'v2'));
      expect(
        publicModel['composition']['references']['roles'].map((r) => r['id']),
        ['style'],
      );
      expect(
        publicModel['post_upscalers'].single['inputs'].map((f) => f['id']),
        ['scale'],
      );
      expect(
        LocalImageModel.fromJson(
          pc.models.first.toJson(),
        ).composition!.roles.keys,
        ['style', 'private'],
      );
      expect(
        describeAgentToolPermission(
          'list_local_generation_capabilities',
        ).operation,
        AgentPermissionOperation.read,
      );
      for (final name in [
        'run_local_generation',
        'cancel_local_generation_task',
        'deliver_local_generation_images',
      ]) {
        expect(
          describeAgentToolPermission(name).operation,
          isNot(AgentPermissionOperation.read),
        );
      }

      const run = 'run_local_generation';
      const args = {
        ...selected,
        'inputs': {'prompt': 'finished prompt', 'post_upscale': 'anime'},
        'references': [
          {
            ...reference,
            'image': {'attachment_index': 2},
          },
          {
            ...secondReference,
            'image': {'attachment_index': 2},
          },
        ],
        'loras': [lora, secondLora],
        'upscale_inputs': {'scale': 3},
        'outputs': ['result'],
      };
      expect(
        (await call(run, {...args, 'revision': 'v1'}))['code'],
        'capability_unavailable',
      );
      expect(
        (await call(run, {
          ...args,
          'upscale_inputs': {'tile': 512},
        }))['code'],
        'invalid_generation_request',
      );
      expect(
        (await call(run, {
          ...args,
          'references': [
            {
              ...reference,
              'role': 'private',
              'image': {'attachment_index': 2},
            },
          ],
        }))['code'],
        'invalid_generation_request',
      );
      expect(requests, isEmpty);
      final flow = h.container.read(imageWorkflowControllerProvider.notifier);
      flow.useForImageToImage(source);
      final stale = await executeApprovedAgentTool(
        tools[run]!,
        'stale-composition',
        args,
        onApproval: (approval) {
          expect(approval.args['operation_revision'], 'v2');
          expect(approval.args['conditions']['references'], [
            reference,
            secondReference,
          ]);
          expect(approval.args['conditions']['loras'], [lora, secondLora]);
          publishedRevision = 'v3';
        },
      );
      expect(_json(stale)['code'], 'target_changed');
      expect(requests, isEmpty);
      expect(
        h.container.read(imageWorkflowControllerProvider).sourceSuspended,
        isFalse,
      );
      publishedRevision = 'v2';
      final submitted = await executeApprovedAgentTool(
        tools[run]!,
        'approved-composition',
        args,
      );
      expect(_json(submitted)['task_id'], 'job');
      expect(
        h.container.read(imageWorkflowControllerProvider).sourceSuspended,
        isTrue,
      );
      expect(requests.single, {
        ...selected,
        'request_id': startsWith('req-'),
        'mode': 'agent',
        'inputs': args['inputs'],
        'references': [
          {
            ...reference,
            'image': {'base64': base64Encode(source)},
          },
          {
            ...secondReference,
            'image': {'base64': base64Encode(source)},
          },
        ],
        'loras': [lora, secondLora],
        'upscale_inputs': {'scale': 3},
        'outputs': ['result'],
      });
      expect(
        (await call('get_local_generation_task', {'task_id': 'job'}))['status'],
        'completed',
      );
      expect(h.registrar.receipts, isEmpty);
      await call('deliver_local_generation_images', {
        'resources': ['image'],
      });
      final receipt = h.registrar.receipts.single!;
      final reopened = LocalGenerationReceipt.fromJson(receipt.toJson());
      expect(reopened.composition, resultReceipt['composition']);
      expect(reopened.upscale, resultReceipt['upscale']);
      expect(reopened.conditions.references.single.image, isNull);
      expect(
        reopened.conditions.conflict(pc.models.first.composition),
        contains('重新选择参考图'),
      );
    }, _Loopback()),
  );
}

final class _Harness {
  _Harness._({
    required this.container,
    required ImageUpscaleToolbox Function() currentToolbox,
    required this.registrar,
    required this.workspace,
    required this.reconfigure,
    required this.setSessionId,
    required this.sourceResolver,
  }) : _currentToolbox = currentToolbox;

  static Future<_Harness> create({
    required Uint8List source,
    ImageResourceExportPreparer? prepareExport,
  }) async {
    final workspace = await Directory.systemTemp.createTemp('agent-upscale-');
    Hive.init(workspace.path);
    final registrar = _Registrar(workspace);
    final container = ProviderContainer(
      overrides: [
        secureStorageServiceProvider.overrideWith((ref) => _Storage()),
        localStorageServiceProvider.overrideWithValue(MemoryLocalStorage()),
        imageGenerationNotifierProvider.overrideWith(() => registrar),
      ],
    );
    final ref = container.read(_refProvider);
    final sourceResolver = _BytesResolver(ref, _withComment(source));
    final pathResolver = GenerationWorkspacePathResolver(
      workspaceDir: workspace.path,
    );
    final writer = GeneratedImageExportWriter(env: pathResolver.env);
    var sessionId = 'upscale-test';
    late ImageUpscaleToolbox toolbox;
    void configure() {
      toolbox = ImageUpscaleToolbox(ref, activeSessionId: () => sessionId);
      toolbox.configure(
        sourceLoader: AgentImageSourceLoader(
          resolver: sourceResolver,
          pathResolver: pathResolver,
        ),
        savePathValidator: GenerationSavePathValidator(
          pathResolver: pathResolver,
          exportWriter: writer,
        ),
        exporter: GenerationSavePathExporter(
          writer: writer,
          prepareExport: prepareExport,
        ),
        readContract: GenerationImageReadContract(pathResolver),
        onPairingRejected: (target) async =>
            toolbox.forgetDeliveryTarget(target),
      );
    }

    configure();
    return _Harness._(
      container: container,
      currentToolbox: () => toolbox,
      registrar: registrar,
      workspace: workspace,
      reconfigure: configure,
      setSessionId: (id) => sessionId = id,
      sourceResolver: sourceResolver,
    );
  }

  final ProviderContainer container;
  final ImageUpscaleToolbox Function() _currentToolbox;
  ImageUpscaleToolbox get toolbox => _currentToolbox();
  final _Registrar registrar;
  final Directory workspace;
  final void Function(String) setSessionId;
  final _BytesResolver sourceResolver;
  int _nextCall = 0;

  /// 权限档切换重建注册表时会重新配置同一个工具箱。
  final void Function() reconfigure;

  Future<AgentToolResult> upscale(
    Map<String, dynamic> args, {
    AbortSignal? signal,
    bool useGate = true,
    bool fullAccess = true,
    FutureOr<void> Function(AgentToolApprovalRequest)? onApproval,
  }) {
    final tool = toolbox.tools().single;
    if (useGate) {
      return executeApprovedAgentTool(
        tool,
        'upscale-${_nextCall++}',
        args,
        signal: signal,
        fullAccess: fullAccess,
        onApproval: onApproval,
      );
    }
    return tool.execute(
      'upscale-${_nextCall++}',
      tool.prepareArguments(args),
      signal,
    );
  }

  Future<void> dispose() async {
    container.dispose();
    await Hive.close();
    await workspace.delete(recursive: true);
  }

  static Uint8List _withComment(Uint8List png) =>
      UnifiedMetadataParser.embedTextChunkOnly(png, 'Comment', _sourceComment);
}

final class _Registration {
  const _Registration({
    required this.bytes,
    required this.saveToLocal,
    required this.replaceCurrentDisplay,
    required this.embedNaiMetadata,
  });

  final Uint8List bytes;
  final bool saveToLocal;
  final bool replaceCurrentDisplay;
  final bool embedNaiMetadata;
}

final class _Loopback extends HttpOverrides {}

final class _Storage extends SecureStorageService {
  final _values = <String, String>{};

  @override
  Future<String?> read(String key) async => _values[key];

  @override
  Future<void> write(String key, String value) async {
    _values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    _values.remove(key);
  }
}

final class _Registrar extends ImageGenerationNotifier {
  _Registrar(this._directory);

  final Directory _directory;
  final registrations = <_Registration>[];
  int restoreCalls = 0;
  final receipts = <LocalGenerationReceipt?>[];
  final attemptedBatches = <String?>[];
  bool failNextRegistration = false;
  String? _registeredBatch;
  GeneratedImage? output;
  @override
  Future<List<GeneratedImage>> registerBatch(
    List<(Uint8List, LocalGenerationReceipt?)> entries, {
    String? batchId,
    Uint8List? source,
  }) async {
    attemptedBatches.add(batchId);
    if (failNextRegistration) {
      failNextRegistration = false;
      throw const FileSystemException('Simulated registration failure');
    }
    if (batchId == _registeredBatch && output != null) return [output!];
    _registeredBatch = batchId;
    receipts.add(entries.single.$2);
    output = GeneratedImage(
      id: 'output',
      bytes: entries.single.$1,
      width: 64,
      height: 64,
    );
    return [output!];
  }

  @override
  ImageGenerationState build() => const ImageGenerationState();

  @override
  Future<void> ensureGenerationHistoryRestored() async => restoreCalls++;

  @override
  Future<GeneratedImage?> registerExternalImageEntry(
    Uint8List imageBytes, {
    required ImageParams params,
    int? width,
    int? height,
    Uint8List? comparisonSourceImage,
    bool saveToLocal = false,
    String? saveDirectoryPath,
    bool syncToGalleryIndex = true,
    bool addToDisplay = false,
    bool replaceCurrentDisplay = false,
    LocalGenerationReceipt? computerReceipt,
    bool embedNaiMetadata = true,
    String fileNameSuffix = '',
    DateTime? createdAt,
  }) async {
    registrations.add(
      _Registration(
        bytes: imageBytes,
        saveToLocal: saveToLocal,
        replaceCurrentDisplay: replaceCurrentDisplay,
        embedNaiMetadata: embedNaiMetadata,
      ),
    );
    final id = 'registered-${registrations.length}';
    final file = File('${_directory.path}/gallery/$id.png')
      ..createSync(recursive: true)
      ..writeAsBytesSync(imageBytes);
    return GeneratedImage(
      id: id,
      bytes: imageBytes,
      width: 1664,
      height: 2432,
      filePath: file.path,
    );
  }
}

final class _BytesResolver extends AgentResourceResolver {
  _BytesResolver(super.ref, this._bytes);

  final Uint8List _bytes;
  int reads = 0;
  Future<void> Function()? beforeResolve;

  @override
  Future<ResolvedAgentResource?> resolve(
    AgentChatResourceReference requested,
  ) async {
    reads++;
    await beforeResolve?.call();
    return ResolvedAgentResource(
      reference: requested,
      label: 'source',
      bytes: _bytes,
    );
  }
}
