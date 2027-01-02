import 'dart:async';
import 'dart:math' as math;
import 'package:supabase_flutter/supabase_flutter.dart';

enum MixerRole { hostOperator, cameraNode }
enum UploadMode { smartLowData, allClips }

class MixerCamSlot {
  final int slot;
  String label, deviceId;
  bool online, recording, onAir;
  int lastSeenMs, uploadedClips, skippedClips;
  MixerCamSlot({
    required this.slot, required this.label, this.deviceId = '',
    this.online = false, this.recording = false, this.onAir = false,
    this.lastSeenMs = 0, this.uploadedClips = 0, this.skippedClips = 0,
  });
  bool isFresh(int nowMs) => online && (nowMs - lastSeenMs) <= 12000;
}

class OnAirSegment {
  final int camSlot, startMs;
  final String label;
  int? endMs;
  String eventTag;
  OnAirSegment({required this.camSlot, required this.label, required this.startMs, this.endMs, this.eventTag = ''});
  Map<String, dynamic> toJson() => <String, dynamic>{'cam': camSlot, 'label': label, 'startMs': startMs, 'endMs': endMs ?? startMs, 'event': eventTag};
}

class BallClipPlan {
  final String ballId, eventTag;
  final UploadMode mode;
  final Set<int> targetSlots;
  final int markedAtMs;
  const BallClipPlan({required this.ballId, required this.eventTag, required this.mode, required this.targetSlots, required this.markedAtMs});
  bool get isBigEvent => eventTag == '4' || eventTag == '6' || eventTag == 'W' || eventTag == 'DRS';
  bool shouldUpload(int slot) => mode == UploadMode.allClips || isBigEvent || targetSlots.contains(slot);
  Map<String, dynamic> toJson() => <String, dynamic>{'ballId': ballId, 'event': eventTag, 'mode': mode.name, 'all': mode == UploadMode.allClips || isBigEvent, 'slots': targetSlots.toList(), 'ts': markedAtMs};
}

class VisionMixerCloud {
  static const List<String> defaultLabels = <String>['BOWLER', 'PITCH', 'MID-OFF', 'BOUNDARY', 'SQ-LEG', 'SLIP', 'KEEPER', 'LONG-ON', 'FINE-LEG', 'CROWD'];
  final List<MixerCamSlot> slots = List<MixerCamSlot>.generate(10, (int i) => MixerCamSlot(slot: i + 1, label: defaultLabels[i]));
  final List<OnAirSegment> timeline = <OnAirSegment>[];
  final Set<int> _ballTouched = <int>{};
  final StreamController<String> _logCtl = StreamController<String>.broadcast();
  final StreamController<Map<String, dynamic>> _cmdCtl = StreamController<Map<String, dynamic>>.broadcast();
  Stream<String> get logs => _logCtl.stream;
  Stream<Map<String, dynamic>> get commands => _cmdCtl.stream;

  SupabaseClient? _client;
  RealtimeChannel? _ch;
  Timer? _hb;
  String roomCode = '', myDeviceId = '';
  MixerRole role = MixerRole.hostOperator;
  UploadMode uploadMode = UploadMode.smartLowData;
  int mySlot = 1, activeCam = 1, _ballSeq = 0;
  bool connected = false, allRecording = false, scoreOverlay = true;

  String get _devId => myDeviceId.isEmpty ? (myDeviceId = 'dev_${math.Random().nextInt(999999)}') : myDeviceId;
  static String generateRoomCode() => 'CP-${1000 + math.Random().nextInt(9000)}';

  Future<bool> startHost({required SupabaseClient? client, String? code, UploadMode mode = UploadMode.smartLowData}) async {
    await leave();
    role = MixerRole.hostOperator;
    uploadMode = mode;
    roomCode = (code == null || code.trim().isEmpty) ? generateRoomCode() : code.trim().toUpperCase();
    _client = client;
    return _joinChannel();
  }

  Future<bool> joinNode({required SupabaseClient? client, required String code, required int slot, String? customLabel}) async {
    await leave();
    role = MixerRole.cameraNode;
    roomCode = code.trim().toUpperCase();
    mySlot = slot.clamp(1, 10);
    if (customLabel != null && customLabel.trim().isNotEmpty) slots[mySlot - 1].label = customLabel.trim().toUpperCase();
    _client = client;
    return _joinChannel();
  }

  Future<bool> _joinChannel() async {
    if (_client == null) { connected = false; _logCtl.add('Offline demo: Supabase keys missing'); return false; }
    final RealtimeChannel ch = _client!.channel('cricprism_$roomCode');
    ch.onBroadcast(event: 'cp_evt', callback: (Map<String, dynamic> p) => _handlePacket(p));
    ch.subscribe((status, error) {
      if (status == RealtimeSubscribeStatus.subscribed) {
        connected = true; _logCtl.add('Room $roomCode live (Supabase)'); _sendHb();
      } else if (status == RealtimeSubscribeStatus.channelError || status == RealtimeSubscribeStatus.timedOut) {
        connected = false; _logCtl.add('Room error: ${error ?? status.name}');
      }
    });
    _ch = ch;
    _hb = Timer.periodic(const Duration(seconds: 4), (_) => _sendHb());
    return true;
  }

