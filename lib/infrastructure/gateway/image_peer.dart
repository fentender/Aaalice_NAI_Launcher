import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

class ComputerOffline implements Exception {
  const ComputerOffline();
}

/// 二维码中的证书指纹和配对密钥只在两端使用。
class ImagePair {
  const ImagePair(this.host, this.pin, this.key);

  final String host;
  final String pin;
  final String key;

  String get address => 'theworld://$host';
  String get code => '$pin/$key';

  static ImagePair? parse(String raw) {
    final match = RegExp(
      r'^theworld://([0-9.]+)/([0-9a-f]{64})/([0-9a-f]{64})$',
    ).firstMatch(raw);
    if (match == null || InternetAddress.tryParse(match[1]!) == null) {
      return null;
    }
    return ImagePair(match[1]!, match[2]!, match[3]!);
  }

  String sign(String value) =>
      Hmac(sha256, utf8.encode(key)).convert(utf8.encode(value)).toString();
}

/// 将已有生图 API 的请求按顺序发到同一条可靠数据通道。
class ImagePeer implements HttpClientAdapter {
  ImagePeer(this.pair);

  final ImagePair pair;
  Future<void> _tail = Future.value();
  _Link? _link;
  bool _closed = false;
  Timer? _idle;

  bool? get relayed => _link?.open == true ? _link!.relayed : null;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final previous = _tail;
    final done = Completer<void>();
    _tail = done.future;
    await previous;
    _idle?.cancel();
    try {
      if (_closed) throw const SocketException('Closed');
      if (_link?.open != true) {
        await _disconnect();
        final link = _link = _Link(pair);
        await link.connect();
      }
      final response = await _link!.exchange(options, requestStream);
      _idle = Timer(const Duration(minutes: 3), _disconnect);
      return response;
    } catch (error, stack) {
      // 插件在连接断开时可能抛出字符串。失败的提交不能自动重发。
      await _disconnect();
      if (error is Error) rethrow;
      throw DioException(
        requestOptions: options,
        error: error,
        stackTrace: stack,
        type: DioExceptionType.connectionError,
        message: error.toString(),
      );
    } finally {
      done.complete();
    }
  }

  Future<void> _disconnect() async {
    final link = _link;
    _link = null;
    await link?.dispose();
  }

  @override
  void close({bool force = false}) {
    _closed = true;
    _idle?.cancel();
    unawaited(_disconnect());
  }
}

class _Link {
  _Link(this.pair);

  static const _open = RTCDataChannelState.RTCDataChannelOpen;
  static const _chunk = 16384;
  static const _limit = 48 * 1024 * 1024;
  final ImagePair pair;
  RTCPeerConnection? _pc;
  RTCDataChannel? _channel;
  StreamIterator<RTCDataChannelMessage>? _responses;
  bool? relayed;

  bool get open => _channel?.state == _open;

  Future<void> connect() async {
    final client = HttpClient(context: SecurityContext(withTrustedRoots: false))
      ..connectionTimeout = const Duration(seconds: 12)
      ..badCertificateCallback = (cert, host, port) =>
          host == pair.host &&
          port == 8443 &&
          sha256.convert(cert.der).toString() == pair.pin;
    WebSocket? socket;
    try {
      socket = await WebSocket.connect(
        'wss://${pair.host}:8443/phone',
        customClient: client,
        headers: {'Authorization': 'Bearer ${pair.sign('signal')}'},
      ).timeout(const Duration(seconds: 16));
      final messages = StreamIterator<dynamic>(socket);
      final hello = await _signal(messages);
      final id = hello['id'] as String;
      final pc = _pc = await createPeerConnection({
        'iceServers': [
          {'urls': 'stun:${pair.host}:3478'},
          {
            'urls': [
              'turn:${pair.host}:3478?transport=udp',
              'turn:${pair.host}:3478?transport=tcp',
            ],
            'username': hello['username'],
            'credential': hello['credential'],
          },
        ],
      });
      final channel = _channel = await pc.createDataChannel(
        'theworld-v1',
        RTCDataChannelInit(),
      );
      // 原生消息流是广播流，直连时应答可能早于 send 返回。
      final inbox = StreamController<RTCDataChannelMessage>();
      channel.onMessage = inbox.add;
      channel.onDataChannelState = (state) {
        if (state == RTCDataChannelState.RTCDataChannelClosed) {
          inbox.close();
        }
      };
      _responses = StreamIterator(inbox.stream);
      final sdp = await _offer(pc);
      socket.add(
        jsonEncode({
          'id': id,
          'sdp': sdp,
          'mac': pair.sign('offer:$id:$sdp'),
          'transport': sdp.contains(' typ relay') && !sdp.contains(' typ srflx')
              ? 'tcp'
              : 'udp',
        }),
      );
      final answer = await _signal(messages);
      final remote = answer['sdp'] as String;
      if (answer['id'] != id ||
          pair.sign('answer:$id:$remote') != answer['mac']) {
        throw const FormatException('Invalid peer signature');
      }
      await pc.setRemoteDescription(RTCSessionDescription(remote, 'answer'));
      if (!open) {
        await channel.stateChangeStream
            .firstWhere((s) => s == _open)
            .timeout(const Duration(seconds: 30));
      }
    } finally {
      await socket?.close();
      client.close(force: true);
    }
  }

