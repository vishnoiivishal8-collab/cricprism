// multi_cam_sync.dart
// Local Wi-Fi / hotspot multi-camera sync for CricPrism.
// Pure Dart: dart:io (+ dart:async / dart:convert from the core SDK). No packages.
//
// One phone is the HOST (CAM 1, starts the WebSocket server on port 8765, ideally
// the phone running the Wi-Fi hotspot). Up to 9 other phones JOIN as CAM 2..CAM 10
// (10 devices max including the host). Any device can fire a sync trigger
// (release / impact / highlight); the host relays it to every other device.
//
// Usage:
//   final sync = MultiCamSync();
//   final addr = await sync.startHost(name: 'Bowler end');   // HOST  -> "192.168.43.1:8765"
//   await sync.join('192.168.43.1', name: 'Side cam');       // JOIN  -> gets CAM 2..10
//   sync.events.listen((e) => print('${e.camLabel} ${e.type.name} @ ${sync.localTimeMs(e)}'));
//   sync.trigger(SyncEventType.release);
//   await sync.stop();   // sync.dispose() when the screen is destroyed

import 'dart:async';
import 'dart:convert';
import 'dart:io';

enum SyncRole { host, join }

enum SyncEventType { release, impact, highlight, angle }

enum SyncStatus { idle, hosting, connecting, connected, reconnecting, error }

class CamInfo {
  final int cam;
  final String name;
  final bool isHost;
  const CamInfo(this.cam, this.name, this.isHost);
  String get label => 'CAM $cam';
  Map<String, dynamic> toJson() => <String, dynamic>{'cam': cam, 'name': name, 'host': isHost};
}

class SyncEvent {
  final SyncEventType type;
  final int cam;

  /// Time of the event on the HOST clock (epoch ms). Use [MultiCamSync.localTimeMs]
  /// to convert it to this device's clock.
  final int ts;
  final int seq;
  final Map<String, dynamic> data;

  const SyncEvent({
    required this.type,
    required this.cam,
    required this.ts,
    required this.seq,
    this.data = const <String, dynamic>{},
  });

  String get camLabel => 'CAM $cam';

  Map<String, dynamic> toJson() => <String, dynamic>{
        'type': 'sync',
        'event': type.name,
        'cam': cam,
        'ts': ts,
        'seq': seq,
        'data': data,
      };

  static SyncEvent? fromJson(Map<String, dynamic> m, {int? cam}) {
    SyncEventType? t;
    for (final SyncEventType e in SyncEventType.values) {
      if (e.name == m['event']) t = e;
    }
    final dynamic ts = m['ts'];
    final dynamic c = cam ?? m['cam'];
    final dynamic seq = m['seq'];
    final dynamic d = m['data'];
    if (t == null || ts is! int || c is! int) return null;
    return SyncEvent(
      type: t,
      cam: c,
      ts: ts,
      seq: seq is int ? seq : 0,
      data: d is Map ? Map<String, dynamic>.from(d) : const <String, dynamic>{},
    );
  }
}

class _Peer {
  final WebSocket ws;
  final int cam;
  String name;
  _Peer(this.ws, this.cam, this.name);
}

class MultiCamSync {
  static const int port = 8765;
  static const int maxDevices = 10;

  /// Typical Android hotspot gateway address (the host phone when it runs the hotspot).
  static const String defaultHotspotIp = '192.168.43.1';

  final StreamController<SyncEvent> _eventsCtl = StreamController<SyncEvent>.broadcast();
  final StreamController<List<CamInfo>> _rosterCtl =
      StreamController<List<CamInfo>>.broadcast();
  final StreamController<SyncStatus> _statusCtl = StreamController<SyncStatus>.broadcast();

  SyncRole? _role;
  SyncStatus _status = SyncStatus.idle;
  String _statusMessage = '';
  int _cam = 0;
  String _name = 'Device';
  int _seq = 0;
  bool _stopping = false;
  bool _fatal = false;
  int _limit = maxDevices;
  int _session = 0;
  int _fails = 0;
  Timer? _welcomeTimer;
  List<String> _hostAddrs = const <String>[];
  List<CamInfo> _roster = const <CamInfo>[];

  // host side
  HttpServer? _server;
  final Map<int, _Peer> _peers = <int, _Peer>{};

