import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'vision_mixer_cloud.dart';

enum ClipJobState { queued, uploading, uploadedDeleted, skippedDeleted, failed }

class ClipJob {
  final String ballId, eventTag, localPath;
  final int slot;
  String remotePath, error;
  int bytes, retries;
  ClipJobState state;
  ClipJob({
    required this.ballId, required this.eventTag, required this.slot, required this.localPath,
    this.remotePath = '', this.error = '', this.bytes = 0, this.retries = 0,
    this.state = ClipJobState.queued,
  });
}

class ClipUploadQueue {
  static const String defaultBucket = 'cricprism-clips';
  static const int maxRetries = 3;
  final String bucket;
  final List<ClipJob> jobs = <ClipJob>[];
  final StreamController<ClipJob> _ctl = StreamController<ClipJob>.broadcast();
  Stream<ClipJob> get updates => _ctl.stream;
  bool _draining = false;
  int uploadedCount = 0, skippedCount = 0, deletedLocalCount = 0, failedCount = 0, savedBytes = 0;

  ClipUploadQueue({this.bucket = defaultBucket});
  static String _safe(String v) => v.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '');

  Future<Directory> ensureTempDir() async {
    final Directory dir = Directory('${Directory.systemTemp.path}/cricprism_clips');
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  Future<String> makeTempClipPath(String roomCode, String ballId, int slot) async {
    final Directory dir = await ensureTempDir();
    return '${dir.path}/${_safe(roomCode)}_${_safe(ballId)}_c$slot.mp4';
  }

  Future<void> _deleteLocal(String path) async {
    try {
      final File f = File(path);
      if (await f.exists()) { await f.delete(); deletedLocalCount += 1; }
    } catch (_) {}
  }

  void _emit(ClipJob job) { if (!_ctl.isClosed) _ctl.add(job); }

  Future<void> handleMarkBall({
    required BallClipPlan plan, required int mySlot, required String localClipPath,
    required String roomCode, required SupabaseClient? client, MixerCamSlot? slotRef,
  }) async {
    final File f = File(localClipPath);
    final int size = await f.exists() ? await f.length() : 0;
    final ClipJob job = ClipJob(ballId: plan.ballId, eventTag: plan.eventTag, slot: mySlot, localPath: localClipPath, bytes: size);
    jobs.add(job);
    if (!plan.shouldUpload(mySlot)) {
      await _deleteLocal(localClipPath);
      job.state = ClipJobState.skippedDeleted;
      skippedCount += 1; savedBytes += size;
      if (slotRef != null) slotRef.skippedClips += 1;
      _emit(job); return;
    }
    job.remotePath = '${_safe(roomCode)}/${_safe(plan.ballId)}/cam_$mySlot.mp4';
    job.state = ClipJobState.queued;
    _emit(job);
    await drain(client, slotRef: slotRef);
  }

  Future<void> drain(SupabaseClient? client, {MixerCamSlot? slotRef}) async {
    if (_draining || client == null) return;
    _draining = true;
    try {
      for (final ClipJob job in jobs) {
        if (job.state != ClipJobState.queued && !(job.state == ClipJobState.failed && job.retries < maxRetries)) continue;
        final File f = File(job.localPath);
        if (!await f.exists()) {
          job.state = ClipJobState.failed; job.error = 'Local clip missing'; failedCount += 1; _emit(job); continue;
        }
        job.state = ClipJobState.uploading; _emit(job);
        try {
          final String saved = await client.storage.from(bucket).upload(
            job.remotePath, f, fileOptions: const FileOptions(contentType: 'video/mp4', upsert: true),
          );
          if (saved.isEmpty) throw Exception('Empty upload key');
          await _deleteLocal(job.localPath);
          job.state = ClipJobState.uploadedDeleted; job.error = ''; uploadedCount += 1;
          if (slotRef != null) slotRef.uploadedClips += 1;
          _emit(job);
        } catch (e) {
          job.retries += 1; job.state = ClipJobState.failed; job.error = e.toString();
          if (job.retries >= maxRetries) failedCount += 1;
          _emit(job);
        }
      }
    } finally { _draining = false; }
  }

  Future<bool> uploadTimelineJson({
    required SupabaseClient? client, required String roomCode, required Map<String, dynamic> timeline,
  }) async {
    if (client == null || roomCode.trim().isEmpty) return false;
    try {
      final Uint8List data = Uint8List.fromList(utf8.encode(jsonEncode(timeline)));
      final String saved = await client.storage.from(bucket).uploadBinary(
        '${_safe(roomCode)}/timeline.json', data,
        fileOptions: const FileOptions(contentType: 'application/json', upsert: true),
      );
      return saved.isNotEmpty;
    } catch (_) { return false; }
  }

  Future<int> sweepStaleTempFiles({Duration maxAge = const Duration(minutes: 30)}) async {
    int removed = 0;
    try {
      final Directory dir = await ensureTempDir();
      final DateTime cutoff = DateTime.now().subtract(maxAge);
      await for (final FileSystemEntity ent in dir.list()) {
        if (ent is File && (await ent.lastModified()).isBefore(cutoff)) {
          await ent.delete(); removed += 1; deletedLocalCount += 1;
        }
      }
    } catch (_) {}
    return removed;
  }

  void dispose() { _ctl.close(); }
}