  Future<void> _send(Map<String, dynamic> body) async {
    body['from'] = _devId; body['ts'] = DateTime.now().millisecondsSinceEpoch;
    final RealtimeChannel? ch = _ch;
    if (ch == null || !connected) return;
    await ch.sendBroadcastMessage(event: 'cp_evt', payload: body);
  }

  void _sendHb() {
    if (role == MixerRole.cameraNode) {
      final MixerCamSlot s = slots[mySlot - 1];
      _send(<String, dynamic>{'t': 'HB', 'slot': mySlot, 'label': s.label, 'rec': s.recording, 'up': s.uploadedClips, 'skip': s.skippedClips});
    } else {
      _send(<String, dynamic>{'t': 'PING', 'onAir': activeCam, 'rec': allRecording});
    }
  }

  Future<void> switchCam(int slot, {String eventTag = ''}) async {
    final int c = slot.clamp(1, 10), now = DateTime.now().millisecondsSinceEpoch;
    if (timeline.isNotEmpty && timeline.last.endMs == null) timeline.last.endMs = now;
    activeCam = c; _ballTouched.add(c);
    for (final MixerCamSlot s in slots) { s.onAir = (s.slot == c); }
    timeline.add(OnAirSegment(camSlot: c, label: slots[c - 1].label, startMs: now, eventTag: eventTag));
    _logCtl.add('ON AIR -> CAM $c (${slots[c - 1].label})');
    await _send(<String, dynamic>{'t': 'SWITCH', 'slot': c, 'tag': eventTag});
  }

  Future<void> setRecordingAll(bool rec) async {
    allRecording = rec;
    _logCtl.add(rec ? 'REC ALL sent (temp cache)' : 'STOP ALL sent');
    await _send(<String, dynamic>{'t': rec ? 'REC_ALL' : 'STOP_ALL'});
  }

  Future<BallClipPlan> markBall(String eventTag) async {
    final int now = DateTime.now().millisecondsSinceEpoch;
    _ballSeq += 1;
    final Set<int> touched = _ballTouched.isEmpty ? <int>{activeCam} : Set<int>.from(_ballTouched);
    _ballTouched.clear(); _ballTouched.add(activeCam);
    if (timeline.isNotEmpty && timeline.last.eventTag.isEmpty) timeline.last.eventTag = eventTag;
    final BallClipPlan plan = BallClipPlan(ballId: '${roomCode}_B$_ballSeq', eventTag: eventTag.toUpperCase(), mode: uploadMode, targetSlots: touched, markedAtMs: now);
    _logCtl.add((plan.isBigEvent || uploadMode == UploadMode.allClips) ? 'MARK $eventTag -> ALL cams upload' : 'MARK $eventTag -> Mode B (${touched.join(",")}) upload');
    await _send(<String, dynamic>{'t': 'MARK_BALL', ...plan.toJson()});
    return plan;
  }

  void _handlePacket(Map<String, dynamic> p) {
    if (p['from'] == _devId) return;
    final String t = (p['t'] ?? '').toString();
    final int now = DateTime.now().millisecondsSinceEpoch;
    if (t == 'HB') {
      final int i = ((p['slot'] as num?)?.toInt() ?? 0) - 1;
      if (i >= 0 && i < 10) {
        final MixerCamSlot s = slots[i];
        s.deviceId = (p['from'] ?? '').toString(); s.label = (p['label'] ?? s.label).toString();
        s.recording = p['rec'] == true; s.online = true; s.lastSeenMs = now;
        s.uploadedClips = (p['up'] as num?)?.toInt() ?? s.uploadedClips;
        s.skippedClips = (p['skip'] as num?)?.toInt() ?? s.skippedClips;
      }
    } else if (t == 'SWITCH') {
      activeCam = ((p['slot'] as num?)?.toInt() ?? 1).clamp(1, 10);
      for (final MixerCamSlot s in slots) { s.onAir = (s.slot == activeCam); }
    } else if (t == 'REC_ALL' || t == 'STOP_ALL') {
      allRecording = (t == 'REC_ALL');
      if (role == MixerRole.cameraNode) slots[mySlot - 1].recording = allRecording;
    }
    _cmdCtl.add(p);
  }

  Map<String, dynamic> exportTimelineJson() => <String, dynamic>{'room': roomCode, 'mode': uploadMode.name, 'segments': timeline.map((OnAirSegment s) => s.toJson()).toList()};

  Future<void> leave() async {
    _hb?.cancel(); _hb = null; connected = false;
    final RealtimeChannel? ch = _ch; _ch = null;
    if (ch != null && _client != null) await _client!.removeChannel(ch);
  }

  void dispose() { leave(); _logCtl.close(); _cmdCtl.close(); }
}