  // client side
  WebSocket? _socket;
  String? _hostIp;
  int? _wantCam;
  int _offsetMs = 0;
  int _bestRtt = 1 << 30;
  int _pingCount = 0;
  Timer? _pingTimer;
  Timer? _retryTimer;

  Stream<SyncEvent> get events => _eventsCtl.stream;
  Stream<List<CamInfo>> get roster => _rosterCtl.stream;
  Stream<SyncStatus> get statusStream => _statusCtl.stream;

  SyncRole? get role => _role;
  SyncStatus get status => _status;
  String get statusMessage => _statusMessage;
  int get camNumber => _cam;
  String get camLabel => _cam == 0 ? '-' : 'CAM $_cam';
  List<CamInfo> get devices => _roster;
  int get deviceCount => _roster.length;

  int get limit => _limit;
  List<String> get hostAddresses => _hostAddrs;

  /// Estimated (host clock - local clock) in ms. 0 on the host.
  int get clockOffsetMs => _offsetMs;

  bool get isActive =>
      _role == SyncRole.host ? _server != null : (_socket != null && _status == SyncStatus.connected);

  int _nowMs() => DateTime.now().millisecondsSinceEpoch;

  /// Converts a host-clock timestamp from an event to this device's clock.
  int localTimeMs(SyncEvent e) => e.ts - _offsetMs;

  /// Private IPv4 addresses of this phone (hotspot / Wi-Fi), best candidates first.
  static Future<List<String>> localAddresses() async {
    final List<String> out = <String>[];
    try {
      final List<NetworkInterface> ifs = await NetworkInterface.list(
          type: InternetAddressType.IPv4, includeLoopback: false);
      for (final NetworkInterface i in ifs) {
        for (final InternetAddress a in i.addresses) {
          out.add(a.address);
        }
      }
    } catch (_) {}
    out.sort((String a, String b) {
      final int pa = a.startsWith('192.168.') ? 0 : 1;
      final int pb = b.startsWith('192.168.') ? 0 : 1;
      return pa.compareTo(pb);
    });
    return out;
  }

  /// Cleans user input ("http://192.168.43.1:8765 " -> "192.168.43.1"). Null if not an IPv4 address.
  static String? parseHost(String raw) {
    String s = raw.trim().toLowerCase();
    s = s.replaceFirst(RegExp(r'^[a-z]+://'), '');
    final int slash = s.indexOf('/');
    if (slash >= 0) s = s.substring(0, slash);
    final int colon = s.indexOf(':');
    if (colon >= 0) s = s.substring(0, colon);
    final Match? m = RegExp(r'^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$').firstMatch(s);
    if (m == null) return null;
    for (int i = 1; i <= 4; i++) {
      if (int.parse(m.group(i)!) > 255) return null;
    }
    return s;
  }

  /// Returns a human hint when this phone is not on the same /24 network as the host.
  static Future<String?> subnetHint(String host) async {
    final List<String> mine = await localAddresses();
    if (mine.isEmpty) return 'No Wi-Fi / hotspot connection found on this phone.';
    final List<String> hp = host.split('.');
    if (hp.length != 4) return null;
    for (final String a in mine) {
      final List<String> p = a.split('.');
      if (p.length == 4 && p[0] == hp[0] && p[1] == hp[1] && p[2] == hp[2]) return null;
    }
    return "This phone is on ${mine.first} but the host is $host - join the host phone's hotspot / same Wi-Fi.";
  }

  Future<void> _safeClose(WebSocket ws) async {
    try {
      await ws.close().timeout(const Duration(seconds: 1));
    } catch (_) {}
  }

  // ---------------------------------------------------------------- HOST