  Future<Map<String, dynamic>> _signal(StreamIterator<dynamic> messages) async {
    if (!await messages.moveNext().timeout(const Duration(seconds: 25))) {
      throw const SocketException('Signaling disconnected');
    }
    final message =
        jsonDecode(messages.current as String) as Map<String, dynamic>;
    if (message['error'] == 'offline') {
      throw const ComputerOffline();
    }
    return message;
  }

  Future<String> _offer(RTCPeerConnection pc) async {
    final gathered = Completer<void>();
    // 已有公网映射和中继时，其他不可用网卡不必阻塞协商。
    var mapped = false;
    var relayed = false;
    pc.onIceCandidate = (candidate) {
      final value = candidate.candidate;
      if (value == null) return;
      mapped |= value.contains(' typ srflx');
      relayed |= value.contains(' typ relay');
      if (mapped && relayed && !gathered.isCompleted) gathered.complete();
    };
    pc.onIceGatheringState = (state) {
      if (state == RTCIceGatheringState.RTCIceGatheringStateComplete &&
          !gathered.isCompleted) {
        gathered.complete();
      }
    };
    // 生图通道只传输数据，关闭插件默认的音视频接收协商。
    final offer = await pc.createOffer({
      'mandatory': {'OfferToReceiveAudio': false, 'OfferToReceiveVideo': false},
    });
    await pc.setLocalDescription(offer);
    // 移动网络上 UDP 可能被拦截，到时使用已收集到的 TCP 中继候选。
    await gathered.future.timeout(const Duration(seconds: 8), onTimeout: () {});
    final sdp = (await pc.getLocalDescription())!.sdp!;
    if (!sdp.contains('a=candidate:')) {
      throw const SocketException('ICE failed');
    }
    return sdp;
  }

  Future<void> _updateRoute() async {
    final stats = await _pc!.getStats();
    final selected = stats
        .where((s) => s.type == 'transport')
        .map((s) => s.values['selectedCandidatePairId'])
        .nonNulls
        .firstOrNull;
    final route = stats.where((s) => s.id == selected).firstOrNull;
    if (route == null) return;
    final ends = stats.where(
      (s) =>
          s.id == route.values['localCandidateId'] ||
          s.id == route.values['remoteCandidateId'],
    );
    if (ends.length == 2) {
      relayed = ends.any((s) => s.values['candidateType'] == 'relay');
    }
  }

  Future<ResponseBody> exchange(
    RequestOptions options,
    Stream<Uint8List>? stream,
  ) async {
    final channel = _channel!;
    final size = int.parse(
      options.headers[Headers.contentLengthHeader]?.toString() ?? '0',
    );
    if (size > _limit) throw const FormatException('Request > 48 MiB');
    final ifNoneMatch = options.headers['If-None-Match']?.toString();
    await channel.send(
      RTCDataChannelMessage(
        jsonEncode({
          'method': options.method,
          'path': options.path,
          'size': size,
          if (ifNoneMatch != null && ifNoneMatch.isNotEmpty)
            'if_none_match': ifNoneMatch,
        }),
      ),
    );
    if (stream != null) {
      await for (final bytes in stream) {
        for (var i = 0; i < bytes.length; i += _chunk) {
          while (await channel.getBufferedAmount() > 262144) {
            if (!open) throw const SocketException('WebRTC disconnected');
            await Future<void>.delayed(const Duration(milliseconds: 20));
          }
          await channel.send(
            RTCDataChannelMessage.fromBinary(
              Uint8List.sublistView(bytes, i, min(i + _chunk, bytes.length)),
            ),
          );
        }
      }
    }
    final header = await _read();
    if (header.isBinary) {
      throw const FormatException('Missing image response header');
    }
    final meta = jsonDecode(header.text) as Map<String, dynamic>;
    final length = meta['size'] as int;
    if (length < 0 || length > _limit) {
      throw const FormatException('Invalid image length');
    }
    final output = BytesBuilder(copy: false);
    while (output.length < length) {
      final chunk = await _read();
      if (!chunk.isBinary ||
          chunk.binary.isEmpty ||
          output.length + chunk.binary.length > length) {
        throw const FormatException('Invalid image chunk');
      }
      output.add(chunk.binary);
    }
    if (options.path == '/models' ||
        options.path.startsWith('/images/') ||
        relayed == null) {
      await _updateRoute();
    }
    final etag = meta['etag'];
    return ResponseBody.fromBytes(
      output.takeBytes(),
      meta['status'] as int,
      headers: {
        Headers.contentTypeHeader: [meta['type'] as String],
        if (etag is String && etag.isNotEmpty) 'etag': [etag],
      },
    );
  }

  Future<RTCDataChannelMessage> _read() async {
    final responses = _responses!;
    if (!await responses.moveNext().timeout(const Duration(seconds: 75))) {
      throw const SocketException('WebRTC disconnected');
    }
    return responses.current;
  }

  Future<void> dispose() async {
    await _responses?.cancel();
    await _pc?.dispose();
  }
}
