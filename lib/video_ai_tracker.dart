import 'dart:typed_data';
import 'package:flutter/services.dart' show rootBundle;
import 'package:image/image.dart' as img;
import 'package:tflite_flutter/tflite_flutter.dart';
import 'package:get_thumbnail_video/video_thumbnail.dart';
import 'package:get_thumbnail_video/index.dart';
import 'ball_tracker.dart';

class VideoAiTracker {
  /// Video ke [startMs]..[endMs] range se har [stepMs] par frame nikal kar
  /// ball_detect.tflite (YOLOv8n) se auto-track karta hai.
  static Future<TrackedDelivery?> analyze({
    required String videoPath,
    required PitchCalibration cal,
    required int durationMs,
    int stepMs = 40,
    void Function(String status)? onProgress,
  }) async {
    onProgress?.call('Loading AI model...');
    final Interpreter interpreter =
        await Interpreter.fromAsset('assets/ball_detect.tflite');
    try {
      final inShape = interpreter.getInputTensor(0).shape;
      final outShape = interpreter.getOutputTensor(0).shape;
      final int inH = inShape[1];
      final int inW = inShape[2];
      final bool isNhwc = inShape[3] == 3;

      final List<TrackedPoint> pts = <TrackedPoint>[];
      double maxConfSeen = 0.0;
      final int endMs = durationMs > 4000 ? 4000 : durationMs;

      int count = 0;
      final int total = ((endMs) / stepMs).ceil();

      for (int ms = 0; ms < endMs; ms += stepMs) {
        count++;
        onProgress?.call('Scanning frame $count/$total...');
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

        // Input tensor banayein (float32 0..1)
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
        final output =
            List.generate(1, (_) => List.generate(d1, (_) => List.filled(d2, 0.0)));

        interpreter.run(input, output);

        // Best ball detection dhoondhein (YOLOv8 output)
        double bestConf = 0.0;
        double bestX = 0.5;
        double bestY = 0.5;
        final bool channelsFirst = d1 < d2;
        final int n = channelsFirst ? d2 : d1;

        for (int i = 0; i < n; i++) {
          final double conf =
              channelsFirst ? output[0][4][i] : output[0][i][4];
          if (conf > bestConf) {
            bestConf = conf;
            final double cx =
                channelsFirst ? output[0][0][i] : output[0][i][0];
            final double cy =
                channelsFirst ? output[0][1][i] : output[0][i][1];
            bestX = cx > 1.5 ? cx / inW : cx;
            bestY = cy > 1.5 ? cy / inH : cy;
          }
        }

        if (bestConf > maxConfSeen) maxConfSeen = bestConf;
      if (bestConf >= 0.20) {
          pts.add(TrackedPoint(bestX, bestY, ms / 1000.0, bestConf));
        }
      }

      if (pts.length < 2) {
        onProgress?.call('No ball | Max: ${(maxConfSeen * 100).toStringAsFixed(0)}% | Hits: ${pts.length}');
        return null;
      }
      pts.sort((a, b) => a.tSec.compareTo(b.tSec));
      final TrackedPoint first = pts.first;
      final TrackedPoint last = pts.last;
      final TrackedPoint? mid = pts.length >= 3 ? pts[pts.length ~/ 2] : null;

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