  /// Starts the server (this device becomes CAM 1). Returns "ip:port" to show to the other phones.
  Future<String> startHost({String name = 'Host', int limit = maxDevices}) async {
    await stop();
    _limit = limit < 2 ? 2 : (limit > maxDevices ? maxDevices : limit);
    _stopping = false;
    _role = SyncRole.host;
    _cam = 1;
    _name = _cleanName(name, 'Host');
    _offsetMs = 0;
    _session++;
    try {
      final HttpServer server = await HttpServer.bind(InternetAddress.anyIPv4, port);
      _server = server;
      server.listen(
        _onRequest,
        onError: (Object e) => _setStatus(SyncStatus.error, 'Server error: $e'),
      );
    } on SocketException catch (e) {
      _role = null;
      _cam = 0;
      _setStatus(SyncStatus.error, 'Cannot open port $port: ${e.message}');
      rethrow;
    }
    _publishRoster();
    final List<String> ips = await localAddresses();
    _hostAddrs = ips.map((String a) => '$a:$port').toList();
    final String addr = ips.isEmpty ? 'port $port' : '${ips.first}:$port';
    _setStatus(SyncStatus.hosting, 'Hosting on $addr');
    return addr;
  }

  Future<void> _onRequest(HttpRequest req) async {
    if (!WebSocketTransformer.isUpgradeRequest(req)) {
      req.response.statusCode = HttpStatus.upgradeRequired;
      req.response.write('CricPrism multi-cam sync');
      await req.response.close();
      return;
    }
    if (_peers.length >= _limit - 1) {
      req.response.statusCode = HttpStatus.serviceUnavailable;
      req.response.write('FULL');
      await req.response.close();
      return;
    }
    WebSocket ws;
    try {
      ws = await WebSocketTransformer.upgrade(req);
    } catch (_) {
      return;
    }
    ws.pingInterval = const Duration(seconds: 5);

    _Peer? peer;
    final Timer helloTimeout = Timer(const Duration(seconds: 4), () {
      if (peer == null) ws.close(WebSocketStatus.policyViolation);
    });

    void dropped() {
      helloTimeout.cancel();
      final _Peer? p = peer;
      if (p != null && _peers[p.cam] == p) {
        _peers.remove(p.cam);
        _publishRoster();
      }
    }

    ws.listen(
      (dynamic data) {
        final Map<String, dynamic>? msg = _decode(data);
        if (msg == null) return;
        final _Peer? p = peer;
        if (p == null) {
          if (msg['type'] != 'hello') return;
          final int? cam = _assignCam(msg['want']);
          if (cam == null) {
            _send(ws, <String, dynamic>{'type': 'full'});
            ws.close(WebSocketStatus.policyViolation);
            return;
          }
          helloTimeout.cancel();
          final _Peer created = _Peer(ws, cam, _cleanName(msg['name'], 'CAM $cam'));
          peer = created;
          _peers[cam] = created;
          _send(ws, <String, dynamic>{'type': 'welcome', 'cam': cam, 'max': maxDevices});
          _publishRoster();
          return;
        }
        _onHostMessage(p, msg);
      },
      onDone: dropped,
      onError: (Object _) => dropped(),
      cancelOnError: true,
    );
  }

  int? _assignCam(dynamic want) {
    if (want is int && want >= 2 && want <= _limit && !_peers.containsKey(want)) {
      return want;
    }
    for (int c = 2; c <= _limit; c++) {
      if (!_peers.containsKey(c)) return c;
    }
    return null;
  }

  void _onHostMessage(_Peer p, Map<String, dynamic> m) {
    switch (m['type']) {
      case 'hello':
        p.name = _cleanName(m['name'], 'CAM ${p.cam}');
        _publishRoster();
        break;
      case 'ping':
        _send(p.ws, <String, dynamic>{'type': 'pong', 't0': m['t0'], 'th': _nowMs()});
        break;
      case 'sync':
        final SyncEvent? ev = SyncEvent.fromJson(m, cam: p.cam);
        if (ev == null) return;
        _emit(_eventsCtl, ev);
        _broadcast(ev.toJson(), exceptCam: p.cam);
        break;
    }
  }

  void _publishRoster() {
    final List<CamInfo> list = <CamInfo>[CamInfo(1, _name, true)];
    final List<int> keys = _peers.keys.toList()..sort();
    for (final int k in keys) {
      list.add(CamInfo(k, _peers[k]!.name, false));
    }
    _setRoster(list);
    _broadcast(<String, dynamic>{
      'type': 'roster',
      'devices': list.map((CamInfo c) => c.toJson()).toList(),
    });
  }

