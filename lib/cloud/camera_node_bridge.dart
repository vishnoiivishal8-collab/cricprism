import 'dart:async';
import 'dart:io';
import 'package:camera/camera.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'clip_upload_queue.dart';
import 'vision_mixer_cloud.dart';

class CameraNodeBridge {
  final VisionMixerCloud mixer;
  final ClipUploadQueue queue;
  final CameraController? Function() getCam;
  final SupabaseClient? Function() getClient;
  final Future<void> Function()? pauseStream;
  final Future<void> Function()? resumeStream;
  final Duration postRoll;
  final Duration maxSegment;

  final StreamController<String> _logCtl = StreamController<String>.broadcast();
  Stream<String> get logs => _logCtl.stream;
  StreamSubscription<dynamic>? _sub;
  Timer? _rollTimer;
  Future<void> _opChain = Future<void>.value();
  bool _pausedForRec = false;

  CameraNodeBridge({
    required this.mixer,
    required this.queue,
    required this.getCam,
    required this.getClient,
    this.pauseStream,
    this.resumeStream,
    this.postRoll = const Duration(milliseconds: 1500),
    this.maxSegment = const Duration(seconds: 45),
  });

  MixerCamSlot get _mySlotRef => mixer.slots[(mixer.mySlot - 1).clamp(0, 9)];

  void _log(String msg) {
    if (!_logCtl.isClosed) _logCtl.add(msg);
  }

  void _setSlotRec(bool v) {
    if (mixer.role == MixerRole.cameraNode) _mySlotRef.recording = v;
  }

  void attach() {
    _sub?.cancel();
    _sub = mixer.commands.listen((dynamic raw) {
      if (raw is Map) _onPacket(raw);
    });
    unawaited(queue.sweepStaleTempFiles());
  }

  Future<void> detach() async {
    _rollTimer?.cancel();
    _rollTimer = null;
    await _sub?.cancel();
    _sub = null;
    await _enqueueOp(() => _stopRec(discard: true));
  }

  void _onPacket(Map<dynamic, dynamic> p) {
    if (mixer.role != MixerRole.cameraNode) return;
    final String t = (p['t'] ?? '').toString();
    if (t == 'REC_ALL') {
      _enqueueOp(_startRec);
    } else if (t == 'STOP_ALL') {
      _enqueueOp(() => _stopRec(discard: true));
    } else if (t == 'MARK_BALL') {
      _enqueueOp(() => _handleMarkBall(p));
    } else if (t == 'SWITCH') {
      final int onAir = (p['slot'] as num?)?.toInt() ?? 0;
      if (onAir == mixer.mySlot) _log('ON AIR now (CAM ${mixer.mySlot})');
    }
  }

  Future<void> _enqueueOp(Future<void> Function() fn) {
    final Future<void> next = _opChain.then((_) => fn()).catchError((Object e) {
      _log('CamNode err: $e');
    });
    _opChain = next;
    return next;
  }

  void _armRollTimer() {
    _rollTimer?.cancel();
    _rollTimer = Timer(maxSegment, () {
      _enqueueOp(() async {
        if (mixer.role != MixerRole.cameraNode || !mixer.allRecording) return;
        final String? old = await _stopAndGetPath();
        if (old != null) await _safeDelete(old);
        await _startRec();
        _log('Idle segment rotated');
      });
    });
  }

  Future<void> _startRec() async {
    if (mixer.role != MixerRole.cameraNode) return;
    final CameraController? cam = getCam();
    if (cam == null || !cam.value.isInitialized) {
      _setSlotRec(false);
      _log('Camera ready nahi hai');
      return;
    }
    if (cam.value.isRecordingVideo) {
      _setSlotRec(true);
      return;
    }
    if (cam.value.isStreamingImages && pauseStream != null) {
      await pauseStream!();
      _pausedForRec = true;
    }
    await cam.startVideoRecording();
    _setSlotRec(true);
    _armRollTimer();
    _log('REC temp cache (CAM ${mixer.mySlot})');
  }

  Future<String?> _stopAndGetPath() async {
    final CameraController? cam = getCam();
    if (cam == null || !cam.value.isInitialized || !cam.value.isRecordingVideo) {
      _setSlotRec(false);
      return null;
    }
    final XFile f = await cam.stopVideoRecording();
    _setSlotRec(false);
    return f.path;
  }

  Future<void> _safeDelete(String path) async {
    try {
      final File f = File(path);
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }

  Future<void> _stopRec({required bool discard}) async {
    _rollTimer?.cancel();
    _rollTimer = null;
    final String? path = await _stopAndGetPath();
    if (discard && path != null && path.isNotEmpty) await _safeDelete(path);
    if (_pausedForRec && resumeStream != null) {
      _pausedForRec = false;
      try { await resumeStream!(); } catch (_) {}
    }
    _log('STOPPED (CAM ${mixer.mySlot})');
  }

  Future<void> _handleMarkBall(Map<dynamic, dynamic> p) async {
    if (mixer.role != MixerRole.cameraNode) return;
    if (postRoll > Duration.zero) await Future<void>.delayed(postRoll);
    _rollTimer?.cancel();
    final String? path = await _stopAndGetPath();
    final String ballId = (p['ballId'] ?? 'B0').toString();
    final String tag = (p['event'] ?? '').toString().toUpperCase();
    final UploadMode mode =
        p['mode'] == UploadMode.allClips.name ? UploadMode.allClips : UploadMode.smartLowData;
    final Set<int> targets = <int>{};
    final dynamic rawSlots = p['slots'];
    if (rawSlots is List) {
      for (final dynamic v in rawSlots) {
        if (v is num) targets.add(v.toInt());
      }
    }
    final int ts = (p['ts'] as num?)?.toInt() ?? DateTime.now().millisecondsSinceEpoch;
    final BallClipPlan plan = BallClipPlan(
      ballId: ballId, eventTag: tag, mode: mode, targetSlots: targets, markedAtMs: ts,
    );

    if (path != null && path.isNotEmpty) {
      final bool up = plan.shouldUpload(mixer.mySlot);
      _log(up ? 'UPLOAD $ballId ($tag)' : 'SKIP+DEL $ballId ($tag)');
      unawaited(queue.handleMarkBall(
        plan: plan, mySlot: mixer.mySlot, localClipPath: path,
        roomCode: mixer.roomCode, client: getClient(), slotRef: _mySlotRef,
      ));
    } else {
      _log('No clip for $ballId');
    }

    if (mixer.allRecording) {
      await _startRec();
    } else if (_pausedForRec && resumeStream != null) {
      _pausedForRec = false;
      try { await resumeStream!(); } catch (_) {}
    }
  }

  void dispose() {
    _rollTimer?.cancel();
    _sub?.cancel();
    _logCtl.close();
  }
}
