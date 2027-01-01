import 'dart:typed_data';
import 'package:flutter/services.dart' show rootBundle;
import 'package:image/image.dart' as img;
import 'package:tflite_flutter/tflite_flutter.dart';
import 'package:get_thumbnail_video/video_thumbnail.dart';
import 'package:get_thumbnail_video/index.dart';
import 'ball_tracker.dart';

class _BallCand {
  final double x;
  final double y;
  final double tSec;
  final double conf;
  const _BallCand(this.x, this.y, this.tSec, this.conf);
}

class VideoAiTracker {
  /// Pro AI Ball Tracker:
  /// - Smart Auto-Step (50ms short / 80ms mid / 120ms long)
  /// - Multi-candidate NMS per frame
  /// - Stationary ball filter (ignores extra balls on ground)
  /// - Smooth motion tracking + real bounce-point detection
  static Future<TrackedDelivery?> analyze({
    required String videoPath,
    required PitchCalibration cal,
    required int durationMs,
    int? stepMs,
    void Function(String status)? onProgress,
  }) async {
    onProgress?.call('Loading Pro AI model...');
    final Interpreter interpreter =
        await Interpreter.fromAsset('assets/ball_detect.tflite');
    try {
      final inShape = interpreter.getInputTensor(0).shape;
      final outShape = interpreter.getOutputTensor(0).shape;
      final bool isNhwc = inShape[3] == 3;
      final int inH = isNhwc ? inShape[1] : inShape[2];
      final int inW = isNhwc ? inShape[2] : inShape[3];

      final int endMs = durationMs > 4000 ? 4000 : durationMs;
      final int effectiveStep = (stepMs != null && stepMs > 0 && stepMs != 40)
          ? stepMs
          : (endMs <= 1800 ? 50 : (endMs <= 3000 ? 80 : 120));

      final List<List<_BallCand>> frameCands = <List<_BallCand>>[];
      double maxConfSeen = 0.0;

      int count = 0;
      final int total = ((endMs) / effectiveStep).ceil();

      for (int ms = 0; ms < endMs; ms += effectiveStep) {
        count++;
        onProgress?.call('Pro AI scan $count/$total (${effectiveStep}ms)...');
        final Uint8List? jpg = await VideoThumbnail.thumbnailData(
          video: videoPath,
          imageFormat: ImageFormat.JPEG,
          timeMs: ms,
          maxWidth: inW,
          quality: 75,
        );
        if (jpg == null) continue;

        final img.Image? decoded = img.decodeJpg(jpg);
        if (decoded == null) continue;

        final img.Image resized =
            img.copyResize(decoded, width: inW, height: inH);

        final input = isNhwc
            ? List.generate(
                1,
                (_) => List.generate(
                  inH,
                  (y) => List.generate(
                    inW,
                    (x) {
                      final p = resized.getPixel(x, y);
                      return [p.r / 255.0, p.g / 255.0, p.b / 255.0];
                    },
                  ),
                ),
              )
            : List.generate(
                1,
                (_) => List.generate(
                  3,
                  (c) => List.generate(
                    inH,
                    (y) => List.generate(
                      inW,
                      (x) {
                        final p = resized.getPixel(x, y);
                        return (c == 0 ? p.r : (c == 1 ? p.g : p.b)) / 255.0;
                      },
                    ),
                  ),
                ),
              );

        final int d1 = outShape[1];
        final int d2 = outShape[2];
        final output = List.generate(
          1,
          (_) => List.generate(d1, (_) => List.filled(d2, 0.0)),
        );

        interpreter.run(input, output);

        final bool channelsFirst = d1 < d2;
        final int channels = channelsFirst ? d1 : d2;
        final int n = channelsFirst ? d2 : d1;

        final List<_BallCand> raw = <_BallCand>[];
        for (int i = 0; i < n; i++) {
          double conf = 0.0;
          for (int c = 4; c < channels; c++) {
            final double v =
                channelsFirst ? output[0][c][i] : output[0][i][c];
            if (v > conf) conf = v;
          }
          if (conf > maxConfSeen) maxConfSeen = conf;
          if (conf >= 0.18) {
            final double cx =
                channelsFirst ? output[0][0][i] : output[0][i][0];
            final double cy =
                channelsFirst ? output[0][1][i] : output[0][i][1];
            final double nx = cx > 1.5 ? cx / inW : cx;
            final double ny = cy > 1.5 ? cy / inH : cy;
            if (nx >= 0.0 && nx <= 1.0 && ny >= 0.0 && ny <= 1.0) {
              raw.add(_BallCand(nx, ny, ms / 1000.0, conf));
            }
          }
        }

        // NMS: keep top 6 distinct balls per frame
        raw.sort((a, b) => b.conf.compareTo(a.conf));
        final List<_BallCand> kept = <_BallCand>[];
        for (final _BallCand c in raw) {
          bool dup = false;
          for (final _BallCand k in kept) {
            final double dx = c.x - k.x;
            final double dy = c.y - k.y;
            if (dx * dx + dy * dy < 0.0016) {
              dup = true;
              break;
            }
          }
          if (!dup) {
            kept.add(c);
            if (kept.length >= 6) break;
          }
        }
        if (kept.isNotEmpty) {
          frameCands.add(kept);
        }
      }

      bool isStationary(_BallCand target) {
        if (frameCands.length < 4) return false;
        int sameSpotFrames = 0;
        for (final List<_BallCand> fc in frameCands) {
          for (final _BallCand other in fc) {
            final double dx = target.x - other.x;
            final double dy = target.y - other.y;
            if (dx * dx + dy * dy < 0.0005) {
              sameSpotFrames++;
              break;
            }
          }
        }
        return sameSpotFrames >= 3 &&
            sameSpotFrames >= (frameCands.length * 0.45);
      }

      // Smooth moving ball track
      final List<_BallCand> track = <_BallCand>[];
      for (final List<_BallCand> fc in frameCands) {
        final List<_BallCand> moving =
            fc.where((c) => !isStationary(c)).toList();
        if (moving.isEmpty) continue;

        _BallCand? chosen;
        if (track.isEmpty) {
          chosen = moving.first;
        } else {
          final _BallCand prev = track.last;
          final double dt =
              (moving.first.tSec - prev.tSec).clamp(0.02, 2.0).toDouble();
          final double maxDistSq = (0.45 + dt * 1.4) * (0.45 + dt * 1.4);
          double bestScore = -1e9;
          for (final _BallCand c in moving) {
            final double dx = c.x - prev.x;
            final double dy = c.y - prev.y;
            final double d2 = dx * dx + dy * dy;
            if (d2 > maxDistSq) continue;
            final double score = c.conf * 2.0 - d2 * 3.0;
            if (score > bestScore) {
              bestScore = score;
              chosen = c;
            }
          }
        }
        if (chosen != null) {
          track.add(chosen);
        }
      }

      final List<_BallCand> finalCands = track.length >= 2
          ? track
          : frameCands.map((fc) => fc.first).toList();

      final List<TrackedPoint> pts = finalCands
          .map((c) => TrackedPoint(c.x, c.y, c.tSec, c.conf))
          .toList();

      if (pts.length < 2) {
        onProgress?.call(
          'Ball not found clearly (Max ${(maxConfSeen * 100).toStringAsFixed(0)}%)',
        );
        return null;
      }

      pts.sort((a, b) => a.tSec.compareTo(b.tSec));
      final TrackedPoint first = pts.first;
      final TrackedPoint last = pts.last;

      // Real bounce detection (lowest point / max y between release and impact)
      TrackedPoint? mid;
      if (finalCands.length >= 3) {
        finalCands.sort((a, b) => a.tSec.compareTo(b.tSec));
        int bounceIdx = finalCands.length ~/ 2;
        double maxY = -1.0;
        for (int i = 1; i < finalCands.length - 1; i++) {
          if (finalCands[i].y > maxY) {
            maxY = finalCands[i].y;
            bounceIdx = i;
          }
        }
        final _BallCand b = finalCands[bounceIdx];
        mid = TrackedPoint(b.x, b.y, b.tSec, b.conf);
      }

      onProgress?.call('Pro AI tracked ${pts.length} ball points!');
      return BallTracker.fromMarks(
        cal,
        release: MarkPoint(first.x, first.y, first.tSec),
        bounce: mid != null ? MarkPoint(mid.x, mid.y, mid.tSec) : null,
        impact: MarkPoint(last.x, last.y, last.tSec),
      );
    } finally {
      interpreter.close();
    }
  }
}