  void _broadcast(Map<String, dynamic> msg, {int? exceptCam}) {
    final String text = jsonEncode(msg);
    for (final _Peer p in _peers.values.toList()) {
      if (p.cam == exceptCam) continue;
      try {
        p.ws.add(text);
      } catch (_) {}
    }
  }

  // ---------------------------------------------------------------- JOIN

  /// Joins a host as a camera. [preferredCam] (2..10) is honoured if that slot is free,
  /// otherwise the host assigns the first free CAM number.
  Future<void> join(String hostIp, {String name = 'Cam', int? preferredCam}) async {
    await stop();
    final String? host = parseHost(hostIp);
    if (host == null) {
      _setStatus(SyncStatus.error, 'Enter the host IP like 192.168.43.1');
      return;
    }
    _session++;
    _fails = 0;
    _stopping = false;
    _fatal = false;
    _role = SyncRole.join;
    _name = _cleanName(name, 'Cam');
    _hostIp = host;
    _wantCam = preferredCam;
    _offsetMs = 0;
    await _connect();
  }

  Future<void> _connect() async {
    final String? ip = _hostIp;
    final int sid = _session;
    if (ip == null || ip.isEmpty || _stopping || _fatal || _role != SyncRole.join) return;
    if (_status != SyncStatus.reconnecting) {
      _setStatus(SyncStatus.connecting, 'Connecting to $ip:$port ...');
    }
    try {
      final WebSocket ws =
          await WebSocket.connect('ws://$ip:$port').timeout(const Duration(seconds: 5));
      if (_stopping || sid != _session) {
        unawaited(_safeClose(ws));
        return;
      }
      ws.pingInterval = const Duration(seconds: 5);
      _socket = ws;
      _send(ws, <String, dynamic>{'type': 'hello', 'name': _name, 'want': _wantCam});
      ws.listen(
        _onClientMessage,
        onDone: () => _onClientClosed(ws, sid),
        onError: (Object _) => _onClientClosed(ws, sid),
        cancelOnError: true,
      );
      // The host must answer with "welcome" quickly, otherwise treat it as a dead link.
      _welcomeTimer?.cancel();
      _welcomeTimer = Timer(const Duration(seconds: 4), () {
        if (sid == _session && _status != SyncStatus.connected) unawaited(_safeClose(ws));
      });
      _startPing();
    } catch (_) {
      if (_stopping || sid != _session) return;
      _socket = null;
      await _failed(sid, 'Cannot reach $ip:$port.');
    }
  }

  /// Counts a failed attempt; after 5 failures falls back to single-phone mode.
  Future<void> _failed(int sid, String what) async {
    _fails++;
    final String? ip = _hostIp;
    final String? hint = ip == null ? null : await subnetHint(ip);
    if (_stopping || sid != _session) return;
    if (_fails >= 5) {
      await stop();
      _setStatus(SyncStatus.idle, 'Host unreachable - single-phone mode. ${hint ?? ''}'.trim());
      return;
    }
    _setStatus(SyncStatus.error, '$what ${hint ?? 'Same Wi-Fi / hotspot?'} (try $_fails/5)');
    _retryTimer?.cancel();
    _retryTimer = Timer(const Duration(seconds: 3), _connect);
  }

  void _onClientMessage(dynamic data) {
    final Map<String, dynamic>? m = _decode(data);
    if (m == null) return;
    switch (m['type']) {
      case 'welcome':
        final dynamic c = m['cam'];
        if (c is int) {
          _fails = 0;
          _welcomeTimer?.cancel();
          _cam = c;
          _setStatus(SyncStatus.connected, 'Connected as CAM $c');
        }
        break;
      case 'full':
        _fatal = true;
        _setStatus(SyncStatus.error, 'Session full (host limit reached)');
        break;
      case 'roster':
        final dynamic d = m['devices'];
        if (d is List) {
          final List<CamInfo> list = <CamInfo>[];
          for (final dynamic e in d) {
            if (e is Map && e['cam'] is int) {
              list.add(CamInfo(e['cam'] as int, _cleanName(e['name'], 'CAM ${e['cam']}'),
                  e['host'] == true));
            }
          }
          _setRoster(list);
        }
        break;
      case 'pong':
        final dynamic t0 = m['t0'];
        final dynamic th = m['th'];
        if (t0 is int && th is int) {
          final int rtt = _nowMs() - t0;
          if (rtt <= _bestRtt + 5) {
            if (rtt < _bestRtt) _bestRtt = rtt;
            _offsetMs = th - (t0 + rtt ~/ 2);
          }
        }
        break;
      case 'sync':
        final SyncEvent? ev = SyncEvent.fromJson(m);
        if (ev != null) _emit(_eventsCtl, ev);
        break;
    }
  }

