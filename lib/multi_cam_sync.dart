import 'dart:async';
import 'dart:convert';
import 'dart:io';

enum SyncRole { host, join }
enum SyncEventType { release, impact, highlight }

class SyncEvent {
  final SyncEventType type;
  final int cam;
  final int ts;
  const SyncEvent({required this.type, required this.cam, required this.ts});
  String get camLabel => 'CAM $cam';
  Map<String, dynamic> toJson() => {'type': 'sync', 'event': type.name, 'cam': cam, 'ts': ts};
  static SyncEvent? fromJson(Map<String, dynamic> m, {int? cam}) {
    final t = SyncEventType.values.where((e) => e.name == m['event']).firstOrNull;
    final ts = m['ts'], c = cam ?? m['cam'];
    if (t == null || ts is! int || c is! int) return null;
    return SyncEvent(type: t, cam: c, ts: ts);
  }
}

class MultiCamSync {
  static const int port = 8765;
  static const int maxDevices = 10;
  static const String defaultHotspotIp = '192.168.43.1';

  final _eventsCtl = StreamController<SyncEvent>.broadcast();
  final _statusCtl = StreamController<String>.broadcast();
  Stream<SyncEvent> get events => _eventsCtl.stream;
  Stream<String> get statusStream => _statusCtl.stream;

  SyncRole? _role;
  String statusMessage = '';
  int _cam = 0;
  HttpServer? _server;
  final Map<int, WebSocket> _peers = {};
  WebSocket? _socket;

  int get deviceCount => _role == SyncRole.host ? _peers.length + 1 : (_socket != null ? 1 : 0);
  int localTimeMs(SyncEvent e) => e.ts;

  Future<String> startHost() async {
    await stop();
    _role = SyncRole.host;
    _cam = 1;
    _server = await HttpServer.bind(InternetAddress.anyIPv4, port);
    _server!.listen((req) async {
      if (!WebSocketTransformer.isUpgradeRequest(req) || _peers.length >= maxDevices - 1) {
        req.response.statusCode = 503;
        await req.response.close();
        return;
      }
      final ws = await WebSocketTransformer.upgrade(req);
      int cam = 2;
      while (_peers.containsKey(cam)) cam++;
      _peers[cam] = ws;
      ws.add(jsonEncode({'type': 'welcome', 'cam': cam}));
      _setStatus('HOSTING on $defaultHotspotIp:$port ($deviceCount/10)');
      ws.listen((data) {
        final m = jsonDecode(data as String) as Map<String, dynamic>;
        final ev = SyncEvent.fromJson(m, cam: cam);
        if (ev != null) {
          _eventsCtl.add(ev);
          for (final p in _peers.entries) {
            if (p.key != cam) p.value.add(jsonEncode(ev.toJson()));
          }
        }
      }, onDone: () {
        _peers.remove(cam);
        _setStatus('HOSTING ($deviceCount/10)');
      });
    });
    _setStatus('HOSTING on $defaultHotspotIp:$port (1/10)');
    return '$defaultHotspotIp:$port';
  }

  Future<void> join(String ip) async {
    await stop();
    _role = SyncRole.join;
    _setStatus('Connecting to $ip:$port...');
    try {
      _socket = await WebSocket.connect('ws://${ip.trim()}:$port').timeout(const Duration(seconds: 5));
      _socket!.listen((data) {
        final m = jsonDecode(data as String) as Map<String, dynamic>;
        if (m['type'] == 'welcome') {
          _cam = m['cam'] as int;
          _setStatus('Connected as CAM $_cam');
        } else {
          final ev = SyncEvent.fromJson(m);
          if (ev != null) _eventsCtl.add(ev);
        }
      }, onDone: () => _setStatus('Disconnected'));
    } catch (_) {
      _setStatus('Failed to connect to $ip');
    }
  }

  void trigger(SyncEventType type) {
    final ev = SyncEvent(type: type, cam: _cam, ts: DateTime.now().millisecondsSinceEpoch);
    final msg = jsonEncode(ev.toJson());
    if (_role == SyncRole.host) {
      for (final ws in _peers.values) ws.add(msg);
    } else {
      _socket?.add(msg);
    }
    _eventsCtl.add(ev);
  }

  Future<void> stop() async {
    await _socket?.close();
    _socket = null;
    for (final ws in _peers.values) await ws.close();
    _peers.clear();
    await _server?.close(force: true);
    _server = null;
    _role = null;
    _cam = 0;
    _setStatus('Stopped');
  }

  void _setStatus(String s) {
    statusMessage = s;
    if (!_statusCtl.isClosed) _statusCtl.add(s);
  }

  Future<void> dispose() async {
    await stop();
    await _eventsCtl.close();
    await _statusCtl.close();
  }
}