  void _onClientClosed(WebSocket ws, int sid) {
    if (_socket == ws) _socket = null;
    _pingTimer?.cancel();
    _welcomeTimer?.cancel();
    if (_stopping || _fatal || sid != _session || _role != SyncRole.join) return;
    _cam = 0;
    _setRoster(const <CamInfo>[]);
    unawaited(_failed(sid, 'Connection lost.'));
  }

  void _startPing() {
    _pingTimer?.cancel();
    _pingCount = 0;
    _bestRtt = 1 << 30;
    _sendPing();
    _pingTimer = Timer.periodic(const Duration(seconds: 2), (Timer t) => _sendPing());
  }

  void _sendPing() {
    _pingCount++;
    if (_pingCount % 20 == 0) _bestRtt = 1 << 30;
    _send(_socket, <String, dynamic>{'type': 'ping', 't0': _nowMs()});
  }

  // ------------------------------------------------------------- TRIGGERS

  /// Fires a sync trigger from this device. Returns the event (also delivered to
  /// this device's own [events] stream), or null if not connected.
  SyncEvent? trigger(SyncEventType type, {Map<String, dynamic>? data}) {
    if (!isActive) return null;
    final SyncEvent ev = SyncEvent(
      type: type,
      cam: _cam,
      ts: _nowMs() + _offsetMs,
      seq: ++_seq,
      data: data ?? const <String, dynamic>{},
    );
    if (_role == SyncRole.host) {
      _broadcast(ev.toJson());
    } else {
      _send(_socket, ev.toJson());
    }
    _emit(_eventsCtl, ev);
    return ev;
  }

  // ------------------------------------------------------------ LIFECYCLE

  Future<void> stop() async {
    _stopping = true;
    _fatal = false;
    _session++;
    _pingTimer?.cancel();
    _retryTimer?.cancel();
    _welcomeTimer?.cancel();
    final WebSocket? s = _socket;
    _socket = null;
    final HttpServer? srv = _server;
    _server = null;
    final List<_Peer> peers = _peers.values.toList();
    _peers.clear();
    // Never await a close handshake with a dead peer: it can hang the UI.
    if (s != null) unawaited(_safeClose(s));
    for (final _Peer p in peers) {
      unawaited(_safeClose(p.ws));
    }
    if (srv != null) {
      try {
        await srv.close(force: true).timeout(const Duration(seconds: 2));
      } catch (_) {}
    }
    _role = null;
    _cam = 0;
    _offsetMs = 0;
    _hostAddrs = const <String>[];
    _setRoster(const <CamInfo>[]);
    _setStatus(SyncStatus.idle, '');
  }

  Future<void> dispose() async {
    await stop();
    await _eventsCtl.close();
    await _rosterCtl.close();
    await _statusCtl.close();
  }

  // -------------------------------------------------------------- HELPERS

  void _setStatus(SyncStatus s, String msg) {
    _status = s;
    _statusMessage = msg;
    _emit(_statusCtl, s);
  }

  void _setRoster(List<CamInfo> list) {
    _roster = list;
    _emit(_rosterCtl, list);
  }

  void _emit<T>(StreamController<T> c, T v) {
    if (!c.isClosed) c.add(v);
  }

  void _send(WebSocket? ws, Map<String, dynamic> m) {
    try {
      ws?.add(jsonEncode(m));
    } catch (_) {}
  }

  Map<String, dynamic>? _decode(dynamic data) {
    if (data is! String) return null;
    try {
      final dynamic d = jsonDecode(data);
      if (d is Map) return Map<String, dynamic>.from(d);
    } catch (_) {}
    return null;
  }

  String _cleanName(dynamic n, String fallback) {
    if (n is! String) return fallback;
    final String t = n.trim();
    if (t.isEmpty) return fallback;
    return t.length > 24 ? t.substring(0, 24) : t;
  }
}
